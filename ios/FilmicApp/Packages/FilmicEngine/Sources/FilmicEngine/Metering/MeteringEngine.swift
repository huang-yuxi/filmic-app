import CoreGraphics
import Foundation
import Vision

/// Computes EXIF EV100 scene intelligence + Apple Vision face detection + Face-Priority Metering
/// matching `compute_auto_exposure_ev` and DR estimation in `filmic/tone.py`.
public enum MeteringEngine {

    /// Detects faces using Apple Vision and returns normalized top-left bounding boxes.
    public static func detectFaces(in cgImage: CGImage) -> [DetectedFace] {
        let request = VNDetectFaceRectanglesRequest()
        let handler = VNImageRequestHandler(cgImage: cgImage, orientation: .up, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return []
        }
        guard let observations = request.results else { return [] }
        return observations.compactMap { obs in
            // Vision boundingBox uses bottom-left origin; convert to top-left origin matching filmic/tone.py.
            let bb = obs.boundingBox
            guard bb.width > 0.01 && bb.height > 0.01 else { return nil }
            let topLeft = CGRect(
                x: bb.origin.x,
                y: max(0.0, 1.0 - bb.origin.y - bb.height),
                width: bb.width,
                height: bb.height
            )
            return DetectedFace(rect: topLeft, confidence: obs.confidence)
        }
    }

    /// Computes exact scene-referred auto-exposure EV, scene key, face rescue split, and DR stops
    /// honoring Leica-style `MeteringMode` (`multi`, `highlightWeighted`, `spot`, `face`).
    public static func computeMetering(
        luminanceY: [Float],
        width: Int,
        height: Int,
        exifEV100: Double?,
        faces: [DetectedFace],
        facePriority: Bool,
        meteringMode: MeteringMode? = nil,
        preserveCameraExposure: Bool = false
    ) -> MeteringStats {
        let mode = meteringMode ?? (facePriority ? .face : .multi)
        guard width > 0, height > 0, luminanceY.count >= width * height else {
            return MeteringStats(
                sceneKey: .normal,
                exifEV100: exifEV100,
                appliedEV: 0,
                sceneEV: 0,
                faceDeltaEV: 0,
                faceShadowExtraEV: 0,
                faceLumaAnchored: nil,
                p50: 0.18,
                p99: 1.0,
                dynamicRangeStops: 6.0,
                faceCount: faces.count
            )
        }

        // Central 80% ROI matching filmic/tone.py lines 218-220
        let cy0 = Int(Double(height) * 0.1)
        let cy1 = max(cy0 + 1, Int(Double(height) * 0.9))
        let cx0 = Int(Double(width) * 0.1)
        let cx1 = max(cx0 + 1, Int(Double(width) * 0.9))

        var roi: [Float] = []
        roi.reserveCapacity((cy1 - cy0) * (cx1 - cx0))
        var darkCount = 0
        var brightCount = 0
        var logSum: Double = 0.0

        for row in cy0..<cy1 {
            let rowOffset = row * width
            for col in cx0..<cx1 {
                let y = max(luminanceY[rowOffset + col], 1e-6)
                roi.append(y)
                if y < 0.015 { darkCount += 1 }
                if y > 0.45 { brightCount += 1 }
                let clamped = min(max(Double(y), 1e-4), 4.0)
                logSum += log(clamped)
            }
        }

        roi.sort()
        let roiCount = max(1, roi.count)
        let p50 = percentile(sorted: roi, p: 0.50)
        let p85 = percentile(sorted: roi, p: 0.85)
        let p99 = percentile(sorted: roi, p: 0.99)
        let darkFrac = Double(darkCount) / Double(roiCount)
        let brightFrac = Double(brightCount) / Double(roiCount)

        // Full-frame log2 luminance DR stops (p98 - p05), matching apply_subtle_shadow_lift
        var fullLogY = [Float]()
        fullLogY.reserveCapacity(width * height)
        for i in 0..<(width * height) {
            let y = min(max(luminanceY[i], 1e-5), 16.0)
            fullLogY.append(log2(y))
        }
        fullLogY.sort()
        let p05EV = percentile(sorted: fullLogY, p: 0.05)
        let p98EV = percentile(sorted: fullLogY, p: 0.98)
        let drStops = max(0.0, p98EV - p05EV)

        // EXIF-anchored night detection (matching filmic/tone.py lines 227-231)
        let histLooksNight = (p50 < 0.025 && darkFrac > 0.35) || (p85 < 0.06)
        let isNight: Bool
        if let ev100 = exifEV100 {
            isNight = (ev100 <= 6.8 && histLooksNight) || (ev100 <= 4.2 && p50 < 0.05)
        } else {
            isNight = histLooksNight
        }

        let isHighKey = (p50 > 0.28 && brightFrac > 0.25)

        let sceneEV: Float
        let sceneKey: SceneKey

        let isBrightDaylight = (exifEV100 ?? 0) >= 10.5

        switch mode {
        case .highlightWeighted:
            // Leica Highlight-Weighted: strictly guard bright highlights so sunlit skies,
            // reflective highlights & neon never blow out; Guided Filter lifts true shadows gently afterward.
            sceneKey = isNight ? .night : (isHighKey ? .highKey : .normal)
            let hiTarget: Float = preserveCameraExposure ? 1.15 : 0.95
            if p99 > hiTarget {
                let hiPull = log2(hiTarget / max(p99, 1e-4))
                sceneEV = clamp(hiPull, min: preserveCameraExposure ? -0.60 : -1.10, max: 0.0)
            } else if !preserveCameraExposure && p99 < 0.45 {
                // Only gently lift very dark imported frames while staying strictly below highlight ceiling
                sceneEV = clamp(log2(0.85 / max(p99, 1e-4)) * 0.5, min: 0.0, max: 0.65)
            } else {
                sceneEV = 0.0
            }

        case .spot:
            // Leica Spot / Focused Area: honor exact camera spot meter on live shots,
            // or anchor to central 16% spot patch on Lab imports.
            sceneKey = isNight ? .night : (isHighKey ? .highKey : .normal)
            if preserveCameraExposure {
                sceneEV = 0.0
            } else {
                let sx0 = Int(Double(width) * 0.42)
                let sx1 = max(sx0 + 2, Int(Double(width) * 0.58))
                let sy0 = Int(Double(height) * 0.42)
                let sy1 = max(sy0 + 2, Int(Double(height) * 0.58))
                var spotPatch: [Float] = []
                spotPatch.reserveCapacity((sy1 - sy0) * (sx1 - sx0))
                for r in sy0..<min(height, sy1) {
                    let rowOff = r * width
                    for c in sx0..<min(width, sx1) {
                        spotPatch.append(max(luminanceY[rowOff + c], 1e-5))
                    }
                }
                spotPatch.sort()
                let spotMed = spotPatch.isEmpty ? p50 : percentile(sorted: spotPatch, p: 0.50)
                let rawSpotEV = log2(0.16 / max(spotMed, 1e-4))
                sceneEV = clamp(rawSpotEV, min: -1.10, max: 1.05)
            }

        case .multi, .face:
            if preserveCameraExposure {
                sceneKey = isNight ? .night : (isHighKey ? .highKey : .normal)
                if p99 > 1.35 {
                    let hiPull = log2(1.35 / max(p99, 1e-4))
                    sceneEV = clamp(hiPull, min: -0.55, max: 0.0)
                } else {
                    sceneEV = 0.0
                }
            } else if isNight {
                let rawEV: Float
                if p99 > 0.05 {
                    let targetEV = log2(0.70 / max(p99, 1e-4))
                    let evMid = log2(0.10 / max(p85, 1e-4))
                    rawEV = 0.45 * targetEV + 0.55 * evMid
                } else {
                    rawEV = log2(0.08 / max(p85, 1e-4))
                }
                sceneEV = clamp(rawEV, min: -0.4, max: 1.15)
                sceneKey = .night
            } else if isHighKey {
                let rawEV = log2(0.20 / max(p50, 1e-4))
                sceneEV = clamp(rawEV, min: -0.85, max: 0.35)
                sceneKey = .highKey
            } else {
                let logMean = Float(exp(logSum / Double(roiCount)))
                let targetMid: Float = isBrightDaylight ? 0.135 : 0.155
                let evMid = log2(targetMid / max(logMean, 1e-4))
                let hiCeiling: Float = isBrightDaylight ? 1.10 : 1.35
                let evHiCap = log2(hiCeiling / max(p99, 1e-4))
                let maxBoost: Float = isBrightDaylight ? 0.45 : 1.05
                sceneEV = clamp(min(evMid, max(evHiCap, -0.55)), min: -0.85, max: maxBoost)
                sceneKey = .normal
            }
        }

        // Optional Face-Priority Metering (matching filmic/tone.py lines 262-304)
        var ev = sceneEV
        var faceDeltaEV: Float = 0.0
        var faceShadowExtra: Float = 0.0
        var faceLumaAnchored: Float? = nil

        if !faces.isEmpty {
            var weightedY: Double = 0.0
            var totalW: Double = 0.0

            for face in faces {
                let x0 = max(0, Int(face.rect.minX * CGFloat(width)))
                let y0 = max(0, Int(face.rect.minY * CGFloat(height)))
                let x1 = min(width, Int(face.rect.maxX * CGFloat(width)))
                let y1 = min(height, Int(face.rect.maxY * CGFloat(height)))
                if x1 - x0 < 4 || y1 - y0 < 4 { continue }

                // Inner 70% of face box -> 65th percentile skin luminance
                let dx = Int(Double(x1 - x0) * 0.15)
                let dy = Int(Double(y1 - y0) * 0.15)
                let px0 = x0 + dx
                let px1 = max(px0 + 2, x1 - dx)
                let py0 = y0 + dy
                let py1 = max(py0 + 2, y1 - dy)

                var patch: [Float] = []
                patch.reserveCapacity((py1 - py0) * (px1 - px0))
                for r in py0..<min(height, py1) {
                    let rowOff = r * width
                    for c in px0..<min(width, px1) {
                        patch.append(max(luminanceY[rowOff + c], 1e-6))
                    }
                }
                if patch.isEmpty { continue }
                patch.sort()
                let skinY = Double(percentile(sorted: patch, p: 0.65))
                let weight = Double((x1 - x0) * (y1 - y0)) * max(0.3, Double(face.confidence))
                weightedY += skinY * weight
                totalW += weight
            }

            if totalW > 0 {
                let rawFaceY = Float(weightedY / totalW)
                let faceYAfterScene = rawFaceY * pow(2.0, sceneEV)
                faceLumaAnchored = faceYAfterScene

                let targetSkinY: Float = (sceneKey != .night) ? 0.22 : 0.16
                let desiredDelta = log2(targetSkinY / max(faceYAfterScene, 1e-4))

                if desiredDelta > 0.20 {
                    let hiCeiling: Float = (preserveCameraExposure || isBrightDaylight) ? 1.35 : 2.1
                    let maxSafeDelta = log2(hiCeiling / max(p99 * pow(2.0, sceneEV), 1e-4))
                    let deltaCap: Float = preserveCameraExposure ? 0.35 : (isBrightDaylight ? 0.45 : 0.70)
                    let shadowCap: Float = preserveCameraExposure ? 0.45 : 0.65
                    faceDeltaEV = clamp(desiredDelta * 0.45, min: 0.0, max: min(deltaCap, max(0.0, maxSafeDelta)))
                    faceShadowExtra = clamp(desiredDelta * 0.40, min: 0.0, max: shadowCap)
                } else if desiredDelta < -0.25 {
                    faceDeltaEV = clamp(desiredDelta * 0.45, min: -0.50, max: 0.0)
                }

                if mode == .face {
                    let maxTotalEV: Float = preserveCameraExposure ? 0.40 : (isBrightDaylight ? 0.65 : 1.45)
                    ev = clamp(sceneEV + faceDeltaEV, min: -0.85, max: maxTotalEV)
                }
            }
        }

        // Highlight-Weighted gets slightly richer deep-shadow lift so protected shadows stay open like Leica M11
        let finalShadowExtra: Float = (mode == .highlightWeighted) ? 0.20 : (mode == .face ? faceShadowExtra : 0.0)

        return MeteringStats(
            sceneKey: sceneKey,
            exifEV100: exifEV100,
            appliedEV: (mode == .face) ? ev : sceneEV,
            sceneEV: sceneEV,
            faceDeltaEV: (mode == .face) ? faceDeltaEV : 0.0,
            faceShadowExtraEV: finalShadowExtra,
            faceLumaAnchored: faceLumaAnchored,
            p50: p50,
            p99: p99,
            dynamicRangeStops: drStops,
            faceCount: faces.count
        )
    }

    private static func percentile(sorted: [Float], p: Double) -> Float {
        guard !sorted.isEmpty else { return 0 }
        let pos = clamp(Float(p * Double(sorted.count - 1)), min: 0, max: Float(sorted.count - 1))
        let lo = Int(floor(pos))
        let hi = min(sorted.count - 1, lo + 1)
        let frac = pos - Float(lo)
        return sorted[lo] * (1.0 - frac) + sorted[hi] * frac
    }

    private static func clamp(_ x: Float, min lo: Float, max hi: Float) -> Float {
        Swift.min(Swift.max(x, lo), hi)
    }
}
