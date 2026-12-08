import CoreGraphics
import Foundation

/// Normalized Device Coordinate (NDC) scale and center offset for presenting an Aspect-Fit
/// rectangle inside a Metal drawable texture (`video_display_vertex`).
public struct ViewportNDCTransform: Equatable, Sendable {
    public let scaleX: Float
    public let scaleY: Float
    public let offsetX: Float
    public let offsetY: Float

    public init(scaleX: Float, scaleY: Float, offsetX: Float, offsetY: Float) {
        self.scaleX = scaleX
        self.scaleY = scaleY
        self.offsetX = offsetX
        self.offsetY = offsetY
    }
}

/// Shared viewport geometry helper used by both `VideoMetalRenderer` and `VideoCropOverlayView`
/// so video rendering and interactive crop overlays remain pixel-aligned across resizes.
public enum VideoViewportGeometry {
    private static let defaultAspectRatio: CGFloat = 16.0 / 9.0
    private static let minimumAspectRatio: CGFloat = 0.01

    /// Computes the effective display aspect ratio (`width / height`) for upright source dimensions
    /// and crop settings. While `isEditingCrop` is `true`, the full uncropped aspect ratio is used.
    public static func effectiveAspectRatio(
        sourceWidth: Int,
        sourceHeight: Int,
        crop: VideoCropSettings,
        isEditingCrop: Bool
    ) -> CGFloat {
        guard sourceWidth > 0, sourceHeight > 0 else {
            return defaultAspectRatio
        }
        let baseAspect = CGFloat(sourceWidth) / CGFloat(sourceHeight)
        if isEditingCrop || crop.isDefault {
            return baseAspect
        }
        let minExt = CGFloat(VideoCropSettings.minimumExtent)
        let cropW = max(minExt, CGFloat(crop.width))
        let cropH = max(minExt, CGFloat(crop.height))
        let croppedAspect = baseAspect * (cropW / cropH)
        return croppedAspect.isFinite ? max(minimumAspectRatio, croppedAspect) : baseAspect
    }

    /// Computes the centered Aspect-Fit rectangle inside `containerSize` for a given `aspectRatio`.
    public static func aspectFitRect(in containerSize: CGSize, aspectRatio: CGFloat) -> CGRect {
        let safeW = max(1, containerSize.width)
        let safeH = max(1, containerSize.height)
        let safeAspect = max(minimumAspectRatio, aspectRatio.isFinite ? aspectRatio : defaultAspectRatio)
        let containerAspect = safeW / safeH

        let drawW: CGFloat
        let drawH: CGFloat
        if safeAspect > containerAspect {
            drawW = safeW
            drawH = safeW / safeAspect
        } else {
            drawH = safeH
            drawW = safeH * safeAspect
        }

        return CGRect(
            x: (safeW - drawW) * 0.5,
            y: (safeH - drawH) * 0.5,
            width: drawW,
            height: drawH
        )
    }

    /// Converts a top-left-origin `fittedRect` in `containerSize` into `ViewportDisplayUniforms.rectTransform`.
    public static func ndcTransform(for fittedRect: CGRect, in containerSize: CGSize) -> ViewportNDCTransform {
        let safeW = max(1, containerSize.width)
        let safeH = max(1, containerSize.height)
        let scaleX = Float(fittedRect.width / safeW)
        let scaleY = Float(fittedRect.height / safeH)
        let offsetX = Float((fittedRect.midX / safeW) * 2.0 - 1.0)
        let offsetY = Float(1.0 - (fittedRect.midY / safeH) * 2.0)
        return ViewportNDCTransform(
            scaleX: scaleX,
            scaleY: scaleY,
            offsetX: offsetX,
            offsetY: offsetY
        )
    }
}
