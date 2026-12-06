import CoreGraphics
import CoreImage
import EditEngine
import Foundation
import RawCore
import XCTest

final class PreviewPipelineTests: XCTestCase {
    private func makeTempDirectory(name: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("RawLabPreviewTests-\(name)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeSolidCGImage(width: Int, height: Int) -> CGImage {
        let space = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
        let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        ctx.setFillColor(red: 0.4, green: 0.6, blue: 0.8, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return ctx.makeImage()!
    }

    // MARK: - PreviewPyramidStore Tests

    func testSettingsFingerprintDeterminismAndSensitivity() {
        let a = EditSettings.default
        let b = EditSettings.default
        var edited = EditSettings.default
        edited.exposure = 0.5

        let fpA = PreviewPyramidStore.settingsFingerprint(a, showBeforeAfter: false)
        let fpB = PreviewPyramidStore.settingsFingerprint(b, showBeforeAfter: false)
        let fpEdited = PreviewPyramidStore.settingsFingerprint(edited, showBeforeAfter: false)
        let fpBeforeAfter = PreviewPyramidStore.settingsFingerprint(a, showBeforeAfter: true)

        XCTAssertEqual(fpA.count, 16)
        XCTAssertEqual(fpA, fpB)
        XCTAssertNotEqual(fpA, fpEdited)
        XCTAssertNotEqual(fpA, fpBeforeAfter)
    }

    func testPreviewPyramidSaveLoadDownscalePruneAndDelete() throws {
        let workspace = try makeTempDirectory(name: "pyramid")
        defer { try? FileManager.default.removeItem(at: workspace) }

        let id = UUID()
        let fp1 = PreviewPyramidStore.settingsFingerprint(.default, showBeforeAfter: false)
        var s2 = EditSettings.default
        s2.contrast = 25
        let fp2 = PreviewPyramidStore.settingsFingerprint(s2, showBeforeAfter: false)

        // Standard level downscales > 2048px to long edge 2048px
        let largeImg = makeSolidCGImage(width: 3000, height: 2000)
        try PreviewPyramidStore.savePreview(largeImg, for: id, level: .standard, fingerprint: fp1, in: workspace)

        let loadedStd1 = PreviewPyramidStore.loadPreview(for: id, level: .standard, fingerprint: fp1, in: workspace)
        XCTAssertNotNil(loadedStd1)
        XCTAssertEqual(loadedStd1?.width, 2048)
        XCTAssertEqual(loadedStd1?.height, 1365)

        // Saving a newer fingerprint prunes the older file for that photo+level
        try PreviewPyramidStore.savePreview(largeImg, for: id, level: .standard, fingerprint: fp2, in: workspace)
        XCTAssertNil(PreviewPyramidStore.loadPreview(for: id, level: .standard, fingerprint: fp1, in: workspace))
        XCTAssertNotNil(PreviewPyramidStore.loadPreview(for: id, level: .standard, fingerprint: fp2, in: workspace))

        // Full level preserves exact 1:1 dimensions
        let fullImg = makeSolidCGImage(width: 2400, height: 1600)
        try PreviewPyramidStore.savePreview(fullImg, for: id, level: .full, fingerprint: fp2, in: workspace)
        let loadedFull = PreviewPyramidStore.loadPreview(for: id, level: .full, fingerprint: fp2, in: workspace)
        XCTAssertEqual(loadedFull?.width, 2400)
        XCTAssertEqual(loadedFull?.height, 1600)

        // Deleting photo previews removes all levels for that photoID
        PreviewPyramidStore.deletePreviews(for: id, in: workspace)
        XCTAssertNil(PreviewPyramidStore.loadPreview(for: id, level: .standard, fingerprint: fp2, in: workspace))
        XCTAssertNil(PreviewPyramidStore.loadPreview(for: id, level: .full, fingerprint: fp2, in: workspace))
    }

    // MARK: - LRUCache Tests

    func testLRUCacheEvictionOrderAndPromotion() {
        let lru = LRUCache<String, Int>(capacity: 3)
        XCTAssertTrue(lru.set("a", value: 1).isEmpty)
        XCTAssertTrue(lru.set("b", value: 2).isEmpty)
        XCTAssertTrue(lru.set("c", value: 3).isEmpty)
        XCTAssertEqual(lru.count, 3)

        // Access "a" to promote it to MRU; now LRU order from oldest is b, c, a
        XCTAssertEqual(lru.get("a"), 1)

        // Inserting "d" must evict "b"
        let evicted = lru.set("d", value: 4)
        XCTAssertEqual(evicted.count, 1)
        XCTAssertEqual(evicted.first?.0, "b")
        XCTAssertEqual(evicted.first?.1, 2)
        XCTAssertNil(lru.get("b"))
        XCTAssertEqual(lru.get("a"), 1)
        XCTAssertEqual(lru.get("c"), 3)
        XCTAssertEqual(lru.get("d"), 4)

        XCTAssertEqual(lru.remove("c"), 3)
        XCTAssertEqual(lru.count, 2)

        let cleared = lru.removeAll()
        XCTAssertEqual(cleared.count, 2)
        XCTAssertEqual(lru.count, 0)
    }

    // MARK: - ViewportCropMath Tests

    func testViewportCropReturnsNilAtFitZoomOrLargeCoverage() {
        let extent = CGRect(x: 0, y: 0, width: 4000, height: 6000)
        let canvas = CGSize(width: 1000, height: 800)
        let fitted = CGSize(width: 500, height: 750)

        XCTAssertNil(
            ViewportCropMath.computeVisibleTile(
                imageExtent: extent,
                fittedSize: fitted,
                canvasSize: canvas,
                zoomScale: 1.0,
                panOffset: .zero
            )
        )

        // Slight zoom 1.1x still covers >= 85% of the image area with overscan -> full frame preferred
        XCTAssertNil(
            ViewportCropMath.computeVisibleTile(
                imageExtent: extent,
                fittedSize: fitted,
                canvasSize: canvas,
                zoomScale: 1.1,
                panOffset: .zero
            )
        )
    }

    func testViewportCropCenteredAndTopLeftPanCoordinateMapping() {
        let extent = CGRect(x: 0, y: 0, width: 4000, height: 6000)
        let canvas = CGSize(width: 800, height: 1200)
        let fitted = CGSize(width: 800, height: 1200)

        // 2x centered zoom -> visible area is ~50% width x 50% height around center
        let centered = ViewportCropMath.computeVisibleTile(
            imageExtent: extent,
            fittedSize: fitted,
            canvasSize: canvas,
            zoomScale: 2.0,
            panOffset: .zero,
            overscanFraction: 0.0
        )
        XCTAssertNotNil(centered)
        if let centered {
            XCTAssertEqual(centered.pixelRect.minX, 1000, accuracy: 2)
            XCTAssertEqual(centered.pixelRect.width, 2000, accuracy: 2)
            XCTAssertEqual(centered.pixelRect.minY, 1500, accuracy: 2)
            XCTAssertEqual(centered.pixelRect.height, 3000, accuracy: 2)
            XCTAssertEqual(centered.normalizedRect.midX, 0.5, accuracy: 0.01)
            XCTAssertEqual(centered.normalizedRect.midY, 0.5, accuracy: 0.01)
        }

        // Pan to top-left corner at 3x zoom:
        // Positive panOffset moves image down/right, exposing the TOP-LEFT of the image!
        let topLeft = ViewportCropMath.computeVisibleTile(
            imageExtent: extent,
            fittedSize: fitted,
            canvasSize: canvas,
            zoomScale: 3.0,
            panOffset: CGSize(width: 800, height: 1200),
            overscanFraction: 0.0
        )
        XCTAssertNotNil(topLeft)
        if let topLeft {
            // Top-left in SwiftUI normalized space: minX == 0, minY == 0
            XCTAssertEqual(topLeft.normalizedRect.minX, 0.0, accuracy: 0.001)
            XCTAssertEqual(topLeft.normalizedRect.minY, 0.0, accuracy: 0.001)
            // Top-left in CoreImage bottom-left pixel space: minX == 0, maxY == 6000
            XCTAssertEqual(topLeft.pixelRect.minX, 0.0, accuracy: 1)
            XCTAssertEqual(topLeft.pixelRect.maxY, 6000.0, accuracy: 1)
            XCTAssertEqual(topLeft.pixelRect.width, 4000.0 / 3.0, accuracy: 2)
            XCTAssertEqual(topLeft.pixelRect.height, 2000.0, accuracy: 2)
        }
    }

    func testRenderContextPartialCropMatchesTileDimensions() {
        let full = CIImage(color: CIColor(red: 0.3, green: 0.5, blue: 0.7))
            .cropped(to: CGRect(x: 0, y: 0, width: 1000, height: 1500))
        let cropRect = CGRect(x: 120, y: 300, width: 420, height: 610)
        let cgTile = RenderContext.shared.makeCGImage(full, from: cropRect)
        XCTAssertNotNil(cgTile)
        XCTAssertEqual(cgTile?.width, 420)
        XCTAssertEqual(cgTile?.height, 610)
    }

    func testCacheEvictionAndTileRenderOnSampleCR3IfPresent() throws {
        guard let path = ProcessInfo.processInfo.environment["RAWLAB_SAMPLE_CR3"],
              FileManager.default.fileExists(atPath: path) else {
            return
        }

        let source = try RawImageSource(url: URL(fileURLWithPath: path))
        XCTAssertFalse(source.hasCachedFullLibRaw)
        XCTAssertFalse(source.hasCachedHalfLibRaw)

        try source.prewarmLibRaw(halfSize: true)
        XCTAssertTrue(source.hasCachedHalfLibRaw)
        XCTAssertFalse(source.hasCachedFullLibRaw)

        let pipeline = EditPipeline(source: source)
        let fullCI = try pipeline.render(.default, quality: .full)
        XCTAssertTrue(source.hasCachedFullLibRaw)

        if let spec = ViewportCropMath.computeVisibleTile(
            imageExtent: fullCI.extent,
            fittedSize: CGSize(width: 600, height: 900),
            canvasSize: CGSize(width: 1200, height: 900),
            zoomScale: 2.5,
            panOffset: .zero
        ) {
            let tileStart = CFAbsoluteTimeGetCurrent()
            let tileCG = RenderContext.shared.makeCGImage(fullCI, from: spec.pixelRect)
            let tileElapsed = CFAbsoluteTimeGetCurrent() - tileStart
            XCTAssertNotNil(tileCG)
            XCTAssertEqual(tileCG?.width, Int(spec.pixelRect.width.rounded()))
            XCTAssertEqual(tileCG?.height, Int(spec.pixelRect.height.rounded()))
            print("CR3 2.5x viewport tile render took \(String(format: "%.3f", tileElapsed))s (\(tileCG?.width ?? 0)x\(tileCG?.height ?? 0))")
        }

        pipeline.evictFullResolutionCache()
        XCTAssertFalse(source.hasCachedFullLibRaw)
        XCTAssertTrue(source.hasCachedHalfLibRaw)

        pipeline.evictAllDecodedCaches()
        XCTAssertFalse(source.hasCachedHalfLibRaw)
    }

    // MARK: - Navigator Math & Clipping Overlay Tests

    func testNavigatorVisibleRectAndPanOffsetRoundTrip() {
        let fitted = CGSize(width: 600, height: 900)
        let canvas = CGSize(width: 600, height: 900)

        XCTAssertNil(
            ViewportCropMath.visibleNormalizedRect(
                fittedSize: fitted,
                canvasSize: canvas,
                zoomScale: 1.0,
                panOffset: .zero
            )
        )

        let targetCenter = CGPoint(x: 0.25, y: 0.75)
        let zoom: CGFloat = 3.0
        let pan = ViewportCropMath.panOffset(
            forNormalizedCenter: targetCenter,
            fittedSize: fitted,
            zoomScale: zoom
        )
        let vr = ViewportCropMath.visibleNormalizedRect(
            fittedSize: fitted,
            canvasSize: canvas,
            zoomScale: zoom,
            panOffset: pan
        )
        XCTAssertNotNil(vr)
        if let vr {
            XCTAssertEqual(vr.midX, targetCenter.x, accuracy: 0.01)
            XCTAssertEqual(vr.midY, targetCenter.y, accuracy: 0.01)
            XCTAssertEqual(vr.width, 1.0 / zoom, accuracy: 0.01)
            XCTAssertEqual(vr.height, 1.0 / zoom, accuracy: 0.01)
        }
    }

    func testClippingOverlayRendererColorsHighlightsRedAndShadowsBlue() throws {
        // 30x10 horizontal strip: [0..10) pure black, [10..20) mid-gray, [20..30) pure white
        let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let ctx = try XCTUnwrap(CGContext(
            data: nil,
            width: 30,
            height: 10,
            bitsPerComponent: 8,
            bytesPerRow: 30 * 4,
            space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        ctx.setFillColor(red: 0.0, green: 0.0, blue: 0.0, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: 10, height: 10))
        ctx.setFillColor(red: 0.5, green: 0.5, blue: 0.5, alpha: 1.0)
        ctx.fill(CGRect(x: 10, y: 0, width: 10, height: 10))
        ctx.setFillColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1.0)
        ctx.fill(CGRect(x: 20, y: 0, width: 10, height: 10))
        let strip = try XCTUnwrap(ctx.makeImage())

        let overlaid = try XCTUnwrap(
            ClippingOverlayRenderer.apply(
                to: strip,
                showHighlights: true,
                showShadows: true
            )
        )
        XCTAssertEqual(overlaid.width, 30)
        XCTAssertEqual(overlaid.height, 10)

        var rgba = [UInt8](repeating: 0, count: 30 * 10 * 4)
        let readCtx = try XCTUnwrap(CGContext(
            data: &rgba,
            width: 30,
            height: 10,
            bitsPerComponent: 8,
            bytesPerRow: 30 * 4,
            space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        readCtx.draw(overlaid, in: CGRect(x: 0, y: 0, width: 30, height: 10))

        func pixel(atX x: Int, y: Int) -> (r: UInt8, g: UInt8, b: UInt8) {
            let idx = (y * 30 + x) * 4
            return (rgba[idx], rgba[idx + 1], rgba[idx + 2])
        }

        let shadowPx = pixel(atX: 5, y: 5)
        let midPx = pixel(atX: 15, y: 5)
        let highlightPx = pixel(atX: 25, y: 5)

        XCTAssertGreaterThan(Int(shadowPx.b), Int(shadowPx.r) + 120)
        XCTAssertEqual(Int(midPx.r), Int(midPx.g), accuracy: 8)
        XCTAssertEqual(Int(midPx.g), Int(midPx.b), accuracy: 8)
        XCTAssertGreaterThan(Int(highlightPx.r), Int(highlightPx.b) + 120)
    }
}
