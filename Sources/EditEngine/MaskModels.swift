import Foundation

public enum MaskKind: String, Codable, CaseIterable, Sendable {
    case subject
    case background
    case people
    case sky

    public var defaultName: String {
        switch self {
        case .subject: return "Subject"
        case .background: return "Background"
        case .people: return "People"
        case .sky: return "Sky"
        }
    }

    public var systemImageName: String {
        switch self {
        case .subject: return "person.crop.rectangle"
        case .background: return "square.dashed.inset.filled"
        case .people: return "person.2"
        case .sky: return "cloud.sun"
        }
    }
}

/// Independent per-mask local develop adjustments.
public struct LocalAdjustments: Codable, Equatable, Sendable {
    public var temperature: Double = 0.0   // -100 ... +100
    public var tint: Double = 0.0          // -100 ... +100
    public var exposure: Double = 0.0      // -4.0 ... +4.0 EV
    public var contrast: Double = 0.0      // -100 ... +100
    public var highlights: Double = 0.0    // -100 ... +100
    public var shadows: Double = 0.0       // -100 ... +100
    public var whites: Double = 0.0        // -100 ... +100
    public var blacks: Double = 0.0        // -100 ... +100
    public var saturation: Double = 0.0    // -100 ... +100
    public var clarity: Double = 0.0       // -100 ... +100

    public init(
        temperature: Double = 0.0,
        tint: Double = 0.0,
        exposure: Double = 0.0,
        contrast: Double = 0.0,
        highlights: Double = 0.0,
        shadows: Double = 0.0,
        whites: Double = 0.0,
        blacks: Double = 0.0,
        saturation: Double = 0.0,
        clarity: Double = 0.0
    ) {
        self.temperature = temperature
        self.tint = tint
        self.exposure = exposure
        self.contrast = contrast
        self.highlights = highlights
        self.shadows = shadows
        self.whites = whites
        self.blacks = blacks
        self.saturation = saturation
        self.clarity = clarity
    }

    public static let `default` = LocalAdjustments()

    public var isDefault: Bool {
        self == Self.default
    }

    private enum CodingKeys: String, CodingKey {
        case temperature, tint, exposure, contrast, highlights, shadows, whites, blacks, saturation, clarity
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.temperature = try c.decodeIfPresent(Double.self, forKey: .temperature) ?? 0.0
        self.tint = try c.decodeIfPresent(Double.self, forKey: .tint) ?? 0.0
        self.exposure = try c.decodeIfPresent(Double.self, forKey: .exposure) ?? 0.0
        self.contrast = try c.decodeIfPresent(Double.self, forKey: .contrast) ?? 0.0
        self.highlights = try c.decodeIfPresent(Double.self, forKey: .highlights) ?? 0.0
        self.shadows = try c.decodeIfPresent(Double.self, forKey: .shadows) ?? 0.0
        self.whites = try c.decodeIfPresent(Double.self, forKey: .whites) ?? 0.0
        self.blacks = try c.decodeIfPresent(Double.self, forKey: .blacks) ?? 0.0
        self.saturation = try c.decodeIfPresent(Double.self, forKey: .saturation) ?? 0.0
        self.clarity = try c.decodeIfPresent(Double.self, forKey: .clarity) ?? 0.0
    }
}

public struct MaskLayer: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var name: String
    public var kind: MaskKind
    public var maskCacheKey: String
    public var isEnabled: Bool
    public var isInverted: Bool
    public var feather: Double      // 0 ... 100
    public var opacity: Double      // 0 ... 100
    public var adjustments: LocalAdjustments

    public init(
        id: UUID = UUID(),
        name: String,
        kind: MaskKind,
        maskCacheKey: String,
        isEnabled: Bool = true,
        isInverted: Bool = false,
        feather: Double = 0.0,
        opacity: Double = 100.0,
        adjustments: LocalAdjustments = .default
    ) {
        self.id = id
        self.name = name
        self.kind = kind
        self.maskCacheKey = maskCacheKey
        self.isEnabled = isEnabled
        self.isInverted = isInverted
        self.feather = feather
        self.opacity = opacity
        self.adjustments = adjustments
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, kind, maskCacheKey, isEnabled, isInverted, feather, opacity, adjustments
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        let decodedKind = try c.decodeIfPresent(MaskKind.self, forKey: .kind) ?? .subject
        self.kind = decodedKind
        self.name = try c.decodeIfPresent(String.self, forKey: .name) ?? decodedKind.defaultName
        self.maskCacheKey = try c.decodeIfPresent(String.self, forKey: .maskCacheKey) ?? ""
        self.isEnabled = try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        self.isInverted = try c.decodeIfPresent(Bool.self, forKey: .isInverted) ?? (decodedKind == .background)
        self.feather = try c.decodeIfPresent(Double.self, forKey: .feather) ?? 0.0
        self.opacity = try c.decodeIfPresent(Double.self, forKey: .opacity) ?? 100.0
        self.adjustments = try c.decodeIfPresent(LocalAdjustments.self, forKey: .adjustments) ?? .default
    }
}
