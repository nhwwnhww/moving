import Foundation
import CoreImage

public struct PhotoMetadata: Sendable, Equatable {
    public var cameraMake: String?
    public var cameraModel: String?
    public var lensModel: String?
    public var iso: Int?
    public var exposureTime: Double?   // seconds
    public var fNumber: Double?
    public var focalLength: Double?    // mm
    public var captureDate: Date?
    public var pixelWidth: Int
    public var pixelHeight: Int        // upright (orientation applied)

    public init(
        cameraMake: String? = nil,
        cameraModel: String? = nil,
        lensModel: String? = nil,
        iso: Int? = nil,
        exposureTime: Double? = nil,
        fNumber: Double? = nil,
        focalLength: Double? = nil,
        captureDate: Date? = nil,
        pixelWidth: Int = 0,
        pixelHeight: Int = 0
    ) {
        self.cameraMake = cameraMake
        self.cameraModel = cameraModel
        self.lensModel = lensModel
        self.iso = iso
        self.exposureTime = exposureTime
        self.fNumber = fNumber
        self.focalLength = focalLength
        self.captureDate = captureDate
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
    }

    public var displayCameraName: String? {
        let trimmedMake = cameraMake?.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedModel = cameraModel?.trimmingCharacters(in: .whitespacesAndNewlines)
        let make = (trimmedMake?.isEmpty == false) ? trimmedMake : nil
        let model = (trimmedModel?.isEmpty == false) ? trimmedModel : nil

        switch (make, model) {
        case let (make?, model?):
            if model.localizedCaseInsensitiveContains(make) {
                return model
            }
            return "\(make) \(model)"
        case let (nil, model?):
            return model
        case let (make?, nil):
            return make
        case (nil, nil):
            return nil
        }
    }

    public var shutterSpeedDescription: String? {
        guard let t = exposureTime, t > 0 else { return nil }
        if t >= 0.5 {
            let rounded = (t * 10).rounded() / 10
            if abs(rounded - rounded.rounded()) < 0.05 {
                return "\(Int(rounded.rounded()))\""
            }
            return String(format: "%.1f\"", rounded)
        }
        let denom = Int((1.0 / t).rounded())
        return "1/\(max(1, denom))"
    }
}

public enum RawDecodeError: Error, LocalizedError, Sendable, Equatable {
    case fileNotFound
    case unsupportedFormat(String)
    case decodeFailed(String)

    public var errorDescription: String? {
        switch self {
        case .fileNotFound:
            return "Image file not found."
        case .unsupportedFormat(let ext):
            return "Unsupported image format: \(ext)"
        case .decodeFailed(let reason):
            return "Failed to decode image: \(reason)"
        }
    }
}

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

    public init() {}
}

public enum DecodeMode: Sendable, Equatable {
    case nativeRAW
    case embeddedPreview
    case bitmap
}

public enum SupportedFormats {
    public static let rawExtensions: Set<String> = [
        "cr3", "cr2", "dng", "nef", "arw", "raf", "orf", "rw2"
    ]
    public static let allExtensions: Set<String> = rawExtensions.union([
        "jpg", "jpeg", "heic", "tif", "tiff", "png"
    ])

    public static func isSupported(_ url: URL) -> Bool {
        allExtensions.contains(url.pathExtension.lowercased())
    }

    public static func nativeRAWSupported(cameraModel: String) -> Bool {
        let query = cameraModel.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return false }
        let normalizedQuery = query
            .replacingOccurrences(of: "mark ii", with: "m2")
            .replacingOccurrences(of: "mark iii", with: "m3")
            .replacingOccurrences(of: "mark iv", with: "m4")

        return CIRAWFilter.supportedCameraModels.contains { model in
            let m = model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !m.isEmpty else { return false }
            if m.contains(query) || query.contains(m) {
                return true
            }
            let normalizedModel = m
                .replacingOccurrences(of: "mark ii", with: "m2")
                .replacingOccurrences(of: "mark iii", with: "m3")
                .replacingOccurrences(of: "mark iv", with: "m4")
            return normalizedModel.contains(normalizedQuery) || normalizedQuery.contains(normalizedModel)
        }
    }
}
