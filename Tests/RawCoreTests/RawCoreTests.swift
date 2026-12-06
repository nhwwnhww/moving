import XCTest
import CoreImage
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
@testable import RawCore

final class RawCoreTests: XCTestCase {

    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("RawCoreTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    // MARK: - SupportedFormats & Errors

    func testSupportedFormatsAndErrors() throws {
        XCTAssertTrue(SupportedFormats.rawExtensions.contains("cr3"))
        XCTAssertTrue(SupportedFormats.rawExtensions.contains("cr2"))
        XCTAssertTrue(SupportedFormats.rawExtensions.contains("dng"))
        XCTAssertTrue(SupportedFormats.isSupported(URL(fileURLWithPath: "/tmp/IMG_0001.CR3")))
        XCTAssertTrue(SupportedFormats.isSupported(URL(fileURLWithPath: "/tmp/photo.tiff")))
        XCTAssertFalse(SupportedFormats.isSupported(URL(fileURLWithPath: "/tmp/notes.txt")))

        XCTAssertThrowsError(try RawImageSource(url: tempDir.appendingPathComponent("missing.jpg"))) { error in
            XCTAssertEqual(error as? RawDecodeError, .fileNotFound)
        }

        let txtURL = tempDir.appendingPathComponent("test.txt")
        try Data("hello".utf8).write(to: txtURL)
        XCTAssertThrowsError(try RawImageSource(url: txtURL)) { error in
            XCTAssertEqual(error as? RawDecodeError, .unsupportedFormat("txt"))
        }
    }

    func testPrintCanonR6SupportedCameraModels() {
        let models = CIRAWFilter.supportedCameraModels
        let canonR6 = models.filter {
            let lower = $0.lowercased()
            return lower.contains("canon") && lower.contains("r6")
        }
        print("CIRAWFilter.supportedCameraModels count = \(models.count)")
        print("CIRAWFilter.supportedCameraModels prefix(5) = \(Array(models.prefix(5)))")
        print("Canon R6* supported models: \(canonR6)")
        XCTAssertFalse(models.isEmpty, "Expected CIRAWFilter.supportedCameraModels to be non-empty on macOS")
        XCTAssertFalse(canonR6.isEmpty, "Expected Canon R6* in CIRAWFilter.supportedCameraModels")
        for r6Model in canonR6 {
            XCTAssertTrue(SupportedFormats.nativeRAWSupported(cameraModel: r6Model))
        }
        XCTAssertTrue(SupportedFormats.nativeRAWSupported(cameraModel: "Canon EOS R6m2"))
        XCTAssertFalse(SupportedFormats.nativeRAWSupported(cameraModel: ""))
    }

    // MARK: - Bitmap & Metadata Tests

    func testJPEGMetadataAndBitmapDecode() async throws {
        let jpegURL = tempDir.appendingPathComponent("sample_oriented.jpg")
        // Write 120x80 image with EXIF orientation = 6 (90° CW -> upright 80x120)
        try writeTestImage(
            to: jpegURL,
            utType: UTType.jpeg.identifier as CFString,
            width: 120,
            height: 80,
            bitsPerComponent: 8,
            orientation: 6,
            includeEXIF: true
        )

        let source = try RawImageSource(url: jpegURL)
        XCTAssertEqual(source.mode, .bitmap)
        XCTAssertEqual(source.orientation, .right)
        XCTAssertNil(source.nativeDecodeFailureReason)
        XCTAssertNil(source.asShotTemperature)
        XCTAssertNil(source.asShotTint)

        // Upright dimensions after orientation 6
        XCTAssertEqual(source.metadata.pixelWidth, 80)
        XCTAssertEqual(source.metadata.pixelHeight, 120)
        XCTAssertEqual(source.nativeSize, CGSize(width: 80, height: 120))

        XCTAssertEqual(source.metadata.cameraMake, "Canon")
        XCTAssertEqual(source.metadata.cameraModel, "Canon EOS R6m2")
        XCTAssertEqual(source.metadata.lensModel, "RF24-105mm F4 L IS USM")
        XCTAssertEqual(source.metadata.iso, 400)
        XCTAssertEqual(source.metadata.exposureTime ?? 0, 0.004, accuracy: 0.0001)
        XCTAssertEqual(source.metadata.shutterSpeedDescription, "1/250")
        XCTAssertEqual(source.metadata.fNumber ?? 0, 4.0, accuracy: 0.01)
        XCTAssertEqual(source.metadata.focalLength ?? 0, 50.0, accuracy: 0.01)
        XCTAssertNotNil(source.metadata.captureDate)

        var options = RawDecodeOptions()
        let fullImage = try source.makeImage(options: options)
        XCTAssertEqual(fullImage.extent.origin, .zero)
        XCTAssertEqual(fullImage.extent.width, 80, accuracy: 1.0)
        XCTAssertEqual(fullImage.extent.height, 120, accuracy: 1.0)

        let fullPreview = source.embeddedPreview(maxPixelSize: nil)
        XCTAssertEqual(fullPreview?.width, 80)
        XCTAssertEqual(fullPreview?.height, 120)

        options.scaleFactor = 0.5
        options.exposure = 1.0
        let scaledImage = try source.makeImage(options: options)
        XCTAssertEqual(scaledImage.extent.origin, .zero)
        XCTAssertEqual(scaledImage.extent.width, 40, accuracy: 1.0)
        XCTAssertEqual(scaledImage.extent.height, 60, accuracy: 1.0)

        let thumb = await ThumbnailService.thumbnail(for: jpegURL, maxPixelSize: 60)
        XCTAssertNotNil(thumb)
        XCTAssertEqual(thumb?.width, 40)
        XCTAssertEqual(thumb?.height, 60)
    }

    func testTIFF16BitDecodeAndConcurrentMakeImage() async throws {
        let tiffURL = tempDir.appendingPathComponent("sample16.tiff")
        try writeTestImage(
            to: tiffURL,
            utType: UTType.tiff.identifier as CFString,
            width: 160,
            height: 100,
            bitsPerComponent: 16,
            orientation: 1,
            includeEXIF: false
        )

        let source = try RawImageSource(url: tiffURL)
        XCTAssertEqual(source.mode, .bitmap)
        XCTAssertEqual(source.metadata.pixelWidth, 160)
        XCTAssertEqual(source.metadata.pixelHeight, 100)

        try await withThrowingTaskGroup(of: CGSize.self) { group in
            for i in 0..<8 {
                group.addTask {
                    var opts = RawDecodeOptions()
                    opts.scaleFactor = (i % 2 == 0) ? 1.0 : 0.5
                    opts.exposure = Double(i) * 0.1
                    let ciImage = try source.makeImage(options: opts)
                    return ciImage.extent.size
                }
            }
            for try await size in group {
                XCTAssertTrue(size.width > 0 && size.height > 0)
            }
        }
    }

    func testShutterSpeedDescription() {
        var meta = PhotoMetadata()
        meta.exposureTime = 1.0 / 250.0
        XCTAssertEqual(meta.shutterSpeedDescription, "1/250")
        meta.exposureTime = 2.5
        XCTAssertEqual(meta.shutterSpeedDescription, "2.5\"")
        meta.exposureTime = 2.0
        XCTAssertEqual(meta.shutterSpeedDescription, "2\"")
        meta.exposureTime = nil
        XCTAssertNil(meta.shutterSpeedDescription)
    }

    // MARK: - Synthetic CR3 Box-Parser Tests

    func testCR3ContainerExtractsLargestJPEGFromCo64Stsz() throws {
        let smallJPEG = makeValidJPEGData(width: 64, height: 48)
        let largeJPEG = makeValidJPEGData(width: 320, height: 240)
        let prvwJPEG = makeValidJPEGData(width: 160, height: 120)
        XCTAssertGreaterThan(largeJPEG.count, prvwJPEG.count)
        XCTAssertGreaterThan(prvwJPEG.count, smallJPEG.count)

        let cr3Data = buildSyntheticCR3(
            mdatPayloads: [smallJPEG, largeJPEG],
            prvwJPEG: prvwJPEG,
            useCo64: true
        )

        let cr3URL = tempDir.appendingPathComponent("synthetic_r6m2.cr3")
        try cr3Data.write(to: cr3URL)

        let extracted = try CR3Container.extractLargestJPEG(from: cr3URL)
        XCTAssertEqual(extracted, largeJPEG)

        // Also test RawImageSource embeddedPreview fallback on this synthetic CR3
        let source = try RawImageSource(url: cr3URL)
        XCTAssertEqual(source.mode, .embeddedPreview)
        XCTAssertEqual(source.metadata.pixelWidth, 320)
        XCTAssertEqual(source.metadata.pixelHeight, 240)

        let ciImage = try source.makeImage(options: RawDecodeOptions())
        XCTAssertEqual(ciImage.extent.width, 320, accuracy: 1.0)
        XCTAssertEqual(ciImage.extent.height, 240, accuracy: 1.0)

        let previewCG = source.embeddedPreview(maxPixelSize: 100)
        XCTAssertNotNil(previewCG)
        XCTAssertEqual(max(previewCG!.width, previewCG!.height), 100)
    }

    func testCR3ContainerExtractsPRVWInsideUUID() async throws {
        let prvwJPEG = makeValidJPEGData(width: 200, height: 150)
        let nonJPEGRawPayload = Data(repeating: 0xAB, count: 8192) // larger than PRVW, not a JPEG

        let cr3Data = buildSyntheticCR3(
            mdatPayloads: [nonJPEGRawPayload],
            prvwJPEG: prvwJPEG,
            useCo64: true
        )
        let cr3URL = tempDir.appendingPathComponent("synthetic_prvw.cr3")
        try cr3Data.write(to: cr3URL)

        let extracted = try CR3Container.extractLargestJPEG(from: cr3URL)
        XCTAssertEqual(extracted, prvwJPEG)

        let thumb = await ThumbnailService.thumbnail(for: cr3URL, maxPixelSize: 80)
        XCTAssertNotNil(thumb)
        XCTAssertEqual(max(thumb!.width, thumb!.height), 80)
    }

    func testCR3CMT1PortraitOrientation6And8() async throws {
        // Landscape 60x40 JPEG (left half red, right half blue) with NO EXIF orientation
        let landscapeJPEG = makeSplitColorJPEGData(width: 60, height: 40)

        // Case 1: CMT1 orientation 6 (90° CW -> 40x60 portrait, top half red, bottom half blue)
        let cr3Orient6 = buildSyntheticCR3(
            mdatPayloads: [landscapeJPEG],
            prvwJPEG: nil,
            useCo64: true,
            cmt1Orientation: 6,
            cmt1LittleEndian: true
        )
        let url6 = tempDir.appendingPathComponent("portrait_6.cr3")
        try cr3Orient6.write(to: url6)

        XCTAssertEqual(CR3Container.orientation(from: url6), 6)

        let source6 = try RawImageSource(url: url6)
        XCTAssertEqual(source6.mode, .embeddedPreview)
        XCTAssertEqual(source6.orientation, .right)
        XCTAssertNotNil(source6.nativeDecodeFailureReason)
        XCTAssertEqual(source6.nativeSize, CGSize(width: 40, height: 60))
        XCTAssertEqual(source6.metadata.pixelWidth, 40)
        XCTAssertEqual(source6.metadata.pixelHeight, 60)

        let ci6 = try source6.makeImage(options: RawDecodeOptions())
        XCTAssertEqual(ci6.extent.origin, .zero)
        XCTAssertEqual(ci6.extent.width, 40, accuracy: 0.5)
        XCTAssertEqual(ci6.extent.height, 60, accuracy: 0.5)
        let swCtx = CIContext(options: [.useSoftwareRenderer: true])
        let rendered6 = try XCTUnwrap(swCtx.createCGImage(ci6, from: ci6.extent))
        assertPixelIsReddish(rendered6, x: 20, y: 10)
        assertPixelIsBluish(rendered6, x: 20, y: 50)

        let preview6 = try XCTUnwrap(source6.embeddedPreview(maxPixelSize: nil))
        XCTAssertEqual(preview6.width, 40)
        XCTAssertEqual(preview6.height, 60)
        assertPixelIsReddish(preview6, x: 20, y: 10)   // top half
        assertPixelIsBluish(preview6, x: 20, y: 50)    // bottom half

        let thumb6Opt = await ThumbnailService.thumbnail(for: url6, maxPixelSize: 60)
        let thumb6 = try XCTUnwrap(thumb6Opt)
        XCTAssertEqual(thumb6.width, 40)
        XCTAssertEqual(thumb6.height, 60)
        assertPixelIsReddish(thumb6, x: 20, y: 10)
        assertPixelIsBluish(thumb6, x: 20, y: 50)

        // Case 2: CMT1 orientation 8 (90° CCW -> 40x60 portrait, top half blue, bottom half red), big-endian TIFF
        let cr3Orient8 = buildSyntheticCR3(
            mdatPayloads: [landscapeJPEG],
            prvwJPEG: nil,
            useCo64: true,
            cmt1Orientation: 8,
            cmt1LittleEndian: false
        )
        let url8 = tempDir.appendingPathComponent("portrait_8.cr3")
        try cr3Orient8.write(to: url8)

        XCTAssertEqual(CR3Container.orientation(from: url8), 8)

        let source8 = try RawImageSource(url: url8)
        XCTAssertEqual(source8.mode, .embeddedPreview)
        XCTAssertEqual(source8.orientation, .left)
        XCTAssertEqual(source8.nativeSize, CGSize(width: 40, height: 60))

        let ci8 = try source8.makeImage(options: RawDecodeOptions())
        XCTAssertEqual(ci8.extent.origin, .zero)
        XCTAssertEqual(ci8.extent.width, 40, accuracy: 0.5)
        XCTAssertEqual(ci8.extent.height, 60, accuracy: 0.5)
        let rendered8 = try XCTUnwrap(swCtx.createCGImage(ci8, from: ci8.extent))
        assertPixelIsBluish(rendered8, x: 20, y: 10)
        assertPixelIsReddish(rendered8, x: 20, y: 50)

        let preview8 = try XCTUnwrap(source8.embeddedPreview(maxPixelSize: nil))
        XCTAssertEqual(preview8.width, 40)
        XCTAssertEqual(preview8.height, 60)
        assertPixelIsBluish(preview8, x: 20, y: 10)   // top half
        assertPixelIsReddish(preview8, x: 20, y: 50)   // bottom half

        let thumb8Opt = await ThumbnailService.thumbnail(for: url8, maxPixelSize: 60)
        let thumb8 = try XCTUnwrap(thumb8Opt)
        XCTAssertEqual(thumb8.width, 40)
        XCTAssertEqual(thumb8.height, 60)
        assertPixelIsBluish(thumb8, x: 20, y: 10)
        assertPixelIsReddish(thumb8, x: 20, y: 50)

        // Case 3: Embedded JPEG ALREADY has EXIF orientation 6 AND CMT1 has orientation 6 -> must NOT rotate twice
        let preOrientedJPEG = makeValidJPEGData(width: 60, height: 40, orientation: 6)
        let cr3NoDouble = buildSyntheticCR3(
            mdatPayloads: [preOrientedJPEG],
            prvwJPEG: nil,
            useCo64: true,
            cmt1Orientation: 6,
            cmt1LittleEndian: true
        )
        let urlNoDouble = tempDir.appendingPathComponent("portrait_nodouble.cr3")
        try cr3NoDouble.write(to: urlNoDouble)

        let sourceNoDouble = try RawImageSource(url: urlNoDouble)
        XCTAssertEqual(sourceNoDouble.nativeSize, CGSize(width: 40, height: 60))
        let ciNoDouble = try sourceNoDouble.makeImage(options: RawDecodeOptions())
        XCTAssertEqual(ciNoDouble.extent.width, 40, accuracy: 0.5)
        XCTAssertEqual(ciNoDouble.extent.height, 60, accuracy: 0.5)
        let previewNoDouble = try XCTUnwrap(sourceNoDouble.embeddedPreview(maxPixelSize: nil))
        XCTAssertEqual(previewNoDouble.width, 40)
        XCTAssertEqual(previewNoDouble.height, 60)
        let thumbNoDoubleOpt = await ThumbnailService.thumbnail(for: urlNoDouble, maxPixelSize: 60)
        let thumbNoDouble = try XCTUnwrap(thumbNoDoubleOpt)
        XCTAssertEqual(thumbNoDouble.width, 40)
        XCTAssertEqual(thumbNoDouble.height, 60)
    }

    func testCR3CMT1Orientation6WithExplicitJPEGEXIF1() async throws {
        // Landscape 60x40 JPEG that explicitly writes EXIF orientation = 1
        let explicitOrient1JPEG = makeSplitColorJPEGData(width: 60, height: 40, orientation: 1)
        let cr3Data = buildSyntheticCR3(
            mdatPayloads: [explicitOrient1JPEG],
            prvwJPEG: nil,
            useCo64: true,
            cmt1Orientation: 6,
            cmt1LittleEndian: true
        )
        let cr3URL = tempDir.appendingPathComponent("explicit_exif1_cmt6.cr3")
        try cr3Data.write(to: cr3URL)

        let source = try RawImageSource(url: cr3URL)
        XCTAssertEqual(source.mode, .embeddedPreview)
        XCTAssertEqual(source.orientation, .right)
        XCTAssertEqual(source.nativeSize, CGSize(width: 40, height: 60))
        let failureReason = try XCTUnwrap(source.nativeDecodeFailureReason)
        XCTAssertTrue(failureReason.contains("cr3Orientation=6"))
        XCTAssertTrue(failureReason.contains("resolvedOrientation=6"))

        let ci = try source.makeImage(options: RawDecodeOptions())
        XCTAssertEqual(ci.extent.width, 40, accuracy: 0.5)
        XCTAssertEqual(ci.extent.height, 60, accuracy: 0.5)

        let swCtx = CIContext(options: [.useSoftwareRenderer: true])
        let rendered = try XCTUnwrap(swCtx.createCGImage(ci, from: ci.extent))
        assertPixelIsReddish(rendered, x: 20, y: 10)
        assertPixelIsBluish(rendered, x: 20, y: 50)

        let preview = try XCTUnwrap(source.embeddedPreview(maxPixelSize: nil))
        XCTAssertEqual(preview.width, 40)
        XCTAssertEqual(preview.height, 60)
        assertPixelIsReddish(preview, x: 20, y: 10)
        assertPixelIsBluish(preview, x: 20, y: 50)

        let thumbOpt = await ThumbnailService.thumbnail(for: cr3URL, maxPixelSize: 60)
        let thumb = try XCTUnwrap(thumbOpt)
        XCTAssertEqual(thumb.width, 40)
        XCTAssertEqual(thumb.height, 60)
        assertPixelIsReddish(thumb, x: 20, y: 10)
        assertPixelIsBluish(thumb, x: 20, y: 50)
    }

    func testCR3TkhdMatrixOrientationFallbackWhenCMT1Absent() throws {
        let jpeg = makeSplitColorJPEGData(width: 60, height: 40)

        // 90° CW matrix (a=0, b=1, c=-1, d=0) -> orientation 6
        let cwData = buildSyntheticCR3(
            mdatPayloads: [jpeg],
            prvwJPEG: nil,
            useCo64: true,
            cmt1Orientation: nil,
            tkhdMatrix: (0, 0x0001_0000, -0x0001_0000, 0)
        )
        let cwURL = tempDir.appendingPathComponent("tkhd_cw.cr3")
        try cwData.write(to: cwURL)
        XCTAssertEqual(CR3Container.orientation(from: cwURL), 6)

        let source = try RawImageSource(url: cwURL)
        XCTAssertEqual(source.orientation, .right)
        XCTAssertEqual(source.nativeSize, CGSize(width: 40, height: 60))

        // 90° CCW matrix (a=0, b=-1, c=1, d=0) -> orientation 8, even when CMT1 says 1
        let ccwData = buildSyntheticCR3(
            mdatPayloads: [jpeg],
            prvwJPEG: nil,
            useCo64: true,
            cmt1Orientation: 1,
            tkhdMatrix: (0, -0x0001_0000, 0x0001_0000, 0)
        )
        let ccwURL = tempDir.appendingPathComponent("tkhd_ccw.cr3")
        try ccwData.write(to: ccwURL)
        XCTAssertEqual(CR3Container.orientation(from: ccwURL), 8)

        // 180° matrix (a=-1, b=0, c=0, d=-1) -> orientation 3
        let rot180Data = buildSyntheticCR3(
            mdatPayloads: [jpeg],
            prvwJPEG: nil,
            useCo64: true,
            cmt1Orientation: nil,
            tkhdMatrix: (-0x0001_0000, 0, 0, -0x0001_0000)
        )
        let rot180URL = tempDir.appendingPathComponent("tkhd_180.cr3")
        try rot180Data.write(to: rot180URL)
        XCTAssertEqual(CR3Container.orientation(from: rot180URL), 3)
    }

    func testLibRawProbeAndDecodeRejectsInvalidData() throws {
        let missingURL = tempDir.appendingPathComponent("missing.cr3")
        XCTAssertNil(LibRawDecoder.probe(url: missingURL))
        XCTAssertThrowsError(try LibRawDecoder.decodeLinear16Bit(url: missingURL, halfSize: true))

        let jpegURL = tempDir.appendingPathComponent("not_raw.jpg")
        try makeValidJPEGData(width: 32, height: 24).write(to: jpegURL)
        XCTAssertNil(LibRawDecoder.probe(url: jpegURL))
        XCTAssertThrowsError(try LibRawDecoder.decodeLinear16Bit(url: jpegURL, halfSize: true))
    }

    func testSampleCR3LibRawNativeDecode() throws {
        guard let samplePath = ProcessInfo.processInfo.environment["RAWLAB_SAMPLE_CR3"],
              !samplePath.isEmpty else {
            throw XCTSkip("RAWLAB_SAMPLE_CR3 not set")
        }
        let sampleURL = URL(fileURLWithPath: samplePath)
        XCTAssertTrue(FileManager.default.fileExists(atPath: sampleURL.path))

        let source = try RawImageSource(url: sampleURL)
        XCTAssertEqual(source.mode, .nativeRAW)
        XCTAssertNil(source.nativeDecodeFailureReason)
        XCTAssertGreaterThan(source.nativeSize.width, 0)
        XCTAssertGreaterThan(source.nativeSize.height, 0)
        print("Sample CR3: model=\(source.metadata.cameraModel ?? "nil"), size=\(source.nativeSize), asShotWB=(\(source.asShotTemperature ?? -1), \(source.asShotTint ?? -1))")

        // Cold half-size decode
        var opts = RawDecodeOptions()
        opts.scaleFactor = 0.25
        let t0 = CFAbsoluteTimeGetCurrent()
        let halfCI = try source.makeImage(options: opts)
        let coldHalfTime = CFAbsoluteTimeGetCurrent() - t0
        print("Cold half-size makeImage took \(String(format: "%.3f", coldHalfTime))s, extent=\(halfCI.extent)")
        XCTAssertEqual(halfCI.extent.origin, .zero)
        XCTAssertEqual(halfCI.extent.width, source.nativeSize.width * 0.25, accuracy: 2.0)
        XCTAssertEqual(halfCI.extent.height, source.nativeSize.height * 0.25, accuracy: 2.0)

        // Cached half-size decode with slider edits must be fast (no re-unpack)
        opts.exposure = 0.5
        opts.temperature = (source.asShotTemperature ?? 5500) + 500
        opts.luminanceNoiseReduction = 0.2
        opts.sharpness = 0.3
        let t1 = CFAbsoluteTimeGetCurrent()
        let cachedCI = try source.makeImage(options: opts)
        let cachedTime = CFAbsoluteTimeGetCurrent() - t1
        print("Cached half-size makeImage with edits took \(String(format: "%.4f", cachedTime))s")
        XCTAssertLessThan(cachedTime, 0.05)

        // Render and verify non-black pixels, no purple/magenta cast, and proper shadow black floor
        let ctx = CIContext(options: [.workingColorSpace: CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!])
        let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
        let cg = try XCTUnwrap(ctx.createCGImage(cachedCI, from: cachedCI.extent, format: .RGBA8, colorSpace: srgb))
        XCTAssertEqual(cg.width, Int(cachedCI.extent.width.rounded()))
        XCTAssertEqual(cg.height, Int(cachedCI.extent.height.rounded()))

        // Also inspect as-shot unedited half-size image for Canon DPP tonal match & color balance
        var asShotOpts = RawDecodeOptions()
        asShotOpts.scaleFactor = 0.25
        let asShotCI = try source.makeImage(options: asShotOpts)
        let asShotCG = try XCTUnwrap(ctx.createCGImage(asShotCI, from: asShotCI.extent, format: .RGBA8, colorSpace: srgb))
        let stats = computeRGBAStats(from: asShotCG)
        print("As-shot R6 V stats (\(sampleURL.lastPathComponent)): avg=(\(String(format: "%.1f", stats.avgR)), \(String(format: "%.1f", stats.avgG)), \(String(format: "%.1f", stats.avgB))), p01=\(String(format: "%.1f", stats.p01Luma)), p10=\(String(format: "%.1f", stats.p10Luma)), p50=\(String(format: "%.1f", stats.p50Luma)), p90=\(String(format: "%.1f", stats.p90Luma)), p99=\(String(format: "%.1f", stats.p99Luma))")

        XCTAssertGreaterThanOrEqual(stats.avgG, 95.0)
        XCTAssertLessThanOrEqual(stats.avgG, 135.0)
        XCTAssertGreaterThanOrEqual(stats.p50Luma, 105.0)
        XCTAssertLessThanOrEqual(stats.p50Luma, 145.0)
        XCTAssertGreaterThanOrEqual(stats.p10Luma, 25.0)
        XCTAssertLessThanOrEqual(stats.p10Luma, 60.0)
        XCTAssertLessThan(stats.p99Luma, 235.0, "Highlights should roll off cleanly without blowing out")
        XCTAssertLessThan(stats.avgR, stats.avgG * 1.35, "Red channel should not show purple cast over green")
        XCTAssertLessThan(stats.avgB, stats.avgG * 1.35, "Blue channel should not show purple cast over green")
        XCTAssertLessThan(stats.p01Luma, 30.0, "Dark shadow pixels should be near black, not lifted to ~20%")

        // Log stats on sibling CR3s in same folder if present (1J5A0815.CR3, 1J5A0822.CR3)
        for siblingName in ["1J5A0815.CR3", "1J5A0822.CR3"] {
            let siblingURL = sampleURL.deletingLastPathComponent().appendingPathComponent(siblingName)
            if FileManager.default.fileExists(atPath: siblingURL.path),
               let sibSource = try? RawImageSource(url: siblingURL),
               let sibCI = try? sibSource.makeImage(options: asShotOpts),
               let sibCG = ctx.createCGImage(sibCI, from: sibCI.extent, format: .RGBA8, colorSpace: srgb) {
                let s = computeRGBAStats(from: sibCG)
                print("Sibling \(siblingName): avg=(\(String(format: "%.1f", s.avgR)), \(String(format: "%.1f", s.avgG)), \(String(format: "%.1f", s.avgB))), p10=\(String(format: "%.1f", s.p10Luma)), p50=\(String(format: "%.1f", s.p50Luma)), p90=\(String(format: "%.1f", s.p90Luma)), p99=\(String(format: "%.1f", s.p99Luma))")
            }
        }

        let blackInfo = try XCTUnwrap(LibRawDecoder.inspectBlackLevelsAfterProcess(url: sampleURL))
        print("LibRaw black levels: initialBlack=\(blackInfo.initialBlack), initialCBlack=\(blackInfo.initialCBlack), measured=\(blackInfo.measuredBlack ?? -1), userBlack=\(blackInfo.userBlack), finalBlack=\(blackInfo.finalBlack), finalCBlack=\(blackInfo.finalCBlack)")
        if blackInfo.initialBlack == 0 {
            XCTAssertGreaterThanOrEqual(blackInfo.userBlack, 400)
            XCTAssertLessThanOrEqual(blackInfo.userBlack, 650)
            XCTAssertEqual(blackInfo.finalCBlack, [0, 0, 0, 0])
        }

        // Measure 5 consecutive simulated slider ticks at 1024px preview size including CIContext.createCGImage
        let previewScale = min(1.0, 1024.0 / max(source.nativeSize.width, source.nativeSize.height))
        var dragOpts = RawDecodeOptions()
        dragOpts.scaleFactor = previewScale
        dragOpts.draft = true
        dragOpts.luminanceNoiseReduction = 0.25
        dragOpts.sharpness = 0.27
        let warmupCI = try source.makeImage(options: dragOpts)
        _ = try XCTUnwrap(ctx.createCGImage(warmupCI, from: warmupCI.extent, format: .RGBA8, colorSpace: srgb))

        let dragStart = CFAbsoluteTimeGetCurrent()
        let baseTemp = source.asShotTemperature ?? 5500.0
        let baseTint = source.asShotTint ?? 0.0
        for tick in 1...5 {
            dragOpts.temperature = baseTemp + Double(tick * 250)
            dragOpts.tint = baseTint + Double(tick * 3)
            dragOpts.exposure = Double(tick) * 0.15
            let tickCI = try source.makeImage(options: dragOpts)
            let tickCG = try XCTUnwrap(ctx.createCGImage(tickCI, from: tickCI.extent, format: .RGBA8, colorSpace: srgb))
            XCTAssertGreaterThan(tickCG.width, 0)
        }
        let avgMsPerFrame = ((CFAbsoluteTimeGetCurrent() - dragStart) / 5.0) * 1000.0
        print("Simulated 5-tick slider drag (1024px preview + CIContext.createCGImage): \(String(format: "%.2f", avgMsPerFrame)) ms/frame")
        XCTAssertLessThan(avgMsPerFrame, 80.0, "Interactive 1024px slider preview should render < 80 ms/frame")

        // Full-res decode extent matches nativeSize
        let t2 = CFAbsoluteTimeGetCurrent()
        let fullCI = try source.makeImage(options: RawDecodeOptions())
        let fullTime = CFAbsoluteTimeGetCurrent() - t2
        print("Full-res makeImage took \(String(format: "%.3f", fullTime))s, extent=\(fullCI.extent)")
        XCTAssertEqual(fullCI.extent.size.width, source.nativeSize.width, accuracy: 1.0)
        XCTAssertEqual(fullCI.extent.size.height, source.nativeSize.height, accuracy: 1.0)
    }

    // MARK: - Helpers

    private func writeTestImage(
        to url: URL,
        utType: CFString,
        width: Int,
        height: Int,
        bitsPerComponent: Int,
        orientation: Int,
        includeEXIF: Bool
    ) throws {
        let cgImage = makeTestCGImage(width: width, height: height, bitsPerComponent: bitsPerComponent)
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, utType, 1, nil) else {
            XCTFail("Could not create CGImageDestination")
            return
        }

        var props: [CFString: Any] = [
            kCGImagePropertyOrientation: orientation
        ]
        if includeEXIF {
            props[kCGImagePropertyTIFFDictionary] = [
                kCGImagePropertyTIFFMake: "Canon",
                kCGImagePropertyTIFFModel: "Canon EOS R6m2",
                kCGImagePropertyTIFFOrientation: orientation
            ]
            props[kCGImagePropertyExifDictionary] = [
                kCGImagePropertyExifLensModel: "RF24-105mm F4 L IS USM",
                kCGImagePropertyExifISOSpeedRatings: [400],
                kCGImagePropertyExifExposureTime: 0.004,
                kCGImagePropertyExifFNumber: 4.0,
                kCGImagePropertyExifFocalLength: 50.0,
                kCGImagePropertyExifDateTimeOriginal: "2025:06:15 14:30:00"
            ]
        }

        CGImageDestinationAddImage(dest, cgImage, props as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
    }

    private func makeTestCGImage(width: Int, height: Int, bitsPerComponent: Int) -> CGImage {
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
        let bytesPerPixel = (bitsPerComponent == 16) ? 8 : 4
        let bitmapInfo: UInt32 = (bitsPerComponent == 16)
            ? (CGBitmapInfo.byteOrder16Little.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue)
            : (CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue)

        let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: bitsPerComponent,
            bytesPerRow: width * bytesPerPixel,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        )!
        ctx.setFillColor(red: 0.2, green: 0.5, blue: 0.8, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return ctx.makeImage()!
    }

    private func makeValidJPEGData(width: Int, height: Int, orientation: Int? = nil) -> Data {
        let cgImage = makeTestCGImage(width: width, height: height, bitsPerComponent: 8)
        let data = NSMutableData()
        let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)!
        var props: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.9]
        if let orientation {
            props[kCGImagePropertyOrientation] = orientation
        }
        CGImageDestinationAddImage(dest, cgImage, props as CFDictionary)
        CGImageDestinationFinalize(dest)
        return data as Data
    }

    private func makeSplitColorJPEGData(width: Int, height: Int, orientation: Int? = nil) -> Data {
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        ctx.setFillColor(red: 1.0, green: 0.0, blue: 0.0, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: width / 2, height: height))
        ctx.setFillColor(red: 0.0, green: 0.0, blue: 1.0, alpha: 1.0)
        ctx.fill(CGRect(x: width / 2, y: 0, width: width - width / 2, height: height))
        let cgImage = ctx.makeImage()!

        let data = NSMutableData()
        let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)!
        var props: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 1.0]
        if let orientation {
            props[kCGImagePropertyOrientation] = orientation
            props[kCGImagePropertyTIFFDictionary] = [kCGImagePropertyTIFFOrientation: orientation]
        }
        CGImageDestinationAddImage(dest, cgImage, props as CFDictionary)
        CGImageDestinationFinalize(dest)
        return data as Data
    }

    private func sampleRGBA(from cgImage: CGImage, x: Int, y: Int) -> (r: UInt8, g: UInt8, b: UInt8) {
        let w = cgImage.width
        let h = cgImage.height
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = CGContext(
            data: &pixels,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w * 4,
            space: cs,
            bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))
        let idx = (y * w + x) * 4
        return (pixels[idx], pixels[idx + 1], pixels[idx + 2])
    }

    private struct RGBAStats {
        let avgR: Double
        let avgG: Double
        let avgB: Double
        let p01Luma: Double
        let p10Luma: Double
        let p50Luma: Double
        let p90Luma: Double
        let p99Luma: Double
    }

    private func computeRGBAStats(from cgImage: CGImage) -> RGBAStats {
        let w = cgImage.width
        let h = cgImage.height
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = CGContext(
            data: &pixels,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w * 4,
            space: cs,
            bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))

        let count = w * h
        var sumR = 0.0
        var sumG = 0.0
        var sumB = 0.0
        var lumas: [Double] = []
        lumas.reserveCapacity(count / 16 + 1)

        for i in stride(from: 0, to: count * 4, by: 4) {
            let r = Double(pixels[i])
            let g = Double(pixels[i + 1])
            let b = Double(pixels[i + 2])
            sumR += r
            sumG += g
            sumB += b
            if (i / 4) % 16 == 0 {
                lumas.append(0.2126 * r + 0.7152 * g + 0.0722 * b)
            }
        }
        lumas.sort()
        func pct(_ p: Double) -> Double {
            let idx = max(0, min(lumas.count - 1, Int(Double(lumas.count - 1) * p)))
            return lumas[idx]
        }
        return RGBAStats(
            avgR: sumR / Double(count),
            avgG: sumG / Double(count),
            avgB: sumB / Double(count),
            p01Luma: pct(0.01),
            p10Luma: pct(0.10),
            p50Luma: pct(0.50),
            p90Luma: pct(0.90),
            p99Luma: pct(0.99)
        )
    }

    private func assertPixelIsReddish(_ cgImage: CGImage, x: Int, y: Int, file: StaticString = #filePath, line: UInt = #line) {
        let rgb = sampleRGBA(from: cgImage, x: x, y: y)
        XCTAssertGreaterThan(rgb.r, 180, "Expected red at (\(x),\(y)), got \(rgb)", file: file, line: line)
        XCTAssertLessThan(rgb.b, 80, "Expected low blue at (\(x),\(y)), got \(rgb)", file: file, line: line)
    }

    private func assertPixelIsBluish(_ cgImage: CGImage, x: Int, y: Int, file: StaticString = #filePath, line: UInt = #line) {
        let rgb = sampleRGBA(from: cgImage, x: x, y: y)
        XCTAssertGreaterThan(rgb.b, 180, "Expected blue at (\(x),\(y)), got \(rgb)", file: file, line: line)
        XCTAssertLessThan(rgb.r, 80, "Expected low red at (\(x),\(y)), got \(rgb)", file: file, line: line)
    }

    private func buildSyntheticCR3(
        mdatPayloads: [Data],
        prvwJPEG: Data?,
        useCo64: Bool,
        cmt1Orientation: Int? = nil,
        cmt1LittleEndian: Bool = true,
        tkhdMatrix: (a: Int32, b: Int32, c: Int32, d: Int32)? = nil
    ) -> Data {
        func u16(_ v: UInt16, littleEndian: Bool) -> Data {
            var val = littleEndian ? v.littleEndian : v.bigEndian
            return Data(bytes: &val, count: 2)
        }
        func u32(_ v: UInt32, littleEndian: Bool) -> Data {
            var val = littleEndian ? v.littleEndian : v.bigEndian
            return Data(bytes: &val, count: 4)
        }
        func u32be(_ v: UInt32) -> Data {
            var be = v.bigEndian
            return Data(bytes: &be, count: 4)
        }
        func u64be(_ v: UInt64) -> Data {
            var be = v.bigEndian
            return Data(bytes: &be, count: 8)
        }
        func box(_ type: String, payload: Data) -> Data {
            var out = u32be(UInt32(8 + payload.count))
            out.append(contentsOf: type.utf8.prefix(4))
            out.append(payload)
            return out
        }

        // 1. ftyp 'crx '
        var ftypPayload = Data("crx ".utf8)
        ftypPayload.append(u32be(0))
        ftypPayload.append(contentsOf: "crx isom".utf8)
        let ftyp = box("ftyp", payload: ftypPayload)

        // 2. uuid (85c0b687-820f-11e0-8111-f4ce462b6a48) + PRVW / CMT1 (optional)
        var uuidChildren = Data()
        if let prvwJPEG {
            var prvwPayload = Data(repeating: 0, count: 12)
            prvwPayload.append(u32be(UInt32(prvwJPEG.count)))
            prvwPayload.append(prvwJPEG)
            uuidChildren.append(box("PRVW", payload: prvwPayload))
        }
        if let cmt1Orientation {
            var tiff = Data(cmt1LittleEndian ? [0x49, 0x49] : [0x4D, 0x4D])
            tiff.append(u16(0x002A, littleEndian: cmt1LittleEndian))
            tiff.append(u32(8, littleEndian: cmt1LittleEndian)) // IFD0 offset = 8
            tiff.append(u16(1, littleEndian: cmt1LittleEndian)) // entry count = 1
            tiff.append(u16(0x0112, littleEndian: cmt1LittleEndian)) // Orientation tag
            tiff.append(u16(3, littleEndian: cmt1LittleEndian))      // SHORT
            tiff.append(u32(1, littleEndian: cmt1LittleEndian))      // count = 1
            tiff.append(u16(UInt16(cmt1Orientation), littleEndian: cmt1LittleEndian))
            tiff.append(u16(0, littleEndian: cmt1LittleEndian))      // padding in 4-byte value field
            tiff.append(u32(0, littleEndian: cmt1LittleEndian))      // next IFD offset = 0
            uuidChildren.append(box("CMT1", payload: tiff))
        }

        var uuidBox = Data()
        if !uuidChildren.isEmpty {
            let canonUUID: [UInt8] = [
                0x85, 0xc0, 0xb6, 0x87, 0x82, 0x0f, 0x11, 0xe0,
                0x81, 0x11, 0xf4, 0xce, 0x46, 0x2b, 0x6a, 0x48
            ]
            var uuidPayload = Data(canonUUID)
            uuidPayload.append(uuidChildren)
            uuidBox = box("uuid", payload: uuidPayload)
        }

        // First build moov with placeholder offsets, then compute exact mdat offsets
        func makeMoov(sampleOffsets: [UInt64]) -> Data {
            var traks = Data()
            for (idx, payload) in mdatPayloads.enumerated() {
                // stsd with 'CRAW' sample entry
                var stsdPayload = u32be(0) // version + flags
                stsdPayload.append(u32be(1)) // entry_count
                let crawEntry = box("CRAW", payload: Data(repeating: 0, count: 78))
                stsdPayload.append(crawEntry)
                let stsd = box("stsd", payload: stsdPayload)

                // stsz
                var stszPayload = u32be(0) // version + flags
                stszPayload.append(u32be(0)) // sample_size = 0
                stszPayload.append(u32be(1)) // sample_count = 1
                stszPayload.append(u32be(UInt32(payload.count)))
                let stsz = box("stsz", payload: stszPayload)

                // co64 or stco
                let offsetBox: Data
                if useCo64 {
                    var co64Payload = u32be(0)
                    co64Payload.append(u32be(1))
                    co64Payload.append(u64be(sampleOffsets[idx]))
                    offsetBox = box("co64", payload: co64Payload)
                } else {
                    var stcoPayload = u32be(0)
                    stcoPayload.append(u32be(1))
                    stcoPayload.append(u32be(UInt32(sampleOffsets[idx])))
                    offsetBox = box("stco", payload: stcoPayload)
                }

                let stbl = box("stbl", payload: stsd + stsz + offsetBox)
                let minf = box("minf", payload: stbl)
                let mdia = box("mdia", payload: minf)
                var trakChildren = Data()
                if let tkhdMatrix, idx == 0 {
                    // tkhd version 0: 40 bytes before matrix, 36 bytes matrix, 8 bytes width/height
                    var tkhdPayload = Data(repeating: 0, count: 40)
                    tkhdPayload.append(u32be(UInt32(bitPattern: tkhdMatrix.a)))
                    tkhdPayload.append(u32be(UInt32(bitPattern: tkhdMatrix.b)))
                    tkhdPayload.append(u32be(0))
                    tkhdPayload.append(u32be(UInt32(bitPattern: tkhdMatrix.c)))
                    tkhdPayload.append(u32be(UInt32(bitPattern: tkhdMatrix.d)))
                    tkhdPayload.append(u32be(0))
                    tkhdPayload.append(u32be(0))
                    tkhdPayload.append(u32be(0))
                    tkhdPayload.append(u32be(0x4000_0000))
                    tkhdPayload.append(Data(repeating: 0, count: 8))
                    trakChildren.append(box("tkhd", payload: tkhdPayload))
                }
                trakChildren.append(mdia)
                let trak = box("trak", payload: trakChildren)
                traks.append(trak)
            }
            return box("moov", payload: traks + uuidBox)
        }

        let placeholderMoov = makeMoov(sampleOffsets: Array(repeating: 0, count: mdatPayloads.count))
        let mdatHeaderOffset = ftyp.count + placeholderMoov.count + 8
        var cursor = UInt64(mdatHeaderOffset)
        var actualOffsets: [UInt64] = []
        var mdatPayload = Data()
        for payload in mdatPayloads {
            actualOffsets.append(cursor)
            mdatPayload.append(payload)
            cursor += UInt64(payload.count)
        }

        let moov = makeMoov(sampleOffsets: actualOffsets)
        let mdat = box("mdat", payload: mdatPayload)
        return ftyp + moov + mdat
    }

    func testDisplayCameraNameDeduplicatesMakeAndModel() {
        let canon = PhotoMetadata(cameraMake: "Canon", cameraModel: "Canon EOS R6 V")
        XCTAssertEqual(canon.displayCameraName, "Canon EOS R6 V")

        let caseInsensitive = PhotoMetadata(cameraMake: "CANON", cameraModel: "Canon EOS R5")
        XCTAssertEqual(caseInsensitive.displayCameraName, "Canon EOS R5")

        let separate = PhotoMetadata(cameraMake: "Nikon", cameraModel: "Z 8")
        XCTAssertEqual(separate.displayCameraName, "Nikon Z 8")

        let modelOnly = PhotoMetadata(cameraMake: nil, cameraModel: "X-T5")
        XCTAssertEqual(modelOnly.displayCameraName, "X-T5")

        let empty = PhotoMetadata(cameraMake: " ", cameraModel: nil)
        XCTAssertNil(empty.displayCameraName)
    }
}
