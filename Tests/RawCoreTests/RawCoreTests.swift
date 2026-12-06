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

        options.scaleFactor = 0.5
        options.exposure = 1.0
        let scaledImage = try source.makeImage(options: options)
        XCTAssertEqual(scaledImage.extent.origin, .zero)
        XCTAssertEqual(scaledImage.extent.width, 40, accuracy: 1.0)
        XCTAssertEqual(scaledImage.extent.height, 60, accuracy: 1.0)

        let thumb = await ThumbnailService.thumbnail(for: jpegURL, maxPixelSize: 64)
        XCTAssertNotNil(thumb)
        XCTAssertEqual(max(thumb!.width, thumb!.height), 64)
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

    private func makeValidJPEGData(width: Int, height: Int) -> Data {
        let cgImage = makeTestCGImage(width: width, height: height, bitsPerComponent: 8)
        let data = NSMutableData()
        let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, cgImage, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
        CGImageDestinationFinalize(dest)
        return data as Data
    }

    private func buildSyntheticCR3(mdatPayloads: [Data], prvwJPEG: Data?, useCo64: Bool) -> Data {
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

        // 2. uuid + PRVW (optional)
        var uuidBox = Data()
        if let prvwJPEG {
            var prvwPayload = Data(repeating: 0, count: 12)
            prvwPayload.append(u32be(UInt32(prvwJPEG.count)))
            prvwPayload.append(prvwJPEG)
            let prvwBox = box("PRVW", payload: prvwPayload)

            var uuidPayload = Data(repeating: 0x85, count: 16)
            uuidPayload.append(prvwBox)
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
                let trak = box("trak", payload: mdia)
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
}
