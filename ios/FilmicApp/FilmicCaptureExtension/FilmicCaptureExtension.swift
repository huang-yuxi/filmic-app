import AVFoundation
import AVKit
import ExtensionKit
import Foundation
import LockedCameraCapture
import SwiftUI
import UIKit

@main
struct FilmicCaptureExtension: LockedCameraCaptureExtension {
    var body: some LockedCameraCaptureExtensionScene {
        LockedCameraCaptureUIScene { session in
            FilmicLockedCaptureView(session: session)
        }
    }
}

/// Fast, lightweight Lock Screen viewfinder for Camera Control launch while iPhone is locked.
/// Supports instant ProRAW/HEIC capture via on-screen shutter or the physical Camera Control button,
/// saves captures into `session.sessionContentURL` for automatic film development in FilmicApp,
/// and offers one-tap transition into the full Filmic darkroom camera.
struct FilmicLockedCaptureView: View {
    let session: LockedCameraCaptureSession
    @StateObject private var controller = LockedCameraController()

    private let amber = Color(red: 0.94, green: 0.78, blue: 0.56)

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            LockedPreviewLayerView(
                captureSession: controller.captureSession,
                onHardwareShutter: {
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    controller.capturePhoto(into: session.sessionContentURL)
                }
            )
            .ignoresSafeArea()

            if controller.flashActive {
                Color.black.opacity(0.8).ignoresSafeArea()
            }

            VStack {
                HStack {
                    HStack(spacing: 6) {
                        Circle().fill(amber).frame(width: 7, height: 7)
                        Text("FILMIC")
                            .font(.system(size: 12, weight: .bold, design: .monospaced))
                            .tracking(2.0)
                            .foregroundStyle(.white)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(.ultraThinMaterial, in: Capsule())

                    Spacer()

                    Button {
                        Task {
                            let activity = NSUserActivity(activityType: NSUserActivityTypeLockedCameraCapture)
                            try? await session.openApplication(for: activity)
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Text("OPEN FILMIC")
                                .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                            Image(systemName: "arrow.up.right")
                                .font(.system(size: 10, weight: .bold))
                        }
                        .foregroundStyle(.black)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(amber, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 18)
                .padding(.top, 18)

                Spacer()

                if let status = controller.statusMessage {
                    Text(status)
                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .background(.ultraThinMaterial, in: Capsule())
                        .padding(.bottom, 12)
                }

                HStack {
                    Spacer()
                    Button {
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        controller.capturePhoto(into: session.sessionContentURL)
                    } label: {
                        ZStack {
                            Circle().stroke(Color.white.opacity(0.92), lineWidth: 3.5).frame(width: 74, height: 74)
                            Circle()
                                .fill(controller.isCapturing ? amber : .white)
                                .frame(width: 62, height: 62)
                        }
                    }
                    .buttonStyle(.plain)
                    .disabled(controller.isCapturing)
                    Spacer()
                }
                .padding(.bottom, 28)
            }
        }
        .onAppear { controller.start() }
        .onDisappear { controller.stop() }
    }
}

// MARK: - Lightweight Extension-Safe Camera Controller

final class LockedCameraController: NSObject, ObservableObject, @unchecked Sendable {
    let captureSession = AVCaptureSession()
    private let queue = DispatchQueue(label: "com.filmic.locked.camera", qos: .userInitiated)
    private let photoOutput = AVCapturePhotoOutput()
    private var isConfigured = false
    private var activeDelegates: [Int64: LockedPhotoDelegate] = [:]

    @MainActor @Published var isCapturing = false
    @MainActor @Published var flashActive = false
    @MainActor @Published var statusMessage: String?

    func start() {
        queue.async { [weak self] in
            guard let self else { return }
            if !self.isConfigured {
                self.configure()
            }
            if !self.captureSession.isRunning {
                self.captureSession.startRunning()
            }
        }
    }

    func stop() {
        queue.async { [weak self] in
            guard let self else { return }
            if self.captureSession.isRunning {
                self.captureSession.stopRunning()
            }
        }
    }

    private func configure() {
        captureSession.beginConfiguration()
        captureSession.sessionPreset = .photo
        if let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
           let input = try? AVCaptureDeviceInput(device: device),
           captureSession.canAddInput(input) {
            captureSession.addInput(input)
        }
        if captureSession.canAddOutput(photoOutput) {
            captureSession.addOutput(photoOutput)
            if photoOutput.isAppleProRAWSupported {
                photoOutput.isAppleProRAWEnabled = true
            }
        }
        captureSession.commitConfiguration()
        isConfigured = true
    }

    func capturePhoto(into directory: URL) {
        Task { @MainActor in
            guard !isCapturing else { return }
            isCapturing = true
            flashActive = true
            Task {
                try? await Task.sleep(for: .milliseconds(90))
                flashActive = false
            }
        }

        queue.async { [weak self] in
            guard let self else { return }
            let settings: AVCapturePhotoSettings
            if let rawFmt = self.photoOutput.availableRawPhotoPixelFormatTypes.first(where: {
                AVCapturePhotoOutput.isAppleProRAWPixelFormat($0)
            }) ?? self.photoOutput.availableRawPhotoPixelFormatTypes.first {
                settings = AVCapturePhotoSettings(rawPixelFormatType: rawFmt)
            } else {
                settings = AVCapturePhotoSettings(format: [AVVideoCodecKey: AVVideoCodecType.hevc])
            }
            let uid = settings.uniqueID
            let delegate = LockedPhotoDelegate { [weak self] data, isRAW in
                self?.queue.async { self?.activeDelegates[uid] = nil }
                if let data {
                    let ext = isRAW ? "dng" : "heic"
                    let fileURL = directory.appendingPathComponent("FILMIC_LOCK_\(Int(Date().timeIntervalSince1970)).\(ext)")
                    try? data.write(to: fileURL, options: .atomic)
                }
                Task { @MainActor [weak self] in
                    self?.isCapturing = false
                    self?.statusMessage = data != nil ? "Saved · Will develop in Filmic" : "Capture failed"
                    try? await Task.sleep(for: .seconds(1.8))
                    self?.statusMessage = nil
                }
            }
            self.activeDelegates[uid] = delegate
            self.photoOutput.capturePhoto(with: settings, delegate: delegate)
        }
    }
}

private final class LockedPhotoDelegate: NSObject, AVCapturePhotoCaptureDelegate, @unchecked Sendable {
    let completion: (Data?, Bool) -> Void
    init(completion: @escaping (Data?, Bool) -> Void) { self.completion = completion }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        completion(error == nil ? photo.fileDataRepresentation() : nil, photo.isRawPhoto)
    }
}

private struct LockedPreviewLayerView: UIViewRepresentable {
    let captureSession: AVCaptureSession
    let onHardwareShutter: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onHardwareShutter: onHardwareShutter)
    }

    func makeUIView(context: Context) -> PreviewHostView {
        let view = PreviewHostView()
        view.previewLayer.session = captureSession
        view.previewLayer.videoGravity = .resizeAspectFill
        let interaction = AVCaptureEventInteraction(
            primary: { [weak coord = context.coordinator] event in
                if event.phase == .ended { coord?.fire() }
            },
            secondary: { [weak coord = context.coordinator] event in
                if event.phase == .ended { coord?.fire() }
            }
        )
        view.addInteraction(interaction)
        return view
    }

    func updateUIView(_ uiView: PreviewHostView, context: Context) {
        context.coordinator.onHardwareShutter = onHardwareShutter
    }

    final class Coordinator {
        var onHardwareShutter: () -> Void
        init(onHardwareShutter: @escaping () -> Void) { self.onHardwareShutter = onHardwareShutter }
        func fire() {
            Task { @MainActor [weak self] in self?.onHardwareShutter() }
        }
    }

    final class PreviewHostView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    }
}
