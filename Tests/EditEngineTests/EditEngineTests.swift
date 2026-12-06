import CoreGraphics
import CoreImage
import ImageIO
import RawCore
import UniformTypeIdentifiers
import XCTest
@testable import EditEngine

final class EditEngineTests: XCTestCase {

    // MARK: - Helpers

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("EditEngineTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: dir)
        }
        return dir
    }

    private func writeTestPNG(
        to url: URL,
        width: Int,
        height: Int,
        draw: (CGContext, Int, Int) -> Void
    ) throws {
        let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: srgb,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            XCTFail("Failed to create CGContext")
            return
        }
        draw(ctx, width, height)
        guard let cgImage = ctx.makeImage(),
              let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            XCTFail("Failed to create PNG destination")
            return
        }
        CGImageDestinationAddImage(dest, cgImage, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
    }

    private func writeTestJPEGWithEXIF(to url: URL, width: Int, height: Int) throws {
        let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: srgb,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            XCTFail("Failed to create CGContext")
            return
        }
        ctx.setFillColor(red: 0.3, green: 0.6, blue: 0.85, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.setFillColor(red: 0.9, green: 0.2, blue: 0.2, alpha: 1.0)
        ctx.fill(CGRect(x: 10, y: 10, width: width / 3, height: height / 3))

        guard let cgImage = ctx.makeImage(),
              let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
            XCTFail("Failed to create JPEG destination")
            return
        }
        let props: [CFString: Any] = [
            kCGImagePropertyTIFFDictionary: [
                kCGImagePropertyTIFFMake: "Canon",
                kCGImagePropertyTIFFModel: "Canon EOS R6",
            ],
            kCGImagePropertyExifDictionary: [
                kCGImagePropertyExifISOSpeedRatings: [400],
                kCGImagePropertyExifFNumber: 2.8,
            ],
        ]
        CGImageDestinationAddImage(dest, cgImage, props as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
    }

    private func renderSRGBPixels(_ image: CIImage) -> [UInt8] {
        let extent = image.extent.integral
        let w = Int(extent.width)
        let h = Int(extent.height)
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
        RenderContext.shared.ciContext.render(
            image,
            toBitmap: &pixels,
            rowBytes: w * 4,
            bounds: extent,
            format: .RGBA8,
            colorSpace: srgb
        )
        return pixels
    }

    private func pixelAt(_ pixels: [UInt8], width: Int, x: Int, yFromBottom: Int) -> (UInt8, UInt8, UInt8) {
        let idx = (yFromBottom * width + x) * 4
        return (pixels[idx], pixels[idx + 1], pixels[idx + 2])
    }

    // MARK: - SidecarDocument & SidecarStore

    func testSidecarDocumentCodableRoundTrip() throws {
        var doc = SidecarDocument()
        doc.rating = 4
        doc.flag = .pick
        doc.settings.temperature = 5600
        doc.settings.tint = -12
        doc.settings.exposure = 0.75
        doc.settings.contrast = 20
        doc.settings.highlights = -35
        doc.settings.shadows = 40
        doc.settings.whites = 15
        doc.settings.blacks = -10
        doc.settings.texture = 18
        doc.settings.clarity = 22
        doc.settings.dehaze = 12
        doc.settings.vibrance = 25
        doc.settings.saturation = -5
        doc.settings.toneCurve = ToneCurve(points: [
            CurvePoint(x: 0.0, y: 0.02),
            CurvePoint(x: 0.3, y: 0.26),
            CurvePoint(x: 0.75, y: 0.80),
            CurvePoint(x: 1.0, y: 0.98),
        ])
        doc.settings.hsl[.red] = HSLAdjustment(hue: 10, saturation: 20, luminance: -5)
        doc.settings.hsl[.blue] = HSLAdjustment(hue: -15, saturation: 30, luminance: -10)
        doc.settings.sharpening = 60
        doc.settings.luminanceNoiseReduction = 20
        doc.settings.colorNoiseReduction = 30
        doc.settings.lensCorrection = false
        doc.settings.vignetteAmount = -25
        doc.settings.grainAmount = 14
        doc.settings.crop = CropSettings(
            rect: CGRect(x: 0.1, y: 0.15, width: 0.8, height: 0.7),
            angle: 2.5,
            quarterTurns: 1,
            flipHorizontal: true,
            aspectRatio: .r3x2
        )

        let data = try JSONEncoder().encode(doc)
        let decoded = try JSONDecoder().decode(SidecarDocument.self, from: data)
        XCTAssertEqual(doc, decoded)
    }

    func testSidecarStoreSaveAndLoad() throws {
        let dir = try makeTempDir()
        let imageURL = dir.appendingPathComponent("IMG_0001.CR3")
        try Data().write(to: imageURL)

        var doc = SidecarDocument()
        doc.rating = 5
        doc.flag = .pick
        doc.settings.exposure = -0.5
        doc.settings.hsl[.orange] = HSLAdjustment(hue: 5, saturation: -10, luminance: 12)

        try SidecarStore.save(doc, for: imageURL)

        let expectedSidecar = SidecarStore.sidecarURL(for: imageURL)
        XCTAssertTrue(FileManager.default.fileExists(atPath: expectedSidecar.path))
        XCTAssertEqual(expectedSidecar.deletingLastPathComponent().standardizedFileURL, dir.standardizedFileURL)

        let loaded = SidecarStore.load(for: imageURL)
        XCTAssertEqual(loaded, doc)
    }

    func testSidecarStoreDedicatedWorkspaceDirectoryDoesNotPollutePhotoFolder() throws {
        let root = try makeTempDir()
        let tempWorkspace = root.appendingPathComponent("RawLabData", isDirectory: true)
        let tempPhotos = root.appendingPathComponent("Photos", isDirectory: true)
        let otherPhotos = root.appendingPathComponent("OtherPhotos", isDirectory: true)
        try FileManager.default.createDirectory(at: tempPhotos, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: otherPhotos, withIntermediateDirectories: true)

        let previousStorage = SidecarStore.storageDirectory
        SidecarStore.storageDirectory = tempWorkspace
        defer { SidecarStore.storageDirectory = previousStorage }

        try SidecarStore.prepareStorageDirectory(tempWorkspace)
        var isDir: ObjCBool = false
        XCTAssertTrue(FileManager.default.fileExists(atPath: SidecarStore.sidecarsDirectory(in: tempWorkspace).path, isDirectory: &isDir) && isDir.boolValue)
        XCTAssertTrue(FileManager.default.fileExists(atPath: SidecarStore.cacheDirectory(in: tempWorkspace).path, isDirectory: &isDir) && isDir.boolValue)

        let imageURL = tempPhotos.appendingPathComponent("IMG_0814.CR3")
        try Data().write(to: imageURL)

        let sameNameOtherURL = otherPhotos.appendingPathComponent("IMG_0814.CR3")
        try Data().write(to: sameNameOtherURL)

        var doc1 = SidecarDocument()
        doc1.rating = 5
        doc1.flag = .pick
        doc1.settings.exposure = 0.65
        doc1.settings.contrast = 22
        doc1.settings.hsl[.blue] = HSLAdjustment(hue: -5, saturation: 18, luminance: -8)

        var doc2 = SidecarDocument()
        doc2.rating = 2
        doc2.flag = .reject
        doc2.settings.exposure = -1.25

        try SidecarStore.save(doc1, for: imageURL)
        try SidecarStore.save(doc2, for: sameNameOtherURL)

        let sidecarURL1 = SidecarStore.sidecarURL(for: imageURL)
        let sidecarURL2 = SidecarStore.sidecarURL(for: sameNameOtherURL)
        let expectedSidecarsDir = SidecarStore.sidecarsDirectory(in: tempWorkspace).standardizedFileURL

        XCTAssertEqual(sidecarURL1.deletingLastPathComponent().standardizedFileURL, expectedSidecarsDir)
        XCTAssertEqual(sidecarURL2.deletingLastPathComponent().standardizedFileURL, expectedSidecarsDir)
        XCTAssertNotEqual(sidecarURL1, sidecarURL2)
        XCTAssertTrue(FileManager.default.fileExists(atPath: sidecarURL1.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: sidecarURL2.path))
        XCTAssertTrue(sidecarURL1.lastPathComponent.hasSuffix("_IMG_0814.CR3.rawlab.json"))

        // Verify imported photo folders contain zero .rawlab.json files
        let photoFolderContents = try FileManager.default.contentsOfDirectory(atPath: tempPhotos.path)
        XCTAssertFalse(photoFolderContents.contains { $0.hasSuffix(".rawlab.json") })
        let otherFolderContents = try FileManager.default.contentsOfDirectory(atPath: otherPhotos.path)
        XCTAssertFalse(otherFolderContents.contains { $0.hasSuffix(".rawlab.json") })

        XCTAssertEqual(SidecarStore.load(for: imageURL), doc1)
        XCTAssertEqual(SidecarStore.load(for: sameNameOtherURL), doc2)
    }

    // MARK: - Identity Render

    func testIdentityRenderMatchesPlainDecode() throws {
        let dir = try makeTempDir()
        let url = dir.appendingPathComponent("identity.png")
        try writeTestPNG(to: url, width: 64, height: 64) { ctx, w, h in
            for y in 0..<h {
                for x in 0..<w {
                    let r = CGFloat(x) / CGFloat(w - 1)
                    let g = CGFloat(y) / CGFloat(h - 1)
                    let b = 0.5
                    ctx.setFillColor(red: r, green: g, blue: b, alpha: 1.0)
                    ctx.fill(CGRect(x: x, y: y, width: 1, height: 1))
                }
            }
        }

        let source = try RawImageSource(url: url)
        let plain = try source.makeImage(options: RawDecodeOptions())
        let pipeline = EditPipeline(source: source)

        // All sliders at 0
        var zeroSettings = EditSettings()
        zeroSettings.sharpening = 0
        zeroSettings.colorNoiseReduction = 0
        let renderedZero = try pipeline.render(zeroSettings, quality: .full)

        XCTAssertEqual(renderedZero.extent.size, plain.extent.size)
        let plainPixels = renderSRGBPixels(plain)
        let zeroPixels = renderSRGBPixels(renderedZero)
        XCTAssertEqual(plainPixels.count, zeroPixels.count)
        for i in 0..<plainPixels.count {
            XCTAssertLessThanOrEqual(abs(Int(plainPixels[i]) - Int(zeroPixels[i])), 1)
        }

        // EditSettings.default on bitmap should also match plain decode
        let renderedDefault = try pipeline.render(.default, quality: .full)
        let defaultPixels = renderSRGBPixels(renderedDefault)
        for i in 0..<plainPixels.count {
            XCTAssertLessThanOrEqual(abs(Int(plainPixels[i]) - Int(defaultPixels[i])), 1)
        }
    }

    // MARK: - Histogram

    func testHistogramOnKnownImages() {
        let srgb = CGColorSpace(name: CGColorSpace.sRGB)!

        // Mid-gray image
        let grayImg = CIImage(color: CIColor(red: 0.5, green: 0.5, blue: 0.5, alpha: 1.0, colorSpace: srgb)!)
            .cropped(to: CGRect(x: 0, y: 0, width: 32, height: 32))
        let grayHist = HistogramCalculator.compute(grayImg)
        XCTAssertEqual(grayHist.red.count, 256)
        XCTAssertEqual(grayHist.luminance.count, 256)
        XCTAssertFalse(grayHist.shadowsClipped)
        XCTAssertFalse(grayHist.highlightsClipped)
        XCTAssertEqual(grayHist.luminance.max() ?? 0, 1.0, accuracy: 1e-4)
        let peakBin = grayHist.luminance.enumerated().max(by: { $0.element < $1.element })?.offset ?? -1
        XCTAssertTrue((124...131).contains(peakBin), "Expected mid-gray peak near 128, got \(peakBin)")

        // Pure black image
        let blackImg = CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 1.0, colorSpace: srgb)!)
            .cropped(to: CGRect(x: 0, y: 0, width: 32, height: 32))
        let blackHist = HistogramCalculator.compute(blackImg)
        XCTAssertTrue(blackHist.shadowsClipped)
        XCTAssertFalse(blackHist.highlightsClipped)
        XCTAssertEqual(blackHist.luminance[0], 1.0, accuracy: 1e-4)

        // Pure white image
        let whiteImg = CIImage(color: CIColor(red: 1, green: 1, blue: 1, alpha: 1.0, colorSpace: srgb)!)
            .cropped(to: CGRect(x: 0, y: 0, width: 32, height: 32))
        let whiteHist = HistogramCalculator.compute(whiteImg)
        XCTAssertFalse(whiteHist.shadowsClipped)
        XCTAssertTrue(whiteHist.highlightsClipped)
        XCTAssertEqual(whiteHist.luminance[255], 1.0, accuracy: 1e-4)

        // Pure saturated red should NOT trigger shadow or highlight clipping
        let redImg = CIImage(color: CIColor(red: 1, green: 0, blue: 0, alpha: 1.0, colorSpace: srgb)!)
            .cropped(to: CGRect(x: 0, y: 0, width: 32, height: 32))
        let redHist = HistogramCalculator.compute(redImg)
        XCTAssertEqual(redHist.red[255], 1.0, accuracy: 1e-4)
        XCTAssertEqual(redHist.green[0], 1.0, accuracy: 1e-4)
        XCTAssertFalse(redHist.shadowsClipped)
        XCTAssertFalse(redHist.highlightsClipped)
    }

    // MARK: - Lightroom Slider Feel & Tone Curve / HSL

    func testSliderDirectionsAndFeel() throws {
        let dir = try makeTempDir()
        let url = dir.appendingPathComponent("gray_and_color.png")
        try writeTestPNG(to: url, width: 64, height: 64) { ctx, w, h in
            // Left half: mid-gray, Right half: saturated red
            ctx.setFillColor(red: 0.5, green: 0.5, blue: 0.5, alpha: 1.0)
            ctx.fill(CGRect(x: 0, y: 0, width: w / 2, height: h))
            ctx.setFillColor(red: 0.85, green: 0.15, blue: 0.15, alpha: 1.0)
            ctx.fill(CGRect(x: w / 2, y: 0, width: w / 2, height: h))
        }

        let source = try RawImageSource(url: url)
        let pipeline = EditPipeline(source: source)

        // Exposure +1 vs -1
        var bright = EditSettings(); bright.exposure = 1.0
        var dark = EditSettings(); dark.exposure = -1.0
        let brightPx = pixelAt(renderSRGBPixels(try pipeline.render(bright, quality: .full)), width: 64, x: 10, yFromBottom: 32)
        let darkPx = pixelAt(renderSRGBPixels(try pipeline.render(dark, quality: .full)), width: 64, x: 10, yFromBottom: 32)
        XCTAssertGreaterThan(brightPx.0, 150)
        XCTAssertLessThan(darkPx.0, 105)

        // White Balance: warmer increases R > B on gray; cooler increases B > R on gray
        var warm = EditSettings(); warm.temperature = 9000
        var cool = EditSettings(); cool.temperature = 3500
        let warmPx = pixelAt(renderSRGBPixels(try pipeline.render(warm, quality: .full)), width: 64, x: 10, yFromBottom: 32)
        let coolPx = pixelAt(renderSRGBPixels(try pipeline.render(cool, quality: .full)), width: 64, x: 10, yFromBottom: 32)
        XCTAssertGreaterThan(warmPx.0, warmPx.2)
        XCTAssertGreaterThan(coolPx.2, coolPx.0)

        // Saturation -100 desaturates red completely
        var bw = EditSettings(); bw.saturation = -100
        let bwPx = pixelAt(renderSRGBPixels(try pipeline.render(bw, quality: .full)), width: 64, x: 48, yFromBottom: 32)
        XCTAssertLessThanOrEqual(abs(Int(bwPx.0) - Int(bwPx.1)), 2)
        XCTAssertLessThanOrEqual(abs(Int(bwPx.1) - Int(bwPx.2)), 2)

        // HSL: desaturate red band reduces red saturation while preserving gray
        var hslDesat = EditSettings()
        hslDesat.hsl[.red] = HSLAdjustment(hue: 0, saturation: -100, luminance: 0)
        let hslPixels = renderSRGBPixels(try pipeline.render(hslDesat, quality: .full))
        let hslGray = pixelAt(hslPixels, width: 64, x: 10, yFromBottom: 32)
        let hslRed = pixelAt(hslPixels, width: 64, x: 48, yFromBottom: 32)
        XCTAssertLessThanOrEqual(abs(Int(hslGray.0) - 127), 3)
        XCTAssertLessThan(Int(hslRed.0) - Int(hslRed.1), 15)

        // Vignette negative darkens corner relative to center
        var vig = EditSettings(); vig.vignetteAmount = -80
        let vigPixels = renderSRGBPixels(try pipeline.render(vig, quality: .full))
        let vigCorner = pixelAt(vigPixels, width: 64, x: 1, yFromBottom: 1)
        let vigCenter = pixelAt(vigPixels, width: 64, x: 20, yFromBottom: 32)
        XCTAssertLessThan(vigCorner.0, vigCenter.0)
    }

    func testMonotoneCubicToneCurve() {
        let curve = [
            CurvePoint(x: 0.0, y: 0.0),
            CurvePoint(x: 0.25, y: 0.25),
            CurvePoint(x: 0.5, y: 0.5),
            CurvePoint(x: 1.0, y: 0.5), // flat plateau from 0.5 to 1.0
        ]
        let xs = stride(from: 0.0, through: 1.0, by: 0.05).map { $0 }
        let ys = ToneCurveLUT.evaluateCurve(curve, at: xs)
        // Must remain monotonic non-decreasing and never overshoot 0.5
        for i in 1..<ys.count {
            XCTAssertGreaterThanOrEqual(ys[i], ys[i - 1] - 1e-6)
            XCTAssertLessThanOrEqual(ys[i], 0.5 + 1e-6)
        }
    }

    // MARK: - Crop & Geometry

    func testCropAndGeometryDimensionsAndCoordinates() throws {
        let dir = try makeTempDir()
        let url = dir.appendingPathComponent("quadrants.png")
        // 200x100 image with 4 distinct quadrants (CGContext origin is bottom-left!)
        // Visual top-left (y in 50..<100 in CGContext) = RED
        // Visual top-right = GREEN
        // Visual bottom-left (y in 0..<50 in CGContext) = BLUE
        // Visual bottom-right = YELLOW
        try writeTestPNG(to: url, width: 200, height: 100) { ctx, w, h in
            ctx.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
            ctx.fill(CGRect(x: 0, y: h / 2, width: w / 2, height: h / 2))
            ctx.setFillColor(red: 0, green: 1, blue: 0, alpha: 1)
            ctx.fill(CGRect(x: w / 2, y: h / 2, width: w / 2, height: h / 2))
            ctx.setFillColor(red: 0, green: 0, blue: 1, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: w / 2, height: h / 2))
            ctx.setFillColor(red: 1, green: 1, blue: 0, alpha: 1)
            ctx.fill(CGRect(x: w / 2, y: 0, width: w / 2, height: h / 2))
        }

        let source = try RawImageSource(url: url)
        let pipeline = EditPipeline(source: source)

        // Quarter turn 90° CW -> 100x200
        var rot1 = EditSettings()
        rot1.crop.quarterTurns = 1
        let rot1Img = try pipeline.render(rot1, quality: .full)
        XCTAssertEqual(rot1Img.extent.size, CGSize(width: 100, height: 200))

        // Quarter turn 180° -> 200x100
        var rot2 = EditSettings()
        rot2.crop.quarterTurns = 2
        let rot2Img = try pipeline.render(rot2, quality: .full)
        XCTAssertEqual(rot2Img.extent.size, CGSize(width: 200, height: 100))

        // Top-left normalized crop (0, 0, 0.5, 0.5) -> 100x50 RED
        var topLeftCrop = EditSettings()
        topLeftCrop.crop.rect = CGRect(x: 0.0, y: 0.0, width: 0.5, height: 0.5)
        let uncropped = try pipeline.renderUncropped(topLeftCrop, quality: .full)
        XCTAssertEqual(uncropped.extent.size, CGSize(width: 200, height: 100))

        let cropped = try pipeline.render(topLeftCrop, quality: .full)
        XCTAssertEqual(cropped.extent.size, CGSize(width: 100, height: 50))
        let croppedPx = pixelAt(renderSRGBPixels(cropped), width: 100, x: 50, yFromBottom: 25)
        XCTAssertGreaterThan(croppedPx.0, 230)
        XCTAssertLessThan(croppedPx.1, 25)
        XCTAssertLessThan(croppedPx.2, 25)

        // Straighten angle reduces dimensions slightly (inscribed rectangle)
        var straight = EditSettings()
        straight.crop.angle = 10
        let straightImg = try pipeline.render(straight, quality: .full)
        XCTAssertLessThan(straightImg.extent.width, 200)
        XCTAssertLessThan(straightImg.extent.height, 100)
        XCTAssertGreaterThan(straightImg.extent.width, 100)
        XCTAssertGreaterThan(straightImg.extent.height, 50)
    }

    // MARK: - Presets

    func testPresetLibrary() {
        XCTAssertTrue((6...8).contains(PresetLibrary.builtIn.count))

        var current = EditSettings()
        current.temperature = 5200
        current.tint = 8
        current.crop.rect = CGRect(x: 0.1, y: 0.1, width: 0.8, height: 0.8)
        current.crop.quarterTurns = 1

        let bw = PresetLibrary.builtIn.first { $0.id == "bw-classic" }
        XCTAssertNotNil(bw)
        let applied = PresetLibrary.apply(bw!, to: current)
        XCTAssertEqual(applied.temperature, 5200)
        XCTAssertEqual(applied.tint, 8)
        XCTAssertEqual(applied.crop, current.crop)
        XCTAssertEqual(applied.saturation, -100)
    }

    // MARK: - Exporter Round-Trip

    func testExportRoundTripAllFormats() async throws {
        let dir = try makeTempDir()
        let srcURL = dir.appendingPathComponent("input_photo.jpg")
        try writeTestJPEGWithEXIF(to: srcURL, width: 200, height: 100)

        let source = try RawImageSource(url: srcURL)
        var settings = EditSettings()
        settings.contrast = 15
        settings.vibrance = 20

        let exportDir = dir.appendingPathComponent("exports", isDirectory: true)

        for format in ExportFormat.allCases {
            var opts = ExportOptions()
            opts.format = format
            opts.quality = 0.9
            opts.colorSpace = (format == .tiff16) ? .displayP3 : .sRGB
            opts.longEdge = 120
            opts.includeMetadata = true
            opts.filenameSuffix = "_\(format.rawValue)"

            let exportedURL = try await Exporter.export(
                source: source,
                settings: settings,
                options: opts,
                toFolder: exportDir
            )
            XCTAssertTrue(FileManager.default.fileExists(atPath: exportedURL.path))

            guard let cgSource = CGImageSourceCreateWithURL(exportedURL as CFURL, nil),
                  let cgImage = CGImageSourceCreateImageAtIndex(cgSource, 0, nil) else {
                XCTFail("Failed to re-read exported \(format.rawValue)")
                continue
            }

            XCTAssertEqual(cgImage.width, 120)
            XCTAssertEqual(cgImage.height, 60)

            if format == .tiff16 {
                XCTAssertEqual(cgImage.bitsPerComponent, 16)
                XCTAssertEqual(cgImage.colorSpace?.name, CGColorSpace.displayP3)
            }

            let props = CGImageSourceCopyPropertiesAtIndex(cgSource, 0, nil) as? [CFString: Any]
            let tiff = props?[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
            XCTAssertEqual(tiff?[kCGImagePropertyTIFFMake] as? String, "Canon")
        }
    }

    func testPreviewScaleAndConcurrentRender() async throws {
        let dir = try makeTempDir()
        let url = dir.appendingPathComponent("wide.png")
        try writeTestPNG(to: url, width: 200, height: 100) { ctx, w, h in
            ctx.setFillColor(red: 0.4, green: 0.5, blue: 0.6, alpha: 1.0)
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        }

        let source = try RawImageSource(url: url)
        let pipeline = EditPipeline(source: source)

        let preview = try pipeline.render(.default, quality: .preview(maxPixelSize: 100))
        XCTAssertEqual(Int(preview.extent.width), 100)
        XCTAssertEqual(Int(preview.extent.height), 50)
        XCTAssertNotNil(RenderContext.shared.makeCGImage(preview))

        // Verify remaining controls & concurrent calls don't crash or race
        try await withThrowingTaskGroup(of: CGSize.self) { group in
            for idx in 0..<6 {
                group.addTask {
                    var s = EditSettings()
                    s.contrast = Double(idx * 5)
                    s.highlights = -20
                    s.shadows = 20
                    s.whites = 10
                    s.blacks = -10
                    s.texture = 15
                    s.clarity = 15
                    s.dehaze = 10
                    s.vibrance = 15
                    s.grainAmount = 20
                    let img = try pipeline.render(s, quality: .preview(maxPixelSize: 100))
                    _ = RenderContext.shared.makeCGImage(img)
                    return img.extent.size
                }
            }
            for try await size in group {
                XCTAssertEqual(size, CGSize(width: 100, height: 50))
            }
        }
    }
}
