import CoreImage
import Foundation

enum ToneCurveLUT {
    /// Evaluates monotone cubic Hermite interpolation (Fritsch-Carlson) for sorted points in [0, 1].
    static func evaluateCurve(_ points: [CurvePoint], at xValues: [Double]) -> [Double] {
        let sorted = sanitizePoints(points)
        guard sorted.count >= 2 else {
            return xValues.map { min(1, max(0, $0)) }
        }

        let n = sorted.count
        var secants = [Double](repeating: 0, count: n - 1)
        for k in 0..<(n - 1) {
            let dx = sorted[k + 1].x - sorted[k].x
            secants[k] = dx > 1e-9 ? (sorted[k + 1].y - sorted[k].y) / dx : 0
        }

        var tangents = [Double](repeating: 0, count: n)
        tangents[0] = secants[0]
        tangents[n - 1] = secants[n - 2]

        if n > 2 {
            for k in 1..<(n - 1) {
                let d0 = secants[k - 1]
                let d1 = secants[k]
                if d0 * d1 <= 0 {
                    tangents[k] = 0
                } else {
                    tangents[k] = 0.5 * (d0 + d1)
                }
            }
        }

        for k in 0..<(n - 1) {
            let dk = secants[k]
            if abs(dk) < 1e-12 {
                tangents[k] = 0
                tangents[k + 1] = 0
            } else {
                let a = tangents[k] / dk
                let b = tangents[k + 1] / dk
                let sq = a * a + b * b
                if sq > 9.0 {
                    let tau = 3.0 / sqrt(sq)
                    tangents[k] = tau * a * dk
                    tangents[k + 1] = tau * b * dk
                }
            }
        }

        var results = [Double]()
        results.reserveCapacity(xValues.count)

        for rawX in xValues {
            let x = min(1.0, max(0.0, rawX))
            if x <= sorted[0].x {
                results.append(min(1.0, max(0.0, sorted[0].y)))
                continue
            }
            if x >= sorted[n - 1].x {
                results.append(min(1.0, max(0.0, sorted[n - 1].y)))
                continue
            }

            // Binary search for segment
            var lo = 0
            var hi = n - 2
            while lo < hi {
                let mid = (lo + hi + 1) / 2
                if sorted[mid].x <= x {
                    lo = mid
                } else {
                    hi = mid - 1
                }
            }

            let x0 = sorted[lo].x
            let x1 = sorted[lo + 1].x
            let h = x1 - x0
            if h < 1e-9 {
                results.append(min(1.0, max(0.0, sorted[lo].y)))
                continue
            }

            let t = (x - x0) / h
            let t2 = t * t
            let t3 = t2 * t

            let h00 = 2.0 * t3 - 3.0 * t2 + 1.0
            let h10 = t3 - 2.0 * t2 + t
            let h01 = -2.0 * t3 + 3.0 * t2
            let h11 = t3 - t2

            let y = h00 * sorted[lo].y
                + h10 * h * tangents[lo]
                + h01 * sorted[lo + 1].y
                + h11 * h * tangents[lo + 1]

            results.append(min(1.0, max(0.0, y)))
        }

        return results
    }

    static func sanitizePoints(_ points: [CurvePoint]) -> [CurvePoint] {
        guard !points.isEmpty else {
            return ToneCurve.linear.points
        }
        let clamped = points
            .map { CurvePoint(x: min(1.0, max(0.0, $0.x)), y: min(1.0, max(0.0, $0.y))) }
            .sorted { $0.x < $1.x }

        var deduped: [CurvePoint] = []
        deduped.reserveCapacity(clamped.count)
        for pt in clamped {
            if let last = deduped.last, abs(pt.x - last.x) < 1e-5 {
                deduped[deduped.count - 1] = pt
            } else {
                deduped.append(pt)
            }
        }
        return deduped.count >= 2 ? deduped : ToneCurve.linear.points
    }

    /// Builds a combined 256-entry RGB curve data buffer for CIColorCurves in sRGB space.
    /// Returns nil when all tone controls are identity.
    static func buildCombinedCurveData(settings: EditSettings, entries: Int = 256) -> Data? {
        let hasContrast = abs(settings.contrast) > 1e-6
        let hasWhites = abs(settings.whites) > 1e-6
        let hasBlacks = abs(settings.blacks) > 1e-6
        let hasPositiveHighlights = settings.highlights > 1e-6
        let hasUserCurve = !settings.toneCurve.isLinear

        guard hasContrast || hasWhites || hasBlacks || hasPositiveHighlights || hasUserCurve else {
            return nil
        }

        let b = settings.blacks / 100.0
        let w = settings.whites / 100.0
        let c = settings.contrast / 100.0
        let hPos = max(0.0, settings.highlights) / 100.0

        var xs = [Double](repeating: 0, count: entries)
        for i in 0..<entries {
            var v = Double(i) / Double(entries - 1)

            // Blacks: affects deep shadows
            if hasBlacks {
                let weight = pow(1.0 - v, 2.5)
                v = min(1.0, max(0.0, v + b * 0.14 * weight))
            }

            // Whites: affects upper highlights
            if hasWhites {
                let weight = pow(v, 2.5)
                v = min(1.0, max(0.0, v + w * 0.16 * weight))
            }

            // Positive highlights (since CIHighlightShadowAdjust caps inputHighlightAmount at 1.0)
            if hasPositiveHighlights {
                let weight = v * v * (1.0 - 0.3 * v)
                v = min(1.0, max(0.0, v + hPos * 0.18 * weight))
            }

            // Contrast: symmetric S-curve around 0.5
            if hasContrast {
                if c > 0 {
                    let sCurve = 0.5 + 0.5 * sin(Double.pi * (v - 0.5))
                    v = v + c * 0.55 * (sCurve - v)
                } else {
                    v = v + (-c) * 0.45 * (0.5 - v)
                }
                v = min(1.0, max(0.0, v))
            }

            xs[i] = v
        }

        let finalValues: [Double]
        if hasUserCurve {
            finalValues = evaluateCurve(settings.toneCurve.points, at: xs)
        } else {
            finalValues = xs
        }

        var rgbFloats = [Float]()
        rgbFloats.reserveCapacity(entries * 3)
        for val in finalValues {
            let f = Float(min(1.0, max(0.0, val)))
            rgbFloats.append(f)
            rgbFloats.append(f)
            rgbFloats.append(f)
        }

        return rgbFloats.withUnsafeBytes { Data($0) }
    }
}
