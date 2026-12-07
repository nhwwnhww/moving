import CoreGraphics
import CoreImage
import ImageIO
import Metal
import RawCore
import UniformTypeIdentifiers
import XCTest
@testable import EditEngine

final class MetalZeroCopyTests: XCTestCase {

    // MARK: - Helpers

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("MetalZeroCopyTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: dir)
        }
        return dir
    }

    private func writePNG(
        to url: URL,
        width: Int,
        height: Int,
        draw: (CGContext, Int, Int) -> Void
    ) throws {
        let srgb = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let ctx = try XCTUnwrap(CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: srgb,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        draw(ctx, width, height)
        let cgImage = try XCTUnwrap(ctx.makeImage())
        let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(
            url as CFURL,
            UTType.png.identifier as CFString,
            1,
            nil
        ))
        CGImageDestinationAddImage(dest, cgImage, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
    }

    private func makeGrayMaskCGImage(width: Int, height: Int, fillTopHalfWhite: Bool) throws -> CGImage {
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
        ctx.setFillColor(gray: 0.0, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        if fillTopHalfWhite {
            // CGContext origin is bottom-left: top half is y in [height/2 ..< height]
            ctx.setFillColor(gray: 1.0, alpha: 1.0)
            ctx.fill(CGRect(x: 0, y: height / 2, width: width, height: height - height / 2))
        }
        return try XCTUnwrap(ctx.makeImage())
    }

    private func renderSRGBPixels(_ image: CIImage) throws -> (pixels: [UInt8], width: Int, height: Int) {
        let extent = image.extent.integral
        let w = Int(extent.width)
        let h = Int(extent.height)
        XCTAssertGreaterThan(w, 0)
        XCTAssertGreaterThan(h, 0)
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        let srgb = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        RenderContext.shared.ciContext.render(
            image,
            toBitmap: &pixels,
            rowBytes: w * 4,
            bounds: extent,
            format: .RGBA8,
            colorSpace: srgb
        )
        return (pixels, w, h)
    }

    /// Reads pixel where `yFromTop = 0` is the visual top row (matching `CIContext.render(toBitmap:)` row order).
    private func pixel(
        in pixels: [UInt8],
        width: Int,
        x: Int,
        yFromTop: Int
    ) -> (r: UInt8, g: UInt8, b: UInt8, a: UInt8) {
        let idx = (yFromTop * width + x) * 4
        return (pixels[idx], pixels[idx + 1], pixels[idx + 2], pixels[idx + 3])
    }

    // MARK: - 1. Shared RenderContext Configuration

    func testSharedRenderContextMetalAndColorSpaceConfiguration() {
        let ctx = RenderContext.shared
        XCTAssertNotNil(ctx.metalDevice, "Expected shared MTLDevice on macOS")
        XCTAssertNotNil(ctx.commandQueue, "Expected shared MTLCommandQueue on macOS")
        XCTAssertEqual(ctx.workingColorSpace.name, CGColorSpace.extendedLinearSRGB)
        XCTAssertEqual(ctx.displayColorSpace.name, CGColorSpace.displayP3)
        XCTAssertEqual(ctx.ciContext.workingFormat, .RGBAh)
    }

    // MARK: - 2. bakeToMTLTexture Orientation (No Y-Flip)

    func testBakeToMTLTexturePreservesUprightOrientationWithoutYFlip() throws {
        let srgb = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let width = 80
        let height = 80

        // CGContext origin is bottom-left:
        // Visual TOP half (y in 40..<80) = RED
        // Visual BOTTOM half (y in 0..<40) = BLUE
        let cgCtx = try XCTUnwrap(CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: srgb,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        cgCtx.setFillColor(red: 1.0, green: 0.0, blue: 0.0, alpha: 1.0)
        cgCtx.fill(CGRect(x: 0, y: height / 2, width: width, height: height / 2))
        cgCtx.setFillColor(red: 0.0, green: 0.0, blue: 1.0, alpha: 1.0)
        cgCtx.fill(CGRect(x: 0, y: 0, width: width, height: height / 2))

        let inputCG = try XCTUnwrap(cgCtx.makeImage())
        let inputCI = CIImage(cgImage: inputCG)

        // Sanity check input orientation before baking (row 20 = visual top RED, row 60 = visual bottom BLUE)
        let inputRendered = try renderSRGBPixels(inputCI)
        let inputTop = pixel(in: inputRendered.pixels, width: width, x: 40, yFromTop: 20)
        let inputBottom = pixel(in: inputRendered.pixels, width: width, x: 40, yFromTop: 60)
        XCTAssertGreaterThan(inputTop.r, 230)
        XCTAssertLessThan(inputTop.b, 20)
        XCTAssertGreaterThan(inputBottom.b, 230)
        XCTAssertLessThan(inputBottom.r, 20)

        // Bake into GPU MTLTexture and verify orientation matches 100% (no Y-flip)
        let baked = try XCTUnwrap(RenderContext.shared.bakeToMTLTexture(inputCI))
        XCTAssertEqual(baked.texture.pixelFormat, .rgba16Float)
        XCTAssertEqual(baked.texture.storageMode, .private)
        XCTAssertEqual(baked.texture.width, width)
        XCTAssertEqual(baked.texture.height, height)
        XCTAssertEqual(baked.image.extent, CGRect(x: 0, y: 0, width: width, height: height))

        let bakedRendered = try renderSRGBPixels(baked.image)
        let bakedTop = pixel(in: bakedRendered.pixels, width: width, x: 40, yFromTop: 20)
        let bakedBottom = pixel(in: bakedRendered.pixels, width: width, x: 40, yFromTop: 60)
        XCTAssertGreaterThan(bakedTop.r, 230, "Top half must remain RED after bakeToMTLTexture, got \(bakedTop)")
        XCTAssertLessThan(bakedTop.b, 20, "Top half must not flip to BLUE, got \(bakedTop)")
        XCTAssertGreaterThan(bakedBottom.b, 230, "Bottom half must remain BLUE after bakeToMTLTexture, got \(bakedBottom)")
        XCTAssertLessThan(bakedBottom.r, 20, "Bottom half must not flip to RED, got \(bakedBottom)")

        // Also verify via CGImage (top-down row 0 = visual top)
        let bakedCG = try XCTUnwrap(RenderContext.shared.makeCGImage(baked.image, colorSpace: srgb))
        var cgPixels = [UInt8](repeating: 0, count: width * height * 4)
        let readCtx = try XCTUnwrap(CGContext(
            data: &cgPixels,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: srgb,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        readCtx.draw(bakedCG, in: CGRect(x: 0, y: 0, width: width, height: height))
        // In CGContext memory buffer (top-down), row 10 is visual top, row 70 is visual bottom
        let cgTopIdx = (10 * width + 40) * 4
        let cgBottomIdx = (70 * width + 40) * 4
        XCTAssertGreaterThan(cgPixels[cgTopIdx], 230, "CGImage top row must be RED")
        XCTAssertLessThan(cgPixels[cgTopIdx + 2], 20, "CGImage top row must not be BLUE")
        XCTAssertGreaterThan(cgPixels[cgBottomIdx + 2], 230, "CGImage bottom row must be BLUE")
        XCTAssertLessThan(cgPixels[cgBottomIdx], 20, "CGImage bottom row must not be RED")
    }

    // MARK: - 3. Persistent GPU Base Texture (Zero Re-Decode on Sliders)

    func testZeroReDecodeAcrossWBExposureNRSharpeningAndToneSliders() throws {
        let dir = try makeTempDir()
        let url = dir.appendingPathComponent("sliders.png")
        try writePNG(to: url, width: 120, height: 80) { ctx, w, h in
            ctx.setFillColor(red: 0.45, green: 0.48, blue: 0.50, alpha: 1.0)
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        }

        let source = try RawImageSource(url: url)
        let pipeline = EditPipeline(source: source)

        // Prewarm preview base texture once
        try pipeline.prewarmBaseTexture(quality: .preview(maxPixelSize: 120))
        XCTAssertEqual(pipeline.baseTextureBakeCount, 1)

        // Drag through WB, Exposure, NR, Sharpening, Tone, HSL, Vignette — must NEVER re-bake!
        let sliderSteps: [(inout EditSettings) -> Void] = [
            { $0.temperature = 7800; $0.tint = 15 },
            { $0.temperature = 4200; $0.tint = -12 },
            { $0.exposure = 1.25 },
            { $0.exposure = -0.75 },
            { $0.luminanceNoiseReduction = 60 },
            { $0.colorNoiseReduction = 80 },
            { $0.sharpening = 120 },
            { $0.contrast = 35; $0.highlights = -40; $0.shadows = 45 },
            { $0.hsl[.red] = HSLAdjustment(hue: 10, saturation: 25, luminance: -5) },
            { $0.vignetteAmount = -35; $0.crop.quarterTurns = 1 },
        ]

        var settings = EditSettings.default
        for mutate in sliderSteps {
            mutate(&settings)
            let out = try pipeline.renderForDisplay(
                settings,
                quality: .preview(maxPixelSize: 120),
                interactive: true
            )
            XCTAssertGreaterThan(out.extent.width, 0)
            XCTAssertGreaterThan(out.extent.height, 0)
        }
        XCTAssertEqual(
            pipeline.baseTextureBakeCount,
            1,
            "Changing WB/Exposure/NR/Sharpening/Tone/HSL sliders must reuse persistent GPU base texture without re-decoding"
        )

        // Full resolution bakes into its own slot once, then evictFullResolutionCache only evicts full
        _ = try pipeline.render(settings, quality: .full)
        XCTAssertEqual(pipeline.baseTextureBakeCount, 2)

        pipeline.evictFullResolutionCache()
        _ = try pipeline.render(settings, quality: .preview(maxPixelSize: 120))
        XCTAssertEqual(pipeline.baseTextureBakeCount, 2, "Preview GPU texture must survive evictFullResolutionCache")

        pipeline.evictAllDecodedCaches()
        _ = try pipeline.render(settings, quality: .preview(maxPixelSize: 120))
        XCTAssertEqual(pipeline.baseTextureBakeCount, 3, "evictAllDecodedCaches should release preview GPU texture")
    }

    // MARK: - 4. Pure-GPU Rubylith CIImage Overlay & renderForDisplay Overlays

    func testRubylithCIImageOverlayAndRenderForDisplayOverlays() throws {
        let dir = try makeTempDir()
        let photoURL = dir.appendingPathComponent("overlay_test.png")

        // Left strip = pure black (shadow clip), middle = mid-gray, right strip = pure white (highlight clip)
        try writePNG(to: photoURL, width: 90, height: 60) { ctx, w, h in
            ctx.setFillColor(red: 0.0, green: 0.0, blue: 0.0, alpha: 1.0)
            ctx.fill(CGRect(x: 0, y: 0, width: 30, height: h))
            ctx.setFillColor(red: 0.5, green: 0.5, blue: 0.5, alpha: 1.0)
            ctx.fill(CGRect(x: 30, y: 0, width: 30, height: h))
            ctx.setFillColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1.0)
            ctx.fill(CGRect(x: 60, y: 0, width: 30, height: h))
        }

        let maskKey = "test_rubylith_top_half"
        let maskCG = try makeGrayMaskCGImage(width: 90, height: 60, fillTopHalfWhite: true)
        try MaskStore.saveMask(maskCG, forKey: maskKey, in: dir)

        let layer = MaskLayer(
            name: "Top Half",
            kind: .sky,
            maskCacheKey: maskKey,
            opacity: 100.0
        )

        let source = try RawImageSource(url: photoURL)
        let pipeline = EditPipeline(source: source)

        // 1. Direct CIImage Rubylith overlay on mid-gray region
        let baseCI = try pipeline.render(.default, quality: .full)
        let rubylithCI = MaskOverlayRenderer.applyRubylith(
            to: baseCI,
            mask: layer,
            crop: .none,
            baseDirectory: dir
        )
        let rubyRendered = try renderSRGBPixels(rubylithCI)
        // Mid-gray x=45: visual top half (yFromTop=15) must be visibly red-tinted, visual bottom half (yFromTop=45) stays neutral gray
        let rubyTop = pixel(in: rubyRendered.pixels, width: 90, x: 45, yFromTop: 15)
        let rubyBottom = pixel(in: rubyRendered.pixels, width: 90, x: 45, yFromTop: 45)
        XCTAssertGreaterThan(Int(rubyTop.r) - Int(rubyTop.g), 40, "Masked top half should have red Rubylith tint, got \(rubyTop)")
        XCTAssertLessThanOrEqual(abs(Int(rubyBottom.r) - Int(rubyBottom.g)), 3, "Unmasked bottom half should stay neutral gray, got \(rubyBottom)")

        // 2. renderForDisplay with both Rubylith + Highlight/Shadow clipping overlays
        let overlays = CanvasOverlayOptions(
            showHighlightClipping: true,
            showShadowClipping: true,
            rubylithMask: layer,
            maskBaseDirectory: dir
        )
        let displayCI = try pipeline.renderForDisplay(
            .default,
            quality: .full,
            includeCrop: true,
            overlays: overlays,
            interactive: false
        )
        let dispRendered = try renderSRGBPixels(displayCI)

        // Unmasked visual bottom-left black strip (x=15, yFromTop=45) -> blue shadow clipping warning
        let shadowPx = pixel(in: dispRendered.pixels, width: 90, x: 15, yFromTop: 45)
        XCTAssertGreaterThan(shadowPx.b, 180, "Crushed shadow should highlight blue, got \(shadowPx)")
        XCTAssertLessThan(shadowPx.r, 100, "Crushed shadow should not highlight red, got \(shadowPx)")

        // Unmasked visual bottom-right white strip (x=75, yFromTop=45) -> red highlight clipping warning
        let highlightPx = pixel(in: dispRendered.pixels, width: 90, x: 75, yFromTop: 45)
        XCTAssertGreaterThan(highlightPx.r, 220, "Clipped highlight should highlight red, got \(highlightPx)")
        XCTAssertGreaterThan(Int(highlightPx.r) - Int(highlightPx.b), 100, "Clipped highlight should be strongly red over blue, got \(highlightPx)")

        // Masked visual top-middle gray (x=45, yFromTop=15) -> Rubylith red tint
        let midTopPx = pixel(in: dispRendered.pixels, width: 90, x: 45, yFromTop: 15)
        XCTAssertGreaterThan(Int(midTopPx.r) - Int(midTopPx.b), 40, "Rubylith overlay should tint masked region, got \(midTopPx)")
    }

    // MARK: - 5. Zero-Copy CIRenderDestination -> .rgba16Float MTLTexture

    func testZeroCopyCIRenderDestinationToRGBA16FloatMetalTexture() throws {
        let ctx = RenderContext.shared
        let device = try XCTUnwrap(ctx.metalDevice)
        let queue = try XCTUnwrap(ctx.commandQueue)

        let dir = try makeTempDir()
        let url = dir.appendingPathComponent("zero_copy_dest.png")
        try writePNG(to: url, width: 64, height: 64) { cg, w, h in
            cg.setFillColor(red: 0.25, green: 0.70, blue: 0.90, alpha: 1.0)
            cg.fill(CGRect(x: 0, y: 0, width: w, height: h))
        }

        let source = try RawImageSource(url: url)
        let pipeline = EditPipeline(source: source)
        let displayCI = try pipeline.renderForDisplay(.default, quality: .full)

        let width = Int(displayCI.extent.width)
        let height = Int(displayCI.extent.height)
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float,
            width: width,
            height: height,
            mipmapped: false
        )
        desc.usage = [.shaderRead, .shaderWrite, .renderTarget]
        desc.storageMode = .shared
        let destTexture = try XCTUnwrap(device.makeTexture(descriptor: desc))
        let cmdBuf = try XCTUnwrap(queue.makeCommandBuffer())

        let destination = CIRenderDestination(
            width: width,
            height: height,
            pixelFormat: .rgba16Float,
            commandBuffer: cmdBuf,
            mtlTextureProvider: { destTexture }
        )
        destination.colorSpace = ctx.displayColorSpace
        destination.alphaMode = .premultiplied
        destination.isFlipped = true

        let task = try ctx.ciContext.startTask(
            toRender: displayCI,
            from: displayCI.extent,
            to: destination,
            at: .zero
        )
        cmdBuf.commit()
        let info = try task.waitUntilCompleted()
        cmdBuf.waitUntilCompleted()

        XCTAssertEqual(cmdBuf.status, .completed)
        XCTAssertGreaterThanOrEqual(info.kernelExecutionTime, 0)

        // Read back a single Float16 pixel from the shared destination texture to confirm valid GPU render
        var halfRGBA = [UInt16](repeating: 0, count: 4)
        destTexture.getBytes(
            &halfRGBA,
            bytesPerRow: width * 8,
            from: MTLRegionMake2D(width / 2, height / 2, 1, 1),
            mipmapLevel: 0
        )
        let r = Float(Float16(bitPattern: halfRGBA[0]))
        let g = Float(Float16(bitPattern: halfRGBA[1]))
        let b = Float(Float16(bitPattern: halfRGBA[2]))
        let a = Float(Float16(bitPattern: halfRGBA[3]))
        XCTAssertGreaterThan(b, g)
        XCTAssertGreaterThan(g, r)
        XCTAssertGreaterThan(r, 0.05)
        XCTAssertEqual(a, 1.0, accuracy: 0.02)
    }
}
