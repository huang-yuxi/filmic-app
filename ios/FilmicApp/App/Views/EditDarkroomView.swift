import FilmicEngine
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

#if os(iOS)
import UIKit
#endif

/// Darkroom Edit Lab supporting both **Portrait** and **Horizontal (Landscape)** layouts,
/// with an unmistakable **Thumb-Zone Bottom Bar (`‹ Camera` | `Photos` | `Files` | `Export`)**
/// plus a native **left-edge swipe-right gesture** to glide straight back to Live Capture.
struct EditDarkroomView: View {
    @ObservedObject var vm: EditViewModel
    var isSyncRunning: Bool = false
    var onOpenCamera: (() -> Void)?
    var onOpenCameraSync: (() -> Void)? = nil
    @State private var showFileImporter = false
    @State private var showSplitCompare = false

    private let amber = Color(red: 0.94, green: 0.78, blue: 0.56)

    private static let importableTypes: [UTType] = [
        .rawImage,
        .image,
        .jpeg,
        .heic,
        .png
    ]

    var body: some View {
        GeometryReader { geo in
            let isLandscape = geo.size.width > geo.size.height

            ZStack {
                Color(red: 0.05, green: 0.05, blue: 0.06)
                    .ignoresSafeArea()

                if isLandscape {
                    landscapeBody
                } else {
                    portraitBody
                }

                // Export Progress Overlay
                if vm.isExporting {
                    exportOverlay
                }

                // Toast Banner
                if let toast = vm.toastMessage {
                    VStack {
                        Spacer()
                        Text(toast)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                            .background(.ultraThinMaterial, in: Capsule())
                            .overlay(Capsule().stroke(amber.opacity(0.45), lineWidth: 0.8))
                            .shadow(color: .black.opacity(0.4), radius: 10)
                            .padding(.bottom, isLandscape ? 28 : 190)
                    }
                    .transition(.opacity.combined(with: .scale(scale: 0.95)))
                }
            }
            // Native left-edge swipe-right gesture to glide straight back to Live Capture!
            .simultaneousGesture(
                DragGesture(minimumDistance: 24)
                    .onEnded { value in
                        if let onOpenCamera,
                           value.startLocation.x < 34,
                           value.translation.width > 72,
                           abs(value.translation.height) < 80 {
                            #if os(iOS)
                            UISelectionFeedbackGenerator().selectionChanged()
                            #endif
                            onOpenCamera()
                        }
                    }
            )
        }
        .preferredColorScheme(.dark)
        .fileImporter(
            isPresented: $showFileImporter,
            allowedContentTypes: Self.importableTypes,
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                if let url = urls.first {
                    vm.loadFromFileURL(url, securityScoped: true)
                }
            case .failure(let error):
                vm.errorMessage = error.localizedDescription
            }
        }
        .alert("Filmic Darkroom", isPresented: Binding(
            get: { vm.errorMessage != nil },
            set: { if !$0 { vm.errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) { vm.errorMessage = nil }
        } message: {
            Text(vm.errorMessage ?? "")
        }
    }

    // MARK: - Portrait Layout

    private var portraitBody: some View {
        VStack(spacing: 0) {
            // Minimal, calm top telemetry header (actions live down in the thumb zone!)
            compactTopHeader

            SplitCompareView(
                beforeImage: vm.baselineImage,
                afterImage: vm.gradedImage,
                afterLabel: vm.selectedRecipe?.short ?? "Film",
                isRendering: vm.isRendering || vm.isLoadingPhoto,
                showSplitCompare: $showSplitCompare
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            // Darkroom Bottom Deck + Thumb-Zone Action Bar
            VStack(spacing: 10) {
                ControlDeckView(
                    opticalGlow: $vm.opticalGlow,
                    meteringMode: $vm.meteringMode,
                    aspectRatio: $vm.aspectRatio,
                    manualExposureEV: $vm.manualExposureEV,
                    metering: vm.metering
                )

                RecipeDialView(
                    categories: vm.categories,
                    selectedCategory: $vm.selectedCategory,
                    recipes: vm.filteredRecipes,
                    selectedRecipe: $vm.selectedRecipe
                )

                thumbActionBar(compact: false)
            }
            .padding(.top, 10)
            .padding(.bottom, 8)
            .background(
                Color(red: 0.075, green: 0.075, blue: 0.09)
                    .overlay(
                        Rectangle()
                            .fill(Color.white.opacity(0.08))
                            .frame(height: 0.5),
                        alignment: .top
                    )
                    .ignoresSafeArea(edges: .bottom)
            )
        }
    }

    // MARK: - Horizontal / Landscape Layout (Left Split Canvas + Right Inspector Rail)

    private var landscapeBody: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                compactTopHeader
                SplitCompareView(
                    beforeImage: vm.baselineImage,
                    afterImage: vm.gradedImage,
                    afterLabel: vm.selectedRecipe?.short ?? "Film",
                    isRendering: vm.isRendering || vm.isLoadingPhoto,
                    showSplitCompare: $showSplitCompare
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(maxWidth: .infinity)

            VStack(spacing: 0) {
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 12) {
                        ControlDeckView(
                            opticalGlow: $vm.opticalGlow,
                            meteringMode: $vm.meteringMode,
                            aspectRatio: $vm.aspectRatio,
                            manualExposureEV: $vm.manualExposureEV,
                            metering: vm.metering,
                            isCompact: true
                        )
                        RecipeDialView(
                            categories: vm.categories,
                            selectedCategory: $vm.selectedCategory,
                            recipes: vm.filteredRecipes,
                            selectedRecipe: $vm.selectedRecipe
                        )
                    }
                    .padding(.vertical, 12)
                }

                Divider().overlay(Color.white.opacity(0.08))

                thumbActionBar(compact: true)
                    .padding(.vertical, 8)
            }
            .frame(width: 344)
            .background(
                Color(red: 0.075, green: 0.075, blue: 0.09)
                    .overlay(
                        Rectangle().fill(Color.white.opacity(0.08)).frame(width: 0.5),
                        alignment: .leading
                    )
                    .ignoresSafeArea(edges: [.trailing, .bottom])
            )
        }
    }

    // MARK: - Calm Top Telemetry Header

    private var compactTopHeader: some View {
        HStack(spacing: 8) {
            Text("FILMIC LAB")
                .font(.system(size: 12, weight: .bold, design: .monospaced))
                .tracking(1.6)
                .foregroundStyle(.white.opacity(0.92))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    if !vm.photoResolutionLabel.isEmpty {
                        metaBadge(vm.photoResolutionLabel)
                    }
                    if let m = vm.metering {
                        if let ev100 = m.exifEV100 {
                            metaBadge(String(format: "EV %.1f", ev100))
                        }
                        metaBadge(m.sceneKey.rawValue.uppercased())
                        if m.isFaceRescued && vm.meteringMode == .face {
                            metaBadge(String(format: "FACE %+.2f", m.faceDeltaEV), highlighted: true)
                        }
                    }
                    if vm.renderTimeMs > 0 {
                        Text(String(format: "%.0f ms", vm.renderTimeMs))
                            .font(.system(size: 10, weight: .medium, design: .monospaced))
                            .foregroundStyle(.white.opacity(0.42))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                }
            }

            if let onOpenCameraSync {
                Button {
                    #if os(iOS)
                    UISelectionFeedbackGenerator().selectionChanged()
                    #endif
                    onOpenCameraSync()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "dot.radiowaves.left.and.right")
                            .font(.system(size: 11, weight: .semibold))
                        Text("Sync")
                            .font(.system(size: 11, weight: .semibold))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .foregroundStyle(isSyncRunning ? Color.green : amber)
                    .padding(.horizontal, 9)
                    .frame(minHeight: 30)
                    .background(isSyncRunning ? Color.green.opacity(0.16) : amber.opacity(0.14), in: Capsule())
                    .overlay(Capsule().stroke(isSyncRunning ? Color.green.opacity(0.55) : amber.opacity(0.45), lineWidth: 0.8))
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Open Sony and Camera Wireless Sync")
            }

            // Optional Split-Compare Toggle (Clean full-photo review is default; hold photo to peek original)
            Button {
                #if os(iOS)
                UISelectionFeedbackGenerator().selectionChanged()
                #endif
                withAnimation(.easeInOut(duration: 0.16)) {
                    showSplitCompare.toggle()
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "rectangle.split.2x1")
                        .font(.system(size: 11.5, weight: .semibold))
                    Text("Split")
                        .font(.system(size: 11, weight: .semibold))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
                .foregroundStyle(showSplitCompare ? amber : .white.opacity(0.68))
                .padding(.horizontal, 9)
                .frame(minHeight: 30)
                .background(showSplitCompare ? amber.opacity(0.16) : Color.white.opacity(0.08), in: Capsule())
                .overlay(Capsule().stroke(showSplitCompare ? amber.opacity(0.5) : Color.white.opacity(0.08), lineWidth: 0.8))
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Toggle before and after split comparison")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
    }

    // MARK: - Unmistakable Thumb-Zone Action Bar (Camera | Photos | Files | Export)

    private func thumbActionBar(compact: Bool) -> some View {
        HStack(spacing: compact ? 6 : 8) {
            if let onOpenCamera {
                Button {
                    #if os(iOS)
                    UISelectionFeedbackGenerator().selectionChanged()
                    #endif
                    onOpenCamera()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "camera.fill")
                            .font(.system(size: compact ? 12.5 : 13.5, weight: .semibold))
                        Text("Camera")
                            .font(.system(size: compact ? 11.5 : 12.5, weight: .semibold))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .foregroundStyle(amber)
                    .padding(.horizontal, compact ? 10 : 13)
                    .frame(minHeight: compact ? 38 : 42)
                    .background(amber.opacity(0.14), in: Capsule())
                    .overlay(Capsule().stroke(amber.opacity(0.5), lineWidth: 0.9))
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Return to live camera capture")
            }

            Spacer(minLength: 2)

            PhotosPicker(
                selection: $vm.selectedPhotosItem,
                matching: .images,
                preferredItemEncoding: .current
            ) {
                HStack(spacing: 4) {
                    Image(systemName: "photo.on.rectangle")
                        .font(.system(size: compact ? 12 : 13, weight: .semibold))
                    Text("Photos")
                        .font(.system(size: compact ? 11.5 : 12, weight: .medium))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
                .foregroundStyle(.white.opacity(0.9))
                .padding(.horizontal, compact ? 9 : 11)
                .frame(minHeight: compact ? 38 : 42)
                .background(Color.white.opacity(0.09), in: Capsule())
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Import from Photos")

            Button {
                showFileImporter = true
            } label: {
                Image(systemName: "folder")
                    .font(.system(size: compact ? 13 : 14, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.9))
                    .frame(width: compact ? 38 : 42, height: compact ? 38 : 42)
                    .background(Color.white.opacity(0.09), in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Import RAW from Files")

            Button {
                vm.exportToPhotos()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "square.and.arrow.down")
                        .font(.system(size: compact ? 12 : 12.5, weight: .bold))
                    Text("Export")
                        .font(.system(size: compact ? 11.5 : 12.5, weight: .bold))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
                .foregroundStyle(.black)
                .padding(.horizontal, compact ? 11 : 14)
                .frame(minHeight: compact ? 38 : 42)
                .background(amber, in: Capsule())
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .disabled(vm.gradedImage == nil || vm.isExporting)
            .opacity(vm.gradedImage == nil ? 0.4 : 1.0)
        }
        .padding(.horizontal, compact ? 10 : 14)
        .padding(.top, 2)
    }

    private func metaBadge(_ text: String, highlighted: Bool = false) -> some View {
        Text(text)
            .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(highlighted ? amber : .white.opacity(0.62))
            .padding(.horizontal, 6)
            .padding(.vertical, 2.5)
            .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
    }

    private var exportOverlay: some View {
        ZStack {
            Color.black.opacity(0.65).ignoresSafeArea()
            VStack(spacing: 14) {
                ProgressView(value: vm.exportProgress)
                    .progressViewStyle(.linear)
                    .tint(amber)
                    .frame(width: 220)
                Text(String(format: "Exporting full-res tiles... %.0f%%", vm.exportProgress * 100))
                    .font(.system(size: 13, weight: .medium, design: .monospaced))
                    .foregroundStyle(.white)
            }
            .padding(24)
            .background(Color(red: 0.11, green: 0.11, blue: 0.13), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(Color.white.opacity(0.12), lineWidth: 1)
            )
        }
    }
}
