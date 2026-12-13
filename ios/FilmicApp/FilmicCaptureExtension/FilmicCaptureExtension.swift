import AVFoundation
import AVKit
import CoreVideo
import ExtensionKit
import FilmicEngine
import Foundation
import LockedCameraCapture
import Metal
import MetalKit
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

// MARK: - Sidecar written alongside each Lock Screen RAW/HEIC shot for exact recipe handoff

struct LockedShotSidecar: Codable {
    let recipeID: String
    let opticalGlow: OpticalGlowMode
}

enum LockedLensOption: String, CaseIterable, Identifiable, Sendable {
    case mm13 = "13"
    case mm24 = "24"
    case mm28 = "28"
    case mm35 = "35"
    case mm48 = "48"
    case mm120 = "120"

    var id: String { rawValue }
    var activeLabel: String { "\(rawValue)mm" }

    var zoomFactor: CGFloat {
        switch self {
        case .mm13:  return 1.0
        case .mm24:  return 1.0
        case .mm28:  return 28.0 / 24.0
        case .mm35:  return 35.0 / 24.0
        case .mm48:  return 2.0
        case .mm120: return 1.0
        }
    }
}

enum LockedFilmCategory: String, CaseIterable, Identifiable {
    case portrait = "Portrait"
    case everyday = "Everyday"
    case slide = "Slide"
    case cinema = "Cinema"
    case ccd = "CCD"
    case bw = "B&W"
    case all = "All"

    var id: String { rawValue }

    func matches(_ recipe: FilmRecipe) -> Bool {
        switch self {
        case .portrait: return recipe.category == "Subtle / Portrait"
        case .everyday: return recipe.category == "Warm / Everyday"
        case .slide:    return recipe.category == "Vivid / Travel" || recipe.category == "Vivid / Slide"
        case .cinema:   return recipe.category == "Cinema / Optical"
        case .ccd:      return recipe.category == "Digital / CCD"
        case .bw:       return recipe.isBW || recipe.category == "Monochrome"
        case .all:      return true
        }
    }
}

// MARK: - Thread-safe frame & look bridge for MTKView

final class LockedFrameBox: @unchecked Sendable {
    private let lock = NSLock()
    private var pixelBuffer: CVPixelBuffer?
    private var recipe: FilmRecipe?
    private var lutTexture: MTLTexture?
    private var glowMode: OpticalGlowMode = .subtle
    private var frameCounter: UInt32 = 0
    private var lookVersion: UInt32 = 0

    struct Snapshot {
        let pixelBuffer: CVPixelBuffer?
        let recipe: FilmRecipe?
        let lut: MTLTexture?
        let glow: OpticalGlowMode
        let frameCounter: UInt32
        let lookVersion: UInt32
    }

    func updateFrame(_ pb: CVPixelBuffer) {
        lock.lock()
        pixelBuffer = pb
        frameCounter &+= 1
        lock.unlock()
    }

    func updateLook(recipe: FilmRecipe, lut: MTLTexture, glow: OpticalGlowMode) {
        lock.lock()
        self.recipe = recipe
        self.lutTexture = lut
        self.glowMode = glow
        lookVersion &+= 1
        lock.unlock()
    }

    func snapshot() -> Snapshot {
        lock.lock()
        defer { lock.unlock() }
        return Snapshot(
            pixelBuffer: pixelBuffer,
            recipe: recipe,
            lut: lutTexture,
            glow: glowMode,
            frameCounter: frameCounter,
            lookVersion: lookVersion
        )
    }
}

// MARK: - Lock Screen Filmic View (Portrait + Landscape with Live Metal Film LUTs)

struct FilmicLockedCaptureView: View {
    let session: LockedCameraCaptureSession
    @StateObject private var camera = LockedFilmicCameraController()

    private let amber = Color(red: 0.94, green: 0.78, blue: 0.56)
    private let panel = Color(red: 0.045, green: 0.045, blue: 0.055)
    private let haptic = UISelectionFeedbackGenerator()

    var body: some View {
        GeometryReader { geo in
            let isLandscape = geo.size.width > geo.size.height

            ZStack {
                panel.ignoresSafeArea()

                if isLandscape {
                    landscapeLayout
                } else {
                    portraitLayout
                }

                if let status = camera.statusMessage {
                    VStack {
                        Text(status)
                            .font(.system(size: 12, weight: .semibold, design: .monospaced))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 7)
                            .background(.ultraThinMaterial, in: Capsule())
                            .overlay(Capsule().stroke(amber.opacity(0.45), lineWidth: 0.8))
                            .padding(.top, isLandscape ? 14 : 52)
                        Spacer()
                    }
                    .transition(.opacity)
                }
            }
        }
        .preferredColorScheme(.dark)
        .onAppear {
            haptic.prepare()
            camera.start(sessionDirectory: session.sessionContentURL)
        }
        .onDisappear {
            camera.stop()
        }
    }

    // MARK: - Portrait Layout

    private var portraitLayout: some View {
        VStack(spacing: 0) {
            HStack {
                HStack(spacing: 6) {
                    Circle().fill(amber).frame(width: 7, height: 7)
                    Text("FILMIC")
                        .font(.system(size: 12.5, weight: .bold, design: .monospaced))
                        .tracking(2.0)
                        .foregroundStyle(.white)
                }
                Spacer()
                openFullAppButton
            }
            .padding(.horizontal, 14)
            .frame(height: 44)

            viewfinder(aspect: 3.0 / 4.0, isLandscape: false)
                .padding(.horizontal, 6)

            VStack(spacing: 9) {
                HStack(spacing: 8) {
                    glowPicker(compact: false)
                    Spacer(minLength: 4)
                    evStepper
                }
                .padding(.horizontal, 12)

                portraitFilmStrip

                HStack {
                    Spacer()
                    shutterButton(outer: 72, inner: 60)
                    Spacer()
                }
                .padding(.top, 2)
                .padding(.bottom, 8)
            }
            .padding(.top, 10)
        }
    }

    // MARK: - Landscape Layout (Upright 4:3 Viewfinder + Right Thumb Rail)

    private var landscapeLayout: some View {
        HStack(spacing: 10) {
            viewfinder(aspect: 4.0 / 3.0, isLandscape: true)
                .padding(.vertical, 6)
                .padding(.leading, 8)

            VStack(spacing: 8) {
                HStack(spacing: 6) {
                    Text("FILMIC")
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .tracking(1.6)
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Spacer()
                    openFullAppButton
                }

                glowPicker(compact: true)
                evStepper

                landscapeFilmGrid
                    .frame(maxHeight: .infinity)

                HStack {
                    Spacer()
                    shutterButton(outer: 64, inner: 52)
                    Spacer()
                }
                .padding(.bottom, 4)
            }
            .frame(width: 248)
            .padding(.vertical, 8)
            .padding(.trailing, 8)
        }
    }

    // MARK: - Upright Live Metal Viewfinder

    private func viewfinder(aspect: CGFloat, isLandscape: Bool) -> some View {
        GeometryReader { geo in
            ZStack {
                Color.black

                if let engine = camera.engine {
                    LockedMetalPreviewView(
                        engine: engine,
                        frameBox: camera.frameBox,
                        onRotationAngleChanged: { angle in
                            camera.updateRotationAngle(angle)
                        },
                        onHardwareShutter: {
                            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                            camera.capturePhoto()
                        }
                    )
                    .frame(width: geo.size.width, height: geo.size.height)
                    .clipped()
                } else {
                    ProgressView().tint(amber)
                }

                if let tracked = camera.trackedSubjectRect {
                    let boxW = max(44, min(geo.size.width * 0.82, tracked.width * geo.size.width))
                    let boxH = max(44, min(geo.size.height * 0.82, tracked.height * geo.size.height))
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .stroke(amber, lineWidth: 1.8)
                        .frame(width: boxW, height: boxH)
                        .position(x: tracked.midX * geo.size.width, y: tracked.midY * geo.size.height)
                        .allowsHitTesting(false)
                        .animation(.easeOut(duration: 0.08), value: tracked)
                } else if let pt = camera.focusPoint {
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .stroke(amber, lineWidth: 1.5)
                        .frame(width: 60, height: 60)
                        .position(x: pt.x * geo.size.width, y: pt.y * geo.size.height)
                        .allowsHitTesting(false)
                }

                if camera.flashActive {
                    Color.black.opacity(0.82).allowsHitTesting(false)
                }

                VStack {
                    HStack {
                        if let rec = camera.selectedRecipe {
                            HStack(spacing: 6) {
                                Circle().fill(lockedHexColor(rec.accentHex)).frame(width: 7, height: 7)
                                Text(rec.short.uppercased())
                                    .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                                    .lineLimit(1)
                                    .foregroundStyle(.white)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(.ultraThinMaterial, in: Capsule())
                        }
                        Spacer()
                        Text(String(format: "EV %+.1f", camera.exposureBiasEV))
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .lineLimit(1)
                            .foregroundStyle(abs(camera.exposureBiasEV) > 0.05 ? amber : .white.opacity(0.82))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(.ultraThinMaterial, in: Capsule())
                    }
                    .padding(10)

                    Spacer()

                    // Focal length switcher (13 | 24 | 28 | 35 | 48 | 120mm)
                    HStack(spacing: 2) {
                        ForEach(camera.availableLenses) { lens in
                            let active = (lens == camera.selectedLens)
                            let minDim: CGFloat = isLandscape ? 28 : 31
                            Button {
                                haptic.selectionChanged()
                                camera.selectLens(lens)
                            } label: {
                                Text(active ? lens.activeLabel : lens.rawValue)
                                    .font(.system(size: active ? 11 : 10, weight: .bold, design: .monospaced))
                                    .lineLimit(1)
                                    .foregroundStyle(active ? amber : .white.opacity(0.84))
                                    .padding(.horizontal, active ? 9 : 7)
                                    .frame(minWidth: minDim, minHeight: minDim)
                                    .background(active ? Color.black.opacity(0.72) : Color.clear, in: Capsule())
                                    .overlay(Capsule().stroke(active ? amber.opacity(0.65) : Color.clear, lineWidth: 1))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(3)
                    .background(.ultraThinMaterial, in: Capsule())
                    .padding(.bottom, 10)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { loc in
                let nx = min(max(loc.x / max(geo.size.width, 1), 0.05), 0.95)
                let ny = min(max(loc.y / max(geo.size.height, 1), 0.05), 0.95)
                haptic.selectionChanged()
                camera.tapToFocus(normalizedPoint: CGPoint(x: nx, y: ny))
            }
        }
        .aspectRatio(aspect, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Controls

    private var openFullAppButton: some View {
        Button {
            Task {
                let activity = NSUserActivity(activityType: NSUserActivityTypeLockedCameraCapture)
                try? await session.openApplication(for: activity)
            }
        } label: {
            HStack(spacing: 4) {
                Text("OPEN FILMIC")
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .lineLimit(1)
                Image(systemName: "arrow.up.right")
                    .font(.system(size: 9.5, weight: .bold))
            }
            .foregroundStyle(.black)
            .padding(.horizontal, 11)
            .frame(minHeight: 30)
            .background(amber, in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private func glowPicker(compact: Bool) -> some View {
        HStack(spacing: 2) {
            ForEach(OpticalGlowMode.allCases) { glow in
                let active = (glow == camera.opticalGlow)
                Button {
                    haptic.selectionChanged()
                    camera.opticalGlow = glow
                } label: {
                    Text(glow.displayName)
                        .font(.system(size: compact ? 10 : 11, weight: .semibold))
                        .lineLimit(1)
                        .foregroundStyle(active ? amber : .white.opacity(0.68))
                        .padding(.horizontal, compact ? 7 : 10)
                        .frame(maxWidth: compact ? .infinity : nil, minHeight: 30)
                        .background(active ? amber.opacity(0.18) : Color.clear, in: Capsule())
                        .overlay(Capsule().stroke(active ? amber.opacity(0.5) : Color.clear, lineWidth: 0.8))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(Color.white.opacity(0.07), in: Capsule())
    }

    private var evStepper: some View {
        HStack(spacing: 4) {
            Button {
                haptic.selectionChanged()
                camera.nudgeEV(-0.3)
            } label: {
                Text("−")
                    .font(.system(size: 14, weight: .bold, design: .monospaced))
                    .foregroundStyle(.white)
                    .frame(width: 30, height: 30)
                    .background(Color.white.opacity(0.09), in: Circle())
            }
            .buttonStyle(.plain)

            Button {
                haptic.selectionChanged()
                camera.setExposureBias(0.0)
            } label: {
                Text(String(format: "%+.1f EV", camera.exposureBiasEV))
                    .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                    .lineLimit(1)
                    .foregroundStyle(abs(camera.exposureBiasEV) > 0.05 ? amber : .white.opacity(0.85))
                    .frame(minWidth: 58, minHeight: 30)
            }
            .buttonStyle(.plain)

            Button {
                haptic.selectionChanged()
                camera.nudgeEV(0.3)
            } label: {
                Text("+")
                    .font(.system(size: 14, weight: .bold, design: .monospaced))
                    .foregroundStyle(.white)
                    .frame(width: 30, height: 30)
                    .background(Color.white.opacity(0.09), in: Circle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 2)
        .background(Color.white.opacity(0.07), in: Capsule())
    }

    private var categoryMenuPill: some View {
        Menu {
            ForEach(LockedFilmCategory.allCases) { cat in
                Button {
                    haptic.selectionChanged()
                    camera.selectedCategory = cat
                } label: {
                    if cat == camera.selectedCategory {
                        Label(cat.rawValue, systemImage: "checkmark")
                    } else {
                        Text(cat.rawValue)
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Text(camera.selectedCategory.rawValue)
                    .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                    .lineLimit(1)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 8, weight: .bold))
            }
            .foregroundStyle(amber)
            .padding(.horizontal, 10)
            .frame(minHeight: 32)
            .background(amber.opacity(0.16), in: Capsule())
            .overlay(Capsule().stroke(amber.opacity(0.5), lineWidth: 0.8))
        }
    }

    private var portraitFilmStrip: some View {
        HStack(spacing: 6) {
            categoryMenuPill.padding(.leading, 10)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 7) {
                    ForEach(camera.filteredRecipes) { recipe in
                        let active = (recipe.id == camera.selectedRecipe?.id)
                        let accent = lockedHexColor(recipe.accentHex)
                        Button {
                            haptic.selectionChanged()
                            camera.selectedRecipe = recipe
                        } label: {
                            HStack(spacing: 5) {
                                Circle().fill(accent).frame(width: 7, height: 7)
                                Text(recipe.short)
                                    .font(.system(size: 12, weight: active ? .semibold : .medium))
                                    .lineLimit(1)
                                    .foregroundStyle(active ? .white : .white.opacity(0.68))
                            }
                            .padding(.horizontal, 11)
                            .frame(minHeight: 32)
                            .background(active ? accent.opacity(0.22) : Color.white.opacity(0.05), in: Capsule())
                            .overlay(Capsule().stroke(active ? accent : Color.white.opacity(0.08), lineWidth: active ? 1.2 : 0.6))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.trailing, 10)
            }
        }
    }

    private var landscapeFilmGrid: some View {
        VStack(spacing: 5) {
            HStack {
                categoryMenuPill
                Spacer()
                Text("\(camera.filteredRecipes.count)/\(camera.recipes.count)")
                    .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.45))
            }
            ScrollView(.vertical, showsIndicators: false) {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 5), GridItem(.flexible(), spacing: 5)], spacing: 5) {
                    ForEach(camera.filteredRecipes) { recipe in
                        let active = (recipe.id == camera.selectedRecipe?.id)
                        let accent = lockedHexColor(recipe.accentHex)
                        Button {
                            haptic.selectionChanged()
                            camera.selectedRecipe = recipe
                        } label: {
                            HStack(spacing: 4) {
                                Circle().fill(accent).frame(width: 6, height: 6)
                                Text(recipe.short)
                                    .font(.system(size: 10.5, weight: active ? .semibold : .medium))
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.8)
                                    .foregroundStyle(active ? .white : .white.opacity(0.7))
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 8)
                            .frame(maxWidth: .infinity, minHeight: 32)
                            .background(active ? accent.opacity(0.22) : Color.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(active ? accent : Color.white.opacity(0.07), lineWidth: active ? 1.1 : 0.6))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private func shutterButton(outer: CGFloat, inner: CGFloat) -> some View {
        Button {
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            camera.capturePhoto()
        } label: {
            ZStack {
                Circle().stroke(Color.white.opacity(0.92), lineWidth: 3.5).frame(width: outer, height: outer)
                Circle()
                    .fill(camera.isCapturing ? amber : .white)
                    .frame(width: inner, height: inner)
                    .scaleEffect(camera.isCapturing ? 0.90 : 1.0)
            }
        }
        .buttonStyle(.plain)
        .disabled(camera.isCapturing)
    }

    private func lockedHexColor(_ hex: String) -> Color {
        let cleaned = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var int: UInt64 = 0
        Scanner(string: cleaned).scanHexInt64(&int)
        return Color(
            red: Double((int >> 16) & 0xFF) / 255.0,
            green: Double((int >> 8) & 0xFF) / 255.0,
            blue: Double(int & 0xFF) / 255.0
        )
    }
}

// MARK: - Extension-Safe 60 FPS Metal Camera Controller

@MainActor
final class LockedFilmicCameraController: NSObject, ObservableObject {
    let frameBox = LockedFrameBox()
    @Published private(set) var engine: FilmicMetalEngine?
    @Published private(set) var recipes: [FilmRecipe] = []
    @Published var selectedCategory: LockedFilmCategory = .all
    @Published var selectedRecipe: FilmRecipe? { didSet { pushLook() } }
    @Published var opticalGlow: OpticalGlowMode = .subtle { didSet { pushLook() } }
    @Published private(set) var availableLenses: [LockedLensOption] = [.mm24, .mm28, .mm35, .mm48]
    @Published private(set) var selectedLens: LockedLensOption = .mm24
    @Published private(set) var exposureBiasEV: Float = 0.0
    @Published private(set) var focusPoint: CGPoint?
    @Published private(set) var trackedSubjectRect: CGRect?
    @Published private(set) var isCapturing = false
    @Published private(set) var flashActive = false
    @Published private(set) var statusMessage: String?

    var filteredRecipes: [FilmRecipe] {
        let m = recipes.filter { selectedCategory.matches($0) }
        return m.isEmpty ? recipes : m
    }

    private var pipeline: FilmicPipeline?
    private let core = LockedSessionCore()
    private var sessionDirectory: URL?
    private var rotationAngle: CGFloat = 90

    override init() {
        super.init()
        let box = frameBox
        core.onFrame = { pb in box.updateFrame(pb) }
        core.onLenses = { [weak self] lenses in
            Task { @MainActor in self?.availableLenses = lenses }
        }
        core.onTrackedSubject = { [weak self] rect in
            Task { @MainActor in self?.trackedSubjectRect = rect }
        }
        core.onControlRecipeIndex = { [weak self] idx in
            Task { @MainActor in
                guard let self, idx >= 0 && idx < self.recipes.count else { return }
                self.selectedRecipe = self.recipes[idx]
            }
        }
        core.onControlGlowIndex = { [weak self] idx in
            Task { @MainActor in
                let all = OpticalGlowMode.allCases
                guard let self, idx >= 0 && idx < all.count else { return }
                self.opticalGlow = all[idx]
            }
        }
        core.onControlEVChanged = { [weak self] ev in
            Task { @MainActor in
                self?.exposureBiasEV = (min(max(ev, -2.0), 2.0) * 10).rounded() / 10
            }
        }
    }

    func start(sessionDirectory: URL) {
        self.sessionDirectory = sessionDirectory
        if pipeline == nil {
            loadPipeline()
        }
        core.start(initialLens: selectedLens, rotationAngle: rotationAngle)
    }

    func stop() {
        core.stop()
    }

    func updateRotationAngle(_ angle: CGFloat) {
        guard angle != rotationAngle else { return }
        rotationAngle = angle
        core.updateRotationAngle(angle)
    }

    func selectLens(_ lens: LockedLensOption) {
        guard lens != selectedLens else { return }
        selectedLens = lens
        trackedSubjectRect = nil
        core.selectLens(lens, evBias: exposureBiasEV)
    }

    func nudgeEV(_ delta: Float) {
        setExposureBias(exposureBiasEV + delta)
    }

    func setExposureBias(_ ev: Float) {
        exposureBiasEV = (min(max(ev, -2.0), 2.0) * 10).rounded() / 10
        core.setExposureBias(exposureBiasEV)
    }

    func tapToFocus(normalizedPoint: CGPoint) {
        focusPoint = normalizedPoint
        Task {
            try? await Task.sleep(for: .seconds(1.3))
            if focusPoint == normalizedPoint { focusPoint = nil }
        }
        let sensorPt = Self.sensorPoint(fromViewPoint: normalizedPoint, rotationAngle: rotationAngle)
        core.focus(at: sensorPt)
    }

    func capturePhoto() {
        guard !isCapturing, let dir = sessionDirectory else { return }
        isCapturing = true
        flashActive = true
        Task {
            try? await Task.sleep(for: .milliseconds(90))
            flashActive = false
        }
        let recipeID = selectedRecipe?.id ?? "portra_400"
        let glow = opticalGlow
        let stockName = selectedRecipe?.short ?? "Film"

        core.capture { [weak self] data, isRAW in
            if let data {
                let ts = Int(Date().timeIntervalSince1970)
                let base = "FILMIC_LOCK_\(ts)"
                let ext = isRAW ? "dng" : "heic"
                let imgURL = dir.appendingPathComponent("\(base).\(ext)")
                let jsonURL = dir.appendingPathComponent("\(base).json")
                try? data.write(to: imgURL, options: .atomic)
                if let sidecar = try? JSONEncoder().encode(LockedShotSidecar(recipeID: recipeID, opticalGlow: glow)) {
                    try? sidecar.write(to: jsonURL, options: .atomic)
                }
            }
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isCapturing = false
                self.statusMessage = data != nil ? "Saved \(stockName) · Develops in Filmic" : "Capture failed"
                try? await Task.sleep(for: .seconds(1.8))
                self.statusMessage = nil
            }
        }
    }

    private func loadPipeline() {
        guard let manifestURL = Bundle.main.url(forResource: "recipes", withExtension: "json") else { return }
        let resDir = manifestURL.deletingLastPathComponent()
        guard let pipe = try? FilmicPipeline(resourcesDirectory: resDir) else { return }
        self.pipeline = pipe
        self.engine = pipe.engine
        self.recipes = pipe.recipes
        let initial = pipe.recipes.first(where: { $0.id == "portra_400" }) ?? pipe.recipes.first
        self.selectedRecipe = initial
        let idx = initial.flatMap { r in pipe.recipes.firstIndex(where: { $0.id == r.id }) } ?? 0
        core.configureRecipes(pipe.recipes.map(\.short), selectedIndex: idx)
        pushLook()
    }

    private func pushLook() {
        guard let pipeline, let recipe = selectedRecipe else { return }
        let glow = opticalGlow
        let box = frameBox
        Task.detached(priority: .userInitiated) {
            if let lut = try? pipeline.lutTexture(for: recipe) {
                box.updateLook(recipe: recipe, lut: lut, glow: glow)
            }
        }
    }

    private static func sensorPoint(fromViewPoint p: CGPoint, rotationAngle: CGFloat) -> CGPoint {
        let deg = Int(rotationAngle.rounded()) % 360
        switch deg {
        case 0:   return p
        case 180: return CGPoint(x: 1.0 - p.x, y: 1.0 - p.y)
        case 270: return CGPoint(x: 1.0 - p.y, y: p.x)
        default:  return CGPoint(x: p.y, y: 1.0 - p.x)
        }
    }
}

// MARK: - Private AVFoundation Session Core (Extension-Safe, Upright Rotation + Tracking AF + Hardware Controls)

private final class LockedSessionCore: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureMetadataOutputObjectsDelegate, AVCaptureSessionControlsDelegate, @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.filmic.locked.session", qos: .userInitiated)
    private let videoQueue = DispatchQueue(label: "com.filmic.locked.video", qos: .userInteractive)
    private let metaQueue = DispatchQueue(label: "com.filmic.locked.meta", qos: .utility)

    private let session = AVCaptureSession()
    private let videoOutput = AVCaptureVideoDataOutput()
    private let photoOutput = AVCapturePhotoOutput()
    private let metadataOutput = AVCaptureMetadataOutput()

    private var currentInput: AVCaptureDeviceInput?
    private var currentDevice: AVCaptureDevice?
    private var isConfigured = false
    private var currentLens: LockedLensOption = .mm24
    private var currentAngle: CGFloat = 90
    private var recipeTitles: [String] = []
    private var selectedRecipeIndex: Int = 0
    private var hadTracked = false
    private var activeCaptures: [Int64: LockedPhotoDelegate] = [:]

    var onFrame: (@Sendable (CVPixelBuffer) -> Void)?
    var onLenses: (@Sendable ([LockedLensOption]) -> Void)?
    var onTrackedSubject: (@Sendable (CGRect?) -> Void)?
    var onControlRecipeIndex: (@Sendable (Int) -> Void)?
    var onControlGlowIndex: (@Sendable (Int) -> Void)?
    var onControlEVChanged: (@Sendable (Float) -> Void)?

    func configureRecipes(_ titles: [String], selectedIndex: Int) {
        queue.async { [weak self] in
            guard let self else { return }
            self.recipeTitles = titles
            self.selectedRecipeIndex = selectedIndex
            if self.isConfigured, let dev = self.currentDevice {
                self.session.beginConfiguration()
                self.installControls(for: dev)
                self.session.commitConfiguration()
            }
        }
    }

    func start(initialLens: LockedLensOption, rotationAngle: CGFloat) {
        queue.async { [weak self] in
            guard let self else { return }
            self.currentAngle = rotationAngle
            if !self.isConfigured {
                self.currentLens = initialLens
                self.configure()
            } else {
                self.applyRotation(rotationAngle)
            }
            if !self.session.isRunning {
                self.session.startRunning()
            }
        }
    }

    func stop() {
        queue.async { [weak self] in
            guard let self else { return }
            if self.session.isRunning {
                self.session.stopRunning()
            }
        }
    }

    func updateRotationAngle(_ angle: CGFloat) {
        queue.async { [weak self] in
            guard let self, self.currentAngle != angle else { return }
            self.currentAngle = angle
            self.applyRotation(angle)
        }
    }

    func selectLens(_ lens: LockedLensOption, evBias: Float) {
        queue.async { [weak self] in
            guard let self, let target = Self.device(for: lens) else { return }
            self.currentLens = lens
            if target.uniqueID != self.currentDevice?.uniqueID {
                self.session.beginConfiguration()
                if let old = self.currentInput { self.session.removeInput(old) }
                if let input = try? AVCaptureDeviceInput(device: target), self.session.canAddInput(input) {
                    self.session.addInput(input)
                    self.currentInput = input
                    self.currentDevice = target
                }
                self.applyRotation(self.currentAngle)
                self.configureMetadata()
                if let dev = self.currentDevice { self.installControls(for: dev) }
                self.session.commitConfiguration()
                self.hadTracked = false
                self.onTrackedSubject?(nil)
            }
            self.applyZoom(for: lens)
            self.setExposureBiasOnQueue(evBias)
        }
    }

    func setExposureBias(_ ev: Float) {
        queue.async { [weak self] in self?.setExposureBiasOnQueue(ev) }
    }

    private func setExposureBiasOnQueue(_ ev: Float) {
        guard let dev = currentDevice else { return }
        try? dev.lockForConfiguration()
        dev.setExposureTargetBias(min(max(ev, dev.minExposureTargetBias), dev.maxExposureTargetBias), completionHandler: nil)
        dev.unlockForConfiguration()
    }

    func focus(at sensorPoint: CGPoint) {
        queue.async { [weak self] in
            guard let dev = self?.currentDevice else { return }
            try? dev.lockForConfiguration()
            if dev.isFocusPointOfInterestSupported {
                dev.focusPointOfInterest = sensorPoint
                if #available(iOS 27.0, *),
                   dev.activeFormat.isContinuousAutoFocusTrackingSupported,
                   dev.isFocusModeSupported(.continuousAutoFocus) {
                    dev.isContinuousAutoFocusTrackingEnabled = true
                    dev.focusMode = .continuousAutoFocus
                } else if dev.isFocusModeSupported(.autoFocus) {
                    dev.focusMode = .autoFocus
                }
            }
            if dev.isExposurePointOfInterestSupported {
                dev.exposurePointOfInterest = sensorPoint
                if dev.isExposureModeSupported(.continuousAutoExposure) {
                    dev.exposureMode = .continuousAutoExposure
                }
            }
            dev.unlockForConfiguration()
        }
    }

    func capture(completion: @escaping @Sendable (Data?, Bool) -> Void) {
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
            settings.maxPhotoDimensions = self.photoOutput.maxPhotoDimensions
            let uid = settings.uniqueID
            let del = LockedPhotoDelegate { [weak self] data, isRAW in
                self?.queue.async { self?.activeCaptures[uid] = nil }
                completion(data, isRAW)
            }
            self.activeCaptures[uid] = del
            self.photoOutput.capturePhoto(with: settings, delegate: del)
        }
    }

    private func configure() {
        session.beginConfiguration()
        session.sessionPreset = .photo

        if let dev = Self.device(for: currentLens) ?? AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
           let input = try? AVCaptureDeviceInput(device: dev),
           session.canAddInput(input) {
            session.addInput(input)
            currentInput = input
            currentDevice = dev
        }

        videoOutput.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA)]
        videoOutput.alwaysDiscardsLateVideoFrames = true
        videoOutput.setSampleBufferDelegate(self, queue: videoQueue)
        if session.canAddOutput(videoOutput) { session.addOutput(videoOutput) }

        if session.canAddOutput(photoOutput) {
            session.addOutput(photoOutput)
            if photoOutput.isAppleProRAWSupported { photoOutput.isAppleProRAWEnabled = true }
            photoOutput.maxPhotoQualityPrioritization = .balanced
        }

        if session.canAddOutput(metadataOutput) {
            session.addOutput(metadataOutput)
            metadataOutput.setMetadataObjectsDelegate(self, queue: metaQueue)
            configureMetadata()
        }

        applyRotation(currentAngle)
        if let dev = currentDevice { installControls(for: dev) }
        session.commitConfiguration()
        isConfigured = true
        applyZoom(for: currentLens)
        onLenses?(Self.discoverLenses())
    }

    private func configureMetadata() {
        let avail = metadataOutput.availableMetadataObjectTypes
        var desired: [AVMetadataObject.ObjectType] = []
        if #available(iOS 27.0, *),
           let dev = currentDevice,
           dev.activeFormat.isContinuousAutoFocusTrackingSupported,
           avail.contains(.focusTrackedObject) {
            desired.append(.focusTrackedObject)
        }
        metadataOutput.metadataObjectTypes = desired
    }

    private func applyRotation(_ angle: CGFloat) {
        if let c = videoOutput.connection(with: .video), c.isVideoRotationAngleSupported(angle) {
            c.videoRotationAngle = angle
        }
        if let c = photoOutput.connection(with: .video), c.isVideoRotationAngleSupported(angle) {
            c.videoRotationAngle = angle
        }
    }

    private func applyZoom(for lens: LockedLensOption) {
        guard let dev = currentDevice else { return }
        let z = min(max(lens.zoomFactor, 1.0), dev.activeFormat.videoMaxZoomFactor)
        try? dev.lockForConfiguration()
        dev.videoZoomFactor = z
        dev.unlockForConfiguration()
    }

    private func installControls(for device: AVCaptureDevice) {
        guard session.supportsControls else { return }
        for existing in session.controls { session.removeControl(existing) }
        session.setControlsDelegate(self, queue: queue)

        var list: [AVCaptureControl] = []
        if !recipeTitles.isEmpty {
            let picker = AVCaptureIndexPicker("Film Stock", symbolName: "film.stack", localizedIndexTitles: recipeTitles)
            picker.selectedIndex = min(max(selectedRecipeIndex, 0), recipeTitles.count - 1)
            picker.setActionQueue(queue) { [weak self] idx in
                self?.selectedRecipeIndex = idx
                self?.onControlRecipeIndex?(idx)
            }
            list.append(picker)
        }
        let ev = AVCaptureSystemExposureBiasSlider(device: device) { [weak self] bias in
            self?.onControlEVChanged?(bias)
        }
        list.append(ev)
        let glow = AVCaptureIndexPicker("Optical Glow", symbolName: "sparkles", localizedIndexTitles: ["Crisp", "Subtle", "Dreamy"])
        glow.selectedIndex = 1
        glow.setActionQueue(queue) { [weak self] idx in
            self?.onControlGlowIndex?(idx)
        }
        list.append(glow)

        for ctrl in list.prefix(session.maxControlsCount) where session.canAddControl(ctrl) {
            session.addControl(ctrl)
        }
    }

    func sessionControlsDidBecomeActive(_ session: AVCaptureSession) {}
    func sessionControlsWillEnterFullscreenAppearance(_ session: AVCaptureSession) {}
    func sessionControlsWillExitFullscreenAppearance(_ session: AVCaptureSession) {}
    func sessionControlsDidBecomeInactive(_ session: AVCaptureSession) {}

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let pb = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        onFrame?(pb)
    }

    func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput metadataObjects: [AVMetadataObject], from connection: AVCaptureConnection) {
        if #available(iOS 27.0, *) {
            if let tracked = metadataObjects.first(where: { $0 is AVMetadataFocusTrackedObject }) {
                hadTracked = true
                onTrackedSubject?(Self.viewRect(fromSensorRect: tracked.bounds, rotationAngle: currentAngle))
            } else if hadTracked {
                hadTracked = false
                onTrackedSubject?(nil)
            }
        }
    }

    private static func viewRect(fromSensorRect b: CGRect, rotationAngle: CGFloat) -> CGRect {
        let deg = Int(rotationAngle.rounded()) % 360
        switch deg {
        case 0:   return b
        case 180: return CGRect(x: max(0, 1 - b.maxX), y: max(0, 1 - b.maxY), width: b.width, height: b.height)
        case 270: return CGRect(x: b.minY, y: max(0, 1 - b.maxX), width: b.height, height: b.width)
        default:  return CGRect(x: max(0, 1 - b.maxY), y: b.minX, width: b.height, height: b.width)
        }
    }

    static func device(for lens: LockedLensOption) -> AVCaptureDevice? {
        switch lens {
        case .mm13: return AVCaptureDevice.default(.builtInUltraWideCamera, for: .video, position: .back)
        case .mm24, .mm28, .mm35, .mm48: return AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back)
        case .mm120: return AVCaptureDevice.default(.builtInTelephotoCamera, for: .video, position: .back)
        }
    }

    static func discoverLenses() -> [LockedLensOption] {
        var list: [LockedLensOption] = []
        if device(for: .mm13) != nil { list.append(.mm13) }
        if device(for: .mm24) != nil { list.append(contentsOf: [.mm24, .mm28, .mm35, .mm48]) }
        if device(for: .mm120) != nil { list.append(.mm120) }
        return list.isEmpty ? [.mm24] : list
    }
}

private final class LockedPhotoDelegate: NSObject, AVCapturePhotoCaptureDelegate, @unchecked Sendable {
    let completion: (Data?, Bool) -> Void
    init(completion: @escaping (Data?, Bool) -> Void) { self.completion = completion }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        completion(error == nil ? photo.fileDataRepresentation() : nil, photo.isRawPhoto)
    }
}

// MARK: - Orientation-Aware MTKView + Camera Control Shutter Interaction

private struct LockedMetalPreviewView: UIViewRepresentable {
    let engine: FilmicMetalEngine
    let frameBox: LockedFrameBox
    let onRotationAngleChanged: (CGFloat) -> Void
    let onHardwareShutter: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(engine: engine, frameBox: frameBox, onHardwareShutter: onHardwareShutter)
    }

    func makeUIView(context: Context) -> OrientationMTKView {
        let view = OrientationMTKView()
        view.device = engine.device
        view.framebufferOnly = false
        view.colorPixelFormat = .bgra8Unorm
        view.preferredFramesPerSecond = 60
        view.isPaused = false
        view.enableSetNeedsDisplay = false
        view.backgroundColor = .black
        view.delegate = context.coordinator
        view.onRotationAngleChanged = onRotationAngleChanged

        let interaction = AVCaptureEventInteraction(
            primary: { [weak coord = context.coordinator] event in
                if event.phase == .ended { coord?.fireShutter() }
            },
            secondary: { [weak coord = context.coordinator] event in
                if event.phase == .ended { coord?.fireShutter() }
            }
        )
        view.addInteraction(interaction)
        return view
    }

    func updateUIView(_ uiView: OrientationMTKView, context: Context) {
        uiView.onRotationAngleChanged = onRotationAngleChanged
        uiView.reportCurrentOrientation()
        context.coordinator.onHardwareShutter = onHardwareShutter
    }

    final class OrientationMTKView: MTKView {
        var onRotationAngleChanged: ((CGFloat) -> Void)?
        private var lastReportedAngle: CGFloat = -1

        override func didMoveToWindow() {
            super.didMoveToWindow()
            reportCurrentOrientation()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            reportCurrentOrientation()
        }

        func reportCurrentOrientation() {
            guard let scene = window?.windowScene else { return }
            let orientation = scene.effectiveGeometry.interfaceOrientation
            let angle: CGFloat
            switch orientation {
            case .landscapeRight:     angle = 0
            case .landscapeLeft:      angle = 180
            case .portraitUpsideDown: angle = 270
            default:                  angle = 90
            }
            if angle != lastReportedAngle {
                lastReportedAngle = angle
                onRotationAngleChanged?(angle)
            }
        }
    }

    final class Coordinator: NSObject, MTKViewDelegate {
        let engine: FilmicMetalEngine
        let frameBox: LockedFrameBox
        var onHardwareShutter: () -> Void
        private let scratch = LiveViewfinderScratch()
        private var textureCache: CVMetalTextureCache?
        private var lastFrameCounter: UInt32 = .max
        private var lastLookVersion: UInt32 = .max
        private var lastDrawableSize: CGSize = .zero
        private let inFlight = DispatchSemaphore(value: 2)

        init(engine: FilmicMetalEngine, frameBox: LockedFrameBox, onHardwareShutter: @escaping () -> Void) {
            self.engine = engine
            self.frameBox = frameBox
            self.onHardwareShutter = onHardwareShutter
            super.init()
            CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, engine.device, nil, &textureCache)
        }

        func fireShutter() {
            Task { @MainActor [weak self] in self?.onHardwareShutter() }
        }

        func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
            lastDrawableSize = .zero
        }

        func draw(in view: MTKView) {
            guard let textureCache else { return }
            let snap = frameBox.snapshot()
            guard let pb = snap.pixelBuffer, let recipe = snap.recipe, let lut = snap.lut else { return }

            let size = view.drawableSize
            if snap.frameCounter == lastFrameCounter && snap.lookVersion == lastLookVersion && size == lastDrawableSize {
                return
            }
            guard inFlight.wait(timeout: .now()) == .success else { return }
            guard let drawable = view.currentDrawable,
                  let cb = engine.commandQueue.makeCommandBuffer() else {
                inFlight.signal()
                return
            }

            let width = CVPixelBufferGetWidth(pb)
            let height = CVPixelBufferGetHeight(pb)
            var cvTex: CVMetalTexture?
            let status = CVMetalTextureCacheCreateTextureFromImage(
                kCFAllocatorDefault, textureCache, pb, nil, .bgra8Unorm, width, height, 0, &cvTex
            )
            guard status == kCVReturnSuccess, let cvTex, let camTex = CVMetalTextureGetTexture(cvTex) else {
                inFlight.signal()
                return
            }

            do {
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
                let sem = inFlight
                cb.addCompletedHandler { _ in
                    _ = cvTex
                    _ = pb
                    sem.signal()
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
