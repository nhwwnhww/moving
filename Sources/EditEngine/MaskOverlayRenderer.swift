import CoreGraphics
import CoreImage
import Foundation

/// Prepares grayscale mask layers (scale, invert, feather, opacity) and renders Rubylith red canvas previews.
public enum MaskOverlayRenderer {
    public static func preparedMask(
        _ rawMask: CIImage,
        targetExtent: CGRect,
        isInverted: Bool,
        feather: Double,
        opacity: Double,
        scaleFactor: Double
    ) -> CIImage {
        guard !targetExtent.isEmpty,
              !rawMask.extent.isEmpty,
              rawMask.extent.width > 0,
              rawMask.extent.height > 0 else {
            return rawMask.cropped(to: targetExtent)
        }

        var normalized = rawMask
        if normalized.extent.origin != .zero {
            normalized = normalized.transformed(
                by: CGAffineTransform(
                    translationX: -normalized.extent.origin.x,
                    y: -normalized.extent.origin.y
                )
            )
        }

        let sx = targetExtent.width / normalized.extent.width
        let sy = targetExtent.height / normalized.extent.height
        var current = normalized
            .transformed(by: CGAffineTransform(scaleX: sx, y: sy))

        if targetExtent.origin != .zero {
            current = current.transformed(
                by: CGAffineTransform(translationX: targetExtent.origin.x, y: targetExtent.origin.y)
            )
        }
        current = current.cropped(to: targetExtent)

        if isInverted, let invert = CIFilter(name: "CIColorInvert") {
            invert.setValue(current, forKey: kCIInputImageKey)
            if let out = invert.outputImage {
                current = out.cropped(to: targetExtent)
            }
        }

        if feather > 0.01 {
            let clampedFeather = min(100.0, max(0.0, feather))
            let sigma = (clampedFeather / 100.0) * 35.0 * max(0.15, scaleFactor)
            if let blur = CIFilter(name: "CIGaussianBlur") {
                blur.setValue(current.clampedToExtent(), forKey: kCIInputImageKey)
                blur.setValue(sigma, forKey: kCIInputRadiusKey)
                if let out = blur.outputImage {
                    current = out.cropped(to: targetExtent)
                }
            }
        }

        let op = CGFloat(min(1.0, max(0.0, opacity / 100.0)))
        if op < 0.999, let matrix = CIFilter(name: "CIColorMatrix") {
            matrix.setValue(current, forKey: kCIInputImageKey)
            matrix.setValue(CIVector(x: op, y: 0, z: 0, w: 0), forKey: "inputRVector")
            matrix.setValue(CIVector(x: 0, y: op, z: 0, w: 0), forKey: "inputGVector")
            matrix.setValue(CIVector(x: 0, y: 0, z: op, w: 0), forKey: "inputBVector")
            matrix.setValue(CIVector(x: 0, y: 0, z: 0, w: 1), forKey: "inputAVector")
            matrix.setValue(CIVector(x: 0, y: 0, z: 0, w: 0), forKey: "inputBiasVector")
            if let out = matrix.outputImage {
                current = out.cropped(to: targetExtent)
            }
        }

        return current.applyingFilter("CIColorClamp", parameters: [
            "inputMinComponents": CIVector(x: 0, y: 0, z: 0, w: 0),
            "inputMaxComponents": CIVector(x: 1, y: 1, z: 1, w: 1)
        ]).cropped(to: targetExtent)
    }

    /// Composites a semi-transparent Rubylith red mask overlay over `image` purely on GPU
    /// using the layer's invert/feather/opacity and the active crop/rotation geometry.
    public static func applyRubylith(
        to image: CIImage,
        mask: MaskLayer,
        crop: CropSettings,
        baseDirectory: URL? = SidecarStore.storageDirectory
    ) -> CIImage {
        let targetExtent = image.extent
        guard !targetExtent.isEmpty,
              !targetExtent.isInfinite,
              let rawMask = MaskStore.loadMaskCIImage(forKey: mask.maskCacheKey, in: baseDirectory) else {
            return image
        }

        let rawScale = min(1.0, max(0.2, Double(max(rawMask.extent.width, rawMask.extent.height)) / 2000.0))
        var prepared = preparedMask(
            rawMask,
            targetExtent: rawMask.extent,
            isInverted: mask.isInverted,
            feather: mask.feather,
            opacity: mask.opacity,
            scaleFactor: rawScale
        )

        prepared = EditPipeline.applyPreCropGeometry(prepared, crop: crop)
        prepared = EditPipeline.applyCropRect(prepared, crop: crop)

        guard !prepared.extent.isEmpty else {
            return image
        }

        if prepared.extent.origin != .zero {
            prepared = prepared.transformed(
                by: CGAffineTransform(translationX: -prepared.extent.origin.x, y: -prepared.extent.origin.y)
            )
        }
        let sx = targetExtent.width / max(1.0, prepared.extent.width)
        let sy = targetExtent.height / max(1.0, prepared.extent.height)
        var alignedMask = prepared.transformed(by: CGAffineTransform(scaleX: sx, y: sy))
        if targetExtent.origin != .zero {
            alignedMask = alignedMask.transformed(
                by: CGAffineTransform(translationX: targetExtent.origin.x, y: targetExtent.origin.y)
            )
        }
        alignedMask = alignedMask.cropped(to: targetExtent)

        let maxAlpha: CGFloat = 0.52
        guard let tintFilter = CIFilter(name: "CIColorMatrix") else {
            return image
        }
        tintFilter.setValue(alignedMask, forKey: kCIInputImageKey)
        // Premultiplied Rubylith red driven directly by linear mask R channel
        tintFilter.setValue(CIVector(x: 0.95 * maxAlpha, y: 0, z: 0, w: 0), forKey: "inputRVector")
        tintFilter.setValue(CIVector(x: 0.10 * maxAlpha, y: 0, z: 0, w: 0), forKey: "inputGVector")
        tintFilter.setValue(CIVector(x: 0.12 * maxAlpha, y: 0, z: 0, w: 0), forKey: "inputBVector")
        tintFilter.setValue(CIVector(x: maxAlpha, y: 0, z: 0, w: 0), forKey: "inputAVector")
        tintFilter.setValue(CIVector(x: 0, y: 0, z: 0, w: 0), forKey: "inputBiasVector")

        guard let redOverlay = tintFilter.outputImage?.cropped(to: targetExtent) else {
            return image
        }
        return redOverlay.composited(over: image).cropped(to: targetExtent)
    }

    /// Composites a semi-transparent Rubylith red mask overlay over `cgImage` using the layer's
    /// invert/feather/opacity and the active crop/rotation geometry.
    public static func applyRubylith(
        to cgImage: CGImage,
        mask: MaskLayer,
        crop: CropSettings,
        baseDirectory: URL? = SidecarStore.storageDirectory,
        context: RenderContext = .shared
    ) -> CGImage? {
        guard MaskStore.loadMaskCIImage(forKey: mask.maskCacheKey, in: baseDirectory) != nil else {
            return cgImage
        }
        let baseCI = CIImage(cgImage: cgImage)
        let composited = applyRubylith(
            to: baseCI,
            mask: mask,
            crop: crop,
            baseDirectory: baseDirectory
        )
        let colorSpace = cgImage.colorSpace ?? CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
        return context.makeCGImage(composited, from: composited.extent, colorSpace: colorSpace)
    }
}
