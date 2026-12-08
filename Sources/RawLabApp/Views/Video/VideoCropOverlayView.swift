import DevelopPanels
import EditEngine
import SwiftUI

/// Interactive DaVinci/Premiere-style crop overlay displayed over the uncropped Metal preview
/// whenever `workspace.isEditingCrop` is true in Video Develop `Edit` mode.
struct VideoCropOverlayView: View {
    private enum Handle {
        case topLeft, topRight, bottomLeft, bottomRight
        case left, right, top, bottom
        case move
    }

    private enum Layout {
        static let handleHitSize: CGFloat = 22
        static let cornerArmLength: CGFloat = 14
        static let cornerStrokeWidth: CGFloat = 3
        static let edgeBarLength: CGFloat = 20
        static let edgeBarThickness: CGFloat = 3
    }

    @ObservedObject var workspace: VideoWorkspaceState

    @State private var dragStartCrop: VideoCropSettings?

    private var currentCrop: VideoCropSettings {
        workspace.activeTimelineClip?.crop ?? .full
    }

    private var sourceAspect: CGFloat {
        if let clip = workspace.activeTimelineClip,
           let meta = workspace.sourceVideo(for: clip)?.metadata {
            return VideoViewportGeometry.effectiveAspectRatio(
                sourceWidth: meta.pixelWidth,
                sourceHeight: meta.pixelHeight,
                crop: currentCrop,
                isEditingCrop: true
            )
        }
        return 16.0 / 9.0
    }

    var body: some View {
        GeometryReader { geo in
            let imageRect = VideoViewportGeometry.aspectFitRect(
                in: geo.size,
                aspectRatio: sourceAspect
            )
            let cropRect = CGRect(
                x: imageRect.minX + CGFloat(currentCrop.minX) * imageRect.width,
                y: imageRect.minY + CGFloat(currentCrop.minY) * imageRect.height,
                width: CGFloat(currentCrop.width) * imageRect.width,
                height: CGFloat(currentCrop.height) * imageRect.height
            )

            ZStack(alignment: .topLeading) {
                // Dark vignette mask outside the crop box
                Path { path in
                    path.addRect(CGRect(origin: .zero, size: geo.size))
                    path.addRect(cropRect)
                }
                .fill(Color.black.opacity(0.62), style: FillStyle(eoFill: true))
                .allowsHitTesting(false)

                // Rule of thirds + border + interior pan gesture
                cropBoxChrome(rect: cropRect)
                    .gesture(dragGesture(handle: .move, imageRect: imageRect))

                // 4 Corner handles
                cornerHandle(at: CGPoint(x: cropRect.minX, y: cropRect.minY), corners: (1, 1))
                    .gesture(dragGesture(handle: .topLeft, imageRect: imageRect))
                cornerHandle(at: CGPoint(x: cropRect.maxX, y: cropRect.minY), corners: (-1, 1))
                    .gesture(dragGesture(handle: .topRight, imageRect: imageRect))
                cornerHandle(at: CGPoint(x: cropRect.minX, y: cropRect.maxY), corners: (1, -1))
                    .gesture(dragGesture(handle: .bottomLeft, imageRect: imageRect))
                cornerHandle(at: CGPoint(x: cropRect.maxX, y: cropRect.maxY), corners: (-1, -1))
                    .gesture(dragGesture(handle: .bottomRight, imageRect: imageRect))

                // 4 Edge midpoint handles
                edgeHandle(at: CGPoint(x: cropRect.minX, y: cropRect.midY), vertical: true)
                    .gesture(dragGesture(handle: .left, imageRect: imageRect))
                edgeHandle(at: CGPoint(x: cropRect.maxX, y: cropRect.midY), vertical: true)
                    .gesture(dragGesture(handle: .right, imageRect: imageRect))
                edgeHandle(at: CGPoint(x: cropRect.midX, y: cropRect.minY), vertical: false)
                    .gesture(dragGesture(handle: .top, imageRect: imageRect))
                edgeHandle(at: CGPoint(x: cropRect.midX, y: cropRect.maxY), vertical: false)
                    .gesture(dragGesture(handle: .bottom, imageRect: imageRect))

                // Bottom floating confirm/reset bar
                VStack {
                    Spacer()
                    HStack(spacing: 10) {
                        Text(currentCrop.aspectPreset.displayName)
                            .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(DevelopTheme.labelSecondary)

                        Button("Reset") {
                            workspace.resetActiveTimelineCrop()
                        }
                        .controlSize(.small)
                        .disabled(currentCrop.isDefault)

                        Button("Done (Return)") {
                            workspace.setCropEditing(false)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Color.black.opacity(0.82))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(DevelopTheme.border, lineWidth: 1)
                    )
                    .cornerRadius(6)
                    .padding(.bottom, 14)
                }
                .frame(maxWidth: .infinity)
            }
        }
    }

    private func cropBoxChrome(rect: CGRect) -> some View {
        ZStack(alignment: .topLeading) {
            Color.white.opacity(0.001)

            // Rule of Thirds lines
            Path { path in
                for step in 1...2 {
                    let frac = CGFloat(step) / 3.0
                    let vx = rect.width * frac
                    path.move(to: CGPoint(x: vx, y: 0))
                    path.addLine(to: CGPoint(x: vx, y: rect.height))
                    let hy = rect.height * frac
                    path.move(to: CGPoint(x: 0, y: hy))
                    path.addLine(to: CGPoint(x: rect.width, y: hy))
                }
            }
            .stroke(Color.white.opacity(0.32), lineWidth: 0.75)

            Rectangle()
                .stroke(Color.white.opacity(0.92), lineWidth: 1.25)
        }
        .frame(width: max(1, rect.width), height: max(1, rect.height))
        .offset(x: rect.minX, y: rect.minY)
        .contentShape(Rectangle())
    }

    private func cornerHandle(at point: CGPoint, corners: (CGFloat, CGFloat)) -> some View {
        Path { path in
            let arm = Layout.cornerArmLength
            path.move(to: CGPoint(x: arm * corners.0, y: 0))
            path.addLine(to: .zero)
            path.addLine(to: CGPoint(x: 0, y: arm * corners.1))
        }
        .stroke(Color.white, style: StrokeStyle(lineWidth: Layout.cornerStrokeWidth, lineCap: .square))
        .frame(width: Layout.handleHitSize, height: Layout.handleHitSize, alignment: .topLeading)
        .contentShape(Rectangle())
        .position(point)
    }

    private func edgeHandle(at point: CGPoint, vertical: Bool) -> some View {
        RoundedRectangle(cornerRadius: 1.5)
            .fill(Color.white)
            .frame(
                width: vertical ? Layout.edgeBarThickness : Layout.edgeBarLength,
                height: vertical ? Layout.edgeBarLength : Layout.edgeBarThickness
            )
            .frame(width: Layout.handleHitSize, height: Layout.handleHitSize)
            .contentShape(Rectangle())
            .position(point)
    }

    private func dragGesture(handle: Handle, imageRect: CGRect) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .local)
            .onChanged { value in
                if dragStartCrop == nil {
                    dragStartCrop = currentCrop
                }
                guard let anchor = dragStartCrop else { return }
                let dx = Double(value.translation.width / max(imageRect.width, 1))
                let dy = Double(value.translation.height / max(imageRect.height, 1))
                let updated = updatedCrop(from: anchor, handle: handle, dx: dx, dy: dy)
                workspace.updateActiveTimelineCrop(updated, commitUndo: false)
            }
            .onEnded { value in
                let anchor = dragStartCrop ?? currentCrop
                dragStartCrop = nil
                let dx = Double(value.translation.width / max(imageRect.width, 1))
                let dy = Double(value.translation.height / max(imageRect.height, 1))
                let updated = updatedCrop(from: anchor, handle: handle, dx: dx, dy: dy)
                workspace.updateActiveTimelineCrop(updated, commitUndo: true)
            }
    }

    private func updatedCrop(
        from anchor: VideoCropSettings,
        handle: Handle,
        dx: Double,
        dy: Double
    ) -> VideoCropSettings {
        let minExt = VideoCropSettings.minimumExtent

        if handle == .move {
            let newX = min(max(0, anchor.minX + dx), 1.0 - anchor.width)
            let newY = min(max(0, anchor.minY + dy), 1.0 - anchor.height)
            return VideoCropSettings(
                minX: newX,
                minY: newY,
                width: anchor.width,
                height: anchor.height,
                aspectPreset: anchor.aspectPreset
            )
        }

        var left = anchor.minX
        var right = anchor.minX + anchor.width
        var top = anchor.minY
        var bottom = anchor.minY + anchor.height

        switch handle {
        case .left, .topLeft, .bottomLeft:
            left = min(max(0, left + dx), right - minExt)
        case .right, .topRight, .bottomRight:
            right = max(min(1, right + dx), left + minExt)
        case .top, .bottom, .move:
            break
        }

        switch handle {
        case .top, .topLeft, .topRight:
            top = min(max(0, top + dy), bottom - minExt)
        case .bottom, .bottomLeft, .bottomRight:
            bottom = max(min(1, bottom + dy), top + minExt)
        case .left, .right, .move:
            break
        }

        var w = right - left
        var h = bottom - top

        let sourceAspectDouble = Double(sourceAspect)
        if let desiredAspect = anchor.aspectPreset.targetRatio(sourceAspect: sourceAspectDouble) {
            // Normalized height needed for normalized width `w`: h = w * (sourceAspect / desiredAspect)
            let normRatio = sourceAspectDouble / desiredAspect
            let isHorizontalOnly = (handle == .left || handle == .right)
            let isVerticalOnly = (handle == .top || handle == .bottom)

            if isVerticalOnly {
                w = h / max(normRatio, 0.01)
                let centerX = (left + right) * 0.5
                left = min(max(0, centerX - w * 0.5), 1.0 - w)
                if w > 1.0 {
                    w = 1.0
                    left = 0
                    h = normRatio
                }
            } else {
                h = w * normRatio
                if !isHorizontalOnly && (top + h > 1.0 || (handle == .topLeft || handle == .topRight)) {
                    if handle == .topLeft || handle == .topRight {
                        let fixedBottom = anchor.minY + anchor.height
                        if fixedBottom - h < 0 {
                            h = fixedBottom
                            w = h / max(normRatio, 0.01)
                            if handle == .topLeft { left = (anchor.minX + anchor.width) - w }
                        }
                        top = fixedBottom - h
                    } else if top + h > 1.0 {
                        h = 1.0 - top
                        w = h / max(normRatio, 0.01)
                        if handle == .bottomLeft { left = (anchor.minX + anchor.width) - w }
                    }
                } else {
                    let centerY = (top + bottom) * 0.5
                    top = min(max(0, centerY - h * 0.5), max(0, 1.0 - h))
                    if h > 1.0 {
                        h = 1.0
                        top = 0
                        w = 1.0 / max(normRatio, 0.01)
                    }
                }
            }
        }

        return VideoCropSettings(
            minX: left,
            minY: top,
            width: w,
            height: h,
            aspectPreset: anchor.aspectPreset
        )
    }
}
