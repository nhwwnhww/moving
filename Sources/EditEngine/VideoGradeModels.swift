import Foundation

/// Camera/source encoding of a clip (transfer function + gamut + YCbCr matrix family).
public enum VideoInputColorSpace: String, Codable, CaseIterable, Identifiable, Sendable {
    case rec709
    case rec2020
    case canonLog3CinemaGamut
    case canonLog3Rec2020Gamut
    case canonLog3Rec709Gamut

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .rec709: "Rec.709"
        case .rec2020: "Rec.2020"
        case .canonLog3CinemaGamut: "Canon Log 3 / Cinema Gamut"
        case .canonLog3Rec2020Gamut: "Canon Log 3 / BT.2020 Gamut"
        case .canonLog3Rec709Gamut: "Canon Log 3 / BT.709 Gamut"
        }
    }

    public var isLog: Bool {
        switch self {
        case .canonLog3CinemaGamut, .canonLog3Rec2020Gamut, .canonLog3Rec709Gamut: true
        case .rec709, .rec2020: false
        }
    }
}

/// Display-referred viewing/delivery space the grade is encoded into.
public enum VideoOutputColorSpace: String, Codable, CaseIterable, Identifiable, Sendable {
    case rec709
    case displayP3

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .rec709: "Rec.709"
        case .displayP3: "Display P3"
        }
    }
}

/// Where the 3D LUT is applied relative to the color space transform (CST).
public enum LUTPlacement: String, Codable, CaseIterable, Identifiable, Sendable {
    /// LUT consumes the camera-encoded signal (e.g. a C-Log3 -> Rec.709 technical LUT) and replaces the CST.
    case cameraInput
    /// LUT consumes the output-encoded signal after the CST (creative look LUT).
    case outputLook

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .cameraInput: "Camera Input (Technical)"
        case .outputLook: "Output Look (Creative)"
        }
    }
}

public enum LUTInterpolation: String, Codable, CaseIterable, Identifiable, Sendable {
    case tetrahedral
    case trilinear

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .tetrahedral: "Tetrahedral"
        case .trilinear: "Trilinear"
        }
    }
}

/// Optional highlight compression applied after linear gamut mapping when decoding scene-referred Log inputs.
public enum VideoToneMapping: String, Codable, CaseIterable, Identifiable, Sendable {
    /// Pure colorimetric CST without highlight compression.
    case none
    /// C2-continuous tanh shoulder above linear 0.75 preserving 0..0.75 (including 18% grey) identically.
    case softRollOff

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .none: "Off (Exact CST)"
        case .softRollOff: "Highlight Roll-Off"
        }
    }
}

/// Path-only reference to a `.cube` file; the LUT file itself is never copied.
public struct VideoLUTReference: Codable, Equatable, Hashable, Sendable {
    public var originalPath: String
    public var bookmarkData: Data?

    public init(originalPath: String, bookmarkData: Data? = nil) {
        self.originalPath = originalPath
        self.bookmarkData = bookmarkData
    }

    public var displayName: String {
        URL(fileURLWithPath: originalPath).deletingPathExtension().lastPathComponent
    }
}

/// RGB offset + master luminance for a single DaVinci-style Lift/Gamma/Gain wheel.
public struct ColorWheelValue: Codable, Equatable, Sendable {
    public static let valueRange: ClosedRange<Double> = -1.0...1.0
    private static let sqrt3: Double = 1.7320508075688772
    private static let sin60: Double = 0.8660254037844386

    public var red: Double
    public var green: Double
    public var blue: Double
    public var master: Double

    public static let zero = ColorWheelValue()

    public var isZero: Bool { self == .zero }

    public init(red: Double = 0, green: Double = 0, blue: Double = 0, master: Double = 0) {
        self.red = Self.clamp(red)
        self.green = Self.clamp(green)
        self.blue = Self.clamp(blue)
        self.master = Self.clamp(master)
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.red = Self.clamp(try container.decodeIfPresent(Double.self, forKey: .red) ?? 0)
        self.green = Self.clamp(try container.decodeIfPresent(Double.self, forKey: .green) ?? 0)
        self.blue = Self.clamp(try container.decodeIfPresent(Double.self, forKey: .blue) ?? 0)
        self.master = Self.clamp(try container.decodeIfPresent(Double.self, forKey: .master) ?? 0)
    }

    /// Projects RGB offsets onto the SwiftUI `AngularGradient` disc (0° = 3 o'clock Red, clockwise).
    public var wheelOffset: (x: Double, y: Double) {
        let x = (2.0 * red - green - blue) / 3.0
        let y = (green - blue) / Self.sqrt3
        return (x, y)
    }

    /// Sets zero-sum RGB offsets from normalized disc coordinates clamped to the unit circle.
    public mutating func setWheelOffset(x: Double, y: Double) {
        guard x.isFinite, y.isFinite else { return }
        let radius = hypot(x, y)
        let cx = radius > 1.0 ? (x / radius) : x
        let cy = radius > 1.0 ? (y / radius) : y
        self.red = Self.clamp(cx)
        self.green = Self.clamp(-0.5 * cx + Self.sin60 * cy)
        self.blue = Self.clamp(-0.5 * cx - Self.sin60 * cy)
    }

    public mutating func resetRGB() {
        red = 0
        green = 0
        blue = 0
    }

    private static func clamp(_ value: Double) -> Double {
        guard value.isFinite else { return 0 }
        return min(max(value, valueRange.lowerBound), valueRange.upperBound)
    }
}

/// Primary color grading controls (Basic sliders + 3-Way Lift/Gamma/Gain wheels) applied in linear space.
public struct PrimaryGradeSettings: Codable, Equatable, Sendable {
    public static let exposureRange: ClosedRange<Double> = -4.0...4.0
    public static let percentRange: ClosedRange<Double> = -100.0...100.0

    public var exposure: Double
    public var contrast: Double
    public var highlights: Double
    public var shadows: Double
    public var temperature: Double
    public var tint: Double
    public var saturation: Double
    public var lift: ColorWheelValue
    public var gamma: ColorWheelValue
    public var gain: ColorWheelValue

    public static let `default` = PrimaryGradeSettings()

    public var isDefault: Bool { self == .default }

    public var isBasicModified: Bool {
        exposure != 0 || contrast != 0 || highlights != 0 ||
            shadows != 0 || temperature != 0 || tint != 0 || saturation != 0
    }

    public var areWheelsModified: Bool {
        !lift.isZero || !gamma.isZero || !gain.isZero
    }

    public init(
        exposure: Double = 0,
        contrast: Double = 0,
        highlights: Double = 0,
        shadows: Double = 0,
        temperature: Double = 0,
        tint: Double = 0,
        saturation: Double = 0,
        lift: ColorWheelValue = .zero,
        gamma: ColorWheelValue = .zero,
        gain: ColorWheelValue = .zero
    ) {
        self.exposure = Self.clamp(exposure, to: Self.exposureRange)
        self.contrast = Self.clamp(contrast, to: Self.percentRange)
        self.highlights = Self.clamp(highlights, to: Self.percentRange)
        self.shadows = Self.clamp(shadows, to: Self.percentRange)
        self.temperature = Self.clamp(temperature, to: Self.percentRange)
        self.tint = Self.clamp(tint, to: Self.percentRange)
        self.saturation = Self.clamp(saturation, to: Self.percentRange)
        self.lift = lift
        self.gamma = gamma
        self.gain = gain
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.exposure = Self.clamp(try container.decodeIfPresent(Double.self, forKey: .exposure) ?? 0, to: Self.exposureRange)
        self.contrast = Self.clamp(try container.decodeIfPresent(Double.self, forKey: .contrast) ?? 0, to: Self.percentRange)
        self.highlights = Self.clamp(try container.decodeIfPresent(Double.self, forKey: .highlights) ?? 0, to: Self.percentRange)
        self.shadows = Self.clamp(try container.decodeIfPresent(Double.self, forKey: .shadows) ?? 0, to: Self.percentRange)
        self.temperature = Self.clamp(try container.decodeIfPresent(Double.self, forKey: .temperature) ?? 0, to: Self.percentRange)
        self.tint = Self.clamp(try container.decodeIfPresent(Double.self, forKey: .tint) ?? 0, to: Self.percentRange)
        self.saturation = Self.clamp(try container.decodeIfPresent(Double.self, forKey: .saturation) ?? 0, to: Self.percentRange)
        self.lift = try container.decodeIfPresent(ColorWheelValue.self, forKey: .lift) ?? .zero
        self.gamma = try container.decodeIfPresent(ColorWheelValue.self, forKey: .gamma) ?? .zero
        self.gain = try container.decodeIfPresent(ColorWheelValue.self, forKey: .gain) ?? .zero
    }

    public mutating func resetBasic() {
        exposure = 0
        contrast = 0
        highlights = 0
        shadows = 0
        temperature = 0
        tint = 0
        saturation = 0
    }

    public mutating func resetWheels() {
        lift = .zero
        gamma = .zero
        gain = .zero
    }

    private static func clamp(_ value: Double, to range: ClosedRange<Double>) -> Double {
        guard value.isFinite else { return 0 }
        return min(max(value, range.lowerBound), range.upperBound)
    }
}

/// Aspect ratio presets for non-destructive Video `TimelineClip` crop.
public enum VideoCropAspectRatio: String, Codable, CaseIterable, Identifiable, Sendable {
    case original
    case ratio16x9
    case ratio9x16
    case ratio4x3
    case ratio1x1
    case ratio235x1
    case free

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .original: "Original"
        case .ratio16x9: "16:9"
        case .ratio9x16: "9:16"
        case .ratio4x3: "4:3"
        case .ratio1x1: "1:1"
        case .ratio235x1: "2.35:1"
        case .free: "Free"
        }
    }

    public func targetRatio(sourceAspect: Double) -> Double? {
        let safeSource = (sourceAspect.isFinite && sourceAspect > 0.01) ? sourceAspect : (16.0 / 9.0)
        switch self {
        case .original: return safeSource
        case .ratio16x9: return 16.0 / 9.0
        case .ratio9x16: return 9.0 / 16.0
        case .ratio4x3: return 4.0 / 3.0
        case .ratio1x1: return 1.0
        case .ratio235x1: return 2.35
        case .free: return nil
        }
    }
}

/// Normalized `[0, 1]` upright display-space crop rectangle persisted per `TimelineClip`.
public struct VideoCropSettings: Codable, Equatable, Sendable {
    public static let minimumExtent: Double = 0.05
    public static let full = VideoCropSettings()

    public var minX: Double
    public var minY: Double
    public var width: Double
    public var height: Double
    public var aspectPreset: VideoCropAspectRatio

    public var isDefault: Bool {
        !isCropped && aspectPreset == .original
    }

    public var isCropped: Bool {
        minX > 1e-4 || minY > 1e-4 || width < (1.0 - 1e-4) || height < (1.0 - 1e-4)
    }

    public var leftInset: Double { minX }
    public var rightInset: Double { max(0, 1.0 - minX - width) }
    public var topInset: Double { minY }
    public var bottomInset: Double { max(0, 1.0 - minY - height) }

    public init(
        minX: Double = 0,
        minY: Double = 0,
        width: Double = 1,
        height: Double = 1,
        aspectPreset: VideoCropAspectRatio = .original
    ) {
        let clampedX = Self.clamp01(minX, fallback: 0)
        let clampedY = Self.clamp01(minY, fallback: 0)
        let maxW = max(Self.minimumExtent, 1.0 - clampedX)
        let maxH = max(Self.minimumExtent, 1.0 - clampedY)
        let safeX = min(clampedX, 1.0 - Self.minimumExtent)
        let safeY = min(clampedY, 1.0 - Self.minimumExtent)
        let clampedW = min(max(Self.clamp01(width, fallback: 1), Self.minimumExtent), min(1.0 - safeX, maxW))
        let clampedH = min(max(Self.clamp01(height, fallback: 1), Self.minimumExtent), min(1.0 - safeY, maxH))
        self.minX = safeX
        self.minY = safeY
        self.width = clampedW
        self.height = clampedH
        self.aspectPreset = aspectPreset
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let x = try container.decodeIfPresent(Double.self, forKey: .minX) ?? 0
        let y = try container.decodeIfPresent(Double.self, forKey: .minY) ?? 0
        let w = try container.decodeIfPresent(Double.self, forKey: .width) ?? 1
        let h = try container.decodeIfPresent(Double.self, forKey: .height) ?? 1
        let preset = try container.decodeIfPresent(VideoCropAspectRatio.self, forKey: .aspectPreset) ?? .original
        self.init(minX: x, minY: y, width: w, height: h, aspectPreset: preset)
    }

    public static func centered(for preset: VideoCropAspectRatio, sourceAspect: Double) -> VideoCropSettings {
        guard preset != .original else { return .full }
        let safeSource = (sourceAspect.isFinite && sourceAspect > 0.01) ? sourceAspect : (16.0 / 9.0)
        guard let desiredAspect = preset.targetRatio(sourceAspect: safeSource) else {
            return VideoCropSettings(minX: 0, minY: 0, width: 1, height: 1, aspectPreset: .free)
        }
        let normW: Double
        let normH: Double
        if desiredAspect >= safeSource {
            normW = 1.0
            normH = min(1.0, max(minimumExtent, safeSource / desiredAspect))
        } else {
            normH = 1.0
            normW = min(1.0, max(minimumExtent, desiredAspect / safeSource))
        }
        return VideoCropSettings(
            minX: (1.0 - normW) * 0.5,
            minY: (1.0 - normH) * 0.5,
            width: normW,
            height: normH,
            aspectPreset: preset
        )
    }

    public func croppedDimensions(sourceWidth: Int, sourceHeight: Int) -> (width: Int, height: Int) {
        let rawW = max(2, Int((Double(max(2, sourceWidth)) * width).rounded()))
        let rawH = max(2, Int((Double(max(2, sourceHeight)) * height).rounded()))
        return (max(2, rawW - (rawW % 2)), max(2, rawH - (rawH % 2)))
    }

    private static func clamp01(_ value: Double, fallback: Double) -> Double {
        guard value.isFinite else { return fallback }
        return min(max(value, 0), 1)
    }
}

/// Per-clip color management + primary grading + LUT settings. Persisted inside `catalog.json`.
public struct VideoGradeSettings: Codable, Equatable, Sendable {
    public static let lutIntensityRange: ClosedRange<Double> = 0.0...1.0
    public static let defaultLUTIntensity: Double = 1.0

    public var inputSpace: VideoInputColorSpace
    public var outputSpace: VideoOutputColorSpace
    public var toneMapping: VideoToneMapping
    public var primary: PrimaryGradeSettings
    public var lut: VideoLUTReference?
    public var lutIntensity: Double
    public var lutPlacement: LUTPlacement
    public var lutInterpolation: LUTInterpolation

    public static let `default` = VideoGradeSettings()

    public init(
        inputSpace: VideoInputColorSpace = .rec709,
        outputSpace: VideoOutputColorSpace = .rec709,
        toneMapping: VideoToneMapping = .softRollOff,
        primary: PrimaryGradeSettings = .default,
        lut: VideoLUTReference? = nil,
        lutIntensity: Double = VideoGradeSettings.defaultLUTIntensity,
        lutPlacement: LUTPlacement = .outputLook,
        lutInterpolation: LUTInterpolation = .tetrahedral
    ) {
        self.inputSpace = inputSpace
        self.outputSpace = outputSpace
        self.toneMapping = toneMapping
        self.primary = primary
        self.lut = lut
        self.lutIntensity = Self.clampedIntensity(lutIntensity)
        self.lutPlacement = lutPlacement
        self.lutInterpolation = lutInterpolation
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let fallback = VideoGradeSettings.default
        self.inputSpace = try container.decodeIfPresent(VideoInputColorSpace.self, forKey: .inputSpace) ?? fallback.inputSpace
        self.outputSpace = try container.decodeIfPresent(VideoOutputColorSpace.self, forKey: .outputSpace) ?? fallback.outputSpace
        self.toneMapping = try container.decodeIfPresent(VideoToneMapping.self, forKey: .toneMapping) ?? fallback.toneMapping
        self.primary = try container.decodeIfPresent(PrimaryGradeSettings.self, forKey: .primary) ?? fallback.primary
        self.lut = try container.decodeIfPresent(VideoLUTReference.self, forKey: .lut)
        let intensity = try container.decodeIfPresent(Double.self, forKey: .lutIntensity) ?? fallback.lutIntensity
        self.lutIntensity = Self.clampedIntensity(intensity)
        self.lutPlacement = try container.decodeIfPresent(LUTPlacement.self, forKey: .lutPlacement) ?? fallback.lutPlacement
        self.lutInterpolation = try container.decodeIfPresent(LUTInterpolation.self, forKey: .lutInterpolation) ?? fallback.lutInterpolation
    }

    public var isDefault: Bool { self == .default }

    private static func clampedIntensity(_ value: Double) -> Double {
        guard value.isFinite else { return defaultLUTIntensity }
        return min(max(value, lutIntensityRange.lowerBound), lutIntensityRange.upperBound)
    }
}
