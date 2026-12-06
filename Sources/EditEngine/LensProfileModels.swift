import CoreGraphics
import Foundation

public enum LensProfileSource: String, Codable, Equatable, Sendable {
    case adobeLCP
    case lensfunXML
    case builtInRAW

    public var badgeLabel: String {
        switch self {
        case .adobeLCP: return "LCP"
        case .lensfunXML: return "Lensfun"
        case .builtInRAW: return "RAW"
        }
    }
}

/// Single optical calibration snapshot at a specific focal length (and optional aperture).
public struct LensCalibrationPoint: Codable, Equatable, Sendable {
    public var focalLength: Double
    public var fNumber: Double?
    public var focusDistance: Double?

    // Normalized pinhole center & focal length (relative to long/short axis convention in .lcp)
    public var focalLengthX: Double
    public var focalLengthY: Double
    public var imageXCenter: Double
    public var imageYCenter: Double

    // Brown-Conrady radial distortion coefficients
    public var k1: Double
    public var k2: Double
    public var k3: Double

    // Radial optical vignetting polynomial coefficients
    public var v1: Double
    public var v2: Double
    public var v3: Double

    // Transverse chromatic aberration (TCA) relative to green channel
    public var caRedScale: Double
    public var caRedK1: Double
    public var caRedK2: Double
    public var caBlueScale: Double
    public var caBlueK1: Double
    public var caBlueK2: Double

    public init(
        focalLength: Double,
        fNumber: Double? = nil,
        focusDistance: Double? = nil,
        focalLengthX: Double = 0.7,
        focalLengthY: Double = 0.7,
        imageXCenter: Double = 0.5,
        imageYCenter: Double = 0.5,
        k1: Double = 0.0,
        k2: Double = 0.0,
        k3: Double = 0.0,
        v1: Double = 0.0,
        v2: Double = 0.0,
        v3: Double = 0.0,
        caRedScale: Double = 1.0,
        caRedK1: Double = 0.0,
        caRedK2: Double = 0.0,
        caBlueScale: Double = 1.0,
        caBlueK1: Double = 0.0,
        caBlueK2: Double = 0.0
    ) {
        self.focalLength = focalLength
        self.fNumber = fNumber
        self.focusDistance = focusDistance
        self.focalLengthX = focalLengthX
        self.focalLengthY = focalLengthY
        self.imageXCenter = imageXCenter
        self.imageYCenter = imageYCenter
        self.k1 = k1
        self.k2 = k2
        self.k3 = k3
        self.v1 = v1
        self.v2 = v2
        self.v3 = v3
        self.caRedScale = caRedScale
        self.caRedK1 = caRedK1
        self.caRedK2 = caRedK2
        self.caBlueScale = caBlueScale
        self.caBlueK1 = caBlueK1
        self.caBlueK2 = caBlueK2
    }
}

public struct LensProfile: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public let source: LensProfileSource
    public let displayName: String
    public let make: String?
    public let cameraModel: String?
    public let lensModel: String
    public let cropFactor: Double
    public let isRawProfile: Bool
    public let filePath: String?
    public let calibrations: [LensCalibrationPoint]

    public init(
        id: String,
        source: LensProfileSource,
        displayName: String,
        make: String? = nil,
        cameraModel: String? = nil,
        lensModel: String,
        cropFactor: Double = 1.0,
        isRawProfile: Bool = true,
        filePath: String? = nil,
        calibrations: [LensCalibrationPoint]
    ) {
        self.id = id
        self.source = source
        self.displayName = displayName
        self.make = make
        self.cameraModel = cameraModel
        self.lensModel = lensModel
        self.cropFactor = cropFactor
        self.isRawProfile = isRawProfile
        self.filePath = filePath
        self.calibrations = calibrations
    }
}

/// Interpolated optical parameters evaluated for a photo's focal length & aperture.
public struct ResolvedLensParameters: Equatable, Sendable {
    public var focalLengthX: Double
    public var focalLengthY: Double
    public var imageXCenter: Double
    public var imageYCenter: Double
    public var k1: Double
    public var k2: Double
    public var k3: Double
    public var v1: Double
    public var v2: Double
    public var v3: Double
    public var caRedScale: Double
    public var caRedK1: Double
    public var caRedK2: Double
    public var caBlueScale: Double
    public var caBlueK1: Double
    public var caBlueK2: Double

    public static let identity = ResolvedLensParameters(
        focalLengthX: 0.7,
        focalLengthY: 0.7,
        imageXCenter: 0.5,
        imageYCenter: 0.5,
        k1: 0, k2: 0, k3: 0,
        v1: 0, v2: 0, v3: 0,
        caRedScale: 1.0, caRedK1: 0, caRedK2: 0,
        caBlueScale: 1.0, caBlueK1: 0, caBlueK2: 0
    )

    public init(
        focalLengthX: Double,
        focalLengthY: Double,
        imageXCenter: Double,
        imageYCenter: Double,
        k1: Double,
        k2: Double,
        k3: Double,
        v1: Double,
        v2: Double,
        v3: Double,
        caRedScale: Double,
        caRedK1: Double,
        caRedK2: Double,
        caBlueScale: Double,
        caBlueK1: Double,
        caBlueK2: Double
    ) {
        self.focalLengthX = focalLengthX
        self.focalLengthY = focalLengthY
        self.imageXCenter = imageXCenter
        self.imageYCenter = imageYCenter
        self.k1 = k1
        self.k2 = k2
        self.k3 = k3
        self.v1 = v1
        self.v2 = v2
        self.v3 = v3
        self.caRedScale = caRedScale
        self.caRedK1 = caRedK1
        self.caRedK2 = caRedK2
        self.caBlueScale = caBlueScale
        self.caBlueK1 = caBlueK1
        self.caBlueK2 = caBlueK2
    }

    public var isIdentity: Bool {
        abs(k1) < 1e-7 && abs(k2) < 1e-7 && abs(k3) < 1e-7 &&
        abs(v1) < 1e-7 && abs(v2) < 1e-7 && abs(v3) < 1e-7 &&
        abs(caRedScale - 1.0) < 1e-7 && abs(caRedK1) < 1e-7 && abs(caRedK2) < 1e-7 &&
        abs(caBlueScale - 1.0) < 1e-7 && abs(caBlueK1) < 1e-7 && abs(caBlueK2) < 1e-7
    }

    /// Computes the minimal zoom-in scale (`>= 1.0`, capped at `1.35`) so all boundary pixels
    /// remain inside `[0, 1]^2` after applying radial distortion with `distortionScale` (1.0 = 100%).
    public func computeAutoScale(distortionScale: Double, aspectRatioWidthOverHeight: Double) -> Double {
        let hasDistortion = abs(distortionScale) > 1e-4 && (abs(k1) > 1e-7 || abs(k2) > 1e-7 || abs(k3) > 1e-7)
        let hasCA = abs(caRedScale - 1.0) > 1e-6 || abs(caBlueScale - 1.0) > 1e-6
        guard hasDistortion || hasCA else { return 1.0 }

        let fx = max(0.15, focalLengthX)
        let fy = max(0.15, focalLengthY)
        let isPortrait = aspectRatioWidthOverHeight < 1.0
        let normX = isPortrait ? fy : fx
        let normY = isPortrait ? fx : fy

        let samples: [Double] = [0.0, 0.25, 0.5, 0.75, 1.0]
        var boundaryPoints: [(Double, Double)] = []
        for t in samples {
            boundaryPoints.append((t, 0.0))
            boundaryPoints.append((t, 1.0))
            boundaryPoints.append((0.0, t))
            boundaryPoints.append((1.0, t))
        }

        let cy = 1.0 - imageYCenter

        func allInside(scale s: Double) -> Bool {
            for (u, v) in boundaryPoints {
                let dx = (u - imageXCenter) / s
                let dy = (v - cy) / s
                let xd = dx / normX
                let yd = dy / normY
                let r2 = xd * xd + yd * yd
                let r4 = r2 * r2
                let r6 = r4 * r2
                let distFactor = 1.0 + distortionScale * (k1 * r2 + k2 * r4 + k3 * r6)

                for chFactor in [distFactor, distFactor * caRedScale, distFactor * caBlueScale] {
                    let srcU = imageXCenter + dx * chFactor
                    let srcV = cy + dy * chFactor
                    if srcU < 0.0 || srcU > 1.0 || srcV < 0.0 || srcV > 1.0 {
                        return false
                    }
                }
            }
            return true
        }

        if allInside(scale: 1.0) {
            return 1.0
        }

        var lo = 1.0
        var hi = 1.35
        if !allInside(scale: hi) {
            return hi
        }
        for _ in 0..<18 {
            let mid = 0.5 * (lo + hi)
            if allInside(scale: mid) {
                hi = mid
            } else {
                lo = mid
            }
        }
        return hi
    }
}

public struct ResolvedLensProfileMatch: Equatable, Sendable {
    public let profile: LensProfile
    public let parameters: ResolvedLensParameters
    public let isAutoMatched: Bool

    public init(profile: LensProfile, parameters: ResolvedLensParameters, isAutoMatched: Bool) {
        self.profile = profile
        self.parameters = parameters
        self.isAutoMatched = isAutoMatched
    }
}
