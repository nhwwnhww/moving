import CoreGraphics
import CoreImage
import EditEngine
import Foundation
import ImageIO
import RawCore
import UniformTypeIdentifiers
import XCTest

final class MaskingTests: XCTestCase {
    private func makeTempDirectory(name: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("RawLabMaskTests-\(name)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeSplitHalfMask(width: Int = 64, height: Int = 64) throws -> CGImage {
        let gray = CGColorSpaceCreateDeviceGray()
        let ctx = try XCTUnwrap(CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width,
            space: gray,
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ))
        // CoreImage & CGContext share bottom-left origin on raw pixel data; left half x < width/2 = white (1.0)
        ctx.setFillColor(gray: 1.0, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: width / 2, height: height))
        ctx.setFillColor(gray: 0.0, alpha: 1.0)
        ctx.fill(CGRect(x: width / 2, y: 0, width: width - width / 2, height: height))
        return try XCTUnwrap(ctx.makeImage())
    }

    private func makeSolidSRGBCGImage(
        width: Int = 64,
        height: Int = 64,
        r: CGFloat,
        g: CGFloat,
        b: CGFloat
    ) throws -> CGImage {
        let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let ctx = try XCTUnwrap(CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        ctx.setFillColor(red: r, green: g, blue: b, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return try XCTUnwrap(ctx.makeImage())
    }

    private func writePNG(_ image: CGImage, to url: URL) throws {
        let pngType = UTType.png.identifier as CFString
        let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, pngType, 1, nil))
        CGImageDestinationAddImage(dest, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
    }

    private func readPixelSRGB(_ cgImage: CGImage, x: Int, y: Int) throws -> (r: UInt8, g: UInt8, b: UInt8) {
        let w = cgImage.width
        let h = cgImage.height
        let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        let ctx = try XCTUnwrap(CGContext(
            data: &rgba,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w * 4,
            space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))
        let idx = (y * w + x) * 4
        return (rgba[idx], rgba[idx + 1], rgba[idx + 2])
    }

    func testEditSettingsBackwardCompatibleDecodingWithoutMasksKey() throws {
        // Legacy JSON missing "masks" key must still decode without throwing
        let legacyJSON = """
        {
          "version": 1,
          "exposure": 0.75,
          "contrast": 15
        }
        """.data(using: .utf8)!

        let decoded = try JSONDecoder().decode(EditSettings.self, from: legacyJSON)
        XCTAssertEqual(decoded.exposure, 0.75, accuracy: 1e-6)
        XCTAssertEqual(decoded.contrast, 15, accuracy: 1e-6)
        XCTAssertTrue(decoded.masks.isEmpty)

        var withMasks = EditSettings.default
        withMasks.masks = [
            MaskLayer(
                name: "Subject",
                kind: .subject,
                maskCacheKey: "abc_subject",
                isEnabled: true,
                isInverted: false,
                feather: 12,
                opacity: 85,
                adjustments: LocalAdjustments(exposure: 0.8, clarity: 25)
            )
        ]
        let encoded = try JSONEncoder().encode(withMasks)
        let roundTripped = try JSONDecoder().decode(EditSettings.self, from: encoded)
        XCTAssertEqual(roundTripped, withMasks)
    }

    func testMaskStoreGrayscaleSaveLoadKeyReuseAndDelete() throws {
        let workspace = try makeTempDirectory(name: "store")
        defer { try? FileManager.default.removeItem(at: workspace) }

        let id = UUID()
        let subjectKey = MaskStore.cacheKey(photoID: id, kind: .subject)
        let bgKey = MaskStore.cacheKey(photoID: id, kind: .background)
        XCTAssertEqual(subjectKey, bgKey)

        let mask = try makeSplitHalfMask(width: 40, height: 40)
        try MaskStore.saveMask(mask, forKey: subjectKey, in: workspace)

        XCTAssertTrue(MaskStore.maskExists(forKey: subjectKey, in: workspace))
        XCTAssertTrue(FileManager.default.fileExists(atPath: MaskStore.maskURL(forKey: subjectKey, in: workspace).path))

        let loaded = try XCTUnwrap(MaskStore.loadMaskCIImage(forKey: bgKey, in: workspace))
        XCTAssertEqual(loaded.extent.width, 40, accuracy: 0.5)
        XCTAssertEqual(loaded.extent.height, 40, accuracy: 0.5)

        MaskStore.deleteMasks(for: id, in: workspace)
        XCTAssertFalse(MaskStore.maskExists(forKey: subjectKey, in: workspace))
        XCTAssertNil(MaskStore.loadMaskCIImage(forKey: subjectKey, in: workspace))
    }

    func testEditPipelineLocalMaskExposureInvertAndDisable() throws {
        let workspace = try makeTempDirectory(name: "pipeline")
        let previousStorage = SidecarStore.storageDirectory
        SidecarStore.storageDirectory = workspace
        defer {
            SidecarStore.storageDirectory = previousStorage
            try? FileManager.default.removeItem(at: workspace)
        }

        let imgURL = workspace.appendingPathComponent("gray64.png")
        let baseCG = try makeSolidSRGBCGImage(width: 64, height: 64, r: 0.35, g: 0.35, b: 0.35)
        try writePNG(baseCG, to: imgURL)

        let id = UUID()
        let maskKey = MaskStore.cacheKey(photoID: id, kind: .subject)
        try MaskStore.saveMask(try makeSplitHalfMask(width: 64, height: 64), forKey: maskKey, in: workspace)

        let source = try RawImageSource(url: imgURL)
        let pipeline = EditPipeline(source: source)

        // 1. Left half masked -> +2.0 EV brightens left side only
        var settings = EditSettings.default
        settings.masks = [
            MaskLayer(
                name: "Left Half",
                kind: .subject,
                maskCacheKey: maskKey,
                isEnabled: true,
                isInverted: false,
                feather: 0,
                opacity: 100,
                adjustments: LocalAdjustments(exposure: 2.0)
            )
        ]

        let ci1 = try pipeline.render(settings, quality: .full)
        let cg1 = try XCTUnwrap(RenderContext.shared.makeCGImage(ci1))
        let left1 = try readPixelSRGB(cg1, x: 10, y: 32)
        let right1 = try readPixelSRGB(cg1, x: 54, y: 32)
        XCTAssertGreaterThan(Int(left1.r), Int(right1.r) + 50, "Masked left side should be brighter than unmasked right")

        // 2. Invert -> right side brightens instead
        settings.masks[0].isInverted = true
        let ci2 = try pipeline.render(settings, quality: .full)
        let cg2 = try XCTUnwrap(RenderContext.shared.makeCGImage(ci2))
        let left2 = try readPixelSRGB(cg2, x: 10, y: 32)
        let right2 = try readPixelSRGB(cg2, x: 54, y: 32)
        XCTAssertGreaterThan(Int(right2.r), Int(left2.r) + 50, "Inverted mask should brighten right side instead")

        // 3. Disable -> both halves equal
        settings.masks[0].isEnabled = false
        let ci3 = try pipeline.render(settings, quality: .full)
        let cg3 = try XCTUnwrap(RenderContext.shared.makeCGImage(ci3))
        let left3 = try readPixelSRGB(cg3, x: 10, y: 32)
        let right3 = try readPixelSRGB(cg3, x: 54, y: 32)
        XCTAssertEqual(Int(left3.r), Int(right3.r), accuracy: 3)
    }

    func testMaskOverlayRendererRubylithColorsMaskedRegionRed() throws {
        let workspace = try makeTempDirectory(name: "rubylith")
        defer { try? FileManager.default.removeItem(at: workspace) }

        let id = UUID()
        let key = MaskStore.cacheKey(photoID: id, kind: .subject)
        try MaskStore.saveMask(try makeSplitHalfMask(width: 64, height: 64), forKey: key, in: workspace)

        let base = try makeSolidSRGBCGImage(width: 64, height: 64, r: 0.5, g: 0.5, b: 0.5)
        let layer = MaskLayer(name: "Subject", kind: .subject, maskCacheKey: key)

        let overlaid = try XCTUnwrap(
            MaskOverlayRenderer.applyRubylith(
                to: base,
                mask: layer,
                crop: .none,
                baseDirectory: workspace
            )
        )
        let maskedPx = try readPixelSRGB(overlaid, x: 10, y: 32)
        let unmaskedPx = try readPixelSRGB(overlaid, x: 54, y: 32)

        XCTAssertGreaterThan(Int(maskedPx.r), Int(maskedPx.b) + 45)
        XCTAssertEqual(Int(unmaskedPx.r), Int(unmaskedPx.b), accuracy: 8)
    }

    func testSkyMaskThrowsMissingModelErrorWhenNoCoreMLModelPresent() async throws {
        let workspace = try makeTempDirectory(name: "sky-missing")
        defer { try? FileManager.default.removeItem(at: workspace) }

        let sample = try makeSolidSRGBCGImage(width: 128, height: 128, r: 0.4, g: 0.6, b: 0.9)
        do {
            _ = try await MaskGenerator.generateMask(
                kind: .sky,
                photoID: UUID(),
                guideImage: sample,
                baseDirectory: workspace
            )
            XCTFail("Expected MaskGenerationError.skyModelMissing")
        } catch let error as MaskGenerationError {
            if case .skyModelMissing(let dir) = error {
                XCTAssertTrue(dir.path.hasSuffix("/Models"))
            } else {
                XCTFail("Unexpected MaskGenerationError: \(error)")
            }
        }
    }

    private func makeSyntheticSubjectImage(width: Int = 512, height: Int = 512) throws -> CGImage {
        let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let ctx = try XCTUnwrap(CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        // Soft sky-blue studio backdrop
        ctx.setFillColor(red: 0.78, green: 0.85, blue: 0.92, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))

        // Distinct multi-tone foreground vase/bottle silhouette in center
        ctx.setFillColor(red: 0.16, green: 0.22, blue: 0.34, alpha: 1.0)
        ctx.fillEllipse(in: CGRect(x: 150, y: 90, width: 212, height: 280))
        ctx.setFillColor(red: 0.85, green: 0.42, blue: 0.22, alpha: 1.0)
        ctx.fillEllipse(in: CGRect(x: 196, y: 240, width: 120, height: 180))
        ctx.setFillColor(red: 0.96, green: 0.82, blue: 0.38, alpha: 1.0)
        ctx.fillEllipse(in: CGRect(x: 218, y: 280, width: 76, height: 90))
        return try XCTUnwrap(ctx.makeImage())
    }

    func testVisionSubjectAndBackgroundReuseOnSampleCR3AndSyntheticSubject() async throws {
        let workspace = try makeTempDirectory(name: "vision-subject")
        defer { try? FileManager.default.removeItem(at: workspace) }

        // 1. Verify Vision subject segmentation + CIGuidedFilter + Background cache reuse on a clear foreground subject
        let subjectCG = try makeSyntheticSubjectImage()
        let syntheticID = UUID()
        let subjectKey = try await MaskGenerator.generateMask(
            kind: .subject,
            photoID: syntheticID,
            guideImage: subjectCG,
            baseDirectory: workspace
        )
        let bgKey = try await MaskGenerator.generateMask(
            kind: .background,
            photoID: syntheticID,
            guideImage: subjectCG,
            baseDirectory: workspace
        )
        XCTAssertEqual(subjectKey, bgKey)
        XCTAssertTrue(MaskStore.maskExists(forKey: subjectKey, in: workspace))

        let loadedMask = try XCTUnwrap(MaskStore.loadMaskCIImage(forKey: subjectKey, in: workspace))
        XCTAssertEqual(loadedMask.extent.width, CGFloat(subjectCG.width), accuracy: 1.0)
        XCTAssertEqual(loadedMask.extent.height, CGFloat(subjectCG.height), accuracy: 1.0)

        // 2. Also exercise Vision against the sample CR3 (landscape scenes may legitimately return .noSubjectDetected)
        if let path = ProcessInfo.processInfo.environment["RAWLAB_SAMPLE_CR3"],
           FileManager.default.fileExists(atPath: path) {
            let source = try RawImageSource(url: URL(fileURLWithPath: path))
            let guide = try XCTUnwrap(source.embeddedPreview(maxPixelSize: 1200))
            do {
                let cr3Key = try await MaskGenerator.generateMask(
                    kind: .subject,
                    photoID: UUID(),
                    guideImage: guide,
                    baseDirectory: workspace
                )
                XCTAssertTrue(MaskStore.maskExists(forKey: cr3Key, in: workspace))
            } catch MaskGenerationError.noSubjectDetected {
                // Pure landscape CR3 without an isolated foreground instance
            }
        }
    }
}
