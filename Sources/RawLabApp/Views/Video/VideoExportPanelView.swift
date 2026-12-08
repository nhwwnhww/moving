import AppKit
import DevelopPanels
import EditEngine
import SwiftUI
import UniformTypeIdentifiers
import VideoEngine

/// Right-side Export Specification Panel for Video Develop `Export` tab.
/// Drives 10-bit zero-copy Metal grading + VideoToolbox hardware encoding via `VideoTimelineExporter`.
struct VideoExportPanelView: View {
    private enum Layout {
        static let labelWidth: CGFloat = 92
        static let cornerRadius: CGFloat = 5
        static let bannerPadding: CGFloat = 10
    }

    @ObservedObject var workspace: VideoWorkspaceState

    @State private var preset: VideoExportPreset = .hevc10Bit
    @State private var resolution: VideoExportResolution = .matchSource
    @State private var frameRate: VideoExportFrameRate = .matchSource
    @State private var exportRange: VideoExportRange = .fullTimeline
    @State private var destinationFolderURL: URL?
    @State private var filenameBase: String = "Moving_Sequence"

    @State private var isExporting = false
    @State private var progress: VideoExportProgress?
    @State private var exportedURL: URL?
    @State private var exportError: String?
    @State private var exportTask: Task<Void, Never>?

    private var hasValidInOutRange: Bool {
        guard let range = workspace.playerController?.clipRange else { return false }
        return range.inPoint != nil || range.outPoint != nil
    }

    private var sourceDimensions: (width: Int, height: Int) {
        if let firstClip = workspace.timeline.v1Clips.first,
           let meta = workspace.sourceVideo(for: firstClip)?.metadata,
           meta.pixelWidth > 0, meta.pixelHeight > 0 {
            return firstClip.crop.croppedDimensions(
                sourceWidth: meta.pixelWidth,
                sourceHeight: meta.pixelHeight
            )
        }
        return (1920, 1080)
    }

    private var sourceFPS: Double {
        if let firstClip = workspace.timeline.v1Clips.first,
           let fps = workspace.sourceVideo(for: firstClip)?.metadata?.nominalFrameRate,
           fps.isFinite, fps > 0 {
            return fps
        }
        return VideoPlayerController.defaultFrameRate
    }

    private var resolvedOutputDims: (width: Int, height: Int) {
        resolution.resolvedDimensions(sourceWidth: sourceDimensions.width, sourceHeight: sourceDimensions.height)
    }

    private var resolvedOutputFPS: Double {
        frameRate.resolvedFPS(sourceFPS: sourceFPS)
    }

    private var resolvedFolderURL: URL {
        if let destinationFolderURL { return destinationFolderURL }
        let fm = FileManager.default
        return fm.urls(for: .moviesDirectory, in: .userDomainMask).first
            ?? fm.urls(for: .desktopDirectory, in: .userDomainMask).first
            ?? fm.temporaryDirectory
    }

    private var effectiveFilename: String {
        let trimmed = filenameBase.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = trimmed.isEmpty ? "Moving_Sequence" : trimmed
        let sanitized = base.replacingOccurrences(of: "/", with: "-")
        return "\(sanitized).\(preset.fileExtension)"
    }

    private var effectiveOutputURL: URL {
        resolvedFolderURL.appendingPathComponent(effectiveFilename, isDirectory: false)
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 14) {
                    summaryCard
                    specSection
                    destinationSection
                    statusCards
                }
                .padding(14)
            }

            Divider().background(DevelopTheme.divider)
            bottomActionBar
        }
        .background(DevelopTheme.panelBackground)
        .onAppear {
            if !hasValidInOutRange {
                exportRange = .fullTimeline
            }
        }
        .onDisappear {
            exportTask?.cancel()
        }
    }

    // MARK: - Sections

    private var summaryCard: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: "film.stack")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(DevelopTheme.accent)
                Text("Export Settings")
                    .font(DevelopTheme.subheaderFont)
                    .foregroundStyle(DevelopTheme.labelPrimary)
                Spacer()
                Text("10-bit GPU")
                    .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.orange)
                    .cornerRadius(3)
            }

            let count = workspace.timeline.v1Clips.count
            let dims = resolvedOutputDims
            let fpsLabel = VideoMetadataDisplay.fpsLabel(resolvedOutputFPS)
            Text("\(count) clip\(count == 1 ? "" : "s") · \(dims.width)×\(dims.height) · \(fpsLabel)")
                .font(DevelopTheme.valueFont)
                .foregroundStyle(DevelopTheme.labelSecondary)
        }
        .padding(10)
        .background(DevelopTheme.sectionHeaderBackground)
        .overlay(
            RoundedRectangle(cornerRadius: Layout.cornerRadius)
                .stroke(DevelopTheme.border, lineWidth: 1)
        )
        .cornerRadius(Layout.cornerRadius)
    }

    private var specSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            specRow("Codec Preset") {
                Picker("", selection: $preset) {
                    ForEach(VideoExportPreset.allCases) { item in
                        Text(item.displayName).tag(item)
                    }
                }
                .labelsHidden()
                .controlSize(.small)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .disabled(isExporting)
            }

            specRow("Resolution") {
                Picker("", selection: $resolution) {
                    ForEach(VideoExportResolution.allCases) { item in
                        Text(item.displayName).tag(item)
                    }
                }
                .labelsHidden()
                .controlSize(.small)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .disabled(isExporting)
            }

            specRow("Frame Rate") {
                Picker("", selection: $frameRate) {
                    ForEach(VideoExportFrameRate.allCases) { item in
                        Text(item.displayName).tag(item)
                    }
                }
                .labelsHidden()
                .controlSize(.small)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .disabled(isExporting)
            }

            specRow("Color Tag") {
                HStack {
                    Spacer()
                    Text(workspace.defaultExportOutputColorSpace.displayName)
                        .font(DevelopTheme.valueFont)
                        .foregroundStyle(DevelopTheme.labelPrimary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(DevelopTheme.fieldBackground)
                        .overlay(
                            RoundedRectangle(cornerRadius: 4)
                                .stroke(DevelopTheme.border, lineWidth: 1)
                        )
                        .cornerRadius(4)
                }
            }

            specRow("Range") {
                Picker("", selection: $exportRange) {
                    ForEach(VideoExportRange.allCases) { item in
                        Text(item.displayName).tag(item)
                    }
                }
                .labelsHidden()
                .controlSize(.small)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .disabled(isExporting || !hasValidInOutRange)
            }

            if exportRange == .inOutRange,
               let range = workspace.playerController?.clipRange {
                let total = workspace.timeline.totalDurationSeconds
                let startSec = min(max(0, range.inPoint?.seconds ?? 0), total)
                let endSec = min(max(startSec, range.outPoint?.seconds ?? total), total)
                specRow("Span") {
                    HStack {
                        Spacer()
                        Text(VideoMetadataDisplay.shortDuration(max(0, endSec - startSec)))
                            .font(DevelopTheme.valueFont)
                            .foregroundStyle(DevelopTheme.accent)
                    }
                }
            }
        }
    }

    private var destinationSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Output Destination")
                .font(DevelopTheme.subheaderFont)
                .foregroundStyle(DevelopTheme.labelSecondary)

            HStack(spacing: 6) {
                TextField("Filename", text: $filenameBase)
                    .textFieldStyle(.plain)
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(DevelopTheme.labelPrimary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(DevelopTheme.fieldBackground)
                    .overlay(
                        RoundedRectangle(cornerRadius: 4)
                            .stroke(DevelopTheme.border, lineWidth: 1)
                    )
                    .cornerRadius(4)
                    .disabled(isExporting)

                Text(".\(preset.fileExtension)")
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(DevelopTheme.labelSecondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 5)
                    .background(DevelopTheme.sectionHeaderBackground)
                    .cornerRadius(4)
            }

            HStack(spacing: 6) {
                Image(systemName: "folder")
                    .font(.system(size: 10.5))
                    .foregroundStyle(DevelopTheme.labelMuted)
                Text(resolvedFolderURL.path)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(DevelopTheme.labelSecondary)
                    .lineLimit(1)
                    .truncationMode(.head)
                Spacer(minLength: 4)
                Button("Folder…") {
                    chooseFolder()
                }
                .controlSize(.small)
                .disabled(isExporting)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(DevelopTheme.fieldBackground)
            .overlay(
                RoundedRectangle(cornerRadius: 4)
                    .stroke(DevelopTheme.border, lineWidth: 1)
            )
            .cornerRadius(4)
        }
    }

    @ViewBuilder
    private var statusCards: some View {
        if let completedURL = exportedURL, !isExporting {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 16))
                        .foregroundStyle(.green)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Export Complete")
                            .font(DevelopTheme.subheaderFont)
                            .foregroundStyle(DevelopTheme.labelPrimary)
                        Text(completedURL.lastPathComponent)
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(DevelopTheme.labelSecondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer()
                }

                Button("Reveal in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([completedURL])
                }
                .controlSize(.small)
            }
            .padding(Layout.bannerPadding)
            .background(Color.green.opacity(0.10))
            .overlay(
                RoundedRectangle(cornerRadius: Layout.cornerRadius)
                    .stroke(Color.green.opacity(0.35), lineWidth: 1)
            )
            .cornerRadius(Layout.cornerRadius)
        }

        if let exportError {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                Text(exportError)
                    .font(DevelopTheme.labelFont)
                    .foregroundStyle(DevelopTheme.labelPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
            }
            .padding(Layout.bannerPadding)
            .background(Color.red.opacity(0.14))
            .overlay(
                RoundedRectangle(cornerRadius: Layout.cornerRadius)
                    .stroke(Color.red.opacity(0.45), lineWidth: 1)
            )
            .cornerRadius(Layout.cornerRadius)
        }
    }

    private var bottomActionBar: some View {
        VStack(spacing: 8) {
            if isExporting, let progress {
                ProgressView(value: progress.fraction, total: 1.0)
                    .progressViewStyle(.linear)

                HStack {
                    Text("\(Int((progress.fraction * 100).rounded()))% · \(progress.framesCompleted)/\(progress.estimatedFrames) f")
                        .font(DevelopTheme.valueFont)
                        .foregroundStyle(DevelopTheme.labelPrimary)
                        .monospacedDigit()
                    Spacer()
                    if let eta = progress.estimatedRemainingSeconds, eta.isFinite {
                        Text("ETA \(VideoMetadataDisplay.shortDuration(eta))")
                            .font(DevelopTheme.valueFont)
                            .foregroundStyle(DevelopTheme.labelSecondary)
                            .monospacedDigit()
                    } else {
                        Text("Estimating…")
                            .font(DevelopTheme.labelFont)
                            .foregroundStyle(DevelopTheme.labelMuted)
                    }
                }

                Button(role: .cancel) {
                    exportTask?.cancel()
                } label: {
                    Text("Cancel")
                        .font(.system(size: 12, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.bordered)
            } else {
                Button {
                    startExport()
                } label: {
                    Label("Export Video", systemImage: "square.and.arrow.up")
                        .font(.system(size: 12.5, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .disabled(!workspace.canExportTimeline)
            }
        }
        .padding(14)
        .background(DevelopTheme.sectionHeaderBackground)
    }

    private func specRow<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 8) {
            Text(title)
                .font(DevelopTheme.labelFont)
                .foregroundStyle(DevelopTheme.labelSecondary)
                .frame(width: Layout.labelWidth, alignment: .leading)
                .lineLimit(1)
            content()
        }
    }

    // MARK: - Actions

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.title = "Choose Export Folder"
        panel.prompt = "Select"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = resolvedFolderURL
        if panel.runModal() == .OK, let url = panel.url {
            destinationFolderURL = url.standardizedFileURL
        }
    }

    private func startExport() {
        workspace.ensureEngineInitialized()
        workspace.pausePlayback()

        guard let renderer = workspace.renderer else {
            exportError = workspace.rendererErrorMessage ?? "Metal renderer unavailable."
            return
        }

        let segments = workspace.makeExportSegments()
        guard !segments.isEmpty else {
            exportError = VideoExportError.emptyTimeline.localizedDescription
            return
        }

        let clipRange = workspace.playerController?.clipRange
        let request = VideoExportRequest(
            segments: segments,
            preset: preset,
            resolution: resolution,
            frameRate: frameRate,
            outputColorSpace: workspace.defaultExportOutputColorSpace,
            exportRange: exportRange,
            inPointSeconds: clipRange?.inPoint?.seconds,
            outPointSeconds: clipRange?.outPoint?.seconds,
            outputURL: effectiveOutputURL
        )

        isExporting = true
        exportError = nil
        exportedURL = nil
        progress = VideoExportProgress(
            fraction: 0,
            framesCompleted: 0,
            estimatedFrames: 1,
            elapsedSeconds: 0,
            estimatedRemainingSeconds: nil
        )

        let exporter = VideoTimelineExporter(renderer: renderer)
        exportTask = Task {
            do {
                let outputURL = try await exporter.export(request) { update in
                    Task { @MainActor in
                        self.progress = update
                    }
                }
                await MainActor.run {
                    self.isExporting = false
                    self.exportedURL = outputURL
                    self.exportTask = nil
                }
            } catch is CancellationError {
                await MainActor.run {
                    self.isExporting = false
                    self.progress = nil
                    self.exportError = VideoExportError.cancelled.localizedDescription
                    self.exportTask = nil
                }
            } catch {
                await MainActor.run {
                    self.isExporting = false
                    self.progress = nil
                    self.exportError = error.localizedDescription
                    self.exportTask = nil
                }
            }
        }
    }
}

/// Minimalist bottom preview scrubber shown exclusively in Video Develop `Export` mode:
/// timestamp ruler + draggable playhead + play/pause + timecode (no V1/A1 tracks or clip blocks).
struct VideoExportPreviewScrubberView: View {
    private enum Layout {
        static let barHeight: CGFloat = 58
    }

    @ObservedObject var workspace: VideoWorkspaceState

    var body: some View {
        if let player = workspace.playerController {
            ExportScrubberContent(workspace: workspace, player: player)
        } else {
            Color(white: 0.12)
                .frame(height: Layout.barHeight)
        }
    }
}

private struct ExportScrubberContent: View {
    private enum Layout {
        static let barHeight: CGFloat = 58
        static let rulerCoordinateSpace = "exportPreviewRulerSpace"
        static let tickCount: Int = 24
    }

    @ObservedObject var workspace: VideoWorkspaceState
    @ObservedObject var player: VideoPlayerController

    @State private var isScrubbing = false
    @State private var scrubSeconds: Double = 0

    private var effectiveDuration: Double {
        max(workspace.timeline.totalDurationSeconds, player.durationSeconds)
    }

    private var displaySeconds: Double {
        let raw = isScrubbing ? scrubSeconds : player.currentTimeSeconds
        guard effectiveDuration > 0 else { return 0 }
        return min(max(raw, 0), effectiveDuration)
    }

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 10) {
                Button {
                    player.handle(.togglePlayPause)
                } label: {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 28, height: 22)
                        .background(player.isPlaying ? DevelopTheme.accent : Color(white: 0.28))
                        .cornerRadius(4)
                }
                .buttonStyle(.plain)
                .help("Play / Pause (Space)")

                GeometryReader { geo in
                    let width = max(geo.size.width, 1)
                    let duration = effectiveDuration
                    let canScrub = duration > 0.001
                    let frac = canScrub ? min(max(displaySeconds / duration, 0), 1) : 0
                    let playheadX = CGFloat(frac) * width

                    let inSec = player.clipRange.inPoint?.seconds
                    let outSec = player.clipRange.outPoint?.seconds
                    let hasRange = inSec != nil || outSec != nil
                    let inX = canScrub ? CGFloat(min(max(inSec ?? 0, 0), duration) / duration) * width : 0
                    let outX = canScrub ? CGFloat(min(max(outSec ?? duration, inSec ?? 0), duration) / duration) * width : width

                    ZStack(alignment: .leading) {
                        VStack(spacing: 3) {
                            HStack(spacing: 0) {
                                ForEach(0..<Layout.tickCount, id: \.self) { idx in
                                    Rectangle()
                                        .fill(Color.white.opacity(idx % 4 == 0 ? 0.25 : 0.10))
                                        .frame(width: 1, height: idx % 4 == 0 ? 6 : 4)
                                    if idx < Layout.tickCount - 1 {
                                        Spacer(minLength: 0)
                                    }
                                }
                            }

                            ZStack(alignment: .leading) {
                                RoundedRectangle(cornerRadius: 3)
                                    .fill(DevelopTheme.wellBackground)
                                    .frame(height: 6)

                                if canScrub {
                                    if hasRange {
                                        RoundedRectangle(cornerRadius: 3)
                                            .fill(DevelopTheme.accent.opacity(0.35))
                                            .frame(width: max(outX - inX, 2), height: 6)
                                            .offset(x: inX)
                                    }

                                    RoundedRectangle(cornerRadius: 3)
                                        .fill(DevelopTheme.sliderTrackFill)
                                        .frame(width: max(playheadX, 0), height: 6)
                                }
                            }
                        }

                        if canScrub {
                            VStack(spacing: 0) {
                                RoundedRectangle(cornerRadius: 2)
                                    .fill(Color.orange)
                                    .frame(width: 8, height: 8)
                                Rectangle()
                                    .fill(Color.orange)
                                    .frame(width: 2)
                            }
                            .frame(height: 28)
                            .offset(x: playheadX - 4)
                            .allowsHitTesting(false)
                        }
                    }
                    .coordinateSpace(name: Layout.rulerCoordinateSpace)
                    .frame(height: 28)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0, coordinateSpace: .named(Layout.rulerCoordinateSpace))
                            .onChanged { value in
                                guard canScrub else { return }
                                let p = min(max(Double(value.location.x / width), 0), 1)
                                let target = p * duration
                                isScrubbing = true
                                scrubSeconds = target
                                player.seek(toSeconds: target, exact: false)
                            }
                            .onEnded { value in
                                guard canScrub else {
                                    isScrubbing = false
                                    return
                                }
                                let p = min(max(Double(value.location.x / width), 0), 1)
                                let target = p * duration
                                scrubSeconds = target
                                isScrubbing = false
                                player.seek(toSeconds: target, exact: true)
                            }
                    )
                }
                .frame(height: 28)

                HStack(spacing: 4) {
                    Text(VideoMetadataDisplay.smpteTimecode(seconds: displaySeconds, fps: player.nominalFrameRate))
                        .foregroundStyle(player.isPlaying ? DevelopTheme.accent : DevelopTheme.labelPrimary)
                    Text("/")
                        .foregroundStyle(DevelopTheme.labelMuted)
                    Text(VideoMetadataDisplay.smpteTimecode(seconds: effectiveDuration, fps: player.nominalFrameRate))
                        .foregroundStyle(DevelopTheme.labelSecondary)
                }
                .font(DevelopTheme.valueFont)
                .monospacedDigit()
            }
        }
        .padding(.horizontal, 14)
        .frame(height: Layout.barHeight)
        .background(DevelopTheme.panelBackground)
    }
}
