import CoreGraphics
import SwiftUI

#if os(iOS)
import UIKit
#endif

/// Full-photo darkroom preview by default (clean, unobstructed review).
/// - Press & hold anywhere on the photo to peek at the Clean Baseline ("ORIGINAL")
/// - Pinch to zoom (1x–4x) and double-tap to zoom/reset
/// - Toggle `showSplitCompare` ON for side-by-side draggable split-slider comparison
struct SplitCompareView: View {
    let beforeImage: CGImage?
    let afterImage: CGImage?
    let afterLabel: String
    let isRendering: Bool
    @Binding var showSplitCompare: Bool

    @State private var splitRatio: CGFloat = 0.5
    @State private var isDraggingSplit: Bool = false
    @State private var isPeekingOriginal: Bool = false
    @State private var crossedCenter: Bool = true
    @State private var zoomScale: CGFloat = 1.0
    @State private var lastZoomScale: CGFloat = 1.0

    #if os(iOS)
    private let detentHaptic = UISelectionFeedbackGenerator()
    #endif

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color(red: 0.04, green: 0.04, blue: 0.05)

                if let afterImage, let beforeImage {
                    let fitted = fittedRect(
                        imageSize: CGSize(width: afterImage.width, height: afterImage.height),
                        in: geo.size
                    )

                    if showSplitCompare {
                        splitView(before: beforeImage, after: afterImage, fitted: fitted)
                    } else {
                        cleanReviewView(before: beforeImage, after: afterImage, fitted: fitted)
                    }
                } else if isRendering {
                    VStack(spacing: 12) {
                        ProgressView()
                            .tint(.white.opacity(0.7))
                        Text("Developing negative...")
                            .font(.system(size: 13, weight: .medium, design: .monospaced))
                            .foregroundStyle(.white.opacity(0.6))
                    }
                } else {
                    VStack(spacing: 10) {
                        Image(systemName: "film.stack")
                            .font(.system(size: 32, weight: .light))
                            .foregroundStyle(Color(red: 0.94, green: 0.78, blue: 0.56).opacity(0.75))
                        Text("NO NEGATIVE LOADED")
                            .font(.system(size: 12, weight: .bold, design: .monospaced))
                            .tracking(1.4)
                            .foregroundStyle(.white.opacity(0.78))
                        Text("Import from Photos or Files below, or shoot in Camera.")
                            .font(.system(size: 12))
                            .foregroundStyle(.white.opacity(0.48))
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 28)
                    }
                }

                if isRendering {
                    VStack {
                        HStack {
                            Spacer()
                            ProgressView()
                                .controlSize(.small)
                                .tint(.white)
                                .padding(8)
                                .background(.ultraThinMaterial, in: Circle())
                                .padding(12)
                        }
                        Spacer()
                    }
                }
            }
        }
    }

    // MARK: - Default Clean Full-Photo Review (Hold to Peek Original, Pinch/Double-Tap to Zoom)

    private func cleanReviewView(before: CGImage, after: CGImage, fitted: CGSize) -> some View {
        ZStack {
            platformImage(isPeekingOriginal ? before : after)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: fitted.width, height: fitted.height)
                .scaleEffect(zoomScale)
                .clipped()

            // Only show a subtle floating pill while peeking Original or zoomed in
            if isPeekingOriginal || zoomScale > 1.05 {
                VStack {
                    HStack {
                        if isPeekingOriginal {
                            labelPill("ORIGINAL")
                        }
                        Spacer()
                        if zoomScale > 1.05 {
                            labelPill(String(format: "%.1f×", zoomScale))
                        }
                    }
                    .padding(10)
                    Spacer()
                }
                .frame(width: fitted.width, height: fitted.height)
                .transition(.opacity)
            }
        }
        .frame(width: fitted.width, height: fitted.height)
        .contentShape(Rectangle())
        .onLongPressGesture(minimumDuration: 0.16, maximumDistance: 24, pressing: { pressing in
            withAnimation(.easeOut(duration: 0.10)) {
                isPeekingOriginal = pressing
            }
            if pressing {
                #if os(iOS)
                detentHaptic.selectionChanged()
                #endif
            }
        }, perform: {})
        .simultaneousGesture(
            MagnificationGesture()
                .onChanged { val in
                    zoomScale = min(max(lastZoomScale * val, 1.0), 4.0)
                }
                .onEnded { _ in
                    if zoomScale < 1.08 {
                        withAnimation(.spring(response: 0.24, dampingFraction: 0.85)) {
                            zoomScale = 1.0
                        }
                    }
                    lastZoomScale = zoomScale
                }
        )
        .onTapGesture(count: 2) {
            #if os(iOS)
            detentHaptic.selectionChanged()
            #endif
            withAnimation(.spring(response: 0.26, dampingFraction: 0.85)) {
                if zoomScale > 1.08 {
                    zoomScale = 1.0
                } else {
                    zoomScale = 2.4
                }
                lastZoomScale = zoomScale
            }
        }
    }

    // MARK: - Optional Side-by-Side Split-Slider Compare Mode

    private func splitView(before: CGImage, after: CGImage, fitted: CGSize) -> some View {
        ZStack {
            platformImage(after)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: fitted.width, height: fitted.height)

            platformImage(before)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: fitted.width, height: fitted.height)
                .mask(
                    HStack(spacing: 0) {
                        Rectangle()
                            .frame(width: max(0, fitted.width * splitRatio))
                        Spacer(minLength: 0)
                    }
                )

            let handleX = fitted.width * splitRatio
            ZStack {
                Rectangle()
                    .fill(Color.white.opacity(0.88))
                    .frame(width: 1.5, height: fitted.height)
                    .shadow(color: .black.opacity(0.6), radius: 3)

                Circle()
                    .fill(.ultraThinMaterial)
                    .frame(width: 38, height: 38)
                    .overlay(Circle().stroke(Color.white.opacity(0.88), lineWidth: 1.4))
                    .overlay(
                        Image(systemName: "chevron.left.chevron.right")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(.white)
                    )
                    .shadow(color: .black.opacity(0.5), radius: 6)
            }
            .position(x: handleX, y: fitted.height * 0.5)

            VStack {
                HStack {
                    if splitRatio > 0.16 {
                        labelPill("ORIGINAL")
                    }
                    Spacer()
                    if splitRatio < 0.84 {
                        labelPill(afterLabel.uppercased())
                    }
                }
                .padding(10)
                Spacer()
            }
            .frame(width: fitted.width, height: fitted.height)
            .opacity(isDraggingSplit ? 1.0 : 0.80)
            .animation(.easeOut(duration: 0.15), value: isDraggingSplit)
        }
        .frame(width: fitted.width, height: fitted.height)
        .scaleEffect(zoomScale)
        .clipped()
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    isDraggingSplit = true
                    let ratio = min(max(value.location.x / max(fitted.width, 1), 0.0), 1.0)
                    let nearCenter = abs(ratio - 0.5) < 0.018
                    if nearCenter && !crossedCenter {
                        crossedCenter = true
                        #if os(iOS)
                        detentHaptic.selectionChanged()
                        #endif
                    } else if abs(ratio - 0.5) > 0.05 {
                        crossedCenter = false
                    }
                    splitRatio = nearCenter ? 0.5 : ratio
                }
                .onEnded { _ in
                    isDraggingSplit = false
                }
        )
        .onTapGesture(count: 2) {
            #if os(iOS)
            detentHaptic.selectionChanged()
            #endif
            withAnimation(.spring(response: 0.26, dampingFraction: 0.85)) {
                splitRatio = 0.5
            }
        }
    }

    private func labelPill(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .semibold, design: .monospaced))
            .tracking(0.8)
            .foregroundStyle(.white.opacity(0.92))
            .padding(.horizontal, 9)
            .padding(.vertical, 4.5)
            .background(.ultraThinMaterial, in: Capsule())
            .overlay(Capsule().stroke(Color.white.opacity(0.14), lineWidth: 0.6))
    }

    private func fittedRect(imageSize: CGSize, in container: CGSize) -> CGSize {
        guard imageSize.width > 0, imageSize.height > 0, container.width > 0, container.height > 0 else {
            return container
        }
        let imgAspect = imageSize.width / imageSize.height
        let boxAspect = container.width / container.height
        if imgAspect > boxAspect {
            let w = container.width
            return CGSize(width: w, height: w / imgAspect)
        } else {
            let h = container.height
            return CGSize(width: h * imgAspect, height: h)
        }
    }

    private func platformImage(_ cgImage: CGImage) -> Image {
        #if os(iOS)
        return Image(uiImage: UIImage(cgImage: cgImage))
        #else
        return Image(nsImage: NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height)))
        #endif
    }
}
