import AppKit
import DevelopPanels
import EditEngine
import RawCore
import SwiftUI

struct DevelopView: View {
    @ObservedObject var appState: AppState

    @State private var panOffset: CGSize = .zero
    @State private var dragStartPan: CGSize = .zero

    var body: some View {
        if let photo = appState.activePhoto {
            HStack(spacing: 0) {
                DevelopLeftSidebar(appState: appState, photo: photo)
                    .frame(width: 256)

                Divider().background(Color(white: 0.08))

                developCanvas(for: photo)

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
                    onEditingChanged: { editing in
                        appState.onEditingChanged(editing)
                    }
                )
                .frame(width: 312)
            }
            .onChange(of: appState.activePhotoID) { _, _ in
                panOffset = .zero
                dragStartPan = .zero
            }
            .onChange(of: appState.isZoomedTo100) { _, zoomed in
                if !zoomed {
                    panOffset = .zero
                    dragStartPan = .zero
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
                Color(white: 0.08)

                GeometryReader { geo in
                    let scale = NSScreen.main?.backingScaleFactor ?? 2.0
                    let canvasSize = geo.size
                    let effectiveZoom100 = appState.isZoomedTo100 && !appState.isCropToolActive

                    ZStack {
                        if let cgImage = appState.renderedImage {
                            let imgW = CGFloat(cgImage.width)
                            let imgH = CGFloat(cgImage.height)

                            if effectiveZoom100 {
                                let displayW = imgW / scale
                                let displayH = imgH / scale
                                Image(decorative: cgImage, scale: scale, orientation: .up)
                                    .resizable()
                                    .frame(width: displayW, height: displayH)
                                    .offset(panOffset)
                                    .frame(width: canvasSize.width, height: canvasSize.height)
                                    .clipped()
                                    .contentShape(Rectangle())
                                    .gesture(
                                        DragGesture(minimumDistance: 3)
                                            .onChanged { value in
                                                let maxX = max(0, (displayW - canvasSize.width) / 2 + 40)
                                                let maxY = max(0, (displayH - canvasSize.height) / 2 + 40)
                                                let nextX = dragStartPan.width + value.translation.width
                                                let nextY = dragStartPan.height + value.translation.height
                                                panOffset = CGSize(
                                                    width: max(-maxX, min(maxX, nextX)),
                                                    height: max(-maxY, min(maxY, nextY))
                                                )
                                            }
                                            .onEnded { _ in
                                                dragStartPan = panOffset
                                            }
                                    )
                                    .onTapGesture {
                                        appState.isZoomedTo100 = false
                                    }
                            } else {
                                let fitted = fittedRect(
                                    imageSize: CGSize(width: imgW, height: imgH),
                                    in: canvasSize,
                                    padding: 20
                                )

                                Image(decorative: cgImage, scale: 1.0, orientation: .up)
                                    .resizable()
                                    .frame(width: fitted.width, height: fitted.height)
                                    .position(x: fitted.midX, y: fitted.midY)
                                    .contentShape(Rectangle())
                                    .onTapGesture {
                                        if !appState.isCropToolActive {
                                            dragStartPan = .zero
                                            panOffset = .zero
                                            appState.isZoomedTo100 = true
                                        }
                                    }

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
                    .onAppear {
                        appState.canvasPixelSize = CGSize(
                            width: canvasSize.width * scale,
                            height: canvasSize.height * scale
                        )
                    }
                    .onChange(of: canvasSize) { _, newSize in
                        appState.canvasPixelSize = CGSize(
                            width: newSize.width * scale,
                            height: newSize.height * scale
                        )
                    }
                }

                // Top overlays: Preview quality badge + Before/After badge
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

            canvasToolbar(for: photo)
        }
    }

    private func canvasToolbar(for photo: PhotoItem) -> some View {
        HStack(spacing: 12) {
            // Rating & Flag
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
            }

            Spacer()

            // Zoom Fit / 100%
            Button {
                appState.isZoomedTo100.toggle()
            } label: {
                Text(appState.isZoomedTo100 ? "100%" : "Fit")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(appState.isZoomedTo100 ? .white : Color(white: 0.75))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(appState.isZoomedTo100 ? Color.accentColor : Color(white: 0.24))
                    .cornerRadius(4)
            }
            .buttonStyle(.plain)
            .help("Toggle Fit / 100% (Z)")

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
            .help("Before / After (\\)")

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

            // Undo / Redo / Reset
            Button {
                appState.undo()
            } label: {
                Image(systemName: "arrow.uturn.backward")
                    .font(.system(size: 12))
            }
            .buttonStyle(.plain)
            .disabled(!photo.canUndo)
            .foregroundColor(photo.canUndo ? Color(white: 0.85) : Color(white: 0.35))
            .help("Undo (Cmd+Z)")

            Button {
                appState.redo()
            } label: {
                Image(systemName: "arrow.uturn.forward")
                    .font(.system(size: 12))
            }
            .buttonStyle(.plain)
            .disabled(!photo.canRedo)
            .foregroundColor(photo.canRedo ? Color(white: 0.85) : Color(white: 0.35))
            .help("Redo (Cmd+Shift+Z)")

            Button {
                appState.resetAllSettings()
            } label: {
                Text("Reset All")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(photo.isEdited ? .white : Color(white: 0.45))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color(white: 0.24))
                    .cornerRadius(4)
            }
            .buttonStyle(.plain)
            .disabled(!photo.isEdited)
            .help("Reset All Settings (Cmd+Shift+R)")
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

    private func fittedRect(imageSize: CGSize, in container: CGSize, padding: CGFloat) -> CGRect {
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
            ZStack {
                Color(white: 0.1)
                if let preview = appState.renderedImage ?? photo.thumbnail {
                    Image(decorative: preview, scale: 1.0, orientation: .up)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                } else {
                    Image(systemName: "photo")
                        .foregroundColor(Color(white: 0.4))
                }
            }
            .frame(height: 130)
            .cornerRadius(4)

            HStack {
                Button("Fit") {
                    appState.isZoomedTo100 = false
                }
                .font(.system(size: 10, weight: !appState.isZoomedTo100 ? .bold : .regular))
                .foregroundColor(!appState.isZoomedTo100 ? .white : Color(white: 0.65))
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(!appState.isZoomedTo100 ? Color(white: 0.3) : Color.clear)
                .cornerRadius(4)
                .buttonStyle(.plain)

                Button("100%") {
                    appState.isZoomedTo100 = true
                }
                .font(.system(size: 10, weight: appState.isZoomedTo100 ? .bold : .regular))
                .foregroundColor(appState.isZoomedTo100 ? .white : Color(white: 0.65))
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(appState.isZoomedTo100 ? Color(white: 0.3) : Color.clear)
                .cornerRadius(4)
                .buttonStyle(.plain)

                Spacer()
            }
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
                if let make = meta.cameraMake, let model = meta.cameraModel {
                    metadataRow("Camera", "\(make) \(model)")
                } else if let model = meta.cameraModel {
                    metadataRow("Camera", model)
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
