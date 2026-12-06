import CoreGraphics
import Foundation

public struct CurvePoint: Codable, Equatable, Sendable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }
}

public struct ToneCurve: Codable, Equatable, Sendable {
    public var points: [CurvePoint]

    public init(points: [CurvePoint] = [CurvePoint(x: 0, y: 0), CurvePoint(x: 1, y: 1)]) {
        self.points = points
    }

    public static let linear = ToneCurve(points: [
        CurvePoint(x: 0, y: 0),
        CurvePoint(x: 1, y: 1),
    ])

    public var isLinear: Bool {
        if points.count == 2,
           abs(points[0].x) < 1e-6, abs(points[0].y) < 1e-6,
           abs(points[1].x - 1) < 1e-6, abs(points[1].y - 1) < 1e-6 {
            return true
        }
        return points.allSatisfy { abs($0.y - $0.x) < 1e-6 }
    }
}

public enum HSLBand: String, Codable, CaseIterable, Sendable {
    case red, orange, yellow, green, aqua, blue, purple, magenta
}

public struct HSLAdjustment: Codable, Equatable, Sendable {
    public var hue: Double
    public var saturation: Double
    public var luminance: Double

    public init(hue: Double = 0.0, saturation: Double = 0.0, luminance: Double = 0.0) {
        self.hue = hue
        self.saturation = saturation
        self.luminance = luminance
    }

    public var isZero: Bool {
        hue == 0.0 && saturation == 0.0 && luminance == 0.0
    }
}

public struct HSLAdjustments: Codable, Equatable, Sendable {
    private var bands: [String: HSLAdjustment] = [:]

    public init() {}

    public subscript(band: HSLBand) -> HSLAdjustment {
        get { bands[band.rawValue] ?? HSLAdjustment() }
        set {
            if newValue.isZero {
                bands.removeValue(forKey: band.rawValue)
            } else {
                bands[band.rawValue] = newValue
            }
        }
    }

    public var isIdentity: Bool {
        bands.isEmpty
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode([String: HSLAdjustment].self)
        var cleaned: [String: HSLAdjustment] = [:]
        for (key, value) in raw where !value.isZero {
            if HSLBand(rawValue: key) != nil {
                cleaned[key] = value
            }
        }
        self.bands = cleaned
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(bands)
    }
}

public enum AspectRatio: String, Codable, CaseIterable, Sendable {
    case original, free, square, r4x5, r3x2, r16x9
}

public struct CropSettings: Codable, Equatable, Sendable {
    public var rect: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1)
    public var angle: Double = 0
    public var quarterTurns: Int = 0
    public var flipHorizontal: Bool = false
    public var aspectRatio: AspectRatio = .original

    public init(
        rect: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1),
        angle: Double = 0,
        quarterTurns: Int = 0,
        flipHorizontal: Bool = false,
        aspectRatio: AspectRatio = .original
    ) {
        self.rect = rect
        self.angle = angle
        self.quarterTurns = quarterTurns
        self.flipHorizontal = flipHorizontal
        self.aspectRatio = aspectRatio
    }

    public static let none = CropSettings()

    public var isIdentityRect: Bool {
        abs(rect.origin.x) < 1e-6 &&
        abs(rect.origin.y) < 1e-6 &&
        abs(rect.size.width - 1) < 1e-6 &&
        abs(rect.size.height - 1) < 1e-6
    }

    public var hasTransformGeometry: Bool {
        ((quarterTurns % 4) + 4) % 4 != 0 || flipHorizontal || abs(angle) > 1e-6
    }

    public var isIdentity: Bool {
        !hasTransformGeometry && isIdentityRect
    }
}

public struct EditSettings: Codable, Equatable, Sendable {
    public var version: Int = 1
    public var temperature: Double? = nil
    public var tint: Double? = nil
    public var exposure: Double = 0.0
    public var contrast: Double = 0.0
    public var highlights: Double = 0.0
    public var shadows: Double = 0.0
    public var whites: Double = 0.0
    public var blacks: Double = 0.0
    public var texture: Double = 0.0
    public var clarity: Double = 0.0
    public var dehaze: Double = 0.0
    public var vibrance: Double = 0.0
    public var saturation: Double = 0.0
    public var toneCurve: ToneCurve = .linear
    public var hsl: HSLAdjustments = HSLAdjustments()
    public var sharpening: Double = 40.0
    public var luminanceNoiseReduction: Double = 0.0
    public var colorNoiseReduction: Double = 25.0
    public var lensCorrection: Bool = true
    public var vignetteAmount: Double = 0.0
    public var grainAmount: Double = 0.0
    public var crop: CropSettings = .none

    public init() {}

    public static let `default` = EditSettings()

    public var isDefault: Bool {
        self == Self.default
    }
}

public enum PickFlag: String, Codable, Sendable {
    case none, pick, reject
}

public struct SidecarDocument: Codable, Equatable, Sendable {
    public var settings: EditSettings
    public var rating: Int
    public var flag: PickFlag

    public init(settings: EditSettings = EditSettings(), rating: Int = 0, flag: PickFlag = .none) {
        self.settings = settings
        self.rating = rating
        self.flag = flag
    }
}

public enum RenderQuality: Sendable, Equatable {
    case preview(maxPixelSize: Int)
    case full
}

public enum ExportFormat: String, Codable, CaseIterable, Sendable {
    case jpeg, heic, tiff16, png
}

public enum ExportColorSpace: String, Codable, CaseIterable, Sendable {
    case sRGB, displayP3, adobeRGB
}

public struct ExportOptions: Codable, Equatable, Sendable {
    public var format: ExportFormat = .jpeg
    public var quality: Double = 0.9
    public var colorSpace: ExportColorSpace = .sRGB
    public var longEdge: Int? = nil
    public var includeMetadata: Bool = true
    public var filenameSuffix: String = ""

    public init() {}
}

public struct Preset: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var settings: EditSettings

    public init(id: String, name: String, settings: EditSettings) {
        self.id = id
        self.name = name
        self.settings = settings
    }
}
