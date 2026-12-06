import EditEngine
import SwiftUI

struct CropOverlayView: View {
    @Binding var crop: CropSettings
    let imagePixelSize: CGSize
    let displayedRect: CGRect
    let onEditingChanged: (Bool) -> Void

    @State private var dragMode: DragMode?
    @State private var initialRect: CGRect?

    private enum DragMode {
        case move
        case topLeft, topRight, bottomLeft, bottomRight
        case top, bottom, left, right
    }

    private let minNormalizedSize: CGFloat = 0.05

    var body: some View {
        let normRect = clampedRect(crop.rect)
        let boxRect = CGRect(
            x: displayedRect.minX + normRect.minX * displayedRect.width,
            y: displayedRect.minY + normRect.minY * displayedRect.height,
            width: normRect.width * displayedRect.width,
            height: normRect.height * displayedRect.height
        )

        ZStack(alignment: .topLeading) {
            // Dimmed outer mask
            Canvas { context, size in
                var fullPath = Path(CGRect(origin: .zero, size: size))
                fullPath.addRect(boxRect)
                context.fill(fullPath, with: .color(.black.opacity(0.55)), style: FillStyle(eoFill: true))
            }
            .allowsHitTesting(false)

            // Crop box + rule-of-thirds grid + drag to move
            ZStack {
                // Rule of thirds
                Path { path in
                    for i in 1...2 {
                        let x = boxRect.width * CGFloat(i) / 3.0
                        path.move(to: CGPoint(x: x, y: 0))
                        path.addLine(to: CGPoint(x: x, y: boxRect.height))
                        let y = boxRect.height * CGFloat(i) / 3.0
                        path.move(to: CGPoint(x: 0, y: y))
                        path.addLine(to: CGPoint(x: boxRect.width, y: y))
                    }
                }
                .stroke(Color.white.opacity(0.45), lineWidth: 0.75)

                Rectangle()
                    .stroke(Color.white, lineWidth: 1.5)
            }
            .frame(width: max(1, boxRect.width), height: max(1, boxRect.height))
            .contentShape(Rectangle())
            .position(x: boxRect.midX, y: boxRect.midY)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        handleDrag(mode: .move, translation: value.translation)
                    }
                    .onEnded { _ in
                        endDrag()
                    }
            )

            // Edge handles
            edgeHandle(mode: .top, position: CGPoint(x: boxRect.midX, y: boxRect.minY), isHorizontal: true)
            edgeHandle(mode: .bottom, position: CGPoint(x: boxRect.midX, y: boxRect.maxY), isHorizontal: true)
            edgeHandle(mode: .left, position: CGPoint(x: boxRect.minX, y: boxRect.midY), isHorizontal: false)
            edgeHandle(mode: .right, position: CGPoint(x: boxRect.maxX, y: boxRect.midY), isHorizontal: false)

            // Corner handles
            cornerHandle(mode: .topLeft, position: CGPoint(x: boxRect.minX, y: boxRect.minY))
            cornerHandle(mode: .topRight, position: CGPoint(x: boxRect.maxX, y: boxRect.minY))
            cornerHandle(mode: .bottomLeft, position: CGPoint(x: boxRect.minX, y: boxRect.maxY))
            cornerHandle(mode: .bottomRight, position: CGPoint(x: boxRect.maxX, y: boxRect.maxY))
        }
    }

    private func cornerHandle(mode: DragMode, position: CGPoint) -> some View {
        Circle()
            .fill(Color.white)
            .frame(width: 12, height: 12)
            .overlay(Circle().stroke(Color.black.opacity(0.6), lineWidth: 1))
            .frame(width: 24, height: 24)
            .contentShape(Rectangle())
            .position(position)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        handleDrag(mode: mode, translation: value.translation)
                    }
                    .onEnded { _ in
                        endDrag()
                    }
            )
    }

    private func edgeHandle(mode: DragMode, position: CGPoint, isHorizontal: Bool) -> some View {
        RoundedRectangle(cornerRadius: 2)
            .fill(Color.white)
            .frame(width: isHorizontal ? 24 : 5, height: isHorizontal ? 5 : 24)
            .overlay(RoundedRectangle(cornerRadius: 2).stroke(Color.black.opacity(0.5), lineWidth: 0.75))
            .frame(width: 24, height: 24)
            .contentShape(Rectangle())
            .position(position)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        handleDrag(mode: mode, translation: value.translation)
                    }
                    .onEnded { _ in
                        endDrag()
                    }
            )
    }

    private func handleDrag(mode: DragMode, translation: CGSize) {
        guard displayedRect.width > 1, displayedRect.height > 1 else { return }

        if dragMode == nil {
            dragMode = mode
            initialRect = clampedRect(crop.rect)
            onEditingChanged(true)
        }
        guard let start = initialRect else { return }

        let dx = translation.width / displayedRect.width
        let dy = translation.height / displayedRect.height

        if mode == .move {
            let newX = max(0, min(1 - start.width, start.minX + dx))
            let newY = max(0, min(1 - start.height, start.minY + dy))
            crop.rect = CGRect(x: newX, y: newY, width: start.width, height: start.height)
            return
        }

        var left = start.minX
        var right = start.maxX
        var top = start.minY
        var bottom = start.maxY

        switch mode {
        case .topLeft:
            left = min(right - minNormalizedSize, max(0, start.minX + dx))
            top = min(bottom - minNormalizedSize, max(0, start.minY + dy))
        case .topRight:
            right = max(left + minNormalizedSize, min(1, start.maxX + dx))
            top = min(bottom - minNormalizedSize, max(0, start.minY + dy))
        case .bottomLeft:
            left = min(right - minNormalizedSize, max(0, start.minX + dx))
            bottom = max(top + minNormalizedSize, min(1, start.maxY + dy))
        case .bottomRight:
            right = max(left + minNormalizedSize, min(1, start.maxX + dx))
            bottom = max(top + minNormalizedSize, min(1, start.maxY + dy))
        case .top:
            top = min(bottom - minNormalizedSize, max(0, start.minY + dy))
        case .bottom:
            bottom = max(top + minNormalizedSize, min(1, start.maxY + dy))
        case .left:
            left = min(right - minNormalizedSize, max(0, start.minX + dx))
        case .right:
            right = max(left + minNormalizedSize, min(1, start.maxX + dx))
        case .move:
            break
        }

        if let normRatio = normalizedAspectRatio() {
            // Adjust width/height to satisfy rect.width / rect.height == normRatio while staying in [0, 1]
            let w = right - left
            let h = bottom - top

            switch mode {
            case .left, .right:
                let targetH = w / normRatio
                let midY = (top + bottom) / 2
                var newTop = midY - targetH / 2
                var newBottom = midY + targetH / 2
                if newTop < 0 {
                    newTop = 0
                    newBottom = min(1, targetH)
                } else if newBottom > 1 {
                    newBottom = 1
                    newTop = max(0, 1 - targetH)
                }
                let finalH = newBottom - newTop
                let finalW = finalH * normRatio
                if mode == .left {
                    left = right - finalW
                } else {
                    right = left + finalW
                }
                top = newTop
                bottom = newBottom

            case .top, .bottom:
                let targetW = h * normRatio
                let midX = (left + right) / 2
                var newLeft = midX - targetW / 2
                var newRight = midX + targetW / 2
                if newLeft < 0 {
                    newLeft = 0
                    newRight = min(1, targetW)
                } else if newRight > 1 {
                    newRight = 1
                    newLeft = max(0, 1 - targetW)
                }
                let finalW = newRight - newLeft
                let finalH = finalW / normRatio
                if mode == .top {
                    top = bottom - finalH
                } else {
                    bottom = top + finalH
                }
                left = newLeft
                right = newRight

            case .topLeft, .topRight, .bottomLeft, .bottomRight:
                let candidateW = max(minNormalizedSize, min(w, h * normRatio))
                let candidateH = candidateW / normRatio
                if mode == .topLeft || mode == .bottomLeft {
                    left = max(0, right - candidateW)
                } else {
                    right = min(1, left + candidateW)
                }
                if mode == .topLeft || mode == .topRight {
                    top = max(0, bottom - candidateH)
                } else {
                    bottom = min(1, top + candidateH)
                }
            case .move:
                break
            }
        }

        crop.rect = clampedRect(CGRect(x: left, y: top, width: right - left, height: bottom - top))
    }

    private func endDrag() {
        if dragMode != nil {
            dragMode = nil
            initialRect = nil
            onEditingChanged(false)
        }
    }

    /// Returns desired (normalizedWidth / normalizedHeight) for the current aspect ratio, or nil for `.free`.
    private func normalizedAspectRatio() -> CGFloat? {
        let visualAspect: CGFloat? = switch crop.aspectRatio {
        case .free:
            nil
        case .original:
            imagePixelSize.height > 0 ? (imagePixelSize.width / imagePixelSize.height) : nil
        case .square:
            1.0
        case .r4x5:
            imagePixelSize.width >= imagePixelSize.height ? 5.0 / 4.0 : 4.0 / 5.0
        case .r3x2:
            imagePixelSize.width >= imagePixelSize.height ? 3.0 / 2.0 : 2.0 / 3.0
        case .r16x9:
            imagePixelSize.width >= imagePixelSize.height ? 16.0 / 9.0 : 9.0 / 16.0
        }

        guard let targetVisual = visualAspect,
              imagePixelSize.width > 0,
              imagePixelSize.height > 0 else { return nil }
        let imageAspect = imagePixelSize.width / imagePixelSize.height
        return targetVisual / imageAspect
    }

    private func clampedRect(_ rect: CGRect) -> CGRect {
        let w = max(minNormalizedSize, min(1, rect.width))
        let h = max(minNormalizedSize, min(1, rect.height))
        let x = max(0, min(1 - w, rect.minX))
        let y = max(0, min(1 - h, rect.minY))
        return CGRect(x: x, y: y, width: w, height: h)
    }
}
