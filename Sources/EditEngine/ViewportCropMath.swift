import CoreGraphics
import Foundation

/// Describes a viewport-cropped tile in both CoreImage bottom-left pixel coordinates
/// and SwiftUI top-left normalized (`0...1`) overlay coordinates.
public struct ViewportTileSpec: Equatable, Sendable {
    /// CoreImage bottom-left pixel rectangle (integer-aligned, clamped to image extent).
    public let pixelRect: CGRect
    /// Top-left normalized coordinates (`0...1`) relative to the full displayed image.
    public let normalizedRect: CGRect

    public init(pixelRect: CGRect, normalizedRect: CGRect) {
        self.pixelRect = pixelRect
        self.normalizedRect = normalizedRect
    }
}

public enum ViewportCropMath {
    /// Area ratio at or above which full-frame rendering is preferred over a partial viewport tile.
    public static let fullFrameCoverageThreshold: CGFloat = 0.85

    public static func shouldRenderFullFrameInstead(normalizedRect: CGRect) -> Bool {
        normalizedRect.width * normalizedRect.height >= fullFrameCoverageThreshold
    }

    /// Computes the integer-aligned CoreImage pixel rectangle and exact top-left normalized
    /// overlay rectangle covering the visible canvas viewport (plus `overscanFraction` margin).
    /// Returns `nil` when not meaningfully zoomed (`zoomScale <= 1.05`), when geometry is invalid,
    /// or when the tile covers >= 85% of the image area.
    public static func computeVisibleTile(
        imageExtent: CGRect,
        fittedSize: CGSize,
        canvasSize: CGSize,
        zoomScale: CGFloat,
        panOffset: CGSize,
        overscanFraction: CGFloat = 0.08
    ) -> ViewportTileSpec? {
        guard zoomScale > 1.05,
              !imageExtent.isEmpty,
              !imageExtent.isInfinite,
              imageExtent.width >= 2,
              imageExtent.height >= 2,
              fittedSize.width > 1,
              fittedSize.height > 1,
              canvasSize.width > 1,
              canvasSize.height > 1 else {
            return nil
        }

        let displayW = fittedSize.width * zoomScale
        let displayH = fittedSize.height * zoomScale
        let imgMinX = canvasSize.width * 0.5 + panOffset.width - displayW * 0.5
        let imgMinY = canvasSize.height * 0.5 + panOffset.height - displayH * 0.5
        let imgMaxX = imgMinX + displayW
        let imgMaxY = imgMinY + displayH

        let visMinX = max(imgMinX, 0)
        let visMaxX = min(imgMaxX, canvasSize.width)
        let visMinY = max(imgMinY, 0)
        let visMaxY = min(imgMaxY, canvasSize.height)

        guard visMaxX > visMinX, visMaxY > visMinY else {
            return nil
        }

        var u0 = max(0, min(1, (visMinX - imgMinX) / displayW))
        var u1 = max(0, min(1, (visMaxX - imgMinX) / displayW))
        var v0 = max(0, min(1, (visMinY - imgMinY) / displayH))
        var v1 = max(0, min(1, (visMaxY - imgMinY) / displayH))

        let padU = max(0, overscanFraction) * (u1 - u0)
        let padV = max(0, overscanFraction) * (v1 - v0)
        u0 = max(0, u0 - padU)
        u1 = min(1, u1 + padU)
        v0 = max(0, v0 - padV)
        v1 = min(1, v1 + padV)

        let rawMinX = floor(imageExtent.minX + u0 * imageExtent.width)
        let rawMaxX = ceil(imageExtent.minX + u1 * imageExtent.width)
        // Top-left v -> CoreImage bottom-left y
        let rawMinY = floor(imageExtent.minY + (1.0 - v1) * imageExtent.height)
        let rawMaxY = ceil(imageExtent.minY + (1.0 - v0) * imageExtent.height)

        let rawRect = CGRect(
            x: rawMinX,
            y: rawMinY,
            width: max(1, rawMaxX - rawMinX),
            height: max(1, rawMaxY - rawMinY)
        )
        let pixelRect = rawRect.intersection(imageExtent.integral)
        guard !pixelRect.isNull, pixelRect.width >= 1, pixelRect.height >= 1 else {
            return nil
        }

        let normX = (pixelRect.minX - imageExtent.minX) / imageExtent.width
        let normY = (imageExtent.maxY - pixelRect.maxY) / imageExtent.height
        let normW = pixelRect.width / imageExtent.width
        let normH = pixelRect.height / imageExtent.height
        let normalizedRect = CGRect(x: normX, y: normY, width: normW, height: normH)

        if shouldRenderFullFrameInstead(normalizedRect: normalizedRect) {
            return nil
        }

        return ViewportTileSpec(pixelRect: pixelRect, normalizedRect: normalizedRect)
    }

    /// Computes the exact top-left normalized (`0...1`) rectangle currently visible in the
    /// Develop canvas for Navigator viewport display. Returns `nil` at Fit zoom (`<= 1.01`).
    public static func visibleNormalizedRect(
        fittedSize: CGSize,
        canvasSize: CGSize,
        zoomScale: CGFloat,
        panOffset: CGSize
    ) -> CGRect? {
        guard zoomScale > 1.01,
              fittedSize.width > 1,
              fittedSize.height > 1,
              canvasSize.width > 1,
              canvasSize.height > 1 else {
            return nil
        }

        let displayW = fittedSize.width * zoomScale
        let displayH = fittedSize.height * zoomScale
        let imgMinX = canvasSize.width * 0.5 + panOffset.width - displayW * 0.5
        let imgMinY = canvasSize.height * 0.5 + panOffset.height - displayH * 0.5
        let imgMaxX = imgMinX + displayW
        let imgMaxY = imgMinY + displayH

        let visMinX = max(imgMinX, 0)
        let visMaxX = min(imgMaxX, canvasSize.width)
        let visMinY = max(imgMinY, 0)
        let visMaxY = min(imgMaxY, canvasSize.height)

        guard visMaxX > visMinX, visMaxY > visMinY else {
            return nil
        }

        let u0 = max(0, min(1, (visMinX - imgMinX) / displayW))
        let u1 = max(0, min(1, (visMaxX - imgMinX) / displayW))
        let v0 = max(0, min(1, (visMinY - imgMinY) / displayH))
        let v1 = max(0, min(1, (visMaxY - imgMinY) / displayH))

        return CGRect(x: u0, y: v0, width: max(0.01, u1 - u0), height: max(0.01, v1 - v0))
    }

    /// Computes the canvas `panOffset` that centers the given normalized (`0...1`, top-left)
    /// point on the canvas at the current `zoomScale`.
    public static func panOffset(
        forNormalizedCenter center: CGPoint,
        fittedSize: CGSize,
        zoomScale: CGFloat
    ) -> CGSize {
        let clampedU = max(0, min(1, center.x))
        let clampedV = max(0, min(1, center.y))
        let displayW = fittedSize.width * max(1.0, zoomScale)
        let displayH = fittedSize.height * max(1.0, zoomScale)
        return CGSize(
            width: (0.5 - clampedU) * displayW,
            height: (0.5 - clampedV) * displayH
        )
    }
}
