import AppKit
import DevelopPanels
import EditEngine
import RawCore
import SwiftUI

struct DevelopView: View {
    @ObservedObject var appState: AppState

    @State private var currentCanvasSize: CGSize = .zero

    var body: some View {
        if let photo = appState.activePhoto {
            HStack(spacing: 0) {
                if !appState.areSidebarsHidden && !appState.isFullscreenPreview {
                    DevelopLeftSidebar(appState: appState, photo: photo)
                        .frame(width: 256)

                    Divider().background(Color(white: 0.08))
                }

                developCanvas(for: photo)

                if !appState.areSidebarsHidden && !appState.isFullscreenPreview {
                    Divider().background(Color(white: 0.08))

                    DevelopPanel(
                        settings: Binding(
                            get: { photo.settings },
                            set: { appState.updateActiveSettings($0) }
                        ),
                        histogram: appState.histogram,
                        asShotTemperature: photo.source?.asShotTemperature,
                        asShotTint: photo.source?.asShotTint,
                        isCropToolActive: $appState.isCropToolActive,
                        showShadowClipping: $appState.showShadowClipping,
                        showHighlightClipping: $appState.showHighlightClipping,
                        isMaskingMode: $appState.isMaskingMode,
                        selectedMaskID: $appState.selectedMaskID,
                        hoveredMaskID: $appState.hoveredMaskID,
                        showMaskOverlay: $appState.showMaskOverlay,
                        isGeneratingMask: appState.isGeneratingMask,
                        onCreateMask: { kind in
                            appState.createMask(kind: kind)
                        },
                        onMasksMutated: { label in
                            appState.commitMaskDiscreteChange(label: label)
                        },
                        availableLensProfiles: appState.lensProfiles,
                        activeLensProfileSummary: appState.activeLensProfileSummary(for: photo),
                        supportsBuiltInRAWProfile: photo.source?.usesAppleCIRAW ?? false,
                        onImportLensProfile: {
                            appState.importLensProfileViaPanel()
                        },
                        onEditingChanged: { editing in
                            appState.onEditingChanged(editing)
                        }
                    )
                    .frame(width: 312)
                }
            }
        } else {
            VStack(spacing: 12) {
                Spacer()
                Image(systemName: "photo")
                    .font(.system(size: 40))
                    .foregroundColor(Color(white: 0.4))
                Text("No Photo Selected")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundColor(Color(white: 0.75))
                Button("Back to Library (G)") {
                    appState.setModule(.library)
                }
                .buttonStyle(.bordered)
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(white: 0.08))
        }
    }

    @ViewBuilder
    private func developCanvas(for photo: PhotoItem) -> some View {
        VStack(spacing: 0) {
            ZStack {
                appState.isFullscreenPreview ? Color.black : Color(white: 0.08)

                GeometryReader { geo in
                    let scale = NSScreen.main?.backingScaleFactor ?? 2.0
                    let canvasSize = geo.size

                    ZStack {
                        if photo.isMissing {
                            ZStack {
                                if let cached = photo.thumbnail {
                                    Image(decorative: cached, scale: 1.0, orientation: .up)
                                        .resizable()
                                        .scaledToFit()
                                        .padding(24)
                                        .opacity(0.32)
                                }
                                VStack(spacing: 10) {
                                    Image(systemName: "exclamationmark.triangle.fill")
                                        .font(.system(size: 30))
                                        .foregroundColor(.orange)
                                    Text("Original File Missing (Offline)")
                                        .font(.system(size: 14, weight: .semibold))
                                        .foregroundColor(.white)
                                    Text(photo.url.path)
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundColor(Color(white: 0.7))
                                        .multilineTextAlignment(.center)
                                        .lineLimit(2)
                                        .padding(.horizontal, 24)
                                    Button("Locate Original…") {
                                        appState.relocateMissingPhoto(photo)
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .controlSize(.small)
                                }
                                .padding(20)
                                .background(Color.black.opacity(0.75))
                                .cornerRadius(10)
                            }
                            .frame(width: canvasSize.width, height: canvasSize.height)
                        } else if let cgImage = appState.displayedCanvasImage {
                            let imgW = CGFloat(cgImage.width)
                            let imgH = CGFloat(cgImage.height)
                            let fitted = fittedRect(
                                imageSize: CGSize(width: imgW, height: imgH),
                                in: canvasSize,
                                padding: appState.isFullscreenPreview ? 8 : 20
                            )

                            let activeTile: AppState.ViewportTile? = {
                                guard !appState.isCropToolActive,
                                      appState.activeRubylithMask == nil,
                                      !(appState.showShadowClipping || appState.showHighlightClipping),
                                      appState.needsFullQuality,
                                      let tile = appState.viewportTile,
                                      tile.photoID == photo.id else {
                                    return nil
                                }
                                return tile
                            }()

                            DevelopCanvasImageView(
                                cgImage: cgImage,
                                viewportTile: activeTile,
                                fitted: fitted,
                                canvasSize: canvasSize,
                                isCropToolActive: appState.isCropToolActive,
                                zoomState: appState.zoomState,
                                clampedPan: clampedPan,
                                onToggleFitOr100: { appState.toggleFitOr100() },
                                onResetZoom: { appState.resetZoom() },
                                onPanEnded: { appState.scheduleViewportPanRefine() }
                            )

                            if appState.isCropToolActive && !appState.showBeforeAfter {
                                CropOverlayView(
                                    crop: Binding(
                                        get: { photo.settings.crop },
                                        set: { newCrop in
                                            var updated = photo.settings
                                            updated.crop = newCrop
                                            appState.updateActiveSettings(updated)
                                        }
                                    ),
                                    imagePixelSize: CGSize(width: imgW, height: imgH),
                                    displayedRect: fitted,
                                    onEditingChanged: { editing in
                                        appState.onEditingChanged(editing)
                                    }
                                )
                            }
                        } else if let error = photo.loadError {
                            VStack(spacing: 8) {
                                Image(systemName: "exclamationmark.triangle")
                                    .font(.system(size: 28))
                                    .foregroundColor(.orange)
                                Text("Could not load image")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundColor(.white)
                                Text(error)
                                    .font(.system(size: 11))
                                    .foregroundColor(Color(white: 0.6))
                            }
                            .frame(width: canvasSize.width, height: canvasSize.height)
                        } else {
                            VStack(spacing: 10) {
                                ProgressView()
                                    .controlSize(.regular)
                                Text("Rendering…")
                                    .font(.system(size: 12))
                                    .foregroundColor(Color(white: 0.6))
                            }
                            .frame(width: canvasSize.width, height: canvasSize.height)
                        }
                    }
                    .overlay(
                        CanvasTrackpadMonitor(
                            appState: appState,
                            isEnabled: !appState.isCropToolActive,
                            onMagnify: { magnification, localPt, ended in
                                handleTrackpadMagnify(
                                    magnification: magnification,
                                    at: localPt,
                                    ended: ended,
                                    canvasSize: canvasSize
                                )
                            },
                            onScroll: { delta in
                                handleTrackpadScroll(delta: delta, canvasSize: canvasSize)
                            },
                            onSmartMagnify: { localPt in
                                handleSmartMagnify(at: localPt, canvasSize: canvasSize)
                            }
                        )
                    )
                    .onAppear {
                        currentCanvasSize = canvasSize
                        appState.canvasPointSize = canvasSize
                        appState.canvasPixelSize = CGSize(
                            width: canvasSize.width * scale,
                            height: canvasSize.height * scale
                        )
                    }
                    .onChange(of: canvasSize) { _, newSize in
                        currentCanvasSize = newSize
                        appState.canvasPointSize = newSize
                        appState.canvasPixelSize = CGSize(
                            width: newSize.width * scale,
                            height: newSize.height * scale
                        )
                    }
                }

                // Top overlays: Preview quality badge + Before/After badge
                if !appState.isFullscreenPreview {
                    VStack {
                        HStack {
                            if let mode = photo.source?.mode, mode != .nativeRAW {
                                HStack(spacing: 6) {
                                    Image(systemName: "info.circle.fill")
                                        .foregroundColor(.orange)
                                    Text("Preview quality – camera not supported by macOS RAW engine")
                                        .font(.system(size: 11, weight: .medium))
                                        .foregroundColor(.white)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(Color.black.opacity(0.75))
                                .cornerRadius(6)
                                .help(photo.source?.nativeDecodeFailureReason ?? "Rendered from \(mode == .embeddedPreview ? "embedded preview" : "bitmap image")")
                            }

                            Spacer()

                            if appState.showBeforeAfter {
                                Text("BEFORE (Original)")
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundColor(.black)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 4)
                                    .background(Color.yellow.opacity(0.9))
                                    .cornerRadius(5)
                            }

                            if appState.isRendering {
                                ProgressView()
                                    .controlSize(.small)
                                    .padding(6)
                                    .background(Color.black.opacity(0.6))
                                    .cornerRadius(6)
                            }
                        }
                        .padding(12)

                        Spacer()
                    }
                }
            }

            if !appState.isFullscreenPreview {
                DevelopCanvasToolbarView(appState: appState, photo: photo)
            }
        }
    }

    private func fittedRect(imageSize: CGSize, in container: CGSize, padding: CGFloat) -> CGRect {
        developFittedRect(imageSize: imageSize, in: container, padding: padding)
    }

    private func clampedPan(_ raw: CGSize, displaySize: CGSize, canvasSize: CGSize) -> CGSize {
        developClampedPan(raw, displaySize: displaySize, canvasSize: canvasSize)
    }

    private func handleTrackpadMagnify(
        magnification: CGFloat,
        at localPt: CGPoint,
        ended: Bool,
        canvasSize: CGSize
    ) {
        guard magnification.isFinite,
              let cg = appState.renderedImage,
              canvasSize.width > 0,
              canvasSize.height > 0 else { return }

        let zoom = appState.zoomState
        let oldScale = max(1.0, zoom.zoomScale)
        let rawNewScale = oldScale * max(0.2, 1.0 + magnification)
        let clampedNewScale = max(1.0, min(8.0, rawNewScale))

        appState.setZoomScaleFromPinch(clampedNewScale, phaseEnded: ended)

        if clampedNewScale <= 1.005 {
            zoom.panOffset = .zero
            zoom.dragStartPan = .zero
            return
        }

        let fitted = fittedRect(
            imageSize: CGSize(width: CGFloat(cg.width), height: CGFloat(cg.height)),
            in: canvasSize,
            padding: appState.isFullscreenPreview ? 8 : 20
        )
        let ratio = clampedNewScale / oldScale
        let dX = localPt.x - canvasSize.width / 2
        let dY = localPt.y - canvasSize.height / 2
        let nextX = dX - (dX - zoom.panOffset.width) * ratio
        let nextY = dY - (dY - zoom.panOffset.height) * ratio
        let nextDispSize = CGSize(width: fitted.width * clampedNewScale, height: fitted.height * clampedNewScale)
        let clamped = clampedPan(CGSize(width: nextX, height: nextY), displaySize: nextDispSize, canvasSize: canvasSize)
        zoom.panOffset = clamped
        zoom.dragStartPan = clamped
    }

    private func handleTrackpadScroll(delta: CGSize, canvasSize: CGSize) {
        let zoom = appState.zoomState
        guard zoom.zoomScale > 1.01,
              let cg = appState.renderedImage,
              canvasSize.width > 0,
              canvasSize.height > 0 else { return }

        let fitted = fittedRect(
            imageSize: CGSize(width: CGFloat(cg.width), height: CGFloat(cg.height)),
            in: canvasSize,
            padding: appState.isFullscreenPreview ? 8 : 20
        )
        let scale = max(1.0, zoom.zoomScale)
        let displaySize = CGSize(width: fitted.width * scale, height: fitted.height * scale)
        let next = CGSize(
            width: zoom.panOffset.width + delta.width,
            height: zoom.panOffset.height + delta.height
        )
        let clamped = clampedPan(next, displaySize: displaySize, canvasSize: canvasSize)
        zoom.panOffset = clamped
        zoom.dragStartPan = clamped
        appState.scheduleViewportPanRefine(delayMilliseconds: 120)
    }

    private func handleSmartMagnify(at localPt: CGPoint, canvasSize: CGSize) {
        guard !appState.isCropToolActive else { return }
        let zoom = appState.zoomState
        if zoom.zoomScale > 1.01 || zoom.isZoomedTo100 {
            appState.resetZoom()
            return
        }

        let targetScale = appState.computed100PercentZoomScale()
        if let cg = appState.renderedImage, canvasSize.width > 0, canvasSize.height > 0 {
            let fitted = fittedRect(
                imageSize: CGSize(width: CGFloat(cg.width), height: CGFloat(cg.height)),
                in: canvasSize,
                padding: 20
            )
            let dX = localPt.x - canvasSize.width / 2
            let dY = localPt.y - canvasSize.height / 2
            let nextX = dX - dX * targetScale
            let nextY = dY - dY * targetScale
            let nextDispSize = CGSize(width: fitted.width * targetScale, height: fitted.height * targetScale)
            let clamped = clampedPan(CGSize(width: nextX, height: nextY), displaySize: nextDispSize, canvasSize: canvasSize)
            zoom.panOffset = clamped
            zoom.dragStartPan = clamped
        }
        zoom.zoomScale = targetScale
        appState.isZoomedTo100 = true
    }
}

// MARK: - Canvas Toolbar & Shared Layout Math

private func developFittedRect(imageSize: CGSize, in container: CGSize, padding: CGFloat) -> CGRect {
    let availW = max(1, container.width - padding * 2)
    let availH = max(1, container.height - padding * 2)
    guard imageSize.width > 0, imageSize.height > 0 else {
        return CGRect(x: padding, y: padding, width: availW, height: availH)
    }
    let scale = min(availW / imageSize.width, availH / imageSize.height)
    let w = imageSize.width * scale
    let h = imageSize.height * scale
    let x = (container.width - w) / 2
    let y = (container.height - h) / 2
    return CGRect(x: x, y: y, width: w, height: h)
}

private func developClampedPan(_ raw: CGSize, displaySize: CGSize, canvasSize: CGSize) -> CGSize {
    guard raw.width.isFinite, raw.height.isFinite,
          displaySize.width.isFinite, displaySize.height.isFinite else {
        return .zero
    }
    let maxX = displaySize.width > canvasSize.width
        ? (displaySize.width - canvasSize.width) / 2 + 24
        : 0
    let maxY = displaySize.height > canvasSize.height
        ? (displaySize.height - canvasSize.height) / 2 + 24
        : 0
    return CGSize(
        width: max(-maxX, min(maxX, raw.width)),
        height: max(-maxY, min(maxY, raw.height))
    )
}

private struct DevelopCanvasToolbarView: View {
    @ObservedObject var appState: AppState
    @ObservedObject var photo: PhotoItem

    var body: some View {
        HStack(spacing: 12) {
            // Rating, Flag & Auto-Advance
            HStack(spacing: 4) {
                Button {
                    appState.setFlag(photo.flag == .pick ? .none : .pick, for: photo)
                } label: {
                    Image(systemName: photo.flag == .pick ? "flag.fill" : "flag")
                        .foregroundColor(photo.flag == .pick ? .green : Color(white: 0.65))
                }
                .buttonStyle(.plain)
                .help("Pick (P)")

                Button {
                    appState.setFlag(photo.flag == .reject ? .none : .reject, for: photo)
                } label: {
                    Image(systemName: "xmark.circle\(photo.flag == .reject ? ".fill" : "")")
                        .foregroundColor(photo.flag == .reject ? .red : Color(white: 0.65))
                }
                .buttonStyle(.plain)
                .help("Reject (X)")

                HStack(spacing: 2) {
                    ForEach(1...5, id: \.self) { star in
                        Button {
                            appState.setRating(photo.rating == star ? 0 : star, for: photo)
                        } label: {
                            Image(systemName: star <= photo.rating ? "star.fill" : "star")
                                .font(.system(size: 11))
                                .foregroundColor(star <= photo.rating ? .yellow : Color(white: 0.45))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.leading, 4)

                Button {
                    appState.toggleAutoAdvance()
                } label: {
                    Text("Auto")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundColor(appState.autoAdvanceEnabled ? .white : Color(white: 0.6))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(appState.autoAdvanceEnabled ? Color.accentColor : Color(white: 0.22))
                        .cornerRadius(4)
                }
                .buttonStyle(.plain)
                .padding(.leading, 6)
                .help("Auto-Advance after rating/flagging (or hold Caps Lock)")
            }

            Spacer()

            // Zoom Fit / 100% / Pinch readout
            CanvasToolbarZoomButton(
                zoomState: appState.zoomState,
                isCropToolActive: appState.isCropToolActive,
                onToggle: { appState.toggleFitOr100() }
            )

            // Before / After
            Button {
                appState.showBeforeAfter.toggle()
            } label: {
                Label("Before/After", systemImage: "rectangle.split.2x1")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(appState.showBeforeAfter ? .black : Color(white: 0.78))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(appState.showBeforeAfter ? Color.yellow : Color(white: 0.24))
                    .cornerRadius(4)
            }
            .buttonStyle(.plain)
            .help("Hold or Press \\ for Before / After")

            // Rotate 90° CCW / CW
            Button {
                appState.rotateCounterClockwise()
            } label: {
                Image(systemName: "rotate.left")
                    .font(.system(size: 12))
                    .foregroundColor(Color(white: 0.78))
                    .padding(4)
                    .background(Color(white: 0.24))
                    .cornerRadius(4)
            }
            .buttonStyle(.plain)
            .help("Rotate Left 90° (Cmd+[)")

            Button {
                appState.rotateClockwise()
            } label: {
                Image(systemName: "rotate.right")
                    .font(.system(size: 12))
                    .foregroundColor(Color(white: 0.78))
                    .padding(4)
                    .background(Color(white: 0.24))
                    .cornerRadius(4)
            }
            .buttonStyle(.plain)
            .help("Rotate Right 90° (Cmd+])")

            // Crop tool toggle
            Button {
                appState.isCropToolActive.toggle()
            } label: {
                Label("Crop", systemImage: "crop")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(appState.isCropToolActive ? .white : Color(white: 0.78))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(appState.isCropToolActive ? Color.accentColor : Color(white: 0.24))
                    .cornerRadius(4)
            }
            .buttonStyle(.plain)

            Divider()
                .frame(height: 14)
                .background(Color(white: 0.25))

            // Undo / Redo
            Button {
                appState.undo()
            } label: {
                Image(systemName: "arrow.uturn.backward")
                    .font(.system(size: 12))
                    .padding(4)
                    .background(Color(white: 0.22))
                    .cornerRadius(4)
            }
            .buttonStyle(.plain)
            .disabled(!photo.canUndo)
            .foregroundColor(photo.canUndo ? Color(white: 0.9) : Color(white: 0.35))
            .help("Undo (Cmd+Z)")

            Button {
                appState.redo()
            } label: {
                Image(systemName: "arrow.uturn.forward")
                    .font(.system(size: 12))
                    .padding(4)
                    .background(Color(white: 0.22))
                    .cornerRadius(4)
            }
            .buttonStyle(.plain)
            .disabled(!photo.canRedo)
            .foregroundColor(photo.canRedo ? Color(white: 0.9) : Color(white: 0.35))
            .help("Redo (Cmd+Shift+Z)")
        }
        .padding(.horizontal, 14)
        .frame(height: 36)
        .background(Color(white: 0.15))
        .overlay(
            Rectangle()
                .frame(height: 1)
                .foregroundColor(Color(white: 0.08)),
            alignment: .top
        )
    }
}

// MARK: - Isolated GPU-Composited Zoom Canvas & Readouts

private struct DevelopCanvasImageView: View {
    let cgImage: CGImage
    let viewportTile: AppState.ViewportTile?
    let fitted: CGRect
    let canvasSize: CGSize
    let isCropToolActive: Bool
    @ObservedObject var zoomState: ZoomController
    let clampedPan: (CGSize, CGSize, CGSize) -> CGSize
    let onToggleFitOr100: () -> Void
    let onResetZoom: () -> Void
    let onPanEnded: () -> Void

    var body: some View {
        let effectiveScale: CGFloat = isCropToolActive ? 1.0 : max(1.0, zoomState.zoomScale)
        let displaySize = CGSize(width: fitted.width * effectiveScale, height: fitted.height * effectiveScale)
        let activePan = effectiveScale > 1.005
            ? clampedPan(zoomState.panOffset, displaySize, canvasSize)
            : .zero

        ZStack {
            ZStack(alignment: .topLeading) {
                Image(decorative: cgImage, scale: 1.0, orientation: .up)
                    .resizable()
                    .frame(width: fitted.width, height: fitted.height)

                if let tile = viewportTile {
                    Image(decorative: tile.image, scale: 1.0, orientation: .up)
                        .resizable()
                        .frame(
                            width: tile.normalizedRect.width * fitted.width,
                            height: tile.normalizedRect.height * fitted.height
                        )
                        .offset(
                            x: tile.normalizedRect.minX * fitted.width,
                            y: tile.normalizedRect.minY * fitted.height
                        )
                        .allowsHitTesting(false)
                }
            }
            .frame(width: fitted.width, height: fitted.height)
            .scaleEffect(effectiveScale)
            .offset(activePan)
        }
        .frame(width: canvasSize.width, height: canvasSize.height)
        .clipped()
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 3)
                .onChanged { value in
                    guard effectiveScale > 1.01 else { return }
                    let next = CGSize(
                        width: zoomState.dragStartPan.width + value.translation.width,
                        height: zoomState.dragStartPan.height + value.translation.height
                    )
                    zoomState.panOffset = clampedPan(next, displaySize, canvasSize)
                }
                .onEnded { _ in
                    guard effectiveScale > 1.01 else { return }
                    zoomState.dragStartPan = zoomState.panOffset
                    onPanEnded()
                }
        )
        .onTapGesture {
            guard !isCropToolActive else { return }
            if effectiveScale > 1.01 {
                onResetZoom()
            } else {
                onToggleFitOr100()
            }
        }
    }
}

private struct CanvasToolbarZoomButton: View {
    @ObservedObject var zoomState: ZoomController
    let isCropToolActive: Bool
    let onToggle: () -> Void

    private var label: String {
        if isCropToolActive || zoomState.zoomScale <= 1.005 {
            return "Fit"
        }
        if zoomState.isZoomedTo100 {
            return "100%"
        }
        return "\(Int((zoomState.zoomScale * 100).rounded()))%"
    }

    var body: some View {
        Button(action: onToggle) {
            let zoomed = zoomState.zoomScale > 1.005 && !isCropToolActive
            Text(label)
                .font(.system(size: 11, weight: .semibold))
                .monospacedDigit()
                .foregroundColor(zoomed ? .white : Color(white: 0.75))
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(zoomed ? Color.accentColor : Color(white: 0.24))
                .cornerRadius(4)
        }
        .buttonStyle(.plain)
        .help("Toggle Fit / 100% (Z), Pinch to Zoom, Cmd+= / Cmd- / Cmd+0")
    }
}

private struct NavigatorZoomControls: View {
    @ObservedObject var zoomState: ZoomController
    let isCropToolActive: Bool
    let onResetFit: () -> Void
    let onSelect100: () -> Void

    var body: some View {
        HStack {
            let isFit = zoomState.zoomScale <= 1.005 && !zoomState.isZoomedTo100
            Button("Fit", action: onResetFit)
                .font(.system(size: 10, weight: isFit ? .bold : .regular))
                .foregroundColor(isFit ? .white : Color(white: 0.65))
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(isFit ? Color(white: 0.3) : Color.clear)
                .cornerRadius(4)
                .buttonStyle(.plain)

            Button("100%", action: onSelect100)
                .disabled(isCropToolActive)
                .font(.system(size: 10, weight: zoomState.isZoomedTo100 ? .bold : .regular))
                .foregroundColor(zoomState.isZoomedTo100 ? .white : Color(white: 0.65))
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(zoomState.isZoomedTo100 ? Color(white: 0.3) : Color.clear)
                .cornerRadius(4)
                .buttonStyle(.plain)

            Spacer()

            if zoomState.zoomScale > 1.005 && !zoomState.isZoomedTo100 {
                Text("\(Int((zoomState.zoomScale * 100).rounded()))%")
                    .font(.system(size: 10, weight: .medium))
                    .monospacedDigit()
                    .foregroundColor(Color(white: 0.7))
            }
        }
    }
}

// MARK: - Trackpad Pinch / Scroll / Smart-Magnify Monitor

private final class FlippedCanvasOverlayNSView: NSView {
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private struct CanvasTrackpadMonitor: NSViewRepresentable {
    @ObservedObject var appState: AppState
    let isEnabled: Bool
    let onMagnify: (CGFloat, CGPoint, Bool) -> Void
    let onScroll: (CGSize) -> Void
    let onSmartMagnify: (CGPoint) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(
            appState: appState,
            isEnabled: isEnabled,
            onMagnify: onMagnify,
            onScroll: onScroll,
            onSmartMagnify: onSmartMagnify
        )
    }

    func makeNSView(context: Context) -> NSView {
        let view = FlippedCanvasOverlayNSView(frame: .zero)
        context.coordinator.hostView = view
        context.coordinator.install()
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.hostView = nsView
        context.coordinator.appState = appState
        context.coordinator.isEnabled = isEnabled
        context.coordinator.onMagnify = onMagnify
        context.coordinator.onScroll = onScroll
        context.coordinator.onSmartMagnify = onSmartMagnify
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.uninstall()
    }

    @MainActor
    final class Coordinator {
        weak var hostView: NSView?
        var appState: AppState
        var isEnabled: Bool
        var onMagnify: (CGFloat, CGPoint, Bool) -> Void
        var onScroll: (CGSize) -> Void
        var onSmartMagnify: (CGPoint) -> Void
        nonisolated(unsafe) private var monitor: Any?

        init(
            appState: AppState,
            isEnabled: Bool,
            onMagnify: @escaping (CGFloat, CGPoint, Bool) -> Void,
            onScroll: @escaping (CGSize) -> Void,
            onSmartMagnify: @escaping (CGPoint) -> Void
        ) {
            self.appState = appState
            self.isEnabled = isEnabled
            self.onMagnify = onMagnify
            self.onScroll = onScroll
            self.onSmartMagnify = onSmartMagnify
        }

        deinit {
            if let monitor {
                NSEvent.removeMonitor(monitor)
            }
        }

        func install() {
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(
                matching: [.magnify, .smartMagnify, .scrollWheel]
            ) { [weak self] event in
                guard let self else { return event }
                return self.handle(event) ? nil : event
            }
        }

        func uninstall() {
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
        }

        private func handle(_ event: NSEvent) -> Bool {
            guard let view = hostView,
                  let window = view.window,
                  event.window === window else {
                return false
            }
            guard isEnabled,
                  appState.activeModule == .develop,
                  !appState.isCropToolActive,
                  !appState.isExportSheetPresented,
                  !appState.isDeleteConfirmationPresented,
                  !appState.isWorkspaceSetupPresented else {
                return false
            }
            if let responder = NSApp.keyWindow?.firstResponder, responder is NSText {
                return false
            }

            let localPt = view.convert(event.locationInWindow, from: nil)
            guard view.bounds.contains(localPt) else {
                return false
            }

            switch event.type {
            case .magnify:
                let ended = (event.phase == .ended || event.phase == .cancelled)
                onMagnify(event.magnification, localPt, ended)
                return true
            case .smartMagnify:
                onSmartMagnify(localPt)
                return true
            case .scrollWheel:
                guard appState.zoomScale > 1.01 || appState.isZoomedTo100 else {
                    return false
                }
                let factor: CGFloat = event.hasPreciseScrollingDeltas ? 1.0 : 10.0
                let dx = event.scrollingDeltaX * factor
                let dy = event.scrollingDeltaY * factor
                if dx.isFinite && dy.isFinite {
                    onScroll(CGSize(width: dx, height: dy))
                }
                return true
            default:
                return false
            }
        }
    }
}

// MARK: - Left Sidebar (Navigator, Presets, History, Metadata)

private struct DevelopLeftSidebar: View {
    @ObservedObject var appState: AppState
    @ObservedObject var photo: PhotoItem

    @State private var navigatorExpanded = true
    @State private var presetsExpanded = true
    @State private var historyExpanded = true
    @State private var metadataExpanded = true

    var body: some View {
        ScrollView {
            VStack(spacing: 1) {
                sidebarSection("Navigator", isExpanded: $navigatorExpanded) {
                    navigatorContent
                }

                sidebarSection("Presets", isExpanded: $presetsExpanded) {
                    PresetsListView { preset in
                        appState.applyPreset(preset)
                    }
                }

                sidebarSection("History", isExpanded: $historyExpanded) {
                    historyContent
                }

                sidebarSection("Metadata", isExpanded: $metadataExpanded) {
                    metadataContent
                }
            }
        }
        .background(Color(red: 0.15, green: 0.15, blue: 0.15))
    }

    private func sidebarSection<Content: View>(
        _ title: String,
        isExpanded: Binding<Bool>,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(spacing: 0) {
            Button {
                withAnimation(.easeInOut(duration: 0.15)) {
                    isExpanded.wrappedValue.toggle()
                }
            } label: {
                HStack {
                    Image(systemName: isExpanded.wrappedValue ? "chevron.down" : "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(Color(white: 0.6))
                        .frame(width: 12)
                    Text(title)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(Color(white: 0.9))
                    Spacer()
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(Color(white: 0.18))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isExpanded.wrappedValue {
                content()
                    .padding(10)
                    .background(Color(red: 0.15, green: 0.15, blue: 0.15))
            }

            Divider().background(Color(white: 0.10))
        }
    }

    private var navigatorContent: some View {
        VStack(spacing: 8) {
            NavigatorPreviewBox(
                appState: appState,
                photo: photo,
                zoomState: appState.zoomState
            )

            NavigatorZoomControls(
                zoomState: appState.zoomState,
                isCropToolActive: appState.isCropToolActive,
                onResetFit: { appState.resetZoom() },
                onSelect100: {
                    if !appState.isZoomedTo100 && !appState.isCropToolActive {
                        appState.zoomScale = appState.computed100PercentZoomScale()
                        appState.isZoomedTo100 = true
                    }
                }
            )
        }
    }

    private var historyContent: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(Array(photo.history.enumerated().reversed()), id: \.element.id) { index, entry in
                let isCurrent = index == photo.historyIndex
                let isFuture = index > photo.historyIndex
                Button {
                    appState.jumpToHistory(index: index)
                } label: {
                    HStack {
                        Circle()
                            .fill(isCurrent ? Color.accentColor : Color.clear)
                            .frame(width: 6, height: 6)
                        Text(entry.label)
                            .font(.system(size: 11, weight: isCurrent ? .semibold : .regular))
                            .foregroundColor(isFuture ? Color(white: 0.45) : (isCurrent ? .white : Color(white: 0.78)))
                            .lineLimit(1)
                        Spacer()
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 4)
                    .background(isCurrent ? Color(white: 0.24) : Color.clear)
                    .cornerRadius(4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    @ViewBuilder
    private var metadataContent: some View {
        VStack(alignment: .leading, spacing: 5) {
            metadataRow("File", photo.filename)
            if let meta = photo.metadata {
                if let camera = meta.displayCameraName {
                    metadataRow("Camera", camera)
                }
                if let lens = meta.lensModel {
                    metadataRow("Lens", lens)
                }
                metadataRow("Dimensions", "\(meta.pixelWidth) × \(meta.pixelHeight)")
                if let iso = meta.iso {
                    metadataRow("ISO", "\(iso)")
                }
                if let fl = meta.focalLength {
                    metadataRow("Focal Length", String(format: "%.0f mm", fl))
                }
                if let f = meta.fNumber {
                    metadataRow("Aperture", String(format: "f/%.1f", f))
                }
                if let shutter = meta.shutterSpeedDescription {
                    metadataRow("Shutter", "\(shutter) s")
                }
                if let date = meta.captureDate {
                    metadataRow("Captured", date.formatted(date: .abbreviated, time: .shortened))
                }
            }
            if let mode = photo.source?.mode {
                let label = switch mode {
                case .nativeRAW: "Native RAW"
                case .embeddedPreview: "Embedded Preview"
                case .bitmap: "Bitmap"
                }
                metadataRow("Decode", label)
            }
        }
    }

    private func metadataRow(_ label: String, _ value: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Text(label)
                .font(.system(size: 10))
                .foregroundColor(Color(white: 0.55))
                .frame(width: 72, alignment: .leading)
            Text(value)
                .font(.system(size: 10, weight: .medium))
                .foregroundColor(Color(white: 0.85))
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct NavigatorPreviewBox: View {
    @ObservedObject var appState: AppState
    @ObservedObject var photo: PhotoItem
    @ObservedObject var zoomState: ZoomController

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color(white: 0.1)

                if let preview = appState.renderedImage ?? photo.thumbnail {
                    let imgSize = CGSize(width: CGFloat(preview.width), height: CGFloat(preview.height))
                    let thumbRect = developFittedRect(imageSize: imgSize, in: geo.size, padding: 2)

                    Image(decorative: preview, scale: 1.0, orientation: .up)
                        .resizable()
                        .frame(width: thumbRect.width, height: thumbRect.height)
                        .position(x: thumbRect.midX, y: thumbRect.midY)

                    let canvasSize = appState.canvasPointSize
                    let canvasFitted = developFittedRect(
                        imageSize: imgSize,
                        in: canvasSize,
                        padding: appState.isFullscreenPreview ? 8 : 20
                    ).size

                    if !appState.isCropToolActive,
                       let vr = ViewportCropMath.visibleNormalizedRect(
                           fittedSize: canvasFitted,
                           canvasSize: canvasSize,
                           zoomScale: zoomState.zoomScale,
                           panOffset: zoomState.panOffset
                       ) {
                        let boxW = max(8, vr.width * thumbRect.width)
                        let boxH = max(8, vr.height * thumbRect.height)
                        let boxCenterX = thumbRect.minX + vr.midX * thumbRect.width
                        let boxCenterY = thumbRect.minY + vr.midY * thumbRect.height

                        Rectangle()
                            .fill(Color.white.opacity(0.18))
                            .overlay(
                                Rectangle()
                                    .stroke(Color.white.opacity(0.92), lineWidth: 1.5)
                            )
                            .frame(width: boxW, height: boxH)
                            .position(x: boxCenterX, y: boxCenterY)
                            .allowsHitTesting(false)
                    }
                } else {
                    Image(systemName: "photo")
                        .foregroundColor(Color(white: 0.4))
                }
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        guard !appState.isCropToolActive,
                              zoomState.zoomScale > 1.01,
                              let preview = appState.renderedImage ?? photo.thumbnail else { return }

                        let imgSize = CGSize(width: CGFloat(preview.width), height: CGFloat(preview.height))
                        let thumbRect = developFittedRect(imageSize: imgSize, in: geo.size, padding: 2)
                        guard thumbRect.width > 1, thumbRect.height > 1 else { return }

                        let u = (value.location.x - thumbRect.minX) / thumbRect.width
                        let v = (value.location.y - thumbRect.minY) / thumbRect.height

                        let canvasSize = appState.canvasPointSize
                        let canvasFitted = developFittedRect(
                            imageSize: imgSize,
                            in: canvasSize,
                            padding: appState.isFullscreenPreview ? 8 : 20
                        ).size
                        let rawPan = ViewportCropMath.panOffset(
                            forNormalizedCenter: CGPoint(x: u, y: v),
                            fittedSize: canvasFitted,
                            zoomScale: zoomState.zoomScale
                        )
                        let displaySize = CGSize(
                            width: canvasFitted.width * zoomState.zoomScale,
                            height: canvasFitted.height * zoomState.zoomScale
                        )
                        let clamped = developClampedPan(rawPan, displaySize: displaySize, canvasSize: canvasSize)
                        zoomState.panOffset = clamped
                        zoomState.dragStartPan = clamped
                    }
                    .onEnded { _ in
                        guard !appState.isCropToolActive, zoomState.zoomScale > 1.01 else { return }
                        appState.scheduleViewportPanRefine(delayMilliseconds: 60)
                    }
            )
        }
        .frame(height: 130)
        .cornerRadius(4)
    }
}
