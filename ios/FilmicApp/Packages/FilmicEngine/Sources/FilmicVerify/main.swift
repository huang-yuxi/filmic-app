import CoreGraphics
import FilmicEngine
import Foundation
import ImageIO
import Metal

/// Standalone real-GPU verification suite for FilmicEngine (runs with Command Line Tools or Xcode).
@main
struct FilmicVerify {
    static func main() throws {
        let thisFile = URL(fileURLWithPath: #filePath)
        // .../ios/FilmicApp/Packages/FilmicEngine/Sources/FilmicVerify/main.swift
        let filmicAppDir = thisFile
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let res = filmicAppDir.appendingPathComponent("Resources", isDirectory: true)

        print("== 1. Verifying recipes.json & all 19 3D LUTs on Metal GPU ==")
        let manifest = try RecipeManifest.load(from: res.appendingPathComponent("recipes.json"))
        precondition(manifest.recipes.count == 19, "Expected 19 recipes, got \(manifest.recipes.count)")
        let engine = try FilmicMetalEngine()
        print("   GPU: \(engine.device.name)")
        let lutsDir = res.appendingPathComponent("LUTs", isDirectory: true)
        for r in manifest.recipes {
            let tex = try engine.lutLoader.loadTexture(from: lutsDir.appendingPathComponent(r.lutFile))
            precondition(tex.textureType == .type3D && tex.width == 33 && tex.height == 33 && tex.depth == 33)
        }
        print("   PASS: Loaded all 19 33x33x33 .cube LUTs (17 film + Leica M9 CCD + CCD Digicam).")

        print("== 2. Verifying EXIF EV100 & Face-Priority Metering ==")
        let w = 100, h = 100
        var luma = [Float](repeating: 0.015, count: w * h)
        for y in 30..<70 { for x in 35..<65 { luma[y * w + x] = 0.04 } }
        for y in 10..<22 { for x in 10..<90 { luma[y * w + x] = 0.90 } }
        let face = DetectedFace(rect: CGRect(x: 0.35, y: 0.30, width: 0.30, height: 0.40), confidence: 0.95)

        let sunlitOff = MeteringEngine.computeMetering(
            luminanceY: luma, width: w, height: h, exifEV100: 11.5, faces: [face], facePriority: false
        )
        let sunlitOn = MeteringEngine.computeMetering(
            luminanceY: luma, width: w, height: h, exifEV100: 11.5, faces: [face], facePriority: true
        )
        let night = MeteringEngine.computeMetering(
            luminanceY: luma, width: w, height: h, exifEV100: 3.0, faces: [], facePriority: false
        )
        precondition(sunlitOff.sceneKey == .normal, "High EV100 must not classify as night")
        precondition(sunlitOn.faceShadowExtraEV > 0.05, "Backlit face must trigger shadow rescue")
        precondition(sunlitOn.appliedEV >= sunlitOff.appliedEV)
        precondition(night.sceneKey == .night, "Low EV100 dark scene must classify as night")
        print(String(format: "   PASS: Sunlit key=%@, Face dEV=%+.2f dSh=%+.2f, Night key=%@",
                     sunlitOn.sceneKey.rawValue, sunlitOn.faceDeltaEV, sunlitOn.faceShadowExtraEV, night.sceneKey.rawValue))

        print("== 3. Verifying End-to-End Metal Render (Portra 400, CineStill 800T Crisp vs Dreamy, Ilford HP5+) ==")
        let pipeline = try FilmicPipeline(resourcesDirectory: res)
        let sampleURL = res.appendingPathComponent("SamplePhoto/sample_scene.jpg")
        let session = try pipeline.prepareSession(from: sampleURL, proxyMaxEdge: 1200)

        let portra = manifest.recipes.first(where: { $0.id == "portra_400" })!
        let cinestill = manifest.recipes.first(where: { $0.id == "cinestill_800t" })!
        let hp5 = manifest.recipes.first(where: { $0.id == "ilford_hp5" })!

        let pRes = try pipeline.renderPreview(
            session: session,
            recipe: portra,
            options: RenderOptions(opticalGlow: .subtle, facePriorityMetering: true)
        )
        let cCrisp = try pipeline.renderPreview(
            session: session,
            recipe: cinestill,
            options: RenderOptions(opticalGlow: .crisp, facePriorityMetering: false)
        )
        let cDreamy = try pipeline.renderPreview(
            session: session,
            recipe: cinestill,
            options: RenderOptions(opticalGlow: .dreamy, facePriorityMetering: false)
        )
        let bwRes = try pipeline.renderPreview(
            session: session,
            recipe: hp5,
            options: RenderOptions(opticalGlow: .subtle, facePriorityMetering: false)
        )

        let crispR = meanChannel(cCrisp.gradedImage, channel: 0)
        let dreamyR = meanChannel(cDreamy.gradedImage, channel: 0)
        precondition(dreamyR > crispR, "Dreamy halation/bloom must boost highlight red glow over Crisp")

        let bwR = meanChannel(bwRes.gradedImage, channel: 0)
        let bwG = meanChannel(bwRes.gradedImage, channel: 1)
        let bwB = meanChannel(bwRes.gradedImage, channel: 2)
        precondition(abs(bwR - bwG) < 4.0 && abs(bwG - bwB) < 5.0, "Ilford HP5+ must be monochrome")
        print(String(format: "   PASS: Portra 400 rendered in %.1fms | CineStill R crisp=%.1f < dreamy=%.1f | HP5+ RGB=(%.1f, %.1f, %.1f)",
                     pRes.renderTimeMs, crispR, dreamyR, bwR, bwG, bwB))

        print("== 4. Verifying Memory-Safe 35-Tile Full-Resolution Export (tileSize=256 on 1200x1600) ==")
        let tiledPipe = try FilmicPipeline(
            recipes: manifest.recipes,
            lutsDirectory: lutsDir,
            exportTileSize: 256
        )
        var lastProg = 0.0
        let jpegData = try tiledPipe.exportFullResolution(
            session: session,
            recipe: portra,
            options: RenderOptions(opticalGlow: .subtle, facePriorityMetering: true),
            utType: .jpeg,
            quality: 0.93,
            progress: { lastProg = $0 }
        )
        precondition(abs(lastProg - 1.0) < 0.001)
        let src = CGImageSourceCreateWithData(jpegData as CFData, nil)!
        let decoded = CGImageSourceCreateImageAtIndex(src, 0, nil)!
        precondition(decoded.width == Int(session.source.fullSize.width))
        precondition(decoded.height == Int(session.source.fullSize.height))
        let seamDiff = meanColumnBoundaryDiff(decoded, boundaryX: 256)
        precondition(seamDiff < 6.0, "Tile boundary seam detected: \(seamDiff)")
        print(String(format: "   PASS: Exported %dx%d JPEG (%d KB) across 35 tiles; boundary seam diff = %.2f/255",
                     decoded.width, decoded.height, jpegData.count / 1024, seamDiff))

        print("\nALL FILMIC ENGINE METAL GPU VERIFICATION CHECKS PASSED!")
    }

    private static func meanChannel(_ image: CGImage, channel: Int) -> Double {
        let w = image.width, h = image.height
        var buf = [UInt8](repeating: 0, count: w * h * 4)
        let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let ctx = CGContext(
            data: &buf, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
            space: cs, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        )!
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        var sum: Double = 0
        for i in stride(from: channel, to: buf.count, by: 4) { sum += Double(buf[i]) }
        return sum / Double(w * h)
    }

    private static func meanColumnBoundaryDiff(_ image: CGImage, boundaryX: Int) -> Double {
        let w = image.width, h = image.height
        var buf = [UInt8](repeating: 0, count: w * h * 4)
        let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let ctx = CGContext(
            data: &buf, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
            space: cs, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        )!
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        var sum: Double = 0
        for y in 0..<h {
            let l = (y * w + (boundaryX - 1)) * 4
            let r = (y * w + boundaryX) * 4
            for c in 0..<3 { sum += abs(Double(buf[l + c]) - Double(buf[r + c])) }
        }
        return sum / Double(h * 3)
    }
}
