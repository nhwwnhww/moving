import CoreGraphics
import CoreImage
import Foundation

/// GPU overlay highlighting clipped highlights in red and crushed shadows in blue for canvas inspection.
public enum ClippingOverlayRenderer {
    public static func apply(
        to image: CIImage,
        showHighlights: Bool,
        showShadows: Bool
    ) -> CIImage {
        guard showHighlights || showShadows,
              !image.extent.isEmpty,
              !image.extent.isInfinite else {
            return image
        }

        let extent = image.extent
        let srgb = image.applyingFilter("CILinearToSRGBToneCurve")
        var current = image

        if showShadows {
            if let shadowOverlay = makeThresholdOverlay(
                from: srgb,
                componentFilter: "CIMinimumComponent",
                slope: -1000.0,
                bias: 4.0,
                tintRGBA: (0.12, 0.45, 0.95, 0.90),
                extent: extent
            ) {
                current = shadowOverlay.composited(over: current).cropped(to: extent)
            }
        }

        if showHighlights {
            if let highlightOverlay = makeThresholdOverlay(
                from: srgb,
                componentFilter: "CIMaximumComponent",
                slope: 1000.0,
                bias: -992.0,
                tintRGBA: (0.95, 0.12, 0.10, 0.90),
                extent: extent
            ) {
                current = highlightOverlay.composited(over: current).cropped(to: extent)
            }
        }

        return current
    }

    public static func apply(
        to cgImage: CGImage,
        showHighlights: Bool,
        showShadows: Bool,
        context: RenderContext = .shared
    ) -> CGImage? {
        guard showHighlights || showShadows else { return cgImage }
        let input = CIImage(cgImage: cgImage)
        let output = apply(to: input, showHighlights: showHighlights, showShadows: showShadows)
        let colorSpace = cgImage.colorSpace ?? CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
        return context.makeCGImage(output, from: output.extent, colorSpace: colorSpace)
    }

    private static func makeThresholdOverlay(
        from srgbImage: CIImage,
        componentFilter: String,
        slope: CGFloat,
        bias: CGFloat,
        tintRGBA: (CGFloat, CGFloat, CGFloat, CGFloat),
        extent: CGRect
    ) -> CIImage? {
        let component = srgbImage.applyingFilter(componentFilter)
        let thresholded = component.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: slope, y: 0, z: 0, w: 0),
            "inputGVector": CIVector(x: slope, y: 0, z: 0, w: 0),
            "inputBVector": CIVector(x: slope, y: 0, z: 0, w: 0),
            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
            "inputBiasVector": CIVector(x: bias, y: bias, z: bias, w: 0)
        ])
        let clamped = thresholded.applyingFilter("CIColorClamp", parameters: [
            "inputMinComponents": CIVector(x: 0, y: 0, z: 0, w: 0),
            "inputMaxComponents": CIVector(x: 1, y: 1, z: 1, w: 1)
        ])
        let maskAlpha = clamped.applyingFilter("CIMaskToAlpha")
        // Output is valid premultiplied RGBA when RGB is multiplied by alpha factor (tintRGBA.3)
        let tinted = maskAlpha.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: tintRGBA.0 * tintRGBA.3, y: 0, z: 0, w: 0),
            "inputGVector": CIVector(x: 0, y: tintRGBA.1 * tintRGBA.3, z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: tintRGBA.2 * tintRGBA.3, w: 0),
            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: tintRGBA.3),
            "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: 0)
        ])
        return tinted.cropped(to: extent)
    }
}
