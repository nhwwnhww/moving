import DevelopPanels
import EditEngine
import SwiftUI
import VideoEngine

/// Premiere Pro + DaVinci Resolve style Video Develop workbench split into
/// `Edit` (Media Bin + Viewport + CST/LUT + V1/A1 Timeline) and
/// `Color` (Full-width Viewport + Waveform/Primary Wheels/Basic + V1/A1 Timeline).
struct VideoDevelopView: View {
    private enum Layout {
        static let mediaBinRange: ClosedRange<Double> = 180...420
        static let inspectorRange: ClosedRange<Double> = 260...480
        static let timelineRange: ClosedRange<Double> = 140...420
        static let defaultMediaBinWidth: Double = 248
        static let defaultInspectorWidth: Double = 312
        static let defaultTimelineHeight: Double = 180
        static let subHeaderHeight: CGFloat = 32
        static let hudPadding: CGFloat = 12
        static let pillCornerRadius: CGFloat = 5
    }

    @ObservedObject var workspace: VideoWorkspaceState
    let areSidebarsHidden: Bool
    let isFullscreenPreview: Bool

    @AppStorage("Moving.VideoDevelop.mediaBinWidth") private var mediaBinWidth: Double = Layout.defaultMediaBinWidth
    @AppStorage("Moving.VideoDevelop.inspectorWidth") private var inspectorWidth: Double = Layout.defaultInspectorWidth
    @AppStorage("Moving.VideoDevelop.timelineHeight") private var timelineHeight: Double = Layout.defaultTimelineHeight

    private var clampedMediaBinWidth: CGFloat {
        CGFloat(min(max(mediaBinWidth, Layout.mediaBinRange.lowerBound), Layout.mediaBinRange.upperBound))
    }

    private var clampedInspectorWidth: CGFloat {
        CGFloat(min(max(inspectorWidth, Layout.inspectorRange.lowerBound), Layout.inspectorRange.upperBound))
    }

    private var clampedTimelineHeight: CGFloat {
        CGFloat(min(max(timelineHeight, Layout.timelineRange.lowerBound), Layout.timelineRange.upperBound))
    }

    private var displayedSourceClip: VideoItem? {
        if let playing = workspace.playingTimelineClip,
           let source = workspace.sourceVideo(for: playing) {
            return source
        }
        return workspace.activeVideo
    }

    private var displayedGrade: VideoGradeSettings {
        workspace.playingTimelineClip?.grade ?? workspace.activeVideo?.grade ?? .default
    }

    var body: some View {
        if workspace.videos.isEmpty && workspace.timeline.v1Clips.isEmpty {
            emptyState
        } else {
            VStack(spacing: 0) {
                if !isFullscreenPreview {
                    subModuleBar
                    Divider().background(DevelopTheme.divider)
                }

                HStack(spacing: 0) {
                    if workspace.developTab == .edit && !areSidebarsHidden && !isFullscreenPreview {
                        VideoMediaBinView(workspace: workspace)
                            .frame(width: clampedMediaBinWidth)
                        ResizableDivider(
                            axis: .horizontal,
                            value: $mediaBinWidth,
                            range: Layout.mediaBinRange,
                            invertDelta: false
                        )
                    }

                    viewportStage(for: displayedSourceClip)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)

                    if !areSidebarsHidden && !isFullscreenPreview {
                        ResizableDivider(
                            axis: .horizontal,
                            value: $inspectorWidth,
                            range: Layout.inspectorRange,
                            invertDelta: true
                        )
                        rightInspector
                            .frame(width: clampedInspectorWidth)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                if !isFullscreenPreview {
                    if workspace.developTab == .export {
                        Divider().background(DevelopTheme.divider)
                        VideoExportPreviewScrubberView(workspace: workspace)
                    } else {
                        ResizableDivider(
                            axis: .vertical,
                            value: $timelineHeight,
                            range: Layout.timelineRange,
                            invertDelta: true
                        )
                        VideoTimelineView(workspace: workspace)
                            .frame(height: clampedTimelineHeight)
                    }
                }
            }
            .background(isFullscreenPreview ? Color.black : Color(white: 0.10))
        }
    }

    private var subModuleBar: some View {
        ZStack {
            HStack(spacing: 2) {
                ForEach(VideoDevelopTab.allCases) { tab in
                    let isSelected = workspace.developTab == tab
                    Button {
                        withAnimation(.easeInOut(duration: 0.14)) {
                            workspace.developTab = tab
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: iconName(for: tab))
                                .font(.system(size: 10.5, weight: .semibold))
                            Text(tab.displayName)
                                .font(.system(size: 11.5, weight: isSelected ? .semibold : .medium))
                        }
                        .foregroundStyle(isSelected ? .white : DevelopTheme.labelSecondary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 4)
                        .background(isSelected ? DevelopTheme.accent : Color.clear)
                        .cornerRadius(4)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(2)
            .background(Color(white: 0.14))
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .stroke(DevelopTheme.border, lineWidth: 1)
            )
            .cornerRadius(6)

            HStack {
                Spacer()
                let clipCount = workspace.timeline.v1Clips.count
                Text("V1 Sequence · \(clipCount) clip\(clipCount == 1 ? "" : "s") · \(VideoMetadataDisplay.shortDuration(workspace.timeline.totalDurationSeconds))")
                    .font(DevelopTheme.valueFont)
                    .foregroundStyle(DevelopTheme.labelSecondary)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: Layout.subHeaderHeight)
        .background(Color(white: 0.11))
    }

    private func iconName(for tab: VideoDevelopTab) -> String {
        switch tab {
        case .edit: "film"
        case .color: "circle.lefthalf.filled"
        case .export: "square.and.arrow.up"
        }
    }

    @ViewBuilder
    private var rightInspector: some View {
        switch workspace.developTab {
        case .edit:
            VideoColorPanelView(workspace: workspace, mode: .edit)
        case .color:
            VStack(spacing: 0) {
                VideoWaveformView(workspace: workspace)
                VideoColorPanelView(workspace: workspace, mode: .color)
            }
        case .export:
            VideoExportPanelView(workspace: workspace)
        }
    }

    private func viewportStage(for clip: VideoItem?) -> some View {
        ZStack {
            VideoMetalViewportView(
                workspace: workspace,
                isFullscreenPreview: isFullscreenPreview
            )

            if workspace.developTab == .edit && workspace.isEditingCrop && !isFullscreenPreview {
                VideoCropOverlayView(workspace: workspace)
            }

            if let clip, clip.isMissing {
                missingClipOverlay(for: clip)
            }

            if !isFullscreenPreview {
                VStack(spacing: 8) {
                    HStack(alignment: .top, spacing: 8) {
                        if let clip {
                            ClipViewportMetadataPill(clip: clip, isLogGrade: displayedGrade.inputSpace.isLog)
                        }
                        Spacer()
                        if let player = workspace.playerController {
                            ShuttleRateHUDBadge(player: player)
                        }
                    }

                    if let rendererError = workspace.rendererErrorMessage {
                        errorBanner(title: "Metal Renderer Unavailable", message: rendererError)
                    } else if let player = workspace.playerController {
                        PlaybackErrorHUDBanner(player: player)
                    }

                    Spacer()
                }
                .padding(Layout.hudPadding)
                .allowsHitTesting(false)
            }
        }
        .background(Color.black)
    }

    private func missingClipOverlay(for clip: VideoItem) -> some View {
        ZStack {
            if let thumb = clip.thumbnail {
                Image(decorative: thumb, scale: 1.0, orientation: .up)
                    .resizable()
                    .scaledToFit()
                    .padding(24)
                    .opacity(0.28)
            }
            VStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 30))
                    .foregroundStyle(.orange)
                Text("Original Clip Missing (Offline)")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white)
                Text(clip.url.path)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(DevelopTheme.labelSecondary)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .padding(.horizontal, 24)
                Button("Locate Original…") {
                    workspace.relocateMissingVideo(clip)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
            .padding(20)
            .background(Color.black.opacity(0.78))
            .cornerRadius(10)
        }
    }

    private func errorBanner(title: String, message: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white)
                Text(message)
                    .font(.system(size: 10.5))
                    .foregroundStyle(DevelopTheme.labelPrimary)
                    .lineLimit(2)
            }
            Spacer()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color.black.opacity(0.82))
        .overlay(
            RoundedRectangle(cornerRadius: Layout.pillCornerRadius)
                .stroke(Color.red.opacity(0.55), lineWidth: 1)
        )
        .cornerRadius(Layout.pillCornerRadius)
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Spacer()
            Image(systemName: "film")
                .font(.system(size: 40))
                .foregroundStyle(Color(white: 0.4))
            Text("No Clip Selected")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(Color(white: 0.75))
            if workspace.videos.isEmpty {
                Button("Import Clips or Folder…") {
                    workspace.requestImport()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            } else {
                Button("Select First Clip") {
                    workspace.selectNextVideo()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(white: 0.08))
    }
}

private struct ClipViewportMetadataPill: View {
    @ObservedObject var clip: VideoItem
    let isLogGrade: Bool

    var body: some View {
        HStack(spacing: 6) {
            Text(clip.filename)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.white)
                .lineLimit(1)
                .truncationMode(.middle)

            if let meta = clip.metadata {
                Text("·")
                    .foregroundStyle(DevelopTheme.labelMuted)
                Text(VideoMetadataDisplay.codecSummary(meta))
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(DevelopTheme.labelPrimary)
                Text("·")
                    .foregroundStyle(DevelopTheme.labelMuted)
                Text(VideoMetadataDisplay.fpsLabel(meta.nominalFrameRate))
                    .font(.system(size: 10.5, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(DevelopTheme.labelSecondary)
            }

            if isLogGrade {
                Text("C-Log3")
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1.5)
                    .background(Color.orange)
                    .cornerRadius(3)
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(Color.black.opacity(0.68))
        .cornerRadius(5)
    }
}

private struct ShuttleRateHUDBadge: View {
    @ObservedObject var player: VideoPlayerController

    var body: some View {
        if player.playbackRate != 0 && abs(player.playbackRate - 1.0) > 0.01 {
            let isReverse = player.playbackRate < 0
            HStack(spacing: 4) {
                Image(systemName: isReverse ? "backward.fill" : "forward.fill")
                    .font(.system(size: 10, weight: .bold))
                Text(formattedRate(player.playbackRate))
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .monospacedDigit()
            }
            .foregroundStyle(.black)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Color.orange.opacity(0.95))
            .cornerRadius(5)
        }
    }

    private func formattedRate(_ rate: Float) -> String {
        let intRate = Int(rate.rounded())
        if abs(Float(intRate) - rate) < 0.05 {
            return "\(intRate)x"
        }
        return String(format: "%.1fx", rate)
    }
}

private struct PlaybackErrorHUDBanner: View {
    @ObservedObject var player: VideoPlayerController

    var body: some View {
        if let error = player.playbackError {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Text(error)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white)
                    .lineLimit(2)
                Spacer()
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color.black.opacity(0.82))
            .overlay(
                RoundedRectangle(cornerRadius: 5)
                    .stroke(Color.orange.opacity(0.55), lineWidth: 1)
            )
            .cornerRadius(5)
        }
    }
}
