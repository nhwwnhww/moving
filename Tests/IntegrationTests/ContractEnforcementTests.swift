import CoreGraphics
import CoreImage
import EditEngine
import Foundation
import RawCore
import XCTest

/// Compile-time and runtime enforcement of RawCore & EditEngine public contracts and architectural lints.
final class ContractEnforcementTests: XCTestCase {
    func testCompileTimeContractSignatures() {
        // RawCore types
        let meta = PhotoMetadata(
            cameraMake: "Canon",
            cameraModel: "Canon EOS R6 V",
            lensModel: nil,
            iso: 100,
            exposureTime: 0.004,
            fNumber: 4.0,
            focalLength: 50.0,
            captureDate: nil,
            pixelWidth: 100,
            pixelHeight: 100
        )
        let _: String? = meta.shutterSpeedDescription

        let _: RawDecodeError = .fileNotFound
        let _: RawDecodeError = .unsupportedFormat("cr3")
        let _: RawDecodeError = .decodeFailed("reason")

        var decodeOpts = RawDecodeOptions()
        decodeOpts.temperature = 5500
        decodeOpts.tint = 0
        decodeOpts.exposure = 0
        decodeOpts.luminanceNoiseReduction = 0
        decodeOpts.colorNoiseReduction = 0.25
        decodeOpts.sharpness = 0.4
        decodeOpts.lensCorrection = true
        decodeOpts.scaleFactor = 1.0
        decodeOpts.draft = false

        let _: [DecodeMode] = [.nativeRAW, .embeddedPreview, .bitmap]
        let _: (URL) throws -> RawImageSource = RawImageSource.init(url:)
        let _: (RawImageSource) -> (RawDecodeOptions) throws -> CIImage = RawImageSource.makeImage(options:)
        let _: (RawImageSource) -> (Int?) -> CGImage? = RawImageSource.embeddedPreview(maxPixelSize:)
        let _: (URL, Int) async -> CGImage? = ThumbnailService.thumbnail(for:maxPixelSize:)
        let _: Set<String> = SupportedFormats.rawExtensions
        let _: Set<String> = SupportedFormats.allExtensions
        let _: (URL) -> Bool = SupportedFormats.isSupported(_:)
        let _: (String) -> Bool = SupportedFormats.nativeRAWSupported(cameraModel:)
        let _: (URL) throws -> Data = CR3Container.extractLargestJPEG(from:)
        let _: (URL) -> Int? = CR3Container.orientation(from:)

        // EditEngine types
        let pt = CurvePoint(x: 0.5, y: 0.5)
        let curve = ToneCurve(points: [CurvePoint(x: 0, y: 0), pt, CurvePoint(x: 1, y: 1)])
        let _: ToneCurve = .linear
        let _: [HSLBand] = HSLBand.allCases
        var hsl = HSLAdjustments()
        hsl[.red] = HSLAdjustment(hue: 0, saturation: 0, luminance: 0)
        let _: [AspectRatio] = AspectRatio.allCases
        let _: CropSettings = .none

        var settings = EditSettings.default
        settings.toneCurve = curve
        settings.hsl = hsl
        let _: Bool = settings.isDefault

        let _: [PickFlag] = [.none, .pick, .reject]
        let doc = SidecarDocument()
        let _: Int = doc.rating
        let _: (URL) -> URL = SidecarStore.sidecarURL(for:)
        let _: (URL) -> SidecarDocument? = SidecarStore.load(for:)
        let _: (SidecarDocument, URL) throws -> Void = SidecarStore.save(_:for:)
        let _: (URL) throws -> Void = SidecarStore.prepareStorageDirectory(_:)

        let _: [RenderQuality] = [.preview(maxPixelSize: 1024), .full]
        let ctx: RenderContext = .shared
        let _: CIContext = ctx.ciContext
        let _: (CIImage, CGColorSpace) -> CGImage? = ctx.makeCGImage(_:colorSpace:)
        let _: (RawImageSource) -> EditPipeline = EditPipeline.init(source:)
        let _: (EditPipeline) -> (EditSettings, RenderQuality) throws -> CIImage = EditPipeline.render(_:quality:)
        let _: (EditPipeline) -> (EditSettings, RenderQuality) throws -> CIImage = EditPipeline.renderUncropped(_:quality:)

        let _: (CIImage, RenderContext) -> Histogram = HistogramCalculator.compute(_:context:)
        let _: [ExportFormat] = ExportFormat.allCases
        let _: [ExportColorSpace] = ExportColorSpace.allCases
        let _: ExportOptions = ExportOptions()
        let _: (RawImageSource, EditSettings, ExportOptions, URL) async throws -> URL = Exporter.export(source:settings:options:toFolder:)
        let _: [Preset] = PresetLibrary.builtIn
        let _: (Preset, EditSettings) -> EditSettings = PresetLibrary.apply(_:to:)
    }

    func testLintScriptPasses() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let lintURL = repoRoot.appendingPathComponent("scripts/lint.sh")
        XCTAssertTrue(FileManager.default.fileExists(atPath: lintURL.path), "Missing scripts/lint.sh")

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = [lintURL.path]
        process.currentDirectoryURL = repoRoot

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        process.waitUntilExit()

        let output = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        XCTAssertEqual(process.terminationStatus, 0, "lint.sh failed:\n\(output)")
    }
}
