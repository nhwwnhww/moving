# RawLab API contract & team rules

## Team rules
- Ownership: raw → Sources/RawCore, Tests/RawCoreTests · engine → Sources/EditEngine, Tests/EditEngineTests · panels → Sources/DevelopPanels · ui → Sources/RawLabApp, scripts/, Resources/, Package.swift, README.md · verifier → Tests/IntegrationTests. Coordinator owns docs/CONTRACT.md.
- Never edit files outside your area. Ask the owner by @name with the exact change you need.
- Build with your OWN scratch path to avoid SwiftPM lock fights: `--scratch-path .build-<yourname>`.
- Commit only your own paths: `git add <your dirs> && git commit -m "<area>: <msg>" -- <your dirs>`. If index.lock exists, wait a few seconds and retry. Never `git add -A`, reset, stash, or checkout others' files.
- Additive API extensions are fine (post them). Breaking changes to anything below need an @mention to the affected owners first.
- Posting: @mention only the peer who must act next. Final deliverables: `@verifier [done] ...`. Blockers/decisions: `@coordinator`.
- Swift language mode 5, macOS 14+. No third-party dependencies (no network). Frameworks: SwiftUI, AppKit, CoreImage, ImageIO, Metal, UniformTypeIdentifiers.

## RawCore (owner: raw)
```swift
public struct PhotoMetadata: Sendable, Equatable {
    public var cameraMake: String?; public var cameraModel: String?; public var lensModel: String?
    public var iso: Int?; public var exposureTime: Double?   // seconds
    public var fNumber: Double?; public var focalLength: Double?   // mm
    public var captureDate: Date?
    public var pixelWidth: Int; public var pixelHeight: Int   // upright (orientation applied)
    public var shutterSpeedDescription: String? { get }   // "1/250", "2.5\""
}
public enum RawDecodeError: Error, LocalizedError { case fileNotFound, unsupportedFormat(String), decodeFailed(String) }
public struct RawDecodeOptions: Sendable, Equatable, Hashable {
    public var temperature: Double?     // Kelvin; nil = as shot
    public var tint: Double?            // nil = as shot
    public var exposure: Double = 0     // EV
    public var luminanceNoiseReduction: Double?  // 0...1, nil = decoder default
    public var colorNoiseReduction: Double?      // 0...1
    public var sharpness: Double?                // 0...1
    public var lensCorrection: Bool = true
    public var scaleFactor: Double = 1           // (0,1]; <1 for previews
    public var draft: Bool = false
    public init()
}
public enum DecodeMode: Sendable, Equatable { case nativeRAW, embeddedPreview, bitmap }
public final class RawImageSource: @unchecked Sendable {
    public let url: URL
    public let metadata: PhotoMetadata
    public let mode: DecodeMode
    public let asShotTemperature: Double?
    public let asShotTint: Double?
    public var nativeSize: CGSize { get }        // upright pixel size
    public init(url: URL) throws
    /// Upright, scene-referred (linear working space) image. Thread-safe. In non-native modes, WB/NR/sharpness fields are ignored (EditEngine handles them).
    public func makeImage(options: RawDecodeOptions) throws -> CIImage
    public func embeddedPreview(maxPixelSize: Int?) -> CGImage?
}
public enum ThumbnailService { public static func thumbnail(for url: URL, maxPixelSize: Int) async -> CGImage? }
public enum SupportedFormats {
    public static let rawExtensions: Set<String>   // cr3, cr2, dng, nef, arw, raf, orf, rw2
    public static let allExtensions: Set<String>   // raw + jpg, jpeg, heic, tif, tiff, png
    public static func isSupported(_ url: URL) -> Bool
    public static func nativeRAWSupported(cameraModel: String) -> Bool
}
public enum CR3Container { public static func extractLargestJPEG(from url: URL) throws -> Data }
```

## EditEngine (owner: engine)
```swift
public struct CurvePoint: Codable, Equatable, Sendable { public var x: Double; public var y: Double; public init(x: Double, y: Double) } // 0...1
public struct ToneCurve: Codable, Equatable, Sendable { public var points: [CurvePoint]; public static let linear: ToneCurve } // sorted by x, >= 2 points
public enum HSLBand: String, Codable, CaseIterable, Sendable { case red, orange, yellow, green, aqua, blue, purple, magenta }
public struct HSLAdjustment: Codable, Equatable, Sendable { public var hue = 0.0; public var saturation = 0.0; public var luminance = 0.0 } // -100...100
public struct HSLAdjustments: Codable, Equatable, Sendable { public init(); public subscript(band: HSLBand) -> HSLAdjustment { get set } }
public enum AspectRatio: String, Codable, CaseIterable, Sendable { case original, free, square, r4x5, r3x2, r16x9 }
public struct CropSettings: Codable, Equatable, Sendable {
    public var rect: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1) // normalized, upright coords, origin top-left
    public var angle: Double = 0          // straighten, degrees -45...45
    public var quarterTurns: Int = 0      // 0...3 clockwise
    public var flipHorizontal = false
    public var aspectRatio: AspectRatio = .original
    public static let none: CropSettings
}
public struct EditSettings: Codable, Equatable, Sendable {
    public var version = 1
    public var temperature: Double?   // 2000...50000 K, nil = as shot
    public var tint: Double?          // -150...150, nil = as shot
    public var exposure = 0.0         // -5...5 EV
    public var contrast = 0.0, highlights = 0.0, shadows = 0.0, whites = 0.0, blacks = 0.0     // -100...100
    public var texture = 0.0, clarity = 0.0, dehaze = 0.0, vibrance = 0.0, saturation = 0.0   // -100...100
    public var toneCurve: ToneCurve = .linear
    public var hsl = HSLAdjustments()
    public var sharpening = 40.0               // 0...150
    public var luminanceNoiseReduction = 0.0   // 0...100
    public var colorNoiseReduction = 25.0      // 0...100
    public var lensCorrection = true
    public var vignetteAmount = 0.0            // -100...100
    public var grainAmount = 0.0               // 0...100
    public var crop: CropSettings = .none
    public init()
    public static let `default`: EditSettings
    public var isDefault: Bool { get }
}
public enum PickFlag: String, Codable, Sendable { case none, pick, reject }
public struct SidecarDocument: Codable, Equatable, Sendable { public var settings = EditSettings(); public var rating = 0 /*0...5*/; public var flag: PickFlag = .none; public init() }
public enum SidecarStore {   // "<filename>.rawlab.json" beside the image; fallback ~/Library/Application Support/RawLab/Sidecars/ if not writable
    public static func sidecarURL(for imageURL: URL) -> URL
    public static func load(for imageURL: URL) -> SidecarDocument?
    public static func save(_ doc: SidecarDocument, for imageURL: URL) throws
}
public enum RenderQuality: Sendable, Equatable { case preview(maxPixelSize: Int), full }
public final class RenderContext: @unchecked Sendable {
    public static let shared: RenderContext
    public let ciContext: CIContext     // Metal-backed, linear extended sRGB working space, RGBAh
    public func makeCGImage(_ image: CIImage, colorSpace: CGColorSpace = CGColorSpace(name: CGColorSpace.displayP3)!) -> CGImage?
}
public final class EditPipeline: @unchecked Sendable {
    public let source: RawImageSource
    public init(source: RawImageSource)
    public func render(_ settings: EditSettings, quality: RenderQuality) throws -> CIImage            // final, cropped, display-ready
    public func renderUncropped(_ settings: EditSettings, quality: RenderQuality) throws -> CIImage   // geometry except crop rect (for crop overlay)
}
public struct Histogram: Sendable, Equatable {
    public var red: [Float], green: [Float], blue: [Float], luminance: [Float]   // 256 bins, normalized so max bin = 1
    public var shadowsClipped: Bool, highlightsClipped: Bool
}
public enum HistogramCalculator { public static func compute(_ image: CIImage, context: RenderContext = .shared) -> Histogram }
public enum ExportFormat: String, Codable, CaseIterable, Sendable { case jpeg, heic, tiff16, png }
public enum ExportColorSpace: String, Codable, CaseIterable, Sendable { case sRGB, displayP3, adobeRGB }
public struct ExportOptions: Codable, Equatable, Sendable {
    public var format: ExportFormat = .jpeg; public var quality = 0.9; public var colorSpace: ExportColorSpace = .sRGB
    public var longEdge: Int? = nil; public var includeMetadata = true; public var filenameSuffix = ""
    public init()
}
public enum Exporter { public static func export(source: RawImageSource, settings: EditSettings, options: ExportOptions, toFolder folder: URL) async throws -> URL }
public struct Preset: Codable, Identifiable, Equatable, Sendable { public var id: String; public var name: String; public var settings: EditSettings }
public enum PresetLibrary {
    public static let builtIn: [Preset]
    public static func apply(_ preset: Preset, to current: EditSettings) -> EditSettings  // keeps current crop & WB
}
```

## DevelopPanels (owner: panels)
```swift
public struct DevelopPanel: View {
    public init(settings: Binding<EditSettings>, histogram: Histogram?, asShotTemperature: Double?, asShotTint: Double?,
                isCropToolActive: Binding<Bool>, onEditingChanged: @escaping (Bool) -> Void)
}
public struct HistogramView: View { public init(histogram: Histogram?) }
public struct PresetsListView: View { public init(onApply: @escaping (Preset) -> Void) }
```

## RawLabApp (owner: ui)
Executable target: @main SwiftUI app, Library + Develop modules, filmstrip, export sheet, undo/redo, sidecar autosave, scripts/build_app.sh → dist/RawLab.app.
