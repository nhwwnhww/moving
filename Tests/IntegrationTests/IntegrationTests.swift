import CoreGraphics
import CoreImage
import EditEngine
import Foundation
import ImageIO
import RawCore
import UniformTypeIdentifiers
import XCTest

final class IntegrationTests: XCTestCase {

    private func makeTempDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("RawLabIntegration-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeGradientCGImage(width: Int, height: Int, bitsPerComponent: Int, colorSpace: CGColorSpace) throws -> CGImage {
        let bitmapInfo: UInt32
        if bitsPerComponent == 16 {
            bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGImageByteOrderInfo.order16Host.rawValue
        } else {
            bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGImageByteOrderInfo.order32Big.rawValue
        }

        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: bitsPerComponent,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            throw NSError(domain: "IntegrationTests", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed to create CGContext"])
        }

        // Draw a varied gradient and colored rectangles so edits & histogram have rich signal
        let locations: [CGFloat] = [0.0, 0.5, 1.0]
        let colors = [
            CGColor(red: 0.08, green: 0.12, blue: 0.22, alpha: 1.0),
            CGColor(red: 0.85, green: 0.45, blue: 0.20, alpha: 1.0),
            CGColor(red: 0.96, green: 0.92, blue: 0.82, alpha: 1.0)
        ] as CFArray

        if let gradient = CGGradient(colorsSpace: colorSpace, colors: colors, locations: locations) {
            ctx.drawLinearGradient(
                gradient,
                start: CGPoint(x: 0, y: 0),
                end: CGPoint(x: width, y: height),
                options: []
            )
        }

        ctx.setFillColor(red: 0.15, green: 0.65, blue: 0.35, alpha: 1.0)
        ctx.fill(CGRect(x: width / 6, y: height / 6, width: width / 3, height: height / 3))

        ctx.setFillColor(red: 0.20, green: 0.35, blue: 0.85, alpha: 1.0)
        ctx.fill(CGRect(x: width / 2, y: height / 2, width: width / 3, height: height / 3))

        guard let cgImage = ctx.makeImage() else {
            throw NSError(domain: "IntegrationTests", code: 2, userInfo: [NSLocalizedDescriptionKey: "Failed to create CGImage"])
        }
        return cgImage
    }

    private func writeImage(
        _ cgImage: CGImage,
        to url: URL,
        utType: UTType,
        properties: [CFString: Any] = [:]
    ) throws {
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, utType.identifier as CFString, 1, nil) else {
            throw NSError(domain: "IntegrationTests", code: 3, userInfo: [NSLocalizedDescriptionKey: "Failed to create CGImageDestination"])
        }
        CGImageDestinationAddImage(dest, cgImage, properties as CFDictionary)
        guard CGImageDestinationFinalize(dest) else {
            throw NSError(domain: "IntegrationTests", code: 4, userInfo: [NSLocalizedDescriptionKey: "Failed to finalize image"])
        }
    }

    private func readExportedImageInfo(at url: URL) throws -> (cgImage: CGImage, properties: [CFString: Any]) {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
            throw NSError(domain: "IntegrationTests", code: 5, userInfo: [NSLocalizedDescriptionKey: "Failed to read exported image at \(url.path)"])
        }
        let props = (CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]) ?? [:]
        return (cgImage, props)
    }

    // MARK: - 16-bit TIFF & JPEG → RawImageSource → EditPipeline → Exporter

    func testTIFF16BitAndJPEGPipelineAndExportRoundTrip() async throws {
        let tempDir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let sRGB = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let width = 320
        let height = 240

        // 1. Generate 16-bit TIFF and JPEG via CoreGraphics
        let tiffCG = try makeGradientCGImage(width: width, height: height, bitsPerComponent: 16, colorSpace: sRGB)
        let tiffURL = tempDir.appendingPathComponent("sample16.tiff")
        try writeImage(tiffCG, to: tiffURL, utType: .tiff)

        let jpegCG = try makeGradientCGImage(width: width, height: height, bitsPerComponent: 8, colorSpace: sRGB)
        let jpegURL = tempDir.appendingPathComponent("sample.jpg")
        let jpegMeta: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: 0.95,
            kCGImagePropertyTIFFDictionary: [
                kCGImagePropertyTIFFMake: "Canon",
                kCGImagePropertyTIFFModel: "Canon EOS R6"
            ],
            kCGImagePropertyExifDictionary: [
                kCGImagePropertyExifISOSpeedRatings: [400],
                kCGImagePropertyExifExposureTime: 0.004,
                kCGImagePropertyExifFNumber: 2.8,
                kCGImagePropertyExifFocalLength: 50.0
            ]
        ]
        try writeImage(jpegCG, to: jpegURL, utType: .jpeg, properties: jpegMeta)

        // Verify source 16-bit TIFF really is 16-bit
        let tiffInfo = try readExportedImageInfo(at: tiffURL)
        XCTAssertEqual(tiffInfo.cgImage.bitsPerComponent, 16)

        // Non-default edit settings (including tone curve, HSL, crop & rotate)
        var editedSettings = EditSettings.default
        editedSettings.temperature = 6200
        editedSettings.tint = 8
        editedSettings.exposure = 0.45
        editedSettings.contrast = 20
        editedSettings.highlights = -25
        editedSettings.shadows = 30
        editedSettings.whites = 10
        editedSettings.blacks = -10
        editedSettings.texture = 15
        editedSettings.clarity = 12
        editedSettings.dehaze = 10
        editedSettings.vibrance = 15
        editedSettings.saturation = 5
        editedSettings.toneCurve = ToneCurve(points: [
            CurvePoint(x: 0.0, y: 0.02),
            CurvePoint(x: 0.25, y: 0.22),
            CurvePoint(x: 0.75, y: 0.79),
            CurvePoint(x: 1.0, y: 0.98)
        ])
        editedSettings.hsl[.orange] = HSLAdjustment(hue: 8, saturation: 20, luminance: 10)
        editedSettings.vignetteAmount = -20
        editedSettings.grainAmount = 10
        editedSettings.crop = CropSettings(
            rect: CGRect(x: 0.1, y: 0.1, width: 0.8, height: 0.8),
            angle: 0,
            quarterTurns: 1,
            flipHorizontal: false,
            aspectRatio: .free
        )

        for (index, inputURL) in [tiffURL, jpegURL].enumerated() {
            let source = try RawImageSource(url: inputURL)
            XCTAssertEqual(source.mode, .bitmap)
            XCTAssertEqual(source.metadata.pixelWidth, width)
            XCTAssertEqual(source.metadata.pixelHeight, height)
            XCTAssertEqual(source.nativeSize, CGSize(width: width, height: height))

            let pipeline = EditPipeline(source: source)

            // Default settings render (preview + full)
            let defaultPreview = try pipeline.render(.default, quality: .preview(maxPixelSize: 160))
            XCTAssertEqual(max(defaultPreview.extent.width, defaultPreview.extent.height), 160, accuracy: 2)
            XCTAssertNotNil(RenderContext.shared.makeCGImage(defaultPreview))

            let defaultFull = try pipeline.render(.default, quality: .full)
            XCTAssertEqual(defaultFull.extent.width, CGFloat(width), accuracy: 1)
            XCTAssertEqual(defaultFull.extent.height, CGFloat(height), accuracy: 1)

            // Non-default settings render (rotated 90 deg CW: 240x320 uncropped, 80% cropped -> 192x256)
            let uncropped = try pipeline.renderUncropped(editedSettings, quality: .full)
            XCTAssertEqual(uncropped.extent.width, CGFloat(height), accuracy: 1)
            XCTAssertEqual(uncropped.extent.height, CGFloat(width), accuracy: 1)

            let cropped = try pipeline.render(editedSettings, quality: .full)
            XCTAssertEqual(cropped.extent.width, CGFloat(height) * 0.8, accuracy: 2)
            XCTAssertEqual(cropped.extent.height, CGFloat(width) * 0.8, accuracy: 2)

            let exportDir = tempDir.appendingPathComponent("exports-\(index)", isDirectory: true)

            // Export 1: Default settings -> 16-bit TIFF in Display P3
            var tiffExportOpts = ExportOptions()
            tiffExportOpts.format = .tiff16
            tiffExportOpts.colorSpace = .displayP3
            tiffExportOpts.filenameSuffix = "-default"
            let exportedTIFF = try await Exporter.export(
                source: source,
                settings: .default,
                options: tiffExportOpts,
                toFolder: exportDir
            )
            XCTAssertTrue(FileManager.default.fileExists(atPath: exportedTIFF.path))
            let readTIFF = try readExportedImageInfo(at: exportedTIFF)
            XCTAssertEqual(readTIFF.cgImage.width, width)
            XCTAssertEqual(readTIFF.cgImage.height, height)
            XCTAssertEqual(readTIFF.cgImage.bitsPerComponent, 16)
            XCTAssertEqual(readTIFF.cgImage.colorSpace?.name, CGColorSpace.displayP3)

            // Export 2: Non-default settings -> JPEG in sRGB with longEdge 160
            var jpegExportOpts = ExportOptions()
            jpegExportOpts.format = .jpeg
            jpegExportOpts.quality = 0.92
            jpegExportOpts.colorSpace = .sRGB
            jpegExportOpts.longEdge = 160
            jpegExportOpts.includeMetadata = true
            jpegExportOpts.filenameSuffix = "-edited"
            let exportedJPEG = try await Exporter.export(
                source: source,
                settings: editedSettings,
                options: jpegExportOpts,
                toFolder: exportDir
            )
            XCTAssertTrue(FileManager.default.fileExists(atPath: exportedJPEG.path))
            let readJPEG = try readExportedImageInfo(at: exportedJPEG)
            XCTAssertEqual(max(readJPEG.cgImage.width, readJPEG.cgImage.height), 160)
            // After 90 deg rotation & square-ish 0.8x0.8 crop of 240x320 -> 192x256 -> aspect 3:4 -> 120x160
            XCTAssertEqual(readJPEG.cgImage.width, 120)
            XCTAssertEqual(readJPEG.cgImage.height, 160)
            XCTAssertEqual(readJPEG.cgImage.colorSpace?.name, CGColorSpace.sRGB)
        }
    }

    // MARK: - SidecarStore Round-Trip

    func testSidecarStoreRoundTripNextToTempImage() throws {
        let tempDir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let sRGB = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let cg = try makeGradientCGImage(width: 64, height: 64, bitsPerComponent: 8, colorSpace: sRGB)
        let imageURL = tempDir.appendingPathComponent("IMG_0001.CR3")
        try writeImage(cg, to: imageURL, utType: .jpeg)

        XCTAssertNil(SidecarStore.load(for: imageURL))

        let expectedSidecarURL = tempDir.appendingPathComponent("IMG_0001.CR3.rawlab.json")
        XCTAssertEqual(SidecarStore.sidecarURL(for: imageURL).standardizedFileURL, expectedSidecarURL.standardizedFileURL)

        var settings = EditSettings.default
        settings.temperature = 5400
        settings.tint = -12
        settings.exposure = -0.35
        settings.contrast = 18
        settings.highlights = -40
        settings.shadows = 35
        settings.hsl[.blue] = HSLAdjustment(hue: -10, saturation: 25, luminance: -15)
        settings.toneCurve = ToneCurve(points: [
            CurvePoint(x: 0, y: 0.05),
            CurvePoint(x: 0.5, y: 0.52),
            CurvePoint(x: 1, y: 0.95)
        ])
        settings.crop = CropSettings(
            rect: CGRect(x: 0.05, y: 0.1, width: 0.9, height: 0.8),
            angle: 1.5,
            quarterTurns: 2,
            flipHorizontal: true,
            aspectRatio: .r3x2
        )

        let doc = SidecarDocument(settings: settings, rating: 4, flag: .pick)
        try SidecarStore.save(doc, for: imageURL)

        XCTAssertTrue(FileManager.default.fileExists(atPath: expectedSidecarURL.path))
        let loaded = try XCTUnwrap(SidecarStore.load(for: imageURL))
        XCTAssertEqual(loaded, doc)
    }

    func testSidecarStoreDedicatedWorkspaceDirectoryLeavesPhotoFolderClean() throws {
        let tempDir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let previousStorage = SidecarStore.storageDirectory
        defer { SidecarStore.storageDirectory = previousStorage }

        let photosDir = tempDir.appendingPathComponent("ImportedPhotos", isDirectory: true)
        let workspaceDir = tempDir.appendingPathComponent("RawLab Data", isDirectory: true)
        try FileManager.default.createDirectory(at: photosDir, withIntermediateDirectories: true)

        try SidecarStore.prepareStorageDirectory(workspaceDir)
        SidecarStore.storageDirectory = workspaceDir

        let sRGB = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let cg = try makeGradientCGImage(width: 64, height: 64, bitsPerComponent: 8, colorSpace: sRGB)
        let imageURL = photosDir.appendingPathComponent("IMG_9999.CR3")
        try writeImage(cg, to: imageURL, utType: .jpeg)

        var settings = EditSettings.default
        settings.exposure = 0.65
        settings.contrast = 14
        settings.vibrance = 18
        let doc = SidecarDocument(settings: settings, rating: 5, flag: .pick)

        try SidecarStore.save(doc, for: imageURL)

        let resolvedURL = SidecarStore.sidecarURL(for: imageURL)
        let expectedSidecarsDir = SidecarStore.sidecarsDirectory(in: workspaceDir).standardizedFileURL.path
        XCTAssertTrue(resolvedURL.standardizedFileURL.path.hasPrefix(expectedSidecarsDir + "/"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: resolvedURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: SidecarStore.cacheDirectory(in: workspaceDir).path))

        // Photo folder must remain completely free of .rawlab.json files
        let photoFolderItems = try FileManager.default.contentsOfDirectory(at: photosDir, includingPropertiesForKeys: nil)
        XCTAssertFalse(photoFolderItems.contains { $0.lastPathComponent.hasSuffix(".rawlab.json") })
        XCTAssertEqual(photoFolderItems.map(\.lastPathComponent), ["IMG_9999.CR3"])

        let loaded = try XCTUnwrap(SidecarStore.load(for: imageURL))
        XCTAssertEqual(loaded, doc)
    }

    // MARK: - Histogram & PresetLibrary Integration

    func testHistogramAndPresetsIntegration() throws {
        let tempDir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let sRGB = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let cg = try makeGradientCGImage(width: 200, height: 150, bitsPerComponent: 8, colorSpace: sRGB)
        let url = tempDir.appendingPathComponent("preset_test.png")
        try writeImage(cg, to: url, utType: .png)

        let source = try RawImageSource(url: url)
        let pipeline = EditPipeline(source: source)

        var current = EditSettings.default
        current.temperature = 4800
        current.tint = 6
        current.crop.quarterTurns = 1

        let preset = try XCTUnwrap(PresetLibrary.builtIn.first)
        let applied = PresetLibrary.apply(preset, to: current)
        XCTAssertEqual(applied.temperature, 4800)
        XCTAssertEqual(applied.tint, 6)
        XCTAssertEqual(applied.crop.quarterTurns, 1)

        let rendered = try pipeline.render(applied, quality: .preview(maxPixelSize: 200))
        let hist = HistogramCalculator.compute(rendered)
        XCTAssertEqual(hist.red.count, 256)
        XCTAssertEqual(hist.green.count, 256)
        XCTAssertEqual(hist.blue.count, 256)
        XCTAssertEqual(hist.luminance.count, 256)
        let peak = max(
            hist.red.max() ?? 0,
            hist.green.max() ?? 0,
            hist.blue.max() ?? 0,
            hist.luminance.max() ?? 0
        )
        XCTAssertEqual(peak, 1.0, accuracy: 0.001)
    }

    // MARK: - Concurrent Pipeline Thread-Safety

    func testConcurrentPipelineRenderSafety() async throws {
        let tempDir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let sRGB = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let cg = try makeGradientCGImage(width: 240, height: 180, bitsPerComponent: 16, colorSpace: sRGB)
        let url = tempDir.appendingPathComponent("concurrent.tiff")
        try writeImage(cg, to: url, utType: .tiff)

        let source = try RawImageSource(url: url)
        let pipeline = EditPipeline(source: source)

        try await withThrowingTaskGroup(of: Bool.self) { group in
            for i in 0..<8 {
                group.addTask {
                    var s = EditSettings.default
                    s.exposure = Double(i - 4) * 0.2
                    s.contrast = Double(i) * 5.0
                    s.hsl[.red] = HSLAdjustment(hue: Double(i), saturation: 10, luminance: 0)
                    let img = try pipeline.render(s, quality: .preview(maxPixelSize: 160))
                    return RenderContext.shared.makeCGImage(img) != nil
                }
            }
            for try await ok in group {
                XCTAssertTrue(ok)
            }
        }
    }

    // MARK: - Optional Real CR3 Integration Test (gated on RAWLAB_SAMPLE_CR3)

    func testSampleCR3PreviewAndExportTimed() async throws {
        guard let cr3Path = ProcessInfo.processInfo.environment["RAWLAB_SAMPLE_CR3"],
              !cr3Path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw XCTSkip("RAWLAB_SAMPLE_CR3 is not set; skipping real CR3 integration test.")
        }

        let cr3URL = URL(fileURLWithPath: cr3Path)
        XCTAssertTrue(FileManager.default.fileExists(atPath: cr3URL.path), "RAWLAB_SAMPLE_CR3 path does not exist: \(cr3Path)")

        let source = try RawImageSource(url: cr3URL)
        XCTAssertEqual(source.mode, .nativeRAW, "Expected .nativeRAW for \(cr3URL.lastPathComponent), failureReason=\(source.nativeDecodeFailureReason ?? "nil")")
        XCTAssertNil(source.nativeDecodeFailureReason)
        XCTAssertGreaterThan(source.metadata.pixelWidth, 0)
        XCTAssertGreaterThan(source.metadata.pixelHeight, 0)

        let pipeline = EditPipeline(source: source)
        var settings = EditSettings.default
        settings.contrast = 12
        settings.vibrance = 10

        let previewStart = CFAbsoluteTimeGetCurrent()
        let previewCI = try pipeline.render(settings, quality: .preview(maxPixelSize: 1600))
        let previewCG = try XCTUnwrap(RenderContext.shared.makeCGImage(previewCI))
        let previewElapsed = CFAbsoluteTimeGetCurrent() - previewStart

        let sourceIsPortrait = source.metadata.pixelHeight > source.metadata.pixelWidth
        XCTAssertEqual(previewCG.height > previewCG.width, sourceIsPortrait)
        print("CR3 mode=\(source.mode), camera=\(source.metadata.cameraModel ?? "nil"), size=\(source.metadata.pixelWidth)x\(source.metadata.pixelHeight), preview=\(previewCG.width)x\(previewCG.height), asShotWB=(\(source.asShotTemperature ?? -1), \(source.asShotTint ?? 0)), previewElapsed=\(String(format: "%.3f", previewElapsed))s")
        XCTAssertLessThan(previewElapsed, 1.5, "Preview render took \(previewElapsed)s, expected < 1.5s")

        let tempDir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        var opts = ExportOptions()
        opts.format = .jpeg
        opts.quality = 0.9
        opts.colorSpace = .sRGB

        let exportStart = CFAbsoluteTimeGetCurrent()
        let exportedURL = try await Exporter.export(source: source, settings: settings, options: opts, toFolder: tempDir)
        let exportElapsed = CFAbsoluteTimeGetCurrent() - exportStart
        print("CR3 JPEG export elapsed=\(String(format: "%.3f", exportElapsed))s -> \(exportedURL.lastPathComponent)")

        let readBack = try readExportedImageInfo(at: exportedURL)
        XCTAssertEqual(readBack.cgImage.width, source.metadata.pixelWidth)
        XCTAssertEqual(readBack.cgImage.height, source.metadata.pixelHeight)
        XCTAssertEqual(readBack.cgImage.height > readBack.cgImage.width, sourceIsPortrait)
        XCTAssertEqual(readBack.cgImage.colorSpace?.name, CGColorSpace.sRGB)
    }

    // MARK: - Portrait Orientation Integration Tests (CR3 CMT1 & EXIF 6 Bitmap)

    func testSyntheticPortraitCR3CMT1Orientation6PipelineAndExport() async throws {
        let tempDir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let sRGB = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let landscapeCG = try makeGradientCGImage(width: 240, height: 160, bitsPerComponent: 8, colorSpace: sRGB)

        let jpegMutable = NSMutableData()
        let jpegDest = try XCTUnwrap(CGImageDestinationCreateWithData(jpegMutable, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(jpegDest, landscapeCG, [kCGImageDestinationLossyCompressionQuality: 0.95] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(jpegDest))
        let landscapeJPEGData = jpegMutable as Data

        let cr3Data = makeSyntheticCR3WithCMT1(jpegPayload: landscapeJPEGData, orientation: 6)
        let cr3URL = tempDir.appendingPathComponent("portrait_cmt1.cr3")
        try cr3Data.write(to: cr3URL)

        let source = try RawImageSource(url: cr3URL)
        XCTAssertEqual(source.mode, .embeddedPreview)
        XCTAssertEqual(source.orientation, .right)
        XCTAssertEqual(source.nativeSize, CGSize(width: 160, height: 240))

        let pipeline = EditPipeline(source: source)

        var settings = EditSettings.default
        settings.contrast = 12
        settings.vibrance = 10

        let previewCI = try pipeline.render(settings, quality: .preview(maxPixelSize: 120))
        XCTAssertLessThan(previewCI.extent.width, previewCI.extent.height)
        XCTAssertEqual(previewCI.extent.width, 80, accuracy: 2)
        XCTAssertEqual(previewCI.extent.height, 120, accuracy: 2)

        let fullCI = try pipeline.render(settings, quality: .full)
        XCTAssertLessThan(fullCI.extent.width, fullCI.extent.height)
        XCTAssertEqual(fullCI.extent.width, 160, accuracy: 1)
        XCTAssertEqual(fullCI.extent.height, 240, accuracy: 1)

        var exportOpts = ExportOptions()
        exportOpts.format = .jpeg
        exportOpts.colorSpace = .sRGB
        let exportDir = tempDir.appendingPathComponent("export", isDirectory: true)
        let exportedURL = try await Exporter.export(source: source, settings: settings, options: exportOpts, toFolder: exportDir)

        let readBack = try readExportedImageInfo(at: exportedURL)
        XCTAssertLessThan(readBack.cgImage.width, readBack.cgImage.height)
        XCTAssertEqual(readBack.cgImage.width, 160)
        XCTAssertEqual(readBack.cgImage.height, 240)
        let topOrient = (readBack.properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue
        XCTAssertTrue(topOrient == nil || topOrient == 1, "Expected exported orientation 1 or nil, got \(String(describing: topOrient))")
        if let tiff = readBack.properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any],
           let tiffOrient = (tiff[kCGImagePropertyTIFFOrientation] as? NSNumber)?.intValue {
            XCTAssertEqual(tiffOrient, 1)
        }
    }

    func testPortraitJPEGEXIFOrientation6BitmapPipelineAndExport() async throws {
        let tempDir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let sRGB = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let landscapeCG = try makeGradientCGImage(width: 240, height: 160, bitsPerComponent: 8, colorSpace: sRGB)
        let jpegURL = tempDir.appendingPathComponent("portrait_exif6.jpg")
        try writeImage(
            landscapeCG,
            to: jpegURL,
            utType: .jpeg,
            properties: [
                kCGImageDestinationLossyCompressionQuality: 0.95,
                kCGImagePropertyOrientation: 6,
                kCGImagePropertyTIFFDictionary: [
                    kCGImagePropertyTIFFMake: "Canon",
                    kCGImagePropertyTIFFModel: "Canon EOS R6",
                    kCGImagePropertyTIFFOrientation: 6
                ]
            ]
        )

        let source = try RawImageSource(url: jpegURL)
        XCTAssertEqual(source.mode, .bitmap)
        XCTAssertEqual(source.orientation, .right)
        XCTAssertEqual(source.nativeSize, CGSize(width: 160, height: 240))

        let pipeline = EditPipeline(source: source)
        var settings = EditSettings.default
        settings.exposure = 0.25
        settings.saturation = 10

        let previewCI = try pipeline.render(settings, quality: .preview(maxPixelSize: 120))
        XCTAssertLessThan(previewCI.extent.width, previewCI.extent.height)
        XCTAssertEqual(previewCI.extent.width, 80, accuracy: 2)
        XCTAssertEqual(previewCI.extent.height, 120, accuracy: 2)

        let fullCI = try pipeline.render(settings, quality: .full)
        XCTAssertLessThan(fullCI.extent.width, fullCI.extent.height)
        XCTAssertEqual(fullCI.extent.width, 160, accuracy: 1)
        XCTAssertEqual(fullCI.extent.height, 240, accuracy: 1)

        var exportOpts = ExportOptions()
        exportOpts.format = .jpeg
        exportOpts.colorSpace = .sRGB
        let exportDir = tempDir.appendingPathComponent("export", isDirectory: true)
        let exportedURL = try await Exporter.export(source: source, settings: settings, options: exportOpts, toFolder: exportDir)

        let readBack = try readExportedImageInfo(at: exportedURL)
        XCTAssertLessThan(readBack.cgImage.width, readBack.cgImage.height)
        XCTAssertEqual(readBack.cgImage.width, 160)
        XCTAssertEqual(readBack.cgImage.height, 240)
        let topOrient = (readBack.properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue
        XCTAssertTrue(topOrient == nil || topOrient == 1, "Expected exported orientation 1 or nil, got \(String(describing: topOrient))")
        if let tiff = readBack.properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any],
           let tiffOrient = (tiff[kCGImagePropertyTIFFOrientation] as? NSNumber)?.intValue {
            XCTAssertEqual(tiffOrient, 1)
        }
    }

    func testSyntheticPortraitCR3CMT1Orientation6WithExplicitJPEGEXIF1() async throws {
        let tempDir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let sRGB = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let landscapeCG = try makeGradientCGImage(width: 240, height: 160, bitsPerComponent: 8, colorSpace: sRGB)

        let jpegMutable = NSMutableData()
        let jpegDest = try XCTUnwrap(CGImageDestinationCreateWithData(jpegMutable, UTType.jpeg.identifier as CFString, 1, nil))
        let jpegProps: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: 0.95,
            kCGImagePropertyOrientation: 1,
            kCGImagePropertyTIFFDictionary: [
                kCGImagePropertyTIFFOrientation: 1
            ]
        ]
        CGImageDestinationAddImage(jpegDest, landscapeCG, jpegProps as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(jpegDest))
        let landscapeJPEGWithEXIF1 = jpegMutable as Data

        let cr3Data = makeSyntheticCR3WithCMT1(jpegPayload: landscapeJPEGWithEXIF1, orientation: 6)
        let cr3URL = tempDir.appendingPathComponent("portrait_cmt1_explicit_exif1.cr3")
        try cr3Data.write(to: cr3URL)

        let source = try RawImageSource(url: cr3URL)
        XCTAssertEqual(source.mode, .embeddedPreview)
        XCTAssertEqual(source.orientation, .right)
        XCTAssertEqual(source.nativeSize, CGSize(width: 160, height: 240))

        let pipeline = EditPipeline(source: source)
        let previewCI = try pipeline.render(.default, quality: .preview(maxPixelSize: 120))
        XCTAssertLessThan(previewCI.extent.width, previewCI.extent.height)
        XCTAssertEqual(previewCI.extent.width, 80, accuracy: 2)
        XCTAssertEqual(previewCI.extent.height, 120, accuracy: 2)

        let fullCI = try pipeline.render(.default, quality: .full)
        XCTAssertLessThan(fullCI.extent.width, fullCI.extent.height)
        XCTAssertEqual(fullCI.extent.width, 160, accuracy: 1)
        XCTAssertEqual(fullCI.extent.height, 240, accuracy: 1)

        let thumb = await ThumbnailService.thumbnail(for: cr3URL, maxPixelSize: 120)
        let unwrappedThumb = try XCTUnwrap(thumb)
        XCTAssertLessThan(unwrappedThumb.width, unwrappedThumb.height)
        XCTAssertEqual(unwrappedThumb.width, 80)
        XCTAssertEqual(unwrappedThumb.height, 120)

        var exportOpts = ExportOptions()
        exportOpts.format = .jpeg
        exportOpts.colorSpace = .sRGB
        let exportDir = tempDir.appendingPathComponent("export", isDirectory: true)
        let exportedURL = try await Exporter.export(source: source, settings: .default, options: exportOpts, toFolder: exportDir)

        let readBack = try readExportedImageInfo(at: exportedURL)
        XCTAssertLessThan(readBack.cgImage.width, readBack.cgImage.height)
        XCTAssertEqual(readBack.cgImage.width, 160)
        XCTAssertEqual(readBack.cgImage.height, 240)
        let topOrient = (readBack.properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue
        XCTAssertTrue(topOrient == nil || topOrient == 1, "Expected exported orientation 1 or nil, got \(String(describing: topOrient))")
    }

    private func makeSyntheticCR3WithCMT1(jpegPayload: Data, orientation: UInt16) -> Data {
        func u16le(_ v: UInt16) -> Data {
            var val = v.littleEndian
            return Data(bytes: &val, count: 2)
        }
        func u32le(_ v: UInt32) -> Data {
            var val = v.littleEndian
            return Data(bytes: &val, count: 4)
        }
        func u32be(_ v: UInt32) -> Data {
            var val = v.bigEndian
            return Data(bytes: &val, count: 4)
        }
        func u64be(_ v: UInt64) -> Data {
            var val = v.bigEndian
            return Data(bytes: &val, count: 8)
        }
        func box(_ type: String, payload: Data) -> Data {
            var out = u32be(UInt32(8 + payload.count))
            out.append(contentsOf: type.utf8.prefix(4))
            out.append(payload)
            return out
        }

        var ftypPayload = Data("crx ".utf8)
        ftypPayload.append(u32be(0))
        ftypPayload.append(contentsOf: "crx isom".utf8)
        let ftyp = box("ftyp", payload: ftypPayload)

        var tiff = Data([0x49, 0x49])
        tiff.append(u16le(0x002A))
        tiff.append(u32le(8))
        tiff.append(u16le(1))
        tiff.append(u16le(0x0112))
        tiff.append(u16le(3))
        tiff.append(u32le(1))
        tiff.append(u16le(orientation))
        tiff.append(u16le(0))
        tiff.append(u32le(0))
        let cmt1 = box("CMT1", payload: tiff)

        let canonUUID: [UInt8] = [
            0x85, 0xc0, 0xb6, 0x87, 0x82, 0x0f, 0x11, 0xe0,
            0x81, 0x11, 0xf4, 0xce, 0x46, 0x2b, 0x6a, 0x48
        ]
        var uuidPayload = Data(canonUUID)
        uuidPayload.append(cmt1)
        let uuidBox = box("uuid", payload: uuidPayload)

        func makeMoov(sampleOffset: UInt64) -> Data {
            var stsdPayload = u32be(0)
            stsdPayload.append(u32be(1))
            stsdPayload.append(box("CRAW", payload: Data(repeating: 0, count: 78)))
            let stsd = box("stsd", payload: stsdPayload)

            var stszPayload = u32be(0)
            stszPayload.append(u32be(0))
            stszPayload.append(u32be(1))
            stszPayload.append(u32be(UInt32(jpegPayload.count)))
            let stsz = box("stsz", payload: stszPayload)

            var co64Payload = u32be(0)
            co64Payload.append(u32be(1))
            co64Payload.append(u64be(sampleOffset))
            let co64 = box("co64", payload: co64Payload)

            let trak = box("trak", payload: box("mdia", payload: box("minf", payload: box("stbl", payload: stsd + stsz + co64))))
            return box("moov", payload: trak + uuidBox)
        }

        let placeholderMoov = makeMoov(sampleOffset: 0)
        let mdatPayloadOffset = UInt64(ftyp.count + placeholderMoov.count + 8)
        let moov = makeMoov(sampleOffset: mdatPayloadOffset)
        let mdat = box("mdat", payload: jpegPayload)
        return ftyp + moov + mdat
    }
}
