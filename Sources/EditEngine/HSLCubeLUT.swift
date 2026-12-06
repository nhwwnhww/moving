import Foundation

enum HSLCubeLUT {
    static let dimension = 32

    private static let bandCenters: [(band: HSLBand, center: Double)] = [
        (.red, 0.0),
        (.orange, 30.0),
        (.yellow, 60.0),
        (.green, 120.0),
        (.aqua, 180.0),
        (.blue, 240.0),
        (.purple, 275.0),
        (.magenta, 315.0),
    ]

    static func buildCubeData(for hsl: HSLAdjustments) -> Data {
        let dim = dimension
        let count = dim * dim * dim * 4
        var cube = [Float](repeating: 0, count: count)

        let bandValues = bandCenters.map { ($0.center, hsl[$0.band]) }

        for bIdx in 0..<dim {
            let b = Double(bIdx) / Double(dim - 1)
            for gIdx in 0..<dim {
                let g = Double(gIdx) / Double(dim - 1)
                for rIdx in 0..<dim {
                    let r = Double(rIdx) / Double(dim - 1)

                    let (outR, outG, outB) = adjustPixel(r: r, g: g, b: b, bands: bandValues)
                    let idx = (bIdx * dim * dim + gIdx * dim + rIdx) * 4
                    cube[idx] = Float(outR)
                    cube[idx + 1] = Float(outG)
                    cube[idx + 2] = Float(outB)
                    cube[idx + 3] = 1.0
                }
            }
        }

        return cube.withUnsafeBytes { Data($0) }
    }

    private static func adjustPixel(
        r: Double,
        g: Double,
        b: Double,
        bands: [(Double, HSLAdjustment)]
    ) -> (Double, Double, Double) {
        let (h, s, l) = rgbToHSL(r: r, g: g, b: b)
        guard s > 1e-4 else {
            return (r, g, b)
        }

        let adj = interpolateAdjustment(hue: h, bands: bands)
        if adj.isZero {
            return (r, g, b)
        }

        // Gentle rolloff near neutral gray so grays do not pick up color noise
        let chromaWeight = min(1.0, s / 0.12)

        let newHue = (h + (adj.hue / 100.0) * 30.0 * chromaWeight).truncatingRemainder(dividingBy: 360.0)
        let wrappedHue = newHue < 0 ? newHue + 360.0 : newHue

        let satScale = 1.0 + (adj.saturation / 100.0) * chromaWeight
        let newSat = min(1.0, max(0.0, s * satScale))

        // Mid-luminance weighted shift that preserves pure black and pure white
        let lumBell = 1.0 - abs(2.0 * l - 1.0) * 0.5
        let lumDelta = (adj.luminance / 100.0) * 0.30 * chromaWeight * lumBell
        let newLum = min(1.0, max(0.0, l + lumDelta))

        return hslToRGB(h: wrappedHue, s: newSat, l: newLum)
    }

    private static func interpolateAdjustment(
        hue: Double,
        bands: [(Double, HSLAdjustment)]
    ) -> HSLAdjustment {
        let count = bands.count
        var i0 = count - 1
        var i1 = 0
        var c0 = bands[count - 1].0
        var c1 = bands[0].0 + 360.0

        for i in 0..<(count - 1) {
            if hue >= bands[i].0 && hue < bands[i + 1].0 {
                i0 = i
                i1 = i + 1
                c0 = bands[i].0
                c1 = bands[i + 1].0
                break
            }
        }

        let hAdjusted = hue < bands[0].0 ? hue + 360.0 : hue
        let span = max(1e-6, c1 - c0)
        let t = min(1.0, max(0.0, (hAdjusted - c0) / span))
        let w = t * t * (3.0 - 2.0 * t)

        let a0 = bands[i0].1
        let a1 = bands[i1].1

        return HSLAdjustment(
            hue: a0.hue * (1.0 - w) + a1.hue * w,
            saturation: a0.saturation * (1.0 - w) + a1.saturation * w,
            luminance: a0.luminance * (1.0 - w) + a1.luminance * w
        )
    }

    private static func rgbToHSL(r: Double, g: Double, b: Double) -> (Double, Double, Double) {
        let maxC = max(r, g, b)
        let minC = min(r, g, b)
        let l = 0.5 * (maxC + minC)
        let delta = maxC - minC

        guard delta > 1e-7 else {
            return (0.0, 0.0, l)
        }

        let denom = 1.0 - abs(2.0 * l - 1.0)
        let s = denom > 1e-7 ? min(1.0, delta / denom) : 0.0

        var h: Double
        if maxC == r {
            h = 60.0 * (((g - b) / delta).truncatingRemainder(dividingBy: 6.0))
        } else if maxC == g {
            h = 60.0 * (((b - r) / delta) + 2.0)
        } else {
            h = 60.0 * (((r - g) / delta) + 4.0)
        }
        if h < 0 {
            h += 360.0
        }
        return (h, s, l)
    }

    private static func hslToRGB(h: Double, s: Double, l: Double) -> (Double, Double, Double) {
        guard s > 1e-7 else {
            return (l, l, l)
        }

        let c = (1.0 - abs(2.0 * l - 1.0)) * s
        let hPrime = h / 60.0
        let x = c * (1.0 - abs(hPrime.truncatingRemainder(dividingBy: 2.0) - 1.0))
        let m = l - 0.5 * c

        let (r1, g1, b1): (Double, Double, Double)
        switch hPrime {
        case 0..<1: (r1, g1, b1) = (c, x, 0)
        case 1..<2: (r1, g1, b1) = (x, c, 0)
        case 2..<3: (r1, g1, b1) = (0, c, x)
        case 3..<4: (r1, g1, b1) = (0, x, c)
        case 4..<5: (r1, g1, b1) = (x, 0, c)
        default:    (r1, g1, b1) = (c, 0, x)
        }

        return (
            min(1.0, max(0.0, r1 + m)),
            min(1.0, max(0.0, g1 + m)),
            min(1.0, max(0.0, b1 + m))
        )
    }
}
