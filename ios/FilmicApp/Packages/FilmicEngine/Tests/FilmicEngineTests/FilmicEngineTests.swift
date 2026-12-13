import CoreGraphics
import Foundation
import Metal
import XCTest
@testable import FilmicEngine

final class FilmicEngineTests: XCTestCase {

    private func resourcesURL() throws -> URL {
        // Locate ios/FilmicApp/Resources relative to this test source file
        let thisFile = URL(fileURLWithPath: #filePath)
        // .../ios/FilmicApp/Packages/FilmicEngine/Tests/FilmicEngineTests/FilmicEngineTests.swift
        let filmicAppDir = thisFile
            .deletingLastPathComponent() // FilmicEngineTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // FilmicEngine
            .deletingLastPathComponent() // Packages
            .deletingLastPathComponent() // FilmicApp
        let res = filmicAppDir.appendingPathComponent("Resources", isDirectory: true)
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: res.appendingPathComponent("recipes.json").path),
            "Expected recipes.json at \(res.path)"
        )
        return res
    }

    func testManifestAndAll18CubeLUTsLoadOnMetal() throws {
        let res = try resourcesURL()
        let manifest = try RecipeManifest.load(from: res.appendingPathComponent("recipes.json"))
        XCTAssertEqual(manifest.recipes.count, 20, "All 20 curated film + CCD recipes should be present")
        XCTAssertEqual(manifest.lutSize, 33)
        XCTAssertEqual(manifest.lutInputSpace, "ACEScct")

        let engine = try FilmicMetalEngine()
        let lutsDir = res.appendingPathComponent("LUTs", isDirectory: true)

        for recipe in manifest.recipes {
            let lutURL = lutsDir.appendingPathComponent(recipe.lutFile)
            XCTAssertTrue(FileManager.default.fileExists(atPath: lutURL.path), "Missing LUT \(recipe.lutFile)")
            let tex = try engine.lutLoader.loadTexture(from: lutURL)
            XCTAssertEqual(tex.textureType, .type3D)
            XCTAssertEqual(tex.width, 33)
            XCTAssertEqual(tex.height, 33)
            XCTAssertEqual(tex.depth, 33)
        }
    }

    func testExifEV100AndFacePriorityMeteringLogic() {
        // Dark-background sunlit portrait: p50 is very low (0.015), but EXIF EV100 = 11.5 -> MUST NOT be night!
        let w = 100
        let h = 100
        var luma = [Float](repeating: 0.015, count: w * h)
        // Place a backlit face in the center with low linear luminance (0.04)
        for y in 30..<70 {
            for x in 35..<65 {
                luma[y * w + x] = 0.04
            }
        }
        // Bright sunlit sky patch at top
        for y in 10..<22 {
            for x in 10..<90 {
                luma[y * w + x] = 0.90
            }
        }

        let face = DetectedFace(rect: CGRect(x: 0.35, y: 0.30, width: 0.30, height: 0.40), confidence: 0.95)

        let statsSunlitOff = MeteringEngine.computeMetering(
            luminanceY: luma, width: w, height: h, exifEV100: 11.5, faces: [face], facePriority: false
        )
        XCTAssertEqual(statsSunlitOff.sceneKey, .normal, "High EV100 portrait with dark bg must not classify as night")

        let statsSunlitOn = MeteringEngine.computeMetering(
            luminanceY: luma, width: w, height: h, exifEV100: 11.5, faces: [face], facePriority: true
        )
        XCTAssertEqual(statsSunlitOn.faceCount, 1)
        XCTAssertGreaterThan(statsSunlitOn.faceShadowExtraEV, 0.05, "Backlit face should trigger shadow rescue")
        XCTAssertGreaterThanOrEqual(statsSunlitOn.appliedEV, statsSunlitOff.appliedEV)

        // Genuine night scene (EV100 = 3.0)
        let statsNight = MeteringEngine.computeMetering(
            luminanceY: luma, width: w, height: h, exifEV100: 3.0, faces: [], facePriority: false
        )
        XCTAssertEqual(statsNight.sceneKey, .night)
    }

    func testEndToEndMetalRenderAcrossStocksAndGlowModes() throws {
        let res = try resourcesURL()
        let pipeline = try FilmicPipeline(resourcesDirectory: res)
        let sampleURL = res.appendingPathComponent("SamplePhoto/sample_scene.jpg")
        let session = try pipeline.prepareSession(from: sampleURL, proxyMaxEdge: 800)

        guard let portra = pipeline.recipes.first(where: { $0.id == "portra_400" }),
              let cinestill = pipeline.recipes.first(where: { $0.id == "cinestill_800t" }),
              let hp5 = pipeline.recipes.first(where: { $0.id == "ilford_hp5" }) else {
            XCTFail("Missing core recipes")
            return
        }

        // Render Portra 400 Subtle
        let portraRes = try pipeline.renderPreview(
            session: session,
            recipe: portra,
            options: RenderOptions(opticalGlow: .subtle, facePriorityMetering: true)
        )
        XCTAssertEqual(portraRes.gradedImage.width, portraRes.baselineImage!.width)
        XCTAssertEqual(portraRes.gradedImage.height, portraRes.baselineImage.height)

        // Render CineStill 800T Crisp vs Dreamy: Dreamy should have brighter red glow around highlights
        let cineCrisp = try pipeline.renderPreview(
            session: session,
            recipe: cinestill,
            options: RenderOptions(opticalGlow: .crisp, facePriorityMetering: false)
        )
        let cineDreamy = try pipeline.renderPreview(
            session: session,
            recipe: cinestill,
            options: RenderOptions(opticalGlow: .dreamy, facePriorityMetering: false)
        )
        let crispMeanR = meanChannel(cineCrisp.gradedImage, channel: 0)
        let dreamyMeanR = meanChannel(cineDreamy.gradedImage, channel: 0)
        XCTAssertGreaterThan(dreamyMeanR, crispMeanR, "Dreamy CineStill 800T should add stronger warm halation/bloom than Crisp")

        // Render Ilford HP5+ B&W: should be nearly achromatic (tiny warm silver-gelatin paper tint only)
        let bwRes = try pipeline.renderPreview(
            session: session,
            recipe: hp5,
            options: RenderOptions(opticalGlow: .subtle, facePriorityMetering: false)
        )
        let bwR = meanChannel(bwRes.gradedImage, channel: 0)
        let bwG = meanChannel(bwRes.gradedImage, channel: 1)
        let bwB = meanChannel(bwRes.gradedImage, channel: 2)
        XCTAssertLessThan(abs(bwR - bwG), 4.0)
        XCTAssertLessThan(abs(bwG - bwB), 5.0)
    }

    func testTiledFullResolutionExportProducesSeamlessValidJPEG() throws {
        let res = try resourcesURL()
        let manifest = try RecipeManifest.load(from: res.appendingPathComponent("recipes.json"))
        // Use small tileSize (256) on the 1200x1600 sample image to force a 5x7 = 35-tile export!
        let pipeline = try FilmicPipeline(
            recipes: manifest.recipes,
            lutsDirectory: res.appendingPathComponent("LUTs", isDirectory: true),
            exportTileSize: 256
        )
        let sampleURL = res.appendingPathComponent("SamplePhoto/sample_scene.jpg")
        let session = try pipeline.prepareSession(from: sampleURL, proxyMaxEdge: 800)
        let recipe = try XCTUnwrap(pipeline.recipes.first(where: { $0.id == "portra_400" }))

        var lastProgress = 0.0
        let jpegData = try pipeline.exportFullResolution(
            session: session,
            recipe: recipe,
            options: RenderOptions(opticalGlow: .subtle, facePriorityMetering: true),
            utType: .jpeg,
            quality: 0.92,
            progress: { p in
                lastProgress = p
            }
        )
        XCTAssertEqual(lastProgress, 1.0, accuracy: 0.001)
        XCTAssertGreaterThan(jpegData.count, 50_000, "Exported full-res JPEG should be non-trivial")

        // Decode exported JPEG and verify exact original dimensions (1200 x 1600)
        guard let src = CGImageSourceCreateWithData(jpegData as CFData, nil),
              let decoded = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
            XCTFail("Exported JPEG could not be decoded")
            return
        }
        XCTAssertEqual(decoded.width, Int(session.source.fullSize.width))
        XCTAssertEqual(decoded.height, Int(session.source.fullSize.height))

        // Check no sharp seam across tile boundary at x = 255 vs x = 256
        let seamDiff = meanColumnBoundaryDiff(decoded, boundaryX: 256)
        XCTAssertLessThan(seamDiff, 6.0, "Tile boundary at x=256 should be seamless (diff=\(seamDiff))")
    }

    // MARK: - Helpers

    private func meanChannel(_ image: CGImage, channel: Int) -> Double {
        let w = image.width
        let h = image.height
        var buf = [UInt8](repeating: 0, count: w * h * 4)
        let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &buf,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { return 0 }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        var sum: Double = 0
        for i in stride(from: channel, to: buf.count, by: 4) {
            sum += Double(buf[i])
        }
        return sum / Double(w * h)
    }

    private func meanColumnBoundaryDiff(_ image: CGImage, boundaryX: Int) -> Double {
        let w = image.width
        let h = image.height
        var buf = [UInt8](repeating: 0, count: w * h * 4)
        let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &buf,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { return 999 }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        var sum: Double = 0
        for y in 0..<h {
            let leftIdx = (y * w + (boundaryX - 1)) * 4
            let rightIdx = (y * w + boundaryX) * 4
            for c in 0..<3 {
                sum += abs(Double(buf[leftIdx + c]) - Double(buf[rightIdx + c]))
            }
        }
        return sum / Double(h * 3)
    }
}
