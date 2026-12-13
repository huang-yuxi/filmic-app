import FilmicEngine
import SwiftUI

#if os(iOS)
import UIKit
#endif

/// Cohesive darkroom control strip: Optical Glow (Crisp/Subtle/Dreamy), Face Metering, and EV trim.
/// Uses unified amber accent language + Apple HIG 40-44pt interactive heights.
struct ControlDeckView: View {
    @Binding var opticalGlow: OpticalGlowMode
    @Binding var meteringMode: MeteringMode
    @Binding var aspectRatio: AspectRatioOption
    @Binding var manualExposureEV: Float
    let metering: MeteringStats?
    var isCompact: Bool = false

    @State private var showExposureSlider: Bool = false

    private let amber = Color(red: 0.94, green: 0.78, blue: 0.56)

    var body: some View {
        VStack(spacing: 9) {
            if isCompact {
                // Landscape right-rail layout: 2 clean single-line rows (zero text wrapping!)
                VStack(spacing: 8) {
                    glowSegmented(fillWidth: true)
                    HStack(spacing: 6) {
                        aspectMenuButton
                        meteringMenuButton
                        Spacer(minLength: 2)
                        exposureTrimButton
                    }
                }
                .padding(.horizontal, 12)
            } else {
                HStack(spacing: 6) {
                    glowSegmented(fillWidth: false)
                    Spacer(minLength: 4)
                    aspectMenuButton
                    meteringMenuButton
                    exposureTrimButton
                }
                .padding(.horizontal, 14)
            }

            if showExposureSlider {
                HStack(spacing: 10) {
                    Text("EV")
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.55))
                        .lineLimit(1)
                    Slider(value: $manualExposureEV, in: -2.0...2.0, step: 0.1)
                        .tint(amber)
                    Button("0.0") {
                        tick()
                        manualExposureEV = 0.0
                    }
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.8))
                    .lineLimit(1)
                    .frame(minWidth: 38, minHeight: 32)
                    .background(Color.white.opacity(0.08), in: Capsule())
                }
                .padding(.horizontal, isCompact ? 12 : 16)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }

    private func glowSegmented(fillWidth: Bool) -> some View {
        HStack(spacing: 2) {
            ForEach(OpticalGlowMode.allCases) { mode in
                let active = (mode == opticalGlow)
                Button {
                    tick()
                    opticalGlow = mode
                } label: {
                    Text(mode.displayName)
                        .font(.system(size: 12, weight: active ? .semibold : .medium))
                        .lineLimit(1)
                        .fixedSize(horizontal: !fillWidth, vertical: false)
                        .foregroundStyle(active ? .black : .white.opacity(0.75))
                        .padding(.horizontal, fillWidth ? 6 : 10)
                        .frame(maxWidth: fillWidth ? .infinity : nil, minHeight: 34)
                        .background(active ? amber : Color.clear, in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(Color.white.opacity(0.08), in: Capsule())
    }

    private var aspectMenuButton: some View {
        Menu {
            ForEach(AspectRatioOption.allCases) { opt in
                Button {
                    tick()
                    aspectRatio = opt
                } label: {
                    if opt == aspectRatio {
                        Label(opt.displayName, systemImage: "checkmark")
                    } else {
                        Text(opt.displayName)
                    }
                }
            }
        } label: {
            let cropped = (aspectRatio != .ratio4x3)
            Text(aspectRatio.shortLabel)
                .font(.system(size: 11, weight: .bold, design: .monospaced))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .foregroundStyle(cropped ? amber : .white.opacity(0.75))
                .padding(.horizontal, 9)
                .frame(minHeight: 36)
                .background(cropped ? amber.opacity(0.16) : Color.white.opacity(0.08), in: Capsule())
                .overlay(Capsule().stroke(cropped ? amber.opacity(0.5) : Color.white.opacity(0.08), lineWidth: 0.8))
        }
    }

    private var meteringMenuButton: some View {
        Menu {
            ForEach(MeteringMode.allCases) { mode in
                Button {
                    tick()
                    meteringMode = mode
                } label: {
                    if mode == meteringMode {
                        Label(mode.displayName, systemImage: "checkmark")
                    } else {
                        Label(mode.displayName, systemImage: mode.symbolName)
                    }
                }
            }
        } label: {
            let highlighted = (meteringMode != .multi)
            HStack(spacing: 4) {
                Image(systemName: meteringMode.symbolName)
                    .font(.system(size: 11, weight: .semibold))
                Text(meteringMode.shortLabel)
                    .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .foregroundStyle(highlighted ? amber : .white.opacity(0.75))
            .padding(.horizontal, 9)
            .frame(minHeight: 36)
            .background(highlighted ? amber.opacity(0.16) : Color.white.opacity(0.08), in: Capsule())
            .overlay(Capsule().stroke(highlighted ? amber.opacity(0.5) : Color.white.opacity(0.08), lineWidth: 0.8))
        }
    }

    private var exposureTrimButton: some View {
        Button {
            tick()
            withAnimation(.easeInOut(duration: 0.16)) {
                showExposureSlider.toggle()
            }
        } label: {
            let trimmed = abs(manualExposureEV) > 0.05
            Text(String(format: "%+.1f", manualExposureEV))
                .font(.system(size: 11.5, weight: .bold, design: .monospaced))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .foregroundStyle(trimmed || showExposureSlider ? amber : .white.opacity(0.75))
                .padding(.horizontal, 10)
                .frame(minHeight: 36)
                .background(
                    showExposureSlider ? amber.opacity(0.16) : Color.white.opacity(0.08),
                    in: Capsule()
                )
                .overlay(
                    Capsule().stroke(trimmed || showExposureSlider ? amber.opacity(0.5) : Color.clear, lineWidth: 0.8)
                )
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private func tick() {
        #if os(iOS)
        UISelectionFeedbackGenerator().selectionChanged()
        #endif
    }
}
