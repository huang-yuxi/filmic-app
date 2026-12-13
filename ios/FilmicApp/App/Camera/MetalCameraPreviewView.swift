import AVKit
import CoreVideo
import FilmicEngine
import Metal
import MetalKit
import SwiftUI

#if os(iOS)
/// Metal camera viewfinder backed by `MTKView`, zero-copy `CVMetalTextureCache`, and native
/// `AVCaptureEventInteraction` for the iPhone Hardware Camera Control & Volume shutter buttons.
struct MetalCameraPreviewView: UIViewRepresentable {
    let engine: FilmicMetalEngine?
    let frameBox: LiveViewfinderFrameBox
    let onHardwareShutter: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(engine: engine, frameBox: frameBox, onHardwareShutter: onHardwareShutter)
    }

    func makeUIView(context: Context) -> MTKView {
        let view = MTKView()
        view.device = engine?.device ?? MTLCreateSystemDefaultDevice()
        view.framebufferOnly = false
        view.colorPixelFormat = .bgra8Unorm
        view.preferredFramesPerSecond = 60
        view.isPaused = false
        view.enableSetNeedsDisplay = false
        view.contentMode = .scaleAspectFill
        view.backgroundColor = .black
        view.delegate = context.coordinator

        // Hook the physical iPhone Camera Control button + Volume buttons to trigger capture!
        if #available(iOS 17.2, *) {
            let interaction = AVCaptureEventInteraction(
                primary: { [weak coord = context.coordinator] event in
                    if event.phase == .ended {
                        coord?.triggerShutter()
                    }
                },
                secondary: { [weak coord = context.coordinator] event in
                    if event.phase == .ended {
                        coord?.triggerShutter()
                    }
                }
            )
            view.addInteraction(interaction)
        }
        return view
    }

    func updateUIView(_ uiView: MTKView, context: Context) {
        context.coordinator.engine = engine
        context.coordinator.onHardwareShutter = onHardwareShutter
    }

    final class Coordinator: NSObject, MTKViewDelegate {
        var engine: FilmicMetalEngine? {
            didSet {
                if textureCache == nil, let dev = engine?.device {
                    CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, dev, nil, &textureCache)
                }
            }
        }
        var onHardwareShutter: () -> Void
        private let frameBox: LiveViewfinderFrameBox
        private let scratch = LiveViewfinderScratch()
        private var textureCache: CVMetalTextureCache?
        private var lastFrameCounter: UInt32 = .max
        private var lastLookVersion: UInt32 = .max
        private var lastDrawableSize: CGSize = .zero
        private let inFlight = DispatchSemaphore(value: 2)

        init(engine: FilmicMetalEngine?, frameBox: LiveViewfinderFrameBox, onHardwareShutter: @escaping () -> Void) {
            self.frameBox = frameBox
            self.onHardwareShutter = onHardwareShutter
            super.init()
            self.engine = engine
            if let dev = engine?.device {
                CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, dev, nil, &textureCache)
            }
        }

        func triggerShutter() {
            Task { @MainActor [weak self] in
                self?.onHardwareShutter()
            }
        }

        func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
            lastDrawableSize = .zero
        }

        func draw(in view: MTKView) {
            guard let engine, let textureCache else { return }

            let snap = frameBox.snapshot()
            guard let pb = snap.pixelBuffer, let recipe = snap.recipe, let lut = snap.lut else { return }

            let size = view.drawableSize
            if snap.frameCounter == lastFrameCounter && snap.lookVersion == lastLookVersion && size == lastDrawableSize {
                return
            }
            guard inFlight.wait(timeout: .now()) == .success else { return }

            guard let drawable = view.currentDrawable else {
                inFlight.signal()
                return
            }

            guard let cb = engine.commandQueue.makeCommandBuffer() else {
                inFlight.signal()
                return
            }

            let pixFmt = CVPixelBufferGetPixelFormatType(pb)
            let is10BitLog = (pixFmt == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange ||
                              pixFmt == kCVPixelFormatType_420YpCbCr10BiPlanarFullRange)

            do {
                if is10BitLog {
                    let yW = CVPixelBufferGetWidthOfPlane(pb, 0)
                    let yH = CVPixelBufferGetHeightOfPlane(pb, 0)
                    let cW = CVPixelBufferGetWidthOfPlane(pb, 1)
                    let cH = CVPixelBufferGetHeightOfPlane(pb, 1)
                    var cvY: CVMetalTexture?
                    var cvC: CVMetalTexture?
                    let s0 = CVMetalTextureCacheCreateTextureFromImage(
                        kCFAllocatorDefault, textureCache, pb, nil, .r16Unorm, yW, yH, 0, &cvY
                    )
                    let s1 = CVMetalTextureCacheCreateTextureFromImage(
                        kCFAllocatorDefault, textureCache, pb, nil, .rg16Unorm, cW, cH, 1, &cvC
                    )
                    guard s0 == kCVReturnSuccess, s1 == kCVReturnSuccess,
                          let cvY, let cvC,
                          let yTex = CVMetalTextureGetTexture(cvY),
                          let cTex = CVMetalTextureGetTexture(cvC) else {
                        inFlight.signal()
                        return
                    }
                    try engine.encodeLiveAppleLogFrame(
                        cb: cb,
                        yPlaneTexture: yTex,
                        cbcrPlaneTexture: cTex,
                        outputTexture: drawable.texture,
                        scratch: scratch,
                        recipe: recipe,
                        lutTexture: lut,
                        glowMode: snap.glow,
                        isFullRange: pixFmt == kCVPixelFormatType_420YpCbCr10BiPlanarFullRange,
                        frameSeed: 42 &+ (snap.frameCounter / 2)
                    )
                    let semaphore = inFlight
                    cb.addCompletedHandler { _ in
                        _ = cvY
                        _ = cvC
                        _ = pb
                        semaphore.signal()
                    }
                } else {
                    let width = CVPixelBufferGetWidth(pb)
                    let height = CVPixelBufferGetHeight(pb)
                    var cvTex: CVMetalTexture?
                    let status = CVMetalTextureCacheCreateTextureFromImage(
                        kCFAllocatorDefault, textureCache, pb, nil, .bgra8Unorm, width, height, 0, &cvTex
                    )
                    guard status == kCVReturnSuccess,
                          let cvTex,
                          let camTex = CVMetalTextureGetTexture(cvTex) else {
                        inFlight.signal()
                        return
                    }
                    try engine.encodeLiveViewfinderFrame(
                        cb: cb,
                        cameraTexture: camTex,
                        drawableTexture: drawable.texture,
                        scratch: scratch,
                        recipe: recipe,
                        lutTexture: lut,
                        glowMode: snap.glow,
                        isP3Input: true,
                        frameSeed: 42 &+ (snap.frameCounter / 2)
                    )
                    let semaphore = inFlight
                    cb.addCompletedHandler { _ in
                        _ = cvTex
                        _ = pb
                        semaphore.signal()
                    }
                }
                cb.present(drawable)
                cb.commit()
                lastFrameCounter = snap.frameCounter
                lastLookVersion = snap.lookVersion
                lastDrawableSize = size
            } catch {
                inFlight.signal()
            }
        }
    }
}
#endif
