import CoreGraphics
import CoreImage
import Foundation

public struct Histogram: Sendable, Equatable {
    public var red: [Float]
    public var green: [Float]
    public var blue: [Float]
    public var luminance: [Float]
    public var shadowsClipped: Bool
    public var highlightsClipped: Bool

    public init(
        red: [Float],
        green: [Float],
        blue: [Float],
        luminance: [Float],
        shadowsClipped: Bool,
        highlightsClipped: Bool
    ) {
        self.red = red
        self.green = green
        self.blue = blue
        self.luminance = luminance
        self.shadowsClipped = shadowsClipped
        self.highlightsClipped = highlightsClipped
    }

    public static let empty = Histogram(
        red: [Float](repeating: 0, count: 256),
        green: [Float](repeating: 0, count: 256),
        blue: [Float](repeating: 0, count: 256),
        luminance: [Float](repeating: 0, count: 256),
        shadowsClipped: false,
        highlightsClipped: false
    )
}

public enum HistogramCalculator {
    public static func compute(_ image: CIImage, context: RenderContext = .shared) -> Histogram {
        let extent = image.extent
        guard !extent.isEmpty, !extent.isInfinite, extent.width >= 1, extent.height >= 1 else {
            return .empty
        }

        let maxDimension: CGFloat = 256
        let longEdge = max(extent.width, extent.height)
        let sampledImage: CIImage
        if longEdge > maxDimension {
            let scale = maxDimension / longEdge
            let transform = CGAffineTransform(scaleX: scale, y: scale)
            sampledImage = image
                .transformed(by: transform)
                .cropped(to: CGRect(
                    x: floor(extent.minX * scale),
                    y: floor(extent.minY * scale),
                    width: max(1, floor(extent.width * scale)),
                    height: max(1, floor(extent.height * scale))
                ))
        } else {
            sampledImage = image
        }

        let bounds = sampledImage.extent.integral
        let width = Int(bounds.width)
        let height = Int(bounds.height)
        guard width > 0, height > 0 else {
            return .empty
        }

        let sRGB = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        context.ciContext.render(
            sampledImage,
            toBitmap: &pixels,
            rowBytes: width * 4,
            bounds: bounds,
            format: .RGBA8,
            colorSpace: sRGB
        )

        var rBins = [Int](repeating: 0, count: 256)
        var gBins = [Int](repeating: 0, count: 256)
        var bBins = [Int](repeating: 0, count: 256)
        var lBins = [Int](repeating: 0, count: 256)

        var shadowClipCount = 0
        var highlightClipCount = 0

        let pixelCount = width * height
        for i in 0..<pixelCount {
            let offset = i * 4
            let r = Int(pixels[offset])
            let g = Int(pixels[offset + 1])
            let b = Int(pixels[offset + 2])

            rBins[r] += 1
            gBins[g] += 1
            bBins[b] += 1

            let lum = Int((0.2126 * Double(r) + 0.7152 * Double(g) + 0.0722 * Double(b) + 0.5))
            let clampedLum = min(255, max(0, lum))
            lBins[clampedLum] += 1

            if r == 0 && g == 0 && b == 0 {
                shadowClipCount += 1
            }
            if r == 255 && g == 255 && b == 255 {
                highlightClipCount += 1
            }
        }

        var maxBin = 0
        for bin in 0..<256 {
            maxBin = max(maxBin, rBins[bin], gBins[bin], bBins[bin], lBins[bin])
        }

        guard maxBin > 0 else {
            return .empty
        }

        let invMax = 1.0 / Float(maxBin)
        let red = rBins.map { Float($0) * invMax }
        let green = gBins.map { Float($0) * invMax }
        let blue = bBins.map { Float($0) * invMax }
        let luminance = lBins.map { Float($0) * invMax }

        let clipThreshold = max(0, pixelCount / 1000)
        return Histogram(
            red: red,
            green: green,
            blue: blue,
            luminance: luminance,
            shadowsClipped: shadowClipCount > clipThreshold,
            highlightsClipped: highlightClipCount > clipThreshold
        )
    }
}
