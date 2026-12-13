import FilmicEngine
import SwiftUI

#if os(iOS)
import UIKit

enum ManualDialTab: String, CaseIterable, Identifiable {
    case aperture, shutter, iso, ev, wb, focus
    var id: String { rawValue }

    var caption: String {
        switch self {
        case .aperture: return "ƒ/"
        case .shutter: return "SHUTTER"
        case .iso: return "ISO"
        case .ev: return "EV"
        case .wb: return "WB"
        case .focus: return "FOCUS"
        }
    }
}

/// Pro 60 FPS Metal still-photography capture screen supporting:
/// - 35mm-equivalent focal length switcher (**13 / 24 / 28 / 35 / 48 / 120mm**) with customizable startup default
/// - 12 / 24 / 48 MP output resolution + Save Original toggle + internal Linear ProRAW
/// - Both **Portrait (3:4)** and **Horizontal / Landscape (4:3)** ergonomic darkroom camera layouts
/// - iPhone **Hardware Camera Control** button (full press = shutter, light-press slide = Film Stock / Aperture / EV / Glow)
/// - iOS 27 physical variable aperture (`Av` / `M`), shutter speed (`Tv` / `M`), ISO, WB lock, manual focus
struct CaptureView: View {
    @ObservedObject var camera: ProCameraController
    var isSyncRunning: Bool = false
    let onOpenLastShot: (URL) -> Void
    let onOpenLab: () -> Void
    var onOpenCameraSync: (() -> Void)? = nil

    @Environment(\.scenePhase) private var scenePhase
    @State private var activeDial: ManualDialTab? = .ev
    @State private var lastHapticEVStep: Int = 0
    @State private var showOutputSettings: Bool = false

    private let amber = Color(red: 0.94, green: 0.78, blue: 0.56)
    private let panel = Color(red: 0.045, green: 0.045, blue: 0.055)
    private let selectionHaptic = UISelectionFeedbackGenerator()

    var body: some View {
        GeometryReader { outerGeo in
            let isLandscape = outerGeo.size.width > outerGeo.size.height

            ZStack {
                panel.ignoresSafeArea()

                if isLandscape {
                    landscapeLayout
                } else {
                    portraitLayout
                }

                if let toast = camera.statusToast {
                    VStack {
                        Text(toast)
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(.ultraThinMaterial, in: Capsule())
                            .overlay(Capsule().stroke(amber.opacity(0.45), lineWidth: 0.8))
                            .shadow(color: .black.opacity(0.45), radius: 10)
                            .padding(.top, isLandscape ? 14 : 54)
                        Spacer()
                    }
                    .transition(.opacity.combined(with: .move(edge: .top)))
                    .animation(.easeOut(duration: 0.18), value: camera.statusToast)
                }
            }
            .onChange(of: outerGeo.size) { _, _ in
                camera.updateOrientationFromWindowScene()
            }
        }
        .onAppear {
            selectionHaptic.prepare()
            camera.startCamera()
        }
        .onDisappear { camera.stopCamera() }
        .onChange(of: scenePhase) { _, newPhase in
            switch newPhase {
            case .active:
                camera.startCamera()
            case .background:
                camera.stopCamera()
            default:
                break
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIDevice.orientationDidChangeNotification)) { _ in
            camera.updateOrientationFromWindowScene()
        }
        .sheet(isPresented: $showOutputSettings) {
            outputSettingsSheet
                .presentationDetents([.large, .fraction(0.84)])
                .presentationDragIndicator(.visible)
                .presentationBackground(Color(red: 0.075, green: 0.075, blue: 0.09))
        }
        .alert("Filmic Camera", isPresented: Binding(
            get: { camera.errorMessage != nil },
            set: { if !$0 { camera.errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) { camera.errorMessage = nil }
        } message: {
            Text(camera.errorMessage ?? "")
        }
    }

    // MARK: - Portrait Layout (3:4 Optical Viewfinder + Bottom Control Deck)

    private var portraitLayout: some View {
        VStack(spacing: 0) {
            statusRow
                .padding(.horizontal, 12)
                .frame(height: 44)
                .opacity(camera.isCameraControlFullscreen ? 0 : 1)

            viewfinder(aspectRatio: 3.0 / 4.0, isLandscape: false)
                .padding(.horizontal, 6)

            VStack(spacing: 8) {
                modeRow
                readoutTabs

                if let dial = activeDial {
                    activeDialView(for: dial)
                        .frame(height: 42)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }

                filmStrip
                shutterRow
            }
            .padding(.top, 8)
            .padding(.bottom, 6)
            .opacity(camera.isCameraControlFullscreen ? 0.08 : 1)
            .animation(.easeOut(duration: 0.16), value: activeDial)
            .animation(.easeOut(duration: 0.18), value: camera.isCameraControlFullscreen)
        }
    }

    // MARK: - Horizontal / Landscape Layout (Leica-Style Side Rails + Full-Height 4:3 Viewfinder)

    private var landscapeLayout: some View {
        HStack(spacing: 8) {
            VStack(spacing: 8) {
                Button {
                    selectionHaptic.selectionChanged()
                    showOutputSettings = true
                } label: {
                    VStack(spacing: 1) {
                        Text("FILMIC")
                            .font(.system(size: 11, weight: .bold, design: .monospaced))
                            .tracking(1.4)
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                        Text(compactOutputBadge)
                            .font(.system(size: 8.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(amber.opacity(0.9))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                    .padding(.vertical, 4)
                    .padding(.horizontal, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.top, 4)

                VStack(spacing: 3) {
                    ForEach(ExposureControlMode.allCases) { mode in
                        let active = (mode == camera.exposureMode)
                        let disabled = (mode == .aperturePriority && !camera.supportsVariableAperture)
                        Button {
                            selectExposureMode(mode)
                        } label: {
                            Text(mode.title)
                                .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                                .foregroundStyle(active ? .black : (disabled ? .white.opacity(0.24) : .white.opacity(0.75)))
                                .frame(width: 56, height: 32)
                                .background(active ? amber : Color.white.opacity(0.06), in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(3)
                .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 20, style: .continuous))

                Spacer(minLength: 4)

                if camera.proRAWAvailable {
                    statusToggleButton(
                        label: camera.captureProRAW ? "RAW" : "HEIC",
                        systemImage: nil,
                        isOn: camera.captureProRAW,
                        accessibility: "Toggle ProRAW"
                    ) {
                        selectionHaptic.selectionChanged()
                        camera.captureProRAW.toggle()
                    }
                }
                aspectMenuPill(compact: true)
                meteringMenuPill(compact: true)
                statusToggleButton(
                    label: nil,
                    systemImage: "squareshape.split.3x3",
                    isOn: camera.showGrid,
                    accessibility: "Toggle 3 by 3 composition grid"
                ) {
                    selectionHaptic.selectionChanged()
                    camera.showGrid.toggle()
                    camera.showToast(camera.showGrid ? "3×3 Grid On" : "3×3 Grid Off")
                }
            }
            .frame(width: 74)
            .padding(.vertical, 6)
            .opacity(camera.isCameraControlFullscreen ? 0.08 : 1)

            viewfinder(aspectRatio: 4.0 / 3.0, isLandscape: true)
                .padding(.vertical, 4)

            VStack(spacing: 8) {
                segmented(
                    items: OpticalGlowMode.allCases.map { ($0.displayName, $0 == camera.opticalGlow, false) },
                    font: .system(size: 10.5, weight: .semibold),
                    amberFill: false,
                    fillWidth: true
                ) { index in
                    selectionHaptic.selectionChanged()
                    camera.opticalGlow = OpticalGlowMode.allCases[index]
                }

                LazyVGrid(columns: [GridItem(.flexible(), spacing: 4), GridItem(.flexible(), spacing: 4), GridItem(.flexible(), spacing: 4)], spacing: 4) {
                    ForEach(ManualDialTab.allCases) { tab in
                        readoutCard(for: tab, compact: true)
                    }
                }

                if let dial = activeDial {
                    activeDialView(for: dial)
                        .frame(height: 38)
                }

                landscapeFilmGrid
                    .frame(maxHeight: .infinity)

                HStack(spacing: 14) {
                    lastShotThumbnailButton(size: 46)
                    shutterButton(outer: 64, inner: 52)
                    labButton(size: 46)
                }
                .padding(.top, 2)
                .padding(.bottom, 2)
            }
            .frame(width: 266)
            .padding(.vertical, 6)
            .padding(.trailing, 4)
            .opacity(camera.isCameraControlFullscreen ? 0.08 : 1)
        }
        .padding(.horizontal, 6)
        .animation(.easeOut(duration: 0.18), value: camera.isCameraControlFullscreen)
    }

    // MARK: - Top Status Row (Portrait)

    private var statusRow: some View {
        HStack(spacing: 4) {
            Button {
                selectionHaptic.selectionChanged()
                showOutputSettings = true
            } label: {
                VStack(alignment: .leading, spacing: 1) {
                    Text("FILMIC")
                        .font(.system(size: 13, weight: .bold, design: .monospaced))
                        .tracking(2.0)
                        .foregroundStyle(.white)
                    HStack(spacing: 3) {
                        Text(captureFormatLabel)
                            .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(amber.opacity(0.88))
                        Image(systemName: "chevron.down")
                            .font(.system(size: 7.5, weight: .bold))
                            .foregroundStyle(amber.opacity(0.75))
                    }
                }
                .padding(.leading, 4)
                .frame(minHeight: 40, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Capture settings: default focal length, output resolution, and save original")

            Spacer()

            aspectMenuPill(compact: false)
            meteringMenuPill(compact: false)
            if camera.proRAWAvailable {
                statusToggleButton(
                    label: camera.captureProRAW ? "RAW" : "HEIC",
                    systemImage: nil,
                    isOn: camera.captureProRAW,
                    accessibility: "Toggle ProRAW capture"
                ) {
                    selectionHaptic.selectionChanged()
                    camera.captureProRAW.toggle()
                }
            }
            statusToggleButton(
                label: nil,
                systemImage: "squareshape.split.3x3",
                isOn: camera.showGrid,
                accessibility: "Toggle 3 by 3 composition grid"
            ) {
                selectionHaptic.selectionChanged()
                camera.showGrid.toggle()
                camera.showToast(camera.showGrid ? "3×3 Grid On" : "3×3 Grid Off")
            }
        }
    }

    private var captureFormatLabel: String {
        let origTag = camera.saveOriginalToPhotos ? "+ORIG" : "FILM ONLY"
        return "\(camera.outputResolution.rawValue)MP · \(origTag)"
    }

    private var compactOutputBadge: String {
        camera.saveOriginalToPhotos ? "\(camera.outputResolution.rawValue)MP+O" : "\(camera.outputResolution.rawValue)MP"
    }

    // MARK: - Capture Settings & Startup Defaults Sheet

    private var outputSettingsSheet: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    Text("CAPTURE SETTINGS & DEFAULTS")
                        .font(.system(size: 12, weight: .bold, design: .monospaced))
                        .tracking(1.4)
                        .foregroundStyle(.white.opacity(0.9))
                        .lineLimit(1)
                    Spacer()
                    Button("Done") { showOutputSettings = false }
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(amber)
                }

                // Sony / Camera Wireless FTP Auto-Ingest Entry
                if let onOpenCameraSync {
                    Button {
                        selectionHaptic.selectionChanged()
                        showOutputSettings = false
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
                            onOpenCameraSync()
                        }
                    } label: {
                        HStack(spacing: 10) {
                            ZStack {
                                Circle()
                                    .fill(isSyncRunning ? Color.green.opacity(0.22) : amber.opacity(0.16))
                                    .frame(width: 34, height: 34)
                                Image(systemName: "dot.radiowaves.left.and.right")
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(isSyncRunning ? Color.green : amber)
                            }
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Sony / Camera Wireless Sync")
                                    .font(.system(size: 13.5, weight: .semibold))
                                    .foregroundStyle(.white)
                                Text(isSyncRunning ? "Receiver live on port 2121 — streaming shots" : "Real-time Auto-FTP RAW stream & USB-C / SD batch")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.white.opacity(0.58))
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.system(size: 11.5, weight: .bold))
                                .foregroundStyle(.white.opacity(0.4))
                        }
                        .padding(11)
                        .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 13, style: .continuous)
                                .stroke(isSyncRunning ? Color.green.opacity(0.55) : amber.opacity(0.3), lineWidth: 0.9)
                        )
                    }
                    .buttonStyle(.plain)
                }

                // 1-Tap Save Current Rig as Startup Defaults
                Button {
                    selectionHaptic.selectionChanged()
                    camera.saveCurrentSetupAsDefaults()
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "bookmark.fill")
                            .font(.system(size: 13, weight: .semibold))
                        Text("Save Current Setup as Startup Defaults")
                            .font(.system(size: 13, weight: .semibold))
                            .lineLimit(1)
                    }
                    .foregroundStyle(.black)
                    .frame(maxWidth: .infinity, minHeight: 42)
                    .background(amber, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(.plain)

                // Default Startup Focal Length
                VStack(alignment: .leading, spacing: 8) {
                    Text("DEFAULT FOCAL LENGTH")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.5))

                    HStack(spacing: 8) {
                        ForEach(CameraLensOption.defaultLensChoices) { lens in
                            let active = (lens == camera.defaultFocalLength)
                            Button {
                                selectionHaptic.selectionChanged()
                                camera.defaultFocalLength = lens
                                camera.selectLens(lens)
                            } label: {
                                Text(lens.activeLabel)
                                    .font(.system(size: 13.5, weight: .bold, design: .monospaced))
                                    .lineLimit(1)
                                    .foregroundStyle(active ? .black : .white)
                                    .frame(maxWidth: .infinity, minHeight: 40)
                                    .background(active ? amber : Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                                            .stroke(active ? amber : Color.white.opacity(0.10), lineWidth: 1)
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                // Default Film Stock / CCD Look
                VStack(alignment: .leading, spacing: 8) {
                    Text("DEFAULT FILM STOCK")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.5))

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 7) {
                            ForEach(camera.recipes) { recipe in
                                let active = (recipe.id == camera.defaultRecipeID)
                                let accent = Color(hex: recipe.accentHex)
                                Button {
                                    selectionHaptic.selectionChanged()
                                    camera.defaultRecipeID = recipe.id
                                    camera.selectedRecipe = recipe
                                } label: {
                                    HStack(spacing: 5) {
                                        Circle().fill(accent).frame(width: 7, height: 7)
                                        Text(recipe.short)
                                            .font(.system(size: 12, weight: active ? .bold : .medium))
                                            .lineLimit(1)
                                            .foregroundStyle(active ? .white : .white.opacity(0.7))
                                    }
                                    .padding(.horizontal, 11)
                                    .frame(minHeight: 36)
                                    .background(active ? accent.opacity(0.24) : Color.white.opacity(0.07), in: Capsule())
                                    .overlay(Capsule().stroke(active ? accent : Color.white.opacity(0.08), lineWidth: active ? 1.2 : 0.8))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }

                // Default Exposure Mode + Default Optical Glow
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("DEFAULT MODE")
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .foregroundStyle(.white.opacity(0.5))
                        HStack(spacing: 4) {
                            ForEach(ExposureControlMode.allCases) { mode in
                                let active = (mode == camera.defaultExposureMode)
                                Button {
                                    selectionHaptic.selectionChanged()
                                    camera.defaultExposureMode = mode
                                    camera.setExposureMode(mode)
                                } label: {
                                    Text(mode.title)
                                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.8)
                                        .foregroundStyle(active ? .black : .white.opacity(0.85))
                                        .frame(maxWidth: .infinity, minHeight: 38)
                                        .background(active ? amber : Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity)
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text("DEFAULT OPTICAL GLOW / BLUR")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.5))
                    HStack(spacing: 8) {
                        ForEach(OpticalGlowMode.allCases) { glow in
                            let active = (glow == camera.defaultOpticalGlow)
                            Button {
                                selectionHaptic.selectionChanged()
                                camera.defaultOpticalGlow = glow
                                camera.opticalGlow = glow
                            } label: {
                                Text(glow.displayName)
                                    .font(.system(size: 12.5, weight: .bold))
                                    .lineLimit(1)
                                    .foregroundStyle(active ? .black : .white)
                                    .frame(maxWidth: .infinity, minHeight: 38)
                                    .background(active ? amber : Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text("DEFAULT METERING MODE (LEICA)")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.5))
                    HStack(spacing: 6) {
                        ForEach(MeteringMode.allCases) { mode in
                            let active = (mode == camera.defaultMeteringMode)
                            Button {
                                selectionHaptic.selectionChanged()
                                camera.defaultMeteringMode = mode
                                camera.meteringMode = mode
                            } label: {
                                Text(mode.shortLabel)
                                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.8)
                                    .foregroundStyle(active ? .black : .white)
                                    .frame(maxWidth: .infinity, minHeight: 38)
                                    .background(active ? amber : Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    Text("HI-WT (Highlight-Weighted) protects bright daylight skies & neon while Guided Filter opens shadows.")
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.52))
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text("DEFAULT ASPECT RATIO")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.5))
                    HStack(spacing: 6) {
                        ForEach(AspectRatioOption.allCases) { opt in
                            let active = (opt == camera.defaultAspectRatio)
                            Button {
                                selectionHaptic.selectionChanged()
                                camera.defaultAspectRatio = opt
                                camera.aspectRatio = opt
                            } label: {
                                Text(opt.shortLabel)
                                    .font(.system(size: 11.5, weight: .bold, design: .monospaced))
                                    .lineLimit(1)
                                    .foregroundStyle(active ? .black : .white)
                                    .frame(maxWidth: .infinity, minHeight: 38)
                                    .background(active ? amber : Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                if camera.supportsFocusTracking {
                    Toggle(isOn: $camera.focusTrackingEnabled) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Tap-to-Track Autofocus (iOS 27)")
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundStyle(.white)
                            Text("Locks hardware continuous tracking AF onto any tapped subject in the viewfinder.")
                                .font(.system(size: 11.5))
                                .foregroundStyle(.white.opacity(0.55))
                        }
                    }
                    .tint(amber)
                }

                Toggle(isOn: Binding(
                    get: { camera.defaultShowGrid },
                    set: { val in
                        camera.defaultShowGrid = val
                        camera.showGrid = val
                    }
                )) {
                    Text("Default 3×3 Composition Grid")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(.white)
                }
                .tint(amber)

                Divider().overlay(Color.white.opacity(0.08))

                VStack(alignment: .leading, spacing: 8) {
                    Text("OUTPUT RESOLUTION")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.5))

                    HStack(spacing: 8) {
                        ForEach(CaptureOutputResolution.allCases) { res in
                            let active = (res == camera.outputResolution)
                            Button {
                                selectionHaptic.selectionChanged()
                                camera.outputResolution = res
                            } label: {
                                VStack(spacing: 3) {
                                    Text(res.label)
                                        .font(.system(size: 14, weight: .bold, design: .monospaced))
                                        .lineLimit(1)
                                        .foregroundStyle(active ? .black : .white)
                                    Text(res == .mp12 ? "Fast" : (res == .mp24 ? "Balanced" : "Max"))
                                        .font(.system(size: 10, weight: .medium))
                                        .lineLimit(1)
                                        .foregroundStyle(active ? .black.opacity(0.75) : .white.opacity(0.5))
                                }
                                .frame(maxWidth: .infinity, minHeight: 50)
                                .background(active ? amber : Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .stroke(active ? amber : Color.white.opacity(0.10), lineWidth: 1)
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    Text(camera.outputResolution.subtitle)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.white.opacity(0.55))
                }

                Divider().overlay(Color.white.opacity(0.08))

                Toggle(isOn: $camera.saveOriginalToPhotos) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Save Original to Apple Photos")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.white)
                        Text(camera.saveOriginalToPhotos
                             ? "Saves both the untouched original RAW/HEIC and the film photo."
                             : "Saves only the graded film photo to Photos (keeps last RAW in Lab).")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.white.opacity(0.55))
                    }
                }
                .tint(amber)

                if camera.proRAWAvailable {
                    Toggle(isOn: $camera.captureProRAW) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Shoot Linear ProRAW Internally")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(.white)
                            Text("Maximum highlight roll-off & shadow latitude before applying film LUT.")
                                .font(.system(size: 11.5))
                                .foregroundStyle(.white.opacity(0.55))
                        }
                    }
                    .tint(amber)
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 20)
            .padding(.bottom, 24)
        }
        .preferredColorScheme(.dark)
    }

    private func aspectMenuPill(compact: Bool) -> some View {
        let cropped = (camera.aspectRatio != .ratio4x3)
        return Menu {
            ForEach(AspectRatioOption.allCases) { opt in
                Button {
                    selectionHaptic.selectionChanged()
                    withAnimation(.easeInOut(duration: 0.2)) {
                        camera.aspectRatio = opt
                    }
                    camera.showToast("Frame: \(opt.displayName)")
                } label: {
                    if opt == camera.aspectRatio {
                        Label(opt.displayName, systemImage: "checkmark")
                    } else {
                        Text(opt.displayName)
                    }
                }
            }
        } label: {
            Text(camera.aspectRatio.shortLabel)
                .font(.system(size: compact ? 10 : 10.5, weight: .bold, design: .monospaced))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .foregroundStyle(cropped ? amber : .white.opacity(0.65))
                .padding(.horizontal, compact ? 7 : 8)
                .frame(minWidth: compact ? 46 : 36, minHeight: 28)
                .background(cropped ? amber.opacity(0.14) : Color.white.opacity(0.07), in: Capsule())
                .overlay(Capsule().stroke(cropped ? amber.opacity(0.5) : Color.white.opacity(0.08), lineWidth: 0.8))
                .frame(minHeight: 38)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("Aspect ratio frame")
    }

    private func meteringMenuPill(compact: Bool) -> some View {
        let highlighted = (camera.meteringMode != .multi)
        return Menu {
            ForEach(MeteringMode.allCases) { mode in
                Button {
                    selectionHaptic.selectionChanged()
                    camera.meteringMode = mode
                    camera.showToast("Metering: \(mode.displayName)")
                } label: {
                    if mode == camera.meteringMode {
                        Label(mode.displayName, systemImage: "checkmark")
                    } else {
                        Label(mode.displayName, systemImage: mode.symbolName)
                    }
                }
            }
            if camera.meteringMode == .spot {
                Divider()
                Button {
                    selectionHaptic.selectionChanged()
                    camera.resetSpotMeterToCenter()
                } label: {
                    Label("Recenter Spot Meter", systemImage: "scope")
                }
            }
        } label: {
            HStack(spacing: 3) {
                Image(systemName: camera.meteringMode.symbolName)
                    .font(.system(size: compact ? 10.5 : 11, weight: .semibold))
                Text(camera.meteringMode.shortLabel)
                    .font(.system(size: compact ? 9.5 : 10, weight: .bold, design: .monospaced))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .foregroundStyle(highlighted ? amber : .white.opacity(0.65))
            .padding(.horizontal, compact ? 6 : 8)
            .frame(minHeight: 28)
            .background(highlighted ? amber.opacity(0.14) : Color.white.opacity(0.07), in: Capsule())
            .overlay(Capsule().stroke(highlighted ? amber.opacity(0.5) : Color.white.opacity(0.08), lineWidth: 0.8))
            .frame(minHeight: 38)
            .contentShape(Rectangle())
        }
        .accessibilityLabel("Leica exposure metering mode")
    }

    private func statusToggleButton(
        label: String?,
        systemImage: String?,
        isOn: Bool,
        accessibility: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Group {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: 13.5, weight: .semibold))
                } else if let label {
                    Text(label)
                        .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 4)
                }
            }
            .foregroundStyle(isOn ? amber : .white.opacity(0.55))
            .frame(minWidth: 34, minHeight: 28)
            .padding(.horizontal, label != nil ? 5 : 0)
            .background(isOn ? amber.opacity(0.14) : Color.white.opacity(0.07), in: Capsule())
            .overlay(Capsule().stroke(isOn ? amber.opacity(0.5) : Color.white.opacity(0.08), lineWidth: 0.8))
            .frame(minWidth: 44, minHeight: 40)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibility)
    }

    // MARK: - Optical Viewfinder (3:4 Portrait / 4:3 Landscape) + Camera Control Shutter Hook

    private func viewfinder(aspectRatio: CGFloat, isLandscape: Bool) -> some View {
        GeometryReader { geo in
            let cropRect = cropFrameRect(in: geo.size, isLandscape: isLandscape)
            ZStack {
                viewfinderContent
                    .frame(width: geo.size.width, height: geo.size.height)
                    .clipped()

                // Leica / Hasselblad XPan dark matte framelines (shows active 3:2 / 1:1 / 65:24 crop)
                if camera.aspectRatio != .ratio4x3 {
                    aspectRatioMatte(in: geo.size, cropRect: cropRect)
                        .allowsHitTesting(false)
                }

                if camera.showGrid {
                    ruleOfThirds(in: cropRect)
                        .allowsHitTesting(false)
                }

                if camera.meteringMode == .face {
                    ForEach(Array(camera.detectedFaceRects.enumerated()), id: \.offset) { _, rect in
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .stroke(amber.opacity(0.85), lineWidth: 1.4)
                            .frame(width: rect.width * geo.size.width, height: rect.height * geo.size.height)
                            .position(x: rect.midX * geo.size.width, y: rect.midY * geo.size.height)
                    }
                    .allowsHitTesting(false)
                }

                if camera.meteringMode == .spot {
                    ZStack {
                        Circle()
                            .stroke(amber.opacity(0.85), style: StrokeStyle(lineWidth: 1.3, dash: [4, 3]))
                            .frame(width: 34, height: 34)
                        Circle()
                            .fill(amber.opacity(0.9))
                            .frame(width: 3.5, height: 3.5)
                    }
                    .position(
                        x: camera.spotMeterPoint.x * geo.size.width,
                        y: camera.spotMeterPoint.y * geo.size.height
                    )
                    .allowsHitTesting(false)
                }

                if let tracked = camera.trackedSubjectRect {
                    trackingReticle(rect: tracked, in: geo.size)
                        .allowsHitTesting(false)
                        .animation(.easeOut(duration: 0.08), value: tracked)
                } else if let pt = camera.focusReticlePoint {
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .stroke(amber, lineWidth: 1.5)
                        .frame(width: 64, height: 64)
                        .position(x: pt.x * geo.size.width, y: pt.y * geo.size.height)
                        .allowsHitTesting(false)
                }

                if camera.shutterFlashActive {
                    Color.black.opacity(0.82).allowsHitTesting(false)
                }

                viewfinderOverlays(isLandscape: isLandscape)
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .contentShape(Rectangle())
            .onTapGesture { location in
                let nx = min(max(location.x / max(geo.size.width, 1), 0.05), 0.95)
                let ny = min(max(location.y / max(geo.size.height, 1), 0.05), 0.95)
                selectionHaptic.selectionChanged()
                camera.tapToFocusAndMeter(normalizedPoint: CGPoint(x: nx, y: ny))
            }
        }
        .aspectRatio(aspectRatio, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func cropFrameRect(in size: CGSize, isLandscape: Bool) -> CGRect {
        guard size.width > 1 && size.height > 1 else { return CGRect(origin: .zero, size: size) }
        if camera.aspectRatio == .ratio4x3 {
            return CGRect(origin: .zero, size: size)
        }
        let targetAspect = camera.aspectRatio.targetWidthOverHeight(isLandscape: isLandscape)
        let currentAspect = size.width / size.height
        let cw: CGFloat
        let ch: CGFloat
        if currentAspect > targetAspect {
            ch = size.height
            cw = ch * targetAspect
        } else {
            cw = size.width
            ch = cw / targetAspect
        }
        return CGRect(x: (size.width - cw) * 0.5, y: (size.height - ch) * 0.5, width: cw, height: ch)
    }

    private func aspectRatioMatte(in size: CGSize, cropRect: CGRect) -> some View {
        ZStack {
            Path { p in
                p.addRect(CGRect(origin: .zero, size: size))
                p.addRect(cropRect)
            }
            .fill(Color.black.opacity(0.76), style: FillStyle(eoFill: true))

            Rectangle()
                .stroke(amber.opacity(0.65), lineWidth: 0.9)
                .frame(width: cropRect.width, height: cropRect.height)
                .position(x: cropRect.midX, y: cropRect.midY)
        }
    }

    @ViewBuilder
    private var viewfinderContent: some View {
        if camera.permissionDenied {
            ZStack {
                Color.black
                VStack(spacing: 10) {
                    Image(systemName: "camera.fill")
                        .font(.system(size: 30))
                        .foregroundStyle(.white.opacity(0.5))
                    Text("Camera access required")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                    Button("Open Settings") {
                        if let url = URL(string: UIApplication.openSettingsURLString) {
                            UIApplication.shared.open(url)
                        }
                    }
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(amber)
                }
            }
        } else {
            #if targetEnvironment(simulator)
            ZStack {
                if let sampleURL = Bundle.main.url(forResource: "sample_scene", withExtension: "jpg", subdirectory: "SamplePhoto")
                    ?? Bundle.main.url(forResource: "sample_scene", withExtension: "jpg"),
                   let img = UIImage(contentsOfFile: sampleURL.path) {
                    Image(uiImage: img)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .clipped()
                } else {
                    LinearGradient(
                        colors: [Color(red: 0.13, green: 0.15, blue: 0.21), Color(red: 0.07, green: 0.07, blue: 0.09)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                }
            }
            #else
            ZStack {
                Color.black
                MetalCameraPreviewView(
                    engine: camera.pipeline?.engine,
                    frameBox: camera.frameBox,
                    onHardwareShutter: {
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        camera.capturePhoto()
                    }
                )
            }
            #endif
        }
    }

    private func viewfinderOverlays(isLandscape: Bool) -> some View {
        VStack {
            HStack(alignment: .top, spacing: 6) {
                if let rec = camera.selectedRecipe {
                    HStack(spacing: 6) {
                        Circle().fill(Color(hex: rec.accentHex)).frame(width: 7, height: 7)
                        Text(rec.short.uppercased())
                            .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                            .lineLimit(1)
                            .foregroundStyle(.white)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(.ultraThinMaterial, in: Capsule())
                    .overlay(Capsule().stroke(Color.white.opacity(0.14), lineWidth: 0.6))
                }
                if camera.trackedSubjectRect != nil {
                    Button {
                        selectionHaptic.selectionChanged()
                        camera.resetAutoFocus()
                        camera.showToast("Tracking AF Released")
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "viewfinder")
                                .font(.system(size: 9.5, weight: .bold))
                            Text("TRK")
                                .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                                .lineLimit(1)
                            Image(systemName: "xmark")
                                .font(.system(size: 8, weight: .bold))
                                .foregroundStyle(amber.opacity(0.85))
                        }
                        .foregroundStyle(amber)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(Color.black.opacity(0.65), in: Capsule())
                        .overlay(Capsule().stroke(amber.opacity(0.75), lineWidth: 0.9))
                    }
                    .buttonStyle(.plain)
                    .transition(.opacity.combined(with: .scale(scale: 0.9)))
                    .accessibilityLabel("Release tracking autofocus")
                }
                Spacer()
                Text(String(format: "EV100 %.1f", camera.telemetry.ev100))
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .lineLimit(1)
                    .foregroundStyle(.white.opacity(0.85))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(.ultraThinMaterial, in: Capsule())
                    .overlay(Capsule().stroke(Color.white.opacity(0.12), lineWidth: 0.6))
            }
            .padding(10)

            Spacer()

            // Floating Focal Length Switcher (13 | 24 | 28 | 35 | 48 | 120mm)
            HStack(spacing: 2) {
                ForEach(camera.availableLenses) { lens in
                    let active = (lens == camera.selectedLens)
                    let fontSize: CGFloat = active ? 11 : 10.5
                    let hPad: CGFloat = active ? 9 : 7
                    let minDim: CGFloat = isLandscape ? 30 : 32
                    Button {
                        selectionHaptic.selectionChanged()
                        camera.selectLens(lens)
                    } label: {
                        Text(active ? lens.activeLabel : lens.rawValue)
                            .font(.system(size: fontSize, weight: .bold, design: .monospaced))
                            .foregroundStyle(active ? amber : .white.opacity(0.84))
                            .padding(.horizontal, hPad)
                            .frame(minWidth: minDim, minHeight: minDim)
                            .background(active ? Color.black.opacity(0.72) : Color.clear, in: Capsule())
                            .overlay(Capsule().stroke(active ? amber.opacity(0.65) : Color.clear, lineWidth: 1))
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(3)
            .background(.ultraThinMaterial, in: Capsule())
            .overlay(Capsule().stroke(Color.white.opacity(0.15), lineWidth: 0.6))
            .padding(.bottom, 10)
            .opacity(camera.isCameraControlFullscreen ? 0 : 1)
        }
    }

    private func trackingReticle(rect: CGRect, in size: CGSize) -> some View {
        let boxW = max(44, min(size.width * 0.85, rect.width * size.width))
        let boxH = max(44, min(size.height * 0.85, rect.height * size.height))
        let cx = min(max(rect.midX * size.width, boxW * 0.5), size.width - boxW * 0.5)
        let cy = min(max(rect.midY * size.height, boxH * 0.5), size.height - boxH * 0.5)
        let arm = min(14, min(boxW, boxH) * 0.28)

        return ZStack(alignment: .topLeading) {
            Path { p in
                // Top-left corner
                p.move(to: CGPoint(x: 0, y: arm))
                p.addLine(to: CGPoint(x: 0, y: 0))
                p.addLine(to: CGPoint(x: arm, y: 0))
                // Top-right corner
                p.move(to: CGPoint(x: boxW - arm, y: 0))
                p.addLine(to: CGPoint(x: boxW, y: 0))
                p.addLine(to: CGPoint(x: boxW, y: arm))
                // Bottom-right corner
                p.move(to: CGPoint(x: boxW, y: boxH - arm))
                p.addLine(to: CGPoint(x: boxW, y: boxH))
                p.addLine(to: CGPoint(x: boxW - arm, y: boxH))
                // Bottom-left corner
                p.move(to: CGPoint(x: arm, y: boxH))
                p.addLine(to: CGPoint(x: 0, y: boxH))
                p.addLine(to: CGPoint(x: 0, y: boxH - arm))
            }
            .stroke(amber, style: StrokeStyle(lineWidth: 2.0, lineCap: .round, lineJoin: .round))
            .shadow(color: .black.opacity(0.55), radius: 2)

            Rectangle()
                .stroke(amber.opacity(0.28), lineWidth: 0.7)

            Text("TRK")
                .font(.system(size: 8, weight: .bold, design: .monospaced))
                .foregroundStyle(.black)
                .padding(.horizontal, 4)
                .padding(.vertical, 1.5)
                .background(amber, in: RoundedRectangle(cornerRadius: 3, style: .continuous))
                .offset(x: 3, y: -13)
        }
        .frame(width: boxW, height: boxH)
        .position(x: cx, y: cy)
    }

    private func ruleOfThirds(in rect: CGRect) -> some View {
        Path { p in
            for f in [1.0 / 3.0, 2.0 / 3.0] {
                let x = rect.minX + rect.width * f
                let y = rect.minY + rect.height * f
                p.move(to: CGPoint(x: x, y: rect.minY)); p.addLine(to: CGPoint(x: x, y: rect.maxY))
                p.move(to: CGPoint(x: rect.minX, y: y)); p.addLine(to: CGPoint(x: rect.maxX, y: y))
            }
        }
        .stroke(Color.white.opacity(0.18), lineWidth: 0.6)
    }

    // MARK: - Mode Row & Readout Cards

    private var modeRow: some View {
        HStack(spacing: 8) {
            segmented(
                items: ExposureControlMode.allCases.map { ($0.title, $0 == camera.exposureMode, $0 == .aperturePriority && !camera.supportsVariableAperture) },
                font: .system(size: 11, weight: .bold, design: .monospaced),
                amberFill: true
            ) { index in
                selectExposureMode(ExposureControlMode.allCases[index])
            }

            Spacer(minLength: 4)

            segmented(
                items: OpticalGlowMode.allCases.map { ($0.displayName, $0 == camera.opticalGlow, false) },
                font: .system(size: 11, weight: .semibold),
                amberFill: false
            ) { index in
                selectionHaptic.selectionChanged()
                camera.opticalGlow = OpticalGlowMode.allCases[index]
            }
        }
        .padding(.horizontal, 12)
    }

    private func selectExposureMode(_ mode: ExposureControlMode) {
        selectionHaptic.selectionChanged()
        camera.setExposureMode(mode)
        switch mode {
        case .auto: activeDial = .ev
        case .aperturePriority: activeDial = .aperture
        case .shutterPriority: activeDial = .shutter
        case .manual: activeDial = camera.supportsVariableAperture ? .aperture : .shutter
        }
    }

    private func segmented(
        items: [(String, Bool, Bool)],
        font: Font,
        amberFill: Bool,
        fillWidth: Bool = false,
        onTap: @escaping (Int) -> Void
    ) -> some View {
        HStack(spacing: 2) {
            ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                let (title, active, disabled) = item
                let fgColor: Color = active
                    ? (amberFill ? .black : amber)
                    : (disabled ? Color.white.opacity(0.24) : Color.white.opacity(0.72))
                let bgColor: Color = active ? (amberFill ? amber : amber.opacity(0.16)) : .clear
                let strokeColor: Color = (active && !amberFill) ? amber.opacity(0.45) : .clear
                let hPad: CGFloat = fillWidth ? 6 : 9
                let maxW: CGFloat? = fillWidth ? .infinity : nil

                Button { onTap(index) } label: {
                    Text(title)
                        .font(font)
                        .lineLimit(1)
                        .minimumScaleFactor(0.78)
                        .fixedSize(horizontal: !fillWidth, vertical: false)
                        .foregroundStyle(fgColor)
                        .padding(.horizontal, hPad)
                        .frame(maxWidth: maxW, minHeight: 32)
                        .background(bgColor, in: Capsule())
                        .overlay(Capsule().stroke(strokeColor, lineWidth: 0.8))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(Color.white.opacity(0.07), in: Capsule())
    }

    private var readoutTabs: some View {
        HStack(spacing: 4) {
            ForEach(ManualDialTab.allCases) { tab in
                readoutCard(for: tab, compact: false)
            }
        }
        .padding(.horizontal, 12)
    }

    private func readoutCard(for tab: ManualDialTab, compact: Bool) -> some View {
        let selected = (tab == activeDial)
        let locked = isLocked(tab)
        return Button {
            selectDial(tab)
        } label: {
            VStack(spacing: 2) {
                Text(tab.caption)
                    .font(.system(size: compact ? 7.5 : 8, weight: .bold, design: .monospaced))
                    .tracking(0.4)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .foregroundStyle(selected ? amber : .white.opacity(0.42))
                Text(readoutValue(tab))
                    .font(.system(size: compact ? 11 : 12, weight: .bold, design: .monospaced))
                    .lineLimit(1)
                    .minimumScaleFactor(0.72)
                    .foregroundStyle(selected ? .white : (locked ? amber : .white.opacity(0.88)))
            }
            .frame(maxWidth: .infinity, minHeight: compact ? 38 : 42)
            .background(selected ? Color.white.opacity(0.14) : Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .stroke(selected ? amber.opacity(0.85) : (locked ? amber.opacity(0.35) : Color.white.opacity(0.06)), lineWidth: selected ? 1.2 : 0.8)
            )
            .opacity(tab == .aperture && !camera.supportsVariableAperture ? 0.42 : 1.0)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func selectDial(_ tab: ManualDialTab) {
        if tab == .aperture && !camera.supportsVariableAperture {
            camera.showToast("Variable aperture is on 24 / 28 / 35 / 48mm")
            return
        }
        selectionHaptic.selectionChanged()
        activeDial = (activeDial == tab) ? nil : tab
    }

    private func isLocked(_ tab: ManualDialTab) -> Bool {
        switch tab {
        case .aperture: return camera.exposureMode == .aperturePriority || (camera.exposureMode == .manual && camera.supportsVariableAperture)
        case .shutter: return camera.exposureMode == .shutterPriority || camera.exposureMode == .manual
        case .iso: return camera.exposureMode == .manual
        case .ev: return abs(camera.exposureBiasEV) > 0.05
        case .wb: return camera.whiteBalance != .auto
        case .focus: return camera.isManualFocus || camera.trackedSubjectRect != nil
        }
    }

    private func readoutValue(_ tab: ManualDialTab) -> String {
        switch tab {
        case .aperture:
            let f = camera.telemetry.aperture
            return (f.isFinite && f > 0.1) ? String(format: "%.1f", f) : "—"
        case .shutter:
            return formatShutter(camera.telemetry.shutterSeconds)
        case .iso:
            let iso = camera.telemetry.iso
            return (iso.isFinite && iso >= 1.0) ? "\(Int(iso.rounded()))" : "—"
        case .ev:
            return String(format: "%+.1f", camera.exposureBiasEV)
        case .wb:
            return camera.whiteBalance == .auto ? "\(camera.telemetry.kelvin)K" : camera.whiteBalance.rawValue
        case .focus:
            if camera.isManualFocus {
                return String(format: "%.0f%%", camera.manualFocusPosition * 100)
            }
            return camera.trackedSubjectRect != nil ? "TRK" : "AF"
        }
    }

    // MARK: - Active Tactile Dial

    @ViewBuilder
    private func activeDialView(for dial: ManualDialTab) -> some View {
        switch dial {
        case .aperture:
            chipScroller(
                values: camera.availableApertureStops,
                label: { String(format: "ƒ/%.1f", $0) },
                isSelected: { abs(camera.targetAperture - $0) < 0.05 && (camera.exposureMode == .aperturePriority || camera.exposureMode == .manual) },
                onTap: {
                    selectionHaptic.selectionChanged()
                    camera.setAperture($0)
                }
            )
        case .shutter:
            chipScroller(
                values: camera.availableShutterSeconds,
                label: { formatShutter($0) },
                isSelected: { abs(camera.targetShutterSeconds - $0) < $0 * 0.08 && (camera.exposureMode == .shutterPriority || camera.exposureMode == .manual) },
                onTap: {
                    selectionHaptic.selectionChanged()
                    camera.setShutterSeconds($0)
                }
            )
        case .iso:
            sliderRow(
                valueLabel: camera.exposureMode == .manual ? "ISO \(Int(camera.targetISO.rounded()))" : "AUTO",
                highlighted: camera.exposureMode == .manual,
                value: Binding(
                    get: { Double(log2(max(camera.targetISO, camera.minISO))) },
                    set: { camera.setISO(Float(pow(2.0, $0))) }
                ),
                range: Double(log2(max(camera.minISO, 25)))...Double(log2(max(camera.maxISO, 1600))),
                resetTitle: "AUTO",
                onReset: {
                    selectionHaptic.selectionChanged()
                    camera.setExposureMode(.auto)
                }
            )
        case .ev:
            tactileEVRuler
        case .wb:
            chipScroller(
                values: WhiteBalancePreset.allCases,
                label: { $0.rawValue },
                isSelected: { $0 == camera.whiteBalance },
                onTap: {
                    selectionHaptic.selectionChanged()
                    camera.setWhiteBalance($0)
                }
            )
        case .focus:
            let focusLabel: String = camera.isManualFocus
                ? "MF"
                : (camera.trackedSubjectRect != nil ? "AF-TRK" : "AF-C")
            let focusHighlighted = camera.isManualFocus || camera.trackedSubjectRect != nil
            sliderRow(
                valueLabel: focusLabel,
                highlighted: focusHighlighted,
                value: Binding(get: { Double(camera.manualFocusPosition) }, set: { camera.setManualFocus(Float($0)) }),
                range: 0.0...1.0,
                resetTitle: "AF",
                onReset: {
                    selectionHaptic.selectionChanged()
                    camera.resetAutoFocus()
                }
            )
        }
    }

    private var tactileEVRuler: some View {
        GeometryReader { geo in
            let pad: CGFloat = 12
            let trackW = max(1, geo.size.width - pad * 2)
            let norm = CGFloat((camera.exposureBiasEV + 2.0) / 4.0)
            let knobX = pad + norm * trackW

            ZStack {
                VStack(spacing: 4) {
                    ZStack {
                        HStack(spacing: 0) {
                            ForEach(0...16, id: \.self) { i in
                                let isMajor = (i % 4 == 0)
                                let isHalf = (i % 2 == 0)
                                Rectangle()
                                    .fill(i == 8 ? amber.opacity(0.9) : Color.white.opacity(isMajor ? 0.6 : 0.25))
                                    .frame(width: isMajor ? 1.5 : 1, height: isMajor ? 12 : (isHalf ? 8 : 5))
                                if i < 16 { Spacer(minLength: 0) }
                            }
                        }
                        .padding(.horizontal, pad)

                        Capsule()
                            .fill(amber)
                            .frame(width: 3, height: 18)
                            .shadow(color: amber.opacity(0.6), radius: 4)
                            .position(x: knobX, y: 9)
                    }
                    .frame(height: 18)

                    HStack {
                        ForEach(["-2", "-1", "0", "+1", "+2"], id: \.self) { lbl in
                            Text(lbl)
                                .font(.system(size: 8.5, weight: .semibold, design: .monospaced))
                                .foregroundStyle(lbl == "0" ? amber : .white.opacity(0.45))
                            if lbl != "+2" { Spacer(minLength: 0) }
                        }
                    }
                    .padding(.horizontal, pad - 4)
                }
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        let frac = min(max((value.location.x - pad) / trackW, 0.0), 1.0)
                        let rawEV = Float(frac * 4.0 - 2.0)
                        let snapped = (rawEV * 10.0).rounded() / 10.0
                        let step = Int((snapped * 2.0).rounded())
                        if step != lastHapticEVStep {
                            lastHapticEVStep = step
                            selectionHaptic.selectionChanged()
                        }
                        camera.setExposureBias(snapped)
                    }
            )
            .onTapGesture(count: 2) {
                selectionHaptic.selectionChanged()
                lastHapticEVStep = 0
                camera.setExposureBias(0.0)
            }
        }
        .padding(.horizontal, 10)
        .accessibilityLabel("Exposure compensation ruler")
    }

    private func chipScroller<T: Hashable>(
        values: [T],
        label: @escaping (T) -> String,
        isSelected: @escaping (T) -> Bool,
        onTap: @escaping (T) -> Void
    ) -> some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(values, id: \.self) { value in
                        let selected = isSelected(value)
                        Button { onTap(value) } label: {
                            Text(label(value))
                                .font(.system(size: 11.5, weight: selected ? .bold : .medium, design: .monospaced))
                                .foregroundStyle(selected ? .black : .white.opacity(0.85))
                                .padding(.horizontal, 11)
                                .frame(minHeight: 34)
                                .background(selected ? amber : Color.white.opacity(0.08), in: Capsule())
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .id(value)
                    }
                }
                .padding(.horizontal, 10)
            }
            .onAppear {
                if let sel = values.first(where: isSelected) {
                    proxy.scrollTo(sel, anchor: .center)
                }
            }
        }
    }

    private func sliderRow(
        valueLabel: String,
        highlighted: Bool,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        resetTitle: String,
        onReset: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 8) {
            Text(valueLabel)
                .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .foregroundStyle(highlighted ? amber : .white.opacity(0.8))
                .frame(width: 58, alignment: .leading)
            Slider(value: value, in: range).tint(amber)
            Button(resetTitle, action: onReset)
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .foregroundStyle(.white.opacity(0.85))
                .frame(minWidth: 42, minHeight: 32)
                .background(Color.white.opacity(0.09), in: Capsule())
        }
        .padding(.horizontal, 10)
    }

    private func filmGroupMenuPill(compact: Bool) -> some View {
        let group = camera.selectedFilmGroup
        let isFiltered = (group != .all)
        return Menu {
            ForEach(FilmStripGroup.allCases) { item in
                let count = camera.countForFilmGroup(item)
                let labelText = "\(item.menuTitle) (\(count))"
                Button {
                    selectionHaptic.selectionChanged()
                    withAnimation(.easeInOut(duration: 0.16)) {
                        camera.selectedFilmGroup = item
                    }
                } label: {
                    if item == group {
                        Label(labelText, systemImage: "checkmark")
                    } else {
                        Label(labelText, systemImage: item.symbolName)
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: group.symbolName)
                    .font(.system(size: compact ? 9.5 : 10, weight: .semibold))
                Text(group.pillLabel)
                    .font(.system(size: compact ? 10.5 : 11, weight: .bold, design: .monospaced))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 8, weight: .bold))
                    .opacity(0.75)
            }
            .foregroundStyle(isFiltered ? amber : .white.opacity(0.82))
            .padding(.horizontal, compact ? 9 : 10)
            .frame(minHeight: compact ? 28 : 34)
            .background(isFiltered ? amber.opacity(0.16) : Color.white.opacity(0.08), in: Capsule())
            .overlay(Capsule().stroke(isFiltered ? amber.opacity(0.55) : Color.white.opacity(0.12), lineWidth: 0.9))
            .contentShape(Capsule())
        }
        .accessibilityLabel("Filter film stock category")
    }

    private var landscapeFilmGrid: some View {
        let visibleRecipes = camera.filteredCaptureRecipes
        return VStack(spacing: 5) {
            HStack(spacing: 6) {
                filmGroupMenuPill(compact: true)
                Spacer(minLength: 4)
                Text("\(visibleRecipes.count)/\(camera.recipes.count)")
                    .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                    .lineLimit(1)
                    .foregroundStyle(.white.opacity(0.45))
            }

            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: false) {
                    LazyVGrid(
                        columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)],
                        spacing: 6
                    ) {
                        ForEach(visibleRecipes) { recipe in
                            let active = (recipe.id == camera.selectedRecipe?.id)
                            let accent = Color(hex: recipe.accentHex)
                            let isFav = camera.isFavoriteRecipe(recipe.id)
                            Button {
                                selectionHaptic.selectionChanged()
                                camera.selectedRecipe = recipe
                            } label: {
                                HStack(spacing: 5) {
                                    Circle().fill(accent).frame(width: 6.5, height: 6.5)
                                    Text(recipe.short)
                                        .font(.system(size: 11, weight: active ? .semibold : .medium))
                                        .foregroundStyle(active ? .white : .white.opacity(0.68))
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.8)
                                    Spacer(minLength: 0)
                                    if isFav && camera.selectedFilmGroup != .favorites {
                                        Image(systemName: "star.fill")
                                            .font(.system(size: 7.5))
                                            .foregroundStyle(amber.opacity(0.75))
                                    }
                                }
                                .padding(.horizontal, 9)
                                .frame(maxWidth: .infinity, minHeight: 34)
                                .background(active ? accent.opacity(0.22) : Color.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                                        .stroke(active ? accent : Color.white.opacity(0.07), lineWidth: active ? 1.2 : 0.6)
                                )
                                .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                            }
                            .buttonStyle(.plain)
                            .contextMenu {
                                Button {
                                    camera.toggleFavoriteRecipe(recipe)
                                } label: {
                                    if isFav {
                                        Label("Remove from ★ Favorites", systemImage: "star.slash")
                                    } else {
                                        Label("Pin to ★ Favorites", systemImage: "star.fill")
                                    }
                                }
                                Button {
                                    camera.defaultRecipeID = recipe.id
                                    camera.selectedRecipe = recipe
                                    camera.showToast("Default stock: \(recipe.short)")
                                } label: {
                                    Label("Set as Startup Default", systemImage: "bookmark")
                                }
                            }
                            .id(recipe.id)
                        }
                    }
                    .padding(.vertical, 2)
                }
                .onChange(of: camera.selectedRecipe?.id) { _, newID in
                    if let newID {
                        withAnimation(.easeInOut(duration: 0.18)) {
                            proxy.scrollTo(newID, anchor: .center)
                        }
                    }
                }
            }
        }
    }

    private var filmStrip: some View {
        let visibleRecipes = camera.filteredCaptureRecipes
        return HStack(spacing: 6) {
            filmGroupMenuPill(compact: false)
                .padding(.leading, 10)

            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 7) {
                        ForEach(visibleRecipes) { recipe in
                            let active = (recipe.id == camera.selectedRecipe?.id)
                            let accent = Color(hex: recipe.accentHex)
                            let isFav = camera.isFavoriteRecipe(recipe.id)
                            Button {
                                selectionHaptic.selectionChanged()
                                camera.selectedRecipe = recipe
                                withAnimation(.easeInOut(duration: 0.2)) {
                                    proxy.scrollTo(recipe.id, anchor: .center)
                                }
                            } label: {
                                HStack(spacing: 6) {
                                    Circle().fill(accent).frame(width: 7, height: 7)
                                    Text(recipe.short)
                                        .font(.system(size: 12, weight: active ? .semibold : .medium))
                                        .lineLimit(1)
                                        .fixedSize(horizontal: true, vertical: false)
                                        .foregroundStyle(active ? .white : .white.opacity(0.66))
                                    if isFav && camera.selectedFilmGroup != .favorites {
                                        Image(systemName: "star.fill")
                                            .font(.system(size: 8))
                                            .foregroundStyle(amber.opacity(0.75))
                                    }
                                }
                                .padding(.horizontal, 11)
                                .frame(minHeight: 34)
                                .background(active ? accent.opacity(0.20) : Color.white.opacity(0.05), in: Capsule())
                                .overlay(Capsule().stroke(active ? accent : Color.white.opacity(0.07), lineWidth: active ? 1.2 : 0.6))
                                .contentShape(Capsule())
                            }
                            .buttonStyle(.plain)
                            .contextMenu {
                                Button {
                                    camera.toggleFavoriteRecipe(recipe)
                                } label: {
                                    if isFav {
                                        Label("Remove from ★ Favorites", systemImage: "star.slash")
                                    } else {
                                        Label("Pin to ★ Favorites", systemImage: "star.fill")
                                    }
                                }
                                Button {
                                    camera.defaultRecipeID = recipe.id
                                    camera.selectedRecipe = recipe
                                    camera.showToast("Default stock: \(recipe.short)")
                                } label: {
                                    Label("Set as Startup Default", systemImage: "bookmark")
                                }
                            }
                            .id(recipe.id)
                        }
                    }
                    .padding(.trailing, 10)
                }
                .onChange(of: camera.selectedRecipe?.id) { _, newID in
                    if let newID {
                        withAnimation(.easeInOut(duration: 0.18)) {
                            proxy.scrollTo(newID, anchor: .center)
                        }
                    }
                }
            }
        }
    }

    // MARK: - Shutter Row & Reusable Action Buttons

    private var shutterRow: some View {
        HStack {
            lastShotThumbnailButton(size: 50)
            Spacer()
            shutterButton(outer: 72, inner: 60)
            Spacer()
            labButton(size: 50)
        }
        .padding(.horizontal, 28)
        .padding(.top, 2)
    }

    private func lastShotThumbnailButton(size: CGFloat) -> some View {
        Button {
            if let url = camera.lastCapturedRawURL {
                selectionHaptic.selectionChanged()
                onOpenLastShot(url)
            }
        } label: {
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.white.opacity(0.08))
                if let thumb = camera.lastCapturedThumbnail {
                    Image(uiImage: UIImage(cgImage: thumb))
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                } else {
                    Image(systemName: "photo")
                        .font(.system(size: 17))
                        .foregroundStyle(.white.opacity(0.4))
                }
                if camera.isDevelopingLastShot {
                    Color.black.opacity(0.45)
                    ProgressView().tint(amber).scaleEffect(0.8)
                }
            }
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Color.white.opacity(0.20), lineWidth: 1))
        }
        .buttonStyle(.plain)
        .disabled(camera.lastCapturedRawURL == nil)
        .accessibilityLabel("Open last captured photo in Lab")
    }

    private func shutterButton(outer: CGFloat, inner: CGFloat) -> some View {
        Button {
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            camera.capturePhoto()
        } label: {
            ZStack {
                Circle().stroke(Color.white.opacity(0.92), lineWidth: 3.5).frame(width: outer, height: outer)
                Circle()
                    .fill(camera.isCapturing ? amber : Color.white)
                    .frame(width: inner, height: inner)
                    .scaleEffect(camera.isCapturing ? 0.90 : 1.0)
                    .animation(.easeOut(duration: 0.1), value: camera.isCapturing)
            }
        }
        .buttonStyle(.plain)
        .disabled(camera.isCapturing)
        .accessibilityLabel("Capture photo")
    }

    private func labButton(size: CGFloat) -> some View {
        Button {
            selectionHaptic.selectionChanged()
            onOpenLab()
        } label: {
            VStack(spacing: 3) {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 16, weight: .semibold))
                Text("LAB")
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
            }
            .foregroundStyle(.white.opacity(0.88))
            .frame(width: size, height: size)
            .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Color.white.opacity(0.12), lineWidth: 0.8))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Open Darkroom Lab editor")
    }

    private func formatShutter(_ seconds: Double) -> String {
        guard seconds.isFinite && seconds > 1e-6 else { return "—" }
        if seconds >= 0.5 { return String(format: "%.1fs", seconds) }
        let inv = (1.0 / seconds).rounded()
        guard inv.isFinite && inv >= 1.0 && inv <= 100_000.0 else { return "—" }
        return "1/\(Int(inv))"
    }
}
#endif
