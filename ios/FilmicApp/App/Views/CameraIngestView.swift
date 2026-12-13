import FilmicEngine
import SwiftUI
import UniformTypeIdentifiers

#if os(iOS)
import UIKit
#endif

/// Sony Alpha (A7 IV / A7R V / A6700 / A7C II / A7CR / FX3) & Lumix Wireless FTP Auto-Ingest Hub
/// + USB-C / SD Card Batch RAW Importer.
struct CameraIngestView: View {
    @ObservedObject var ingest: CameraIngestController
    let onOpenInLab: (URL, FilmRecipe?, OpticalGlowMode, MeteringMode, AspectRatioOption) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var showSetupGuide = false
    @State private var showBatchImporter = false
    @State private var copiedBadge: String?

    private let amber = Color(red: 0.94, green: 0.78, blue: 0.56)
    private let bg = Color(red: 0.05, green: 0.05, blue: 0.06)

    private static let importTypes: [UTType] = [.rawImage, .image, .jpeg, .heic, .png]

    var body: some View {
        ZStack {
            bg.ignoresSafeArea()

            VStack(spacing: 0) {
                headerBar
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        connectionCard
                        recipeAndOptionsCard
                        incomingGallerySection
                        batchImportButton
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 10)
                    .padding(.bottom, 28)
                }
            }

            // OLED Pocket Dim Overlay: keeps iPhone awake with near-zero battery drain while shooting Sony!
            if ingest.isPocketDimmed {
                pocketDimOverlay
                    .transition(.opacity)
            }
        }
        .preferredColorScheme(.dark)
        .animation(.easeInOut(duration: 0.2), value: ingest.isPocketDimmed)
        .onAppear {
            ingest.refreshAddresses()
        }
        .fileImporter(
            isPresented: $showBatchImporter,
            allowedContentTypes: Self.importTypes,
            allowsMultipleSelection: true
        ) { result in
            if case .success(let urls) = result, !urls.isEmpty {
                ingest.enqueueBatchFiles(urls)
            }
        }
        .alert("Camera Sync", isPresented: Binding(
            get: { ingest.errorMessage != nil },
            set: { if !$0 { ingest.errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) { ingest.errorMessage = nil }
        } message: {
            Text(ingest.errorMessage ?? "")
        }
    }

    // MARK: - Header

    private var headerBar: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("SONY / CAMERA SYNC")
                    .font(.system(size: 13, weight: .bold, design: .monospaced))
                    .tracking(1.6)
                    .foregroundStyle(.white)
                Text("Wireless Auto-FTP · USB-C / SD Batch")
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.55))
            }
            Spacer()
            if ingest.isRunning {
                Button {
                    ingest.isPocketDimmed = true
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "moon.fill")
                            .font(.system(size: 11))
                        Text("Dim")
                            .font(.system(size: 11.5, weight: .semibold))
                    }
                    .foregroundStyle(amber)
                    .padding(.horizontal, 10)
                    .frame(minHeight: 32)
                    .background(amber.opacity(0.14), in: Capsule())
                    .overlay(Capsule().stroke(amber.opacity(0.45), lineWidth: 0.8))
                }
                .buttonStyle(.plain)
            }
            Button("Done") { dismiss() }
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(amber)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(Color.white.opacity(0.03))
    }

    // MARK: - Wireless FTP Connection Card

    private var connectionCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                HStack(spacing: 8) {
                    Circle()
                        .fill(ingest.isRunning ? Color.green : Color.white.opacity(0.3))
                        .frame(width: 9, height: 9)
                        .shadow(color: ingest.isRunning ? Color.green.opacity(0.8) : .clear, radius: 5)
                    Text(ingest.isRunning ? "RECEIVER LIVE" : "RECEIVER OFF")
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .tracking(1.1)
                        .foregroundStyle(ingest.isRunning ? .white : .white.opacity(0.6))
                }
                Spacer()
                Button {
                    #if os(iOS)
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    #endif
                    ingest.toggleServer()
                } label: {
                    Text(ingest.isRunning ? "Stop" : "Start Receiver")
                        .font(.system(size: 12.5, weight: .bold))
                        .foregroundStyle(ingest.isRunning ? .white : .black)
                        .padding(.horizontal, 14)
                        .frame(minHeight: 34)
                        .background(ingest.isRunning ? Color.white.opacity(0.14) : amber, in: Capsule())
                }
                .buttonStyle(.plain)
            }

            // Live status line
            HStack(spacing: 8) {
                if ingest.isProcessing {
                    ProgressView().tint(amber).scaleEffect(0.75)
                }
                Text(ingest.statusLine)
                    .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.78))
                    .lineLimit(2)
                Spacer()
                if ingest.queueCount > 0 {
                    Text("+\(ingest.queueCount) queued")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundStyle(amber)
                }
            }

            Divider().overlay(Color.white.opacity(0.08))

            // Exact IP & Port Credentials for Sony Menu
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("CAMERA FTP CREDENTIALS")
                        .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.45))
                    Spacer()
                    Button {
                        ingest.refreshAddresses()
                    } label: {
                        Label("Refresh IP", systemImage: "arrow.clockwise")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(amber.opacity(0.9))
                    }
                    .buttonStyle(.plain)
                }

                if ingest.addresses.isEmpty {
                    credRow(title: "Host (Hotspot)", value: "172.20.10.1")
                } else {
                    ForEach(ingest.addresses) { addr in
                        credRow(title: "Host (\(addr.label))", value: addr.ip)
                    }
                }

                HStack(spacing: 8) {
                    credChip(title: "PORT", value: "\(ingest.port)")
                    credChip(title: "USER", value: "filmic")
                    credChip(title: "PASS", value: "filmic")
                    credChip(title: "SSL", value: "Off")
                }
            }

            // Collapsible Sony Alpha Setup Steps
            Button {
                withAnimation(.easeInOut(duration: 0.18)) { showSetupGuide.toggle() }
            } label: {
                HStack {
                    Label("Sony Alpha Setup Guide (2 min, one-time)", systemImage: "questionmark.circle")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(amber)
                    Spacer()
                    Image(systemName: showSetupGuide ? "chevron.up" : "chevron.down")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(amber.opacity(0.8))
                }
                .padding(.top, 2)
            }
            .buttonStyle(.plain)

            if showSetupGuide {
                VStack(alignment: .leading, spacing: 6) {
                    guideStep("1", "Turn on iPhone Personal Hotspot (or join the same Wi-Fi) and connect your Sony camera under Menu → Network → Wi-Fi.")
                    guideStep("2", "Go to Menu → Network → Transfer/Remote → FTP Transfer Func. → Server Setting → Server 1.")
                    guideStep("3", "Set Host Name = 172.20.10.1 (Hotspot) or Wi-Fi IP above, Port = 2121, Secure Protocol = Off, User/Pass = filmic.")
                    guideStep("4", "Turn ON Auto FTP Transfer (choose RAW or JPEG/HEIF). Tap Start Receiver above and shoot — photos grade & save automatically!")
                }
                .padding(10)
                .background(Color.black.opacity(0.32), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
        }
        .padding(14)
        .background(Color.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Color.white.opacity(0.09), lineWidth: 0.8))
    }

    private func credRow(title: String, value: String) -> some View {
        Button {
            #if os(iOS)
            UIPasteboard.general.string = value
            UISelectionFeedbackGenerator().selectionChanged()
            #endif
            copiedBadge = value
            Task {
                try? await Task.sleep(for: .seconds(1.5))
                if copiedBadge == value { copiedBadge = nil }
            }
        } label: {
            HStack {
                Text(title)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.white.opacity(0.65))
                Spacer()
                Text(copiedBadge == value ? "Copied!" : value)
                    .font(.system(size: 13, weight: .bold, design: .monospaced))
                    .foregroundStyle(copiedBadge == value ? Color.green : amber)
                Image(systemName: "doc.on.doc")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.white.opacity(0.45))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Color.black.opacity(0.3), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private func credChip(title: String, value: String) -> some View {
        VStack(spacing: 2) {
            Text(title)
                .font(.system(size: 8, weight: .bold, design: .monospaced))
                .foregroundStyle(.white.opacity(0.45))
            Text(value)
                .font(.system(size: 11.5, weight: .bold, design: .monospaced))
                .foregroundStyle(.white)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 6)
        .background(Color.black.opacity(0.3), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func guideStep(_ num: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 7) {
            Text(num)
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .foregroundStyle(.black)
                .frame(width: 17, height: 17)
                .background(amber, in: Circle())
            Text(text)
                .font(.system(size: 11.5))
                .foregroundStyle(.white.opacity(0.78))
        }
    }

    // MARK: - Live Recipe & Develop Options

    private var recipeAndOptionsCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("AUTO-DEVELOP RECIPE")
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .foregroundStyle(.white.opacity(0.5))

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 7) {
                    ForEach(ingest.recipes) { recipe in
                        let active = (recipe.id == ingest.selectedRecipe?.id)
                        let accent = Color(hex: recipe.accentHex)
                        Button {
                            ingest.selectedRecipe = recipe
                        } label: {
                            HStack(spacing: 5) {
                                Circle().fill(accent).frame(width: 7, height: 7)
                                Text(recipe.short)
                                    .font(.system(size: 12, weight: active ? .bold : .medium))
                                    .lineLimit(1)
                                    .foregroundStyle(active ? .white : .white.opacity(0.7))
                            }
                            .padding(.horizontal, 11)
                            .frame(minHeight: 34)
                            .background(active ? accent.opacity(0.24) : Color.white.opacity(0.06), in: Capsule())
                            .overlay(Capsule().stroke(active ? accent : Color.white.opacity(0.08), lineWidth: active ? 1.2 : 0.7))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            HStack(spacing: 6) {
                // Optical Glow
                Menu {
                    ForEach(OpticalGlowMode.allCases) { g in
                        Button { ingest.opticalGlow = g } label: {
                            if g == ingest.opticalGlow {
                                Label(g.displayName, systemImage: "checkmark")
                            } else {
                                Text(g.displayName)
                            }
                        }
                    }
                } label: {
                    optionPill(title: "GLOW", value: ingest.opticalGlow.displayName)
                }

                // Leica Metering
                Menu {
                    ForEach(MeteringMode.allCases) { m in
                        Button { ingest.meteringMode = m } label: {
                            if m == ingest.meteringMode {
                                Label(m.displayName, systemImage: "checkmark")
                            } else {
                                Label(m.displayName, systemImage: m.symbolName)
                            }
                        }
                    }
                } label: {
                    optionPill(title: "METER", value: ingest.meteringMode.shortLabel)
                }

                // Aspect Ratio
                Menu {
                    ForEach(AspectRatioOption.allCases) { a in
                        Button { ingest.aspectRatio = a } label: {
                            if a == ingest.aspectRatio {
                                Label(a.displayName, systemImage: "checkmark")
                            } else {
                                Text(a.displayName)
                            }
                        }
                    }
                } label: {
                    optionPill(title: "FRAME", value: ingest.aspectRatio.shortLabel)
                }

                // Resolution
                Menu {
                    ForEach(CaptureOutputResolution.allCases) { r in
                        Button { ingest.outputResolution = r } label: {
                            if r == ingest.outputResolution {
                                Label(r.label, systemImage: "checkmark")
                            } else {
                                Text(r.label)
                            }
                        }
                    }
                } label: {
                    optionPill(title: "RES", value: "\(ingest.outputResolution.rawValue)MP")
                }
            }

            Toggle("Auto-Save Graded Photos to Apple Photos", isOn: $ingest.autoSaveToPhotos)
                .font(.system(size: 13, weight: .semibold))
                .tint(amber)

            Toggle("Also Save Untouched Sony/Camera RAW", isOn: $ingest.saveOriginalRAW)
                .font(.system(size: 13, weight: .semibold))
                .tint(amber)
        }
        .padding(14)
        .background(Color.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Color.white.opacity(0.09), lineWidth: 0.8))
    }

    private func optionPill(title: String, value: String) -> some View {
        VStack(spacing: 2) {
            Text(title)
                .font(.system(size: 8, weight: .bold, design: .monospaced))
                .foregroundStyle(.white.opacity(0.45))
            Text(value)
                .font(.system(size: 11, weight: .bold, design: .monospaced))
                .foregroundStyle(amber)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 7)
        .background(Color.black.opacity(0.3), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    // MARK: - Live Incoming Film Roll

    private var incomingGallerySection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("STREAMED SHOTS (\(ingest.totalDevelopedCount))")
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.5))
                Spacer()
                if !ingest.recentItems.isEmpty {
                    Text("Tap any shot to tweak in Lab")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.white.opacity(0.45))
                }
            }

            if ingest.recentItems.isEmpty {
                HStack(spacing: 12) {
                    Image(systemName: "dot.radiowaves.left.and.right")
                        .font(.system(size: 22))
                        .foregroundStyle(amber.opacity(0.75))
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Waiting for photos from your camera")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.85))
                        Text("Press the shutter on your Sony with Auto FTP enabled, or batch-import from USB-C / SD card below.")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.white.opacity(0.52))
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            } else {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                    ForEach(ingest.recentItems) { item in
                        Button {
                            guard item.errorText == nil else { return }
                            onOpenInLab(
                                item.localRawURL,
                                ingest.selectedRecipe,
                                ingest.opticalGlow,
                                ingest.meteringMode,
                                ingest.aspectRatio
                            )
                            dismiss()
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                ZStack {
                                    Color.black
                                    if let thumb = item.thumbnail {
                                        #if os(iOS)
                                        Image(uiImage: UIImage(cgImage: thumb))
                                            .resizable()
                                            .aspectRatio(contentMode: .fill)
                                        #endif
                                    } else {
                                        Image(systemName: "exclamationmark.triangle")
                                            .foregroundStyle(.red.opacity(0.8))
                                    }
                                }
                                .frame(height: 120)
                                .clipped()
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                                HStack {
                                    Text(item.filename)
                                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                                        .foregroundStyle(.white.opacity(0.85))
                                        .lineLimit(1)
                                    Spacer()
                                    if item.savedToPhotos {
                                        Image(systemName: "checkmark.circle.fill")
                                            .font(.system(size: 11))
                                            .foregroundStyle(Color.green)
                                    }
                                }
                                Text(item.errorText ?? "\(item.recipeShort) · \(Int(item.renderMs)) ms")
                                    .font(.system(size: 10))
                                    .foregroundStyle(item.errorText != nil ? .red : .white.opacity(0.5))
                                    .lineLimit(1)
                            }
                            .padding(8)
                            .background(Color.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    // MARK: - USB-C / SD Card Batch Import Button

    private var batchImportButton: some View {
        Button {
            showBatchImporter = true
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "sdcard.fill")
                    .font(.system(size: 14))
                Text("Batch Import RAWs from USB-C / SD Card / Files")
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, minHeight: 46)
            .background(Color.white.opacity(0.09), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).stroke(Color.white.opacity(0.14), lineWidth: 0.8))
        }
        .buttonStyle(.plain)
    }

    // MARK: - OLED Pocket Dim Overlay

    private var pocketDimOverlay: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 14) {
                Circle()
                    .fill(Color.green.opacity(0.75))
                    .frame(width: 8, height: 8)
                Text("FILMIC SONY SYNC ACTIVE")
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .tracking(2.0)
                    .foregroundStyle(.white.opacity(0.45))
                Text("\(ingest.totalDevelopedCount) developed")
                    .font(.system(size: 24, weight: .light, design: .monospaced))
                    .foregroundStyle(amber.opacity(0.7))
                Text(ingest.statusLine)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.35))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 32)
                Text("Double-tap anywhere to wake screen")
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.28))
                    .padding(.top, 24)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            ingest.isPocketDimmed = false
        }
    }
}
