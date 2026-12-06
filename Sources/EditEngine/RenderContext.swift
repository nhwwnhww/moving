import CoreGraphics
import CoreImage
import Foundation
import Metal

public final class RenderContext: @unchecked Sendable {
    public static let shared = RenderContext()

    public let ciContext: CIContext

    private init() {
        let workingColorSpace = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)
            ?? CGColorSpaceCreateDeviceRGB()
        let options: [CIContextOption: Any] = [
            .workingColorSpace: workingColorSpace,
            .workingFormat: CIFormat.RGBAh,
            .cacheIntermediates: true,
            .highQualityDownsample: true,
        ]
        if let device = MTLCreateSystemDefaultDevice() {
            self.ciContext = CIContext(mtlDevice: device, options: options)
        } else {
            self.ciContext = CIContext(options: options)
        }
    }

    public func makeCGImage(
        _ image: CIImage,
        colorSpace: CGColorSpace = CGColorSpace(name: CGColorSpace.displayP3)!
    ) -> CGImage? {
        let extent = image.extent
        guard !extent.isEmpty, !extent.isInfinite else {
            return nil
        }
        return ciContext.createCGImage(
            image,
            from: extent,
            format: .RGBA16,
            colorSpace: colorSpace
        )
    }
}
