import EditEngine
import Foundation
import simd

/// Single source of truth for all video color math. The CPU reference functions here define
/// the specification the MSL grading shader must match within half-float tolerance; the matrices
/// are uploaded to the GPU through `GradingUniforms`.
public enum ColorScience {

    // MARK: - Chromaticities (CIE 1931 xy)

    public struct Chromaticity: Sendable, Equatable {
        public let x: Double
        public let y: Double

        public init(x: Double, y: Double) {
            self.x = x
            self.y = y
        }
    }

    public struct Primaries: Sendable, Equatable {
        public let red: Chromaticity
        public let green: Chromaticity
        public let blue: Chromaticity
        public let white: Chromaticity

        public init(
            red: Chromaticity,
            green: Chromaticity,
            blue: Chromaticity,
            white: Chromaticity
        ) {
            self.red = red
            self.green = green
            self.blue = blue
            self.white = white
        }
    }

    public static let whiteD65 = Chromaticity(x: 0.3127, y: 0.3290)

    public static let rec709Primaries = Primaries(
        red: Chromaticity(x: 0.640, y: 0.330),
        green: Chromaticity(x: 0.300, y: 0.600),
        blue: Chromaticity(x: 0.150, y: 0.060),
        white: whiteD65
    )

    public static let rec2020Primaries = Primaries(
        red: Chromaticity(x: 0.708, y: 0.292),
        green: Chromaticity(x: 0.170, y: 0.797),
        blue: Chromaticity(x: 0.131, y: 0.046),
        white: whiteD65
    )

    public static let displayP3Primaries = Primaries(
        red: Chromaticity(x: 0.680, y: 0.320),
        green: Chromaticity(x: 0.265, y: 0.690),
        blue: Chromaticity(x: 0.150, y: 0.060),
        white: whiteD65
    )

    /// Canon Cinema Gamut (Canon white paper), D65 white.
    public static let cinemaGamutPrimaries = Primaries(
        red: Chromaticity(x: 0.740, y: 0.270),
        green: Chromaticity(x: 0.170, y: 1.140),
        blue: Chromaticity(x: 0.080, y: -0.100),
        white: whiteD65
    )

    // MARK: - Matrices

    /// Normalized primary matrix (RGB -> XYZ), SMPTE RP 177.
    public static func rgbToXYZ(_ p: Primaries) -> simd_double3x3 {
        func xyz(_ c: Chromaticity) -> SIMD3<Double> {
            SIMD3(c.x / c.y, 1.0, (1.0 - c.x - c.y) / c.y)
        }
        let primaryMatrix = simd_double3x3(columns: (xyz(p.red), xyz(p.green), xyz(p.blue)))
        let scale = primaryMatrix.inverse * xyz(p.white)
        return simd_double3x3(columns: (
            primaryMatrix.columns.0 * scale.x,
            primaryMatrix.columns.1 * scale.y,
            primaryMatrix.columns.2 * scale.z
        ))
    }

    /// Linear-light gamut conversion `source -> destination` (both D65 white).
    public static func gamutMatrix(from source: Primaries, to destination: Primaries) -> simd_double3x3 {
        if source == destination {
            return matrix_identity_double3x3
        }
        return rgbToXYZ(destination).inverse * rgbToXYZ(source)
    }

    public static func toFloat3x3(_ m: simd_double3x3) -> simd_float3x3 {
        simd_float3x3(columns: (
            SIMD3<Float>(Float(m.columns.0.x), Float(m.columns.0.y), Float(m.columns.0.z)),
            SIMD3<Float>(Float(m.columns.1.x), Float(m.columns.1.y), Float(m.columns.1.z)),
            SIMD3<Float>(Float(m.columns.2.x), Float(m.columns.2.y), Float(m.columns.2.z))
        ))
    }

    // MARK: - YCbCr

    public struct LumaCoefficients: Sendable, Equatable {
        public let kr: Double
        public let kb: Double
        public var kg: Double { 1.0 - kr - kb }

        public init(kr: Double, kb: Double) {
            self.kr = kr
            self.kb = kb
        }

        public var weights: SIMD3<Double> {
            SIMD3(kr, kg, kb)
        }
    }

    public static let bt601Luma = LumaCoefficients(kr: 0.299, kb: 0.114)
    public static let rec709Luma = LumaCoefficients(kr: 0.2126, kb: 0.0722)
    public static let rec2020Luma = LumaCoefficients(kr: 0.2627, kb: 0.0593)
    /// Luminance weights for Display P3 (second row of P3->XYZ normalized primary matrix).
    public static let displayP3Luma = LumaCoefficients(kr: 0.22897456, kb: 0.07928691)

    /// `(Y', Cb, Cr) -> (R', G', B')` with Y' in [0,1] and Cb/Cr in [-0.5, 0.5].
    public static func ycbcrToRGBMatrix(_ k: LumaCoefficients) -> simd_double3x3 {
        let crToR = 2.0 * (1.0 - k.kr)
        let cbToB = 2.0 * (1.0 - k.kb)
        let cbToG = -(2.0 * k.kb * (1.0 - k.kb)) / k.kg
        let crToG = -(2.0 * k.kr * (1.0 - k.kr)) / k.kg
        return simd_double3x3(rows: [
            SIMD3(1.0, 0.0, crToR),
            SIMD3(1.0, cbToG, crToG),
            SIMD3(1.0, cbToB, 0.0),
        ])
    }

    /// Quantization of an N-bit YCbCr signal stored MSB-aligned in an M-bit Metal unorm texture
    /// (e.g. 10-bit in 16-bit `.r16Unorm`/`.rg16Unorm`, 16-bit in `.r16Unorm`, or 8-bit in `.r8Unorm`).
    public struct YCbCrQuantization: Sendable, Equatable {
        /// Multiply a sampled unorm value in `[0, 1]` by this to recover the N-bit integer code value.
        public let codeScale: Double
        public let lumaOffset: Double
        public let lumaRange: Double
        public let chromaOffset: Double
        public let chromaRange: Double
        /// Maps legal-normalized R'G'B' back to `code / maxCode` for log curves defined on full-scale code values.
        public let legalToCodeScale: Double
        public let legalToCodeOffset: Double

        public static func make(bitDepth: Int, storageBitDepth: Int, fullRange: Bool) -> YCbCrQuantization {
            let clampedBitDepth = max(8, min(16, bitDepth))
            let clampedStorage = max(clampedBitDepth, min(16, storageBitDepth))
            let storageMax = Double((1 << clampedStorage) - 1)
            let unusedLowBits = Double(1 << (clampedStorage - clampedBitDepth))
            let maxCode = Double((1 << clampedBitDepth) - 1)
            let step = Double(1 << (clampedBitDepth - 8))
            let chromaCenter = 128.0 * step
            let codeScale = storageMax / unusedLowBits

            if fullRange {
                return YCbCrQuantization(
                    codeScale: codeScale,
                    lumaOffset: 0.0,
                    lumaRange: maxCode,
                    chromaOffset: chromaCenter,
                    chromaRange: maxCode,
                    legalToCodeScale: 1.0,
                    legalToCodeOffset: 0.0
                )
            }
            let blackCode = 16.0 * step
            let lumaSpan = 219.0 * step
            return YCbCrQuantization(
                codeScale: codeScale,
                lumaOffset: blackCode,
                lumaRange: lumaSpan,
                chromaOffset: chromaCenter,
                chromaRange: 224.0 * step,
                legalToCodeScale: lumaSpan / maxCode,
                legalToCodeOffset: blackCode / maxCode
            )
        }
    }

    // MARK: - Canon Log 3 (Canon "Canon Log Gamma Curves" white paper, code-value form)

    /// Constants operate on `t = code / 1023` (full-scale normalized code value).
    /// Linear output is scene reflectance (18% grey -> 0.18) after the 0.9 reflection factor.
    public enum CanonLog3 {
        public static let reflectionFactor = 0.9
        public static let linearSlope = 1.9754798
        public static let linearOffset = 0.12512219
        public static let logScale = 0.36726845
        public static let logGain = 14.98325
        public static let logOffsetHigh = 0.12240537
        public static let logOffsetLow = 0.12783901
        /// Linear-segment bounds in scene-linear (pre-reflection) units.
        public static let linearSegmentBound = 0.014
        /// `t` breakpoints = linearOffset -/+ linearSlope * linearSegmentBound.
        public static let lowBreakpoint = 0.097465473
        public static let highBreakpoint = 0.152778907

        public static func decode(_ t: Double) -> Double {
            let x: Double
            if t < lowBreakpoint {
                x = -(pow(10.0, (logOffsetLow - t) / logScale) - 1.0) / logGain
            } else if t <= highBreakpoint {
                x = (t - linearOffset) / linearSlope
            } else {
                x = (pow(10.0, (t - logOffsetHigh) / logScale) - 1.0) / logGain
            }
            return x * reflectionFactor
        }

        public static func encode(_ linear: Double) -> Double {
            let x = linear / reflectionFactor
            if x < -linearSegmentBound {
                return -logScale * log10(-x * logGain + 1.0) + logOffsetLow
            } else if x <= linearSegmentBound {
                return linearSlope * x + linearOffset
            }
            return logScale * log10(x * logGain + 1.0) + logOffsetHigh
        }
    }

    // MARK: - Highlight Roll-Off

    /// C2-continuous smooth highlight compression mapping `[kneeStart, +inf) -> [kneeStart, 1.0)`
    /// while leaving `[0, kneeStart]` (including 18% middle grey and skin tones) completely untouched.
    public enum SoftHighlightRollOff {
        public static let kneeStart = 0.75
        public static let kneeSpan = 1.0 - kneeStart

        public static func apply(_ linear: Double) -> Double {
            let clamped = max(linear, 0.0)
            guard clamped > kneeStart else { return clamped }
            return kneeStart + kneeSpan * tanh((clamped - kneeStart) / kneeSpan)
        }
    }

    // MARK: - Display Transfer Functions

    /// ITU-R BT.709 / BT.2020 (10-bit) camera OETF.
    public enum Rec709Transfer {
        public static let alpha = 1.099
        public static let beta = 0.018
        public static let exponent = 0.45
        public static let linearGain = 4.5

        public static func oetf(_ linear: Double) -> Double {
            let l = max(linear, 0.0)
            return l < beta ? linearGain * l : alpha * pow(l, exponent) - (alpha - 1.0)
        }

        public static func inverseOETF(_ encoded: Double) -> Double {
            let e = max(encoded, 0.0)
            return e < linearGain * beta ? e / linearGain : pow((e + (alpha - 1.0)) / alpha, 1.0 / exponent)
        }
    }

    /// IEC 61966-2-1 sRGB piecewise transfer (used by Display P3).
    public enum SRGBTransfer {
        public static let alpha = 1.055
        public static let linearThreshold = 0.0031308
        public static let linearGain = 12.92
        public static let gamma = 2.4

        public static func encode(_ linear: Double) -> Double {
            let l = max(linear, 0.0)
            return l <= linearThreshold ? linearGain * l : alpha * pow(l, 1.0 / gamma) - (alpha - 1.0)
        }

        public static func decode(_ encoded: Double) -> Double {
            let e = max(encoded, 0.0)
            return e <= linearThreshold * linearGain ? e / linearGain : pow((e + (alpha - 1.0)) / alpha, gamma)
        }
    }

    // MARK: - Space Lookups & CPU Reference CST

    public static func primaries(for input: VideoInputColorSpace) -> Primaries {
        switch input {
        case .rec709, .canonLog3Rec709Gamut: rec709Primaries
        case .rec2020, .canonLog3Rec2020Gamut: rec2020Primaries
        case .canonLog3CinemaGamut: cinemaGamutPrimaries
        }
    }

    public static func primaries(for output: VideoOutputColorSpace) -> Primaries {
        switch output {
        case .rec709: rec709Primaries
        case .displayP3: displayP3Primaries
        }
    }

    public static func lumaCoefficients(for output: VideoOutputColorSpace) -> LumaCoefficients {
        switch output {
        case .rec709: rec709Luma
        case .displayP3: displayP3Luma
        }
    }

    /// True when input and output spaces are identical display-referred spaces (no CST required).
    public static func isIdentityCST(input: VideoInputColorSpace, output: VideoOutputColorSpace) -> Bool {
        input == .rec709 && output == .rec709
    }

    /// Exact CPU reference of the Color Space Transform stage (excluding 3D LUT).
    public static func evaluateCST(
        rgbPrime: SIMD3<Double>,
        quantization: YCbCrQuantization,
        grade: VideoGradeSettings
    ) -> SIMD3<Double> {
        if isIdentityCST(input: grade.inputSpace, output: grade.outputSpace) {
            return rgbPrime
        }

        let linearInput: SIMD3<Double>
        switch grade.inputSpace {
        case .canonLog3CinemaGamut, .canonLog3Rec2020Gamut, .canonLog3Rec709Gamut:
            let codeNorm = rgbPrime * quantization.legalToCodeScale + SIMD3<Double>(repeating: quantization.legalToCodeOffset)
            linearInput = SIMD3(
                CanonLog3.decode(codeNorm.x),
                CanonLog3.decode(codeNorm.y),
                CanonLog3.decode(codeNorm.z)
            )
        case .rec709, .rec2020:
            linearInput = SIMD3(
                Rec709Transfer.inverseOETF(rgbPrime.x),
                Rec709Transfer.inverseOETF(rgbPrime.y),
                Rec709Transfer.inverseOETF(rgbPrime.z)
            )
        }

        let matrix = gamutMatrix(
            from: primaries(for: grade.inputSpace),
            to: primaries(for: grade.outputSpace)
        )
        var linearOutput = matrix * linearInput

        if grade.inputSpace.isLog && grade.toneMapping == .softRollOff {
            linearOutput = SIMD3(
                SoftHighlightRollOff.apply(linearOutput.x),
                SoftHighlightRollOff.apply(linearOutput.y),
                SoftHighlightRollOff.apply(linearOutput.z)
            )
        }

        switch grade.outputSpace {
        case .rec709:
            return SIMD3(
                Rec709Transfer.oetf(linearOutput.x),
                Rec709Transfer.oetf(linearOutput.y),
                Rec709Transfer.oetf(linearOutput.z)
            )
        case .displayP3:
            return SIMD3(
                SRGBTransfer.encode(linearOutput.x),
                SRGBTransfer.encode(linearOutput.y),
                SRGBTransfer.encode(linearOutput.z)
            )
        }
    }
}
