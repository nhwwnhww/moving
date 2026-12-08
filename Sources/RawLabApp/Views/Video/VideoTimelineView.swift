import AppKit
import DevelopPanels
import EditEngine
import SwiftUI
import UniformTypeIdentifiers
import VideoEngine

/// Premiere Pro-style V1 / A1 dual-track timeline shared between Video Develop `Edit` and `Color`.
/// Supports drag-and-drop from Media Bin, in-track reordering, left/right edge trimming,
/// click/Shift/Cmd/marquee selection, linked A1 audio blocks, and zero-copy playhead scrubbing.
struct VideoTimelineView: View {
    @ObservedObject var workspace: VideoWorkspaceState

    var body: some View {
        if let player = workspace.playerController {
            VideoTimelineContent(workspace: workspace, player: player)
        } else {
            VStack {
                Spacer()
                Text("Initializing Timeline…")
                    .font(DevelopTheme.labelFont)
                    .foregroundStyle(DevelopTheme.labelMuted)
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(DevelopTheme.panelBackground)
        }
    }
}

private struct VideoTimelineContent: View {
    private enum Layout {
        static let transportHeight: CGFloat = 32
        static let trackHeaderWidth: CGFloat = 56
        static let rulerHeight: CGFloat = 22
        static let minV1Height: CGFloat = 48
        static let minA1Height: CGFloat = 32
        static let trackSpacing: CGFloat = 4
        static let buttonCornerRadius: CGFloat = 4
        static let trimHandleWidth: CGFloat = 8
        static let minZoomPPS: CGFloat = 20
        static let maxZoomPPS: CGFloat = 180
        static let defaultZoomPPS: CGFloat = 60
        static let minClipWidth: CGFloat = 26
        static let rulerCoordinateSpace = "prTimelineRulerSpace"
        static let tracksCoordinateSpace = "prTimelineTracksSpace"
    }

    @ObservedObject var workspace: VideoWorkspaceState
    @ObservedObject var player: VideoPlayerController

    @State private var pixelsPerSecond: CGFloat = Layout.defaultZoomPPS
    @State private var isScrubbing = false
    @State private var scrubSeconds: Double = 0
    @State private var isDropTargeted = false
    @State private var dropInsertIndex: Int?
    @State private var reorderDragClipID: UUID?
    @State private var reorderTargetIndex: Int?
    @State private var marqueeOrigin: CGPoint?
    @State private var marqueeCurrent: CGPoint?

    var body: some View {
        VStack(spacing: 0) {
            transportBar
            Divider().background(DevelopTheme.divider)
            dualTrackBody
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(DevelopTheme.panelBackground)
    }

    // MARK: - Top Transport Bar

    private var effectiveDuration: Double {
        max(workspace.timeline.totalDurationSeconds, player.durationSeconds)
    }

    private var displaySeconds: Double {
        let raw = isScrubbing ? scrubSeconds : player.currentTimeSeconds
        guard effectiveDuration > 0 else { return 0 }
        return min(max(raw, 0), effectiveDuration)
    }

    private var transportBar: some View {
        HStack(spacing: 12) {
            timecodeCluster
            Spacer(minLength: 8)
            transportButtons
            Spacer(minLength: 8)
            toolsAndAudioCluster
        }
        .padding(.horizontal, 12)
        .frame(height: Layout.transportHeight)
        .background(Color(white: 0.13))
    }

    private var timecodeCluster: some View {
        HStack(spacing: 6) {
            Text(VideoMetadataDisplay.smpteTimecode(
                seconds: displaySeconds,
                fps: player.nominalFrameRate
            ))
            .font(DevelopTheme.valueFont)
            .foregroundStyle(player.isPlaying ? DevelopTheme.accent : DevelopTheme.labelPrimary)

            Text("/")
                .font(DevelopTheme.valueFont)
                .foregroundStyle(DevelopTheme.labelMuted)

            Text(VideoMetadataDisplay.smpteTimecode(
                seconds: effectiveDuration,
                fps: player.nominalFrameRate
            ))
            .font(DevelopTheme.valueFont)
            .foregroundStyle(DevelopTheme.labelSecondary)

            if player.clipRange.inPoint != nil || player.clipRange.outPoint != nil {
                let inSec = player.clipRange.inPoint?.seconds ?? 0
                let outSec = player.clipRange.outPoint?.seconds ?? effectiveDuration
                let span = max(0, outSec - inSec)
                Text("IO \(VideoMetadataDisplay.smpteTimecode(seconds: span, fps: player.nominalFrameRate))")
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(DevelopTheme.accent)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(DevelopTheme.accent.opacity(0.16))
                    .cornerRadius(3)
            }
        }
    }

    private var transportButtons: some View {
        HStack(spacing: 4) {
            transportIconButton(
                systemName: "backward.fill",
                isActive: player.playbackRate < 0,
                helpText: "Shuttle Reverse (J)"
            ) {
                player.handle(.shuttleReverse)
            }

            transportIconButton(
                systemName: "backward.frame.fill",
                isActive: false,
                helpText: "Step Back 1 Frame (Left Arrow)"
            ) {
                player.handle(.stepFrame(-1))
            }

            transportIconButton(
                systemName: "stop.fill",
                isActive: false,
                helpText: "Pause / Stop (K)"
            ) {
                player.handle(.pause)
            }

            Button {
                player.handle(.togglePlayPause)
            } label: {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 28, height: 22)
                    .background(player.isPlaying ? DevelopTheme.accent : Color(white: 0.28))
                    .cornerRadius(Layout.buttonCornerRadius)
            }
            .buttonStyle(.plain)
            .help("Play / Pause (Space)")

            transportIconButton(
                systemName: "forward.frame.fill",
                isActive: false,
                helpText: "Step Forward 1 Frame (Right Arrow)"
            ) {
                player.handle(.stepFrame(1))
            }

            transportIconButton(
                systemName: "forward.fill",
                isActive: player.playbackRate > 1.0,
                helpText: "Shuttle Forward (L)"
            ) {
                player.handle(.shuttleForward)
            }

            if player.playbackRate != 0 && abs(player.playbackRate - 1.0) > 0.01 {
                Text(formattedRate(player.playbackRate))
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(.black)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.orange)
                    .cornerRadius(Layout.buttonCornerRadius)
            }
        }
    }

    private var toolsAndAudioCluster: some View {
        HStack(spacing: 5) {
            let hasIn = player.clipRange.inPoint != nil
            let hasOut = player.clipRange.outPoint != nil
            let hasAnyIO = hasIn || hasOut

            Button { player.handle(.markIn) } label: {
                Text("I")
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(hasIn ? .white : DevelopTheme.labelSecondary)
                    .frame(width: 20, height: 20)
                    .background(hasIn ? DevelopTheme.accent : DevelopTheme.sectionHeaderBackground)
                    .cornerRadius(Layout.buttonCornerRadius)
            }
            .buttonStyle(.plain)
            .help("Mark In Point (I)")

            Button { player.handle(.markOut) } label: {
                Text("O")
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(hasOut ? .white : DevelopTheme.labelSecondary)
                    .frame(width: 20, height: 20)
                    .background(hasOut ? DevelopTheme.accent : DevelopTheme.sectionHeaderBackground)
                    .cornerRadius(Layout.buttonCornerRadius)
            }
            .buttonStyle(.plain)
            .help("Mark Out Point (O)")

            Button { player.handle(.clearInOut) } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(hasAnyIO ? DevelopTheme.labelPrimary : DevelopTheme.labelMuted)
                    .frame(width: 18, height: 20)
                    .background(DevelopTheme.sectionHeaderBackground)
                    .cornerRadius(Layout.buttonCornerRadius)
            }
            .buttonStyle(.plain)
            .disabled(!hasAnyIO)
            .help("Clear In / Out (Option+X)")

            Button { player.handle(.toggleLoop) } label: {
                Image(systemName: "repeat")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(player.isLoopEnabled ? .white : DevelopTheme.labelSecondary)
                    .frame(width: 20, height: 20)
                    .background(player.isLoopEnabled ? DevelopTheme.accent : DevelopTheme.sectionHeaderBackground)
                    .cornerRadius(Layout.buttonCornerRadius)
            }
            .buttonStyle(.plain)
            .help("Loop Range")

            Divider().frame(height: 14).background(DevelopTheme.border).padding(.horizontal, 2)

            Image(systemName: "magnifyingglass")
                .font(.system(size: 9.5))
                .foregroundStyle(DevelopTheme.labelMuted)
            Slider(value: $pixelsPerSecond, in: Layout.minZoomPPS...Layout.maxZoomPPS)
                .frame(width: 64)
                .controlSize(.mini)
                .help("Timeline Zoom")

            Divider().frame(height: 14).background(DevelopTheme.border).padding(.horizontal, 2)

            Button {
                player.toggleMute()
            } label: {
                Image(systemName: player.isMuted || player.volume <= 0.001 ? "speaker.slash.fill" : "speaker.wave.2.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(player.isMuted ? .orange : DevelopTheme.labelSecondary)
                    .frame(width: 20, height: 20)
                    .background(DevelopTheme.sectionHeaderBackground)
                    .cornerRadius(Layout.buttonCornerRadius)
            }
            .buttonStyle(.plain)
            .help(player.isMuted ? "Unmute Monitor" : "Mute Monitor")

            Slider(
                value: Binding(
                    get: { Double(player.volume) },
                    set: { player.setVolume(Float($0)) }
                ),
                in: 0...1
            )
            .frame(width: 52)
            .controlSize(.mini)
            .opacity(player.isMuted ? 0.45 : 1.0)

            Button {
                workspace.removeTimelineClips(workspace.selectedTimelineClipIDs)
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 10))
                    .foregroundStyle(workspace.selectedTimelineClipIDs.isEmpty ? DevelopTheme.labelMuted : DevelopTheme.labelSecondary)
                    .frame(width: 20, height: 20)
                    .background(DevelopTheme.sectionHeaderBackground)
                    .cornerRadius(Layout.buttonCornerRadius)
            }
            .buttonStyle(.plain)
            .disabled(workspace.selectedTimelineClipIDs.isEmpty)
            .help("Remove Selected Clip(s) from Timeline")
        }
    }

    // MARK: - Dual-Track Body (V1 + A1)

    private var dualTrackBody: some View {
        GeometryReader { bodyGeo in
            let availableTracksHeight = max(
                Layout.minV1Height + Layout.minA1Height,
                bodyGeo.size.height - Layout.rulerHeight - Layout.trackSpacing * 2 - 12
            )
            let v1H = max(Layout.minV1Height, floor(availableTracksHeight * 0.60))
            let a1H = max(Layout.minA1Height, floor(availableTracksHeight * 0.40))

            HStack(spacing: 0) {
                trackHeadersColumn(v1Height: v1H, a1Height: a1H)
                Divider().background(DevelopTheme.divider)
                scrollableTracksArea(v1Height: v1H, a1Height: a1H)
            }
        }
    }

    private func trackHeadersColumn(v1Height: CGFloat, a1Height: CGFloat) -> some View {
        VStack(spacing: Layout.trackSpacing) {
            Color(white: 0.12)
                .frame(height: Layout.rulerHeight)
                .overlay(
                    Text("TC")
                        .font(.system(size: 9, weight: .semibold, design: .monospaced))
                        .foregroundStyle(DevelopTheme.labelMuted)
                )

            HStack(spacing: 4) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(Color(red: 0.25, green: 0.56, blue: 0.96))
                    .frame(width: 3, height: 24)
                Text("V1")
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .foregroundStyle(DevelopTheme.labelPrimary)
                Spacer()
            }
            .padding(.horizontal, 8)
            .frame(height: v1Height)
            .background(Color(white: 0.14))

            HStack(spacing: 4) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(Color(red: 0.18, green: 0.72, blue: 0.65))
                    .frame(width: 3, height: 18)
                Text("A1")
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .foregroundStyle(workspace.timeline.isAudioTrackMuted ? DevelopTheme.labelMuted : DevelopTheme.labelPrimary)
                Spacer()
                Button {
                    workspace.toggleTimelineAudioMute()
                } label: {
                    Text("M")
                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                        .foregroundStyle(workspace.timeline.isAudioTrackMuted ? .black : DevelopTheme.labelSecondary)
                        .frame(width: 16, height: 16)
                        .background(workspace.timeline.isAudioTrackMuted ? Color.orange : Color(white: 0.22))
                        .cornerRadius(3)
                }
                .buttonStyle(.plain)
                .help("Mute A1 Audio Track")
            }
            .padding(.horizontal, 8)
            .frame(height: a1Height)
            .background(Color(white: 0.14))

            Spacer(minLength: 0)
        }
        .frame(width: Layout.trackHeaderWidth)
        .background(Color(white: 0.11))
    }

    private func scrollableTracksArea(v1Height: CGFloat, a1Height: CGFloat) -> some View {
        GeometryReader { viewportGeo in
            let clips = workspace.timeline.v1Clips
            let contentWidth = max(
                viewportGeo.size.width,
                CGFloat(effectiveDuration) * pixelsPerSecond + 160
            )
            let playheadX = CGFloat(displaySeconds) * pixelsPerSecond

            ScrollView(.horizontal, showsIndicators: true) {
                ZStack(alignment: .topLeading) {
                    VStack(alignment: .leading, spacing: Layout.trackSpacing) {
                        rulerStrip(contentWidth: contentWidth)
                        v1TrackStrip(clips: clips, contentWidth: contentWidth, trackHeight: v1Height)
                        a1TrackStrip(clips: clips, contentWidth: contentWidth, trackHeight: a1Height)
                        Spacer(minLength: 0)
                    }
                    .frame(width: contentWidth, alignment: .topLeading)

                    if let rect = marqueeRect {
                        Rectangle()
                            .fill(DevelopTheme.accent.opacity(0.18))
                            .overlay(
                                Rectangle()
                                    .stroke(DevelopTheme.accent, lineWidth: 1)
                            )
                            .frame(width: rect.width, height: rect.height)
                            .offset(x: rect.minX, y: rect.minY)
                            .allowsHitTesting(false)
                    }

                    // Unified vertical playhead across Ruler + V1 + A1
                    VStack(spacing: 0) {
                        TrianglePlayheadCap()
                            .fill(Color.orange)
                            .frame(width: 11, height: 9)
                        Rectangle()
                            .fill(Color.orange)
                            .frame(width: 1.5)
                    }
                    .frame(height: Layout.rulerHeight + v1Height + a1Height + Layout.trackSpacing * 2)
                    .offset(x: playheadX - 5.5)
                    .allowsHitTesting(false)
                }
                .coordinateSpace(name: Layout.tracksCoordinateSpace)
                .frame(width: contentWidth)
            }
            .background(Color(white: 0.095))
            .onDrop(of: [.plainText], isTargeted: $isDropTargeted) { providers, location in
                handleDrop(providers: providers, dropX: location.x, clips: clips)
            }
        }
    }

    private var marqueeRect: CGRect? {
        guard let origin = marqueeOrigin, let current = marqueeCurrent else { return nil }
        let x = min(origin.x, current.x)
        let y = min(origin.y, current.y)
        let w = abs(current.x - origin.x)
        let h = abs(current.y - origin.y)
        guard w > 3 || h > 3 else { return nil }
        return CGRect(x: x, y: y, width: w, height: h)
    }

    private func rulerStrip(contentWidth: CGFloat) -> some View {
        let stepSeconds: Double = pixelsPerSecond >= 90 ? 1.0 : (pixelsPerSecond >= 45 ? 2.0 : 5.0)
        let tickCount = max(1, Int(ceil(Double(contentWidth) / (Double(pixelsPerSecond) * stepSeconds))))

        return ZStack(alignment: .leading) {
            Color(white: 0.13)

            ForEach(0..<tickCount, id: \.self) { idx in
                let sec = Double(idx) * stepSeconds
                let x = CGFloat(sec) * pixelsPerSecond
                VStack(alignment: .leading, spacing: 1) {
                    Text(VideoMetadataDisplay.shortDuration(sec))
                        .font(.system(size: 8.5, design: .monospaced))
                        .foregroundStyle(DevelopTheme.labelMuted)
                        .offset(x: 3)
                    Spacer(minLength: 0)
                    Rectangle()
                        .fill(Color.white.opacity(0.24))
                        .frame(width: 1, height: 6)
                }
                .offset(x: x)
            }
        }
        .frame(width: contentWidth, height: Layout.rulerHeight, alignment: .leading)
        .coordinateSpace(name: Layout.rulerCoordinateSpace)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .named(Layout.rulerCoordinateSpace))
                .onChanged { value in
                    let sec = max(0, min(effectiveDuration, Double(value.location.x / pixelsPerSecond)))
                    isScrubbing = true
                    scrubSeconds = sec
                    player.seek(toSeconds: sec, exact: false)
                }
                .onEnded { value in
                    let sec = max(0, min(effectiveDuration, Double(value.location.x / pixelsPerSecond)))
                    scrubSeconds = sec
                    isScrubbing = false
                    player.seek(toSeconds: sec, exact: true)
                }
        )
    }

    private func v1TrackStrip(clips: [TimelineClip], contentWidth: CGFloat, trackHeight: CGFloat) -> some View {
        ZStack(alignment: .leading) {
            Color(white: 0.115)
                .contentShape(Rectangle())
                .gesture(marqueeDragGesture(clips: clips))

            if clips.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.down.to.line")
                        .font(.system(size: 11))
                    Text("Drag clips from Media Bin or double-click to add to V1")
                        .font(DevelopTheme.labelFont)
                }
                .foregroundStyle(isDropTargeted ? DevelopTheme.accent : DevelopTheme.labelMuted)
                .padding(.horizontal, 16)
                .allowsHitTesting(false)
            }

            ForEach(Array(clips.enumerated()), id: \.element.id) { index, clip in
                let x = CGFloat(clip.timelineStartSeconds) * pixelsPerSecond
                let w = max(Layout.minClipWidth, CGFloat(clip.durationSeconds) * pixelsPerSecond)
                let source = workspace.sourceVideo(for: clip)

                TimelineVideoClipView(
                    clip: clip,
                    source: source,
                    width: w,
                    height: trackHeight - 4,
                    isSelected: workspace.selectedTimelineClipIDs.contains(clip.id),
                    isPlayingClip: workspace.playingTimelineClipID == clip.id,
                    pixelsPerSecond: pixelsPerSecond,
                    onSelect: { cmd, shift in
                        workspace.selectTimelineClip(clip.id, commandDown: cmd, shiftDown: shift)
                    },
                    onTrim: { newStart, newEnd, commit in
                        workspace.trimTimelineClip(
                            id: clip.id,
                            trimStart: newStart,
                            trimEnd: newEnd,
                            commitComposition: commit
                        )
                    },
                    onReorderChanged: { translationX in
                        reorderDragClipID = clip.id
                        let centerX = x + w * 0.5 + translationX
                        reorderTargetIndex = insertionIndex(forX: centerX, clips: clips)
                    },
                    onReorderEnded: { translationX in
                        let centerX = x + w * 0.5 + translationX
                        let rawIdx = insertionIndex(forX: centerX, clips: clips)
                        let adjustedIdx = rawIdx > index ? rawIdx - 1 : rawIdx
                        reorderDragClipID = nil
                        reorderTargetIndex = nil
                        workspace.moveTimelineClip(id: clip.id, toIndex: adjustedIdx)
                    }
                )
                .offset(x: x)
            }

            if let targetIdx = reorderTargetIndex ?? dropInsertIndex {
                let indicatorX = insertionX(forIndex: targetIdx, clips: clips)
                Rectangle()
                    .fill(Color.white)
                    .frame(width: 2, height: trackHeight)
                    .offset(x: max(0, indicatorX - 1))
                    .allowsHitTesting(false)
            }
        }
        .frame(width: contentWidth, height: trackHeight, alignment: .leading)
        .overlay(
            RoundedRectangle(cornerRadius: 2)
                .stroke(isDropTargeted ? DevelopTheme.accent : Color.clear, lineWidth: 1.5)
        )
    }

    private func a1TrackStrip(clips: [TimelineClip], contentWidth: CGFloat, trackHeight: CGFloat) -> some View {
        let isMuted = workspace.timeline.isAudioTrackMuted

        return ZStack(alignment: .leading) {
            Color(white: 0.105)
                .contentShape(Rectangle())
                .gesture(marqueeDragGesture(clips: clips))

            ForEach(clips) { clip in
                if clip.hasAudio {
                    let x = CGFloat(clip.timelineStartSeconds) * pixelsPerSecond
                    let w = max(Layout.minClipWidth, CGFloat(clip.durationSeconds) * pixelsPerSecond)
                    let isSelected = workspace.selectedTimelineClipIDs.contains(clip.id)
                    let sourceName = workspace.sourceVideo(for: clip)?.filename ?? "Audio"

                    TimelineAudioClipView(
                        title: sourceName,
                        width: w,
                        height: trackHeight - 4,
                        isSelected: isSelected,
                        isMuted: isMuted
                    )
                    .offset(x: x)
                    .onTapGesture {
                        let flags = NSEvent.modifierFlags
                        workspace.selectTimelineClip(
                            clip.id,
                            commandDown: flags.contains(.command),
                            shiftDown: flags.contains(.shift)
                        )
                    }
                }
            }
        }
        .frame(width: contentWidth, height: trackHeight, alignment: .leading)
    }

    private func marqueeDragGesture(clips: [TimelineClip]) -> some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .named(Layout.tracksCoordinateSpace))
            .onChanged { value in
                marqueeOrigin = value.startLocation
                marqueeCurrent = value.location
                let minX = min(value.startLocation.x, value.location.x)
                let maxX = max(value.startLocation.x, value.location.x)
                let matched = clips.filter { clip in
                    let cx0 = CGFloat(clip.timelineStartSeconds) * pixelsPerSecond
                    let cx1 = cx0 + max(Layout.minClipWidth, CGFloat(clip.durationSeconds) * pixelsPerSecond)
                    return cx1 >= minX && cx0 <= maxX
                }
                if !matched.isEmpty {
                    workspace.selectTimelineClipsInMarquee(Set(matched.map(\.id)))
                }
            }
            .onEnded { _ in
                marqueeOrigin = nil
                marqueeCurrent = nil
            }
    }

    // MARK: - Drop & Insertion Geometry

    private func insertionIndex(forX x: CGFloat, clips: [TimelineClip]) -> Int {
        for (idx, clip) in clips.enumerated() {
            let midX = (CGFloat(clip.timelineStartSeconds) + CGFloat(clip.durationSeconds) * 0.5) * pixelsPerSecond
            if x < midX {
                return idx
            }
        }
        return clips.count
    }

    private func insertionX(forIndex index: Int, clips: [TimelineClip]) -> CGFloat {
        guard !clips.isEmpty else { return 0 }
        if index <= 0 { return 0 }
        if index >= clips.count {
            return CGFloat(clips[clips.count - 1].timelineEndSeconds) * pixelsPerSecond
        }
        return CGFloat(clips[index].timelineStartSeconds) * pixelsPerSecond
    }

    private func handleDrop(providers: [NSItemProvider], dropX: CGFloat, clips: [TimelineClip]) -> Bool {
        guard let provider = providers.first(where: { $0.canLoadObject(ofClass: NSString.self) }) else {
            return false
        }
        let targetIndex = insertionIndex(forX: dropX, clips: clips)
        provider.loadObject(ofClass: NSString.self) { item, _ in
            guard let idString = item as? String,
                  let uuid = UUID(uuidString: idString.trimmingCharacters(in: .whitespacesAndNewlines)) else {
                return
            }
            Task { @MainActor in
                if let video = workspace.videos.first(where: { $0.id == uuid }) {
                    workspace.appendVideoToTimeline(video, at: targetIndex)
                }
            }
        }
        return true
    }

    private func transportIconButton(
        systemName: String,
        isActive: Bool,
        helpText: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(isActive ? .white : DevelopTheme.labelPrimary)
                .frame(width: 24, height: 22)
                .background(isActive ? DevelopTheme.accent : DevelopTheme.sectionHeaderBackground)
                .cornerRadius(Layout.buttonCornerRadius)
        }
        .buttonStyle(.plain)
        .help(helpText)
    }

    private func formattedRate(_ rate: Float) -> String {
        let intRate = Int(rate.rounded())
        if abs(Float(intRate) - rate) < 0.05 {
            return "\(intRate)x"
        }
        return String(format: "%.1fx", rate)
    }
}

// MARK: - V1 Clip Block (with Edge Trim Handles & Reorder Drag)

private struct TimelineVideoClipView: View {
    private enum Layout {
        static let trimHandleWidth: CGFloat = 8
        static let cornerRadius: CGFloat = 4
    }

    let clip: TimelineClip
    let source: VideoItem?
    let width: CGFloat
    let height: CGFloat
    let isSelected: Bool
    let isPlayingClip: Bool
    let pixelsPerSecond: CGFloat
    let onSelect: (Bool, Bool) -> Void
    let onTrim: (Double, Double, Bool) -> Void
    let onReorderChanged: (CGFloat) -> Void
    let onReorderEnded: (CGFloat) -> Void

    @State private var trimAnchorStart: Double?
    @State private var trimAnchorEnd: Double?
    @State private var bodyDragOffsetX: CGFloat = 0

    var body: some View {
        ZStack(alignment: .leading) {
            HStack(spacing: 6) {
                if let thumb = source?.thumbnail, width >= 72 {
                    Image(decorative: thumb, scale: 1.0, orientation: .up)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: min(44, width * 0.32), height: height - 6)
                        .clipped()
                        .cornerRadius(2)
                }

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        Text(source?.filename ?? "Clip")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .truncationMode(.middle)

                        if !clip.grade.isDefault {
                            Circle()
                                .fill(Color.orange)
                                .frame(width: 5, height: 5)
                        }
                    }

                    Text(VideoMetadataDisplay.shortDuration(clip.durationSeconds))
                        .font(.system(size: 9, design: .monospaced))
                        .foregroundStyle(Color.white.opacity(0.72))
                }

                Spacer(minLength: 2)
            }
            .padding(.horizontal, Layout.trimHandleWidth + 2)
            .frame(width: max(1, width - 2), height: height)
            .background(
                LinearGradient(
                    colors: [
                        Color(red: 0.16, green: 0.34, blue: 0.56),
                        Color(red: 0.12, green: 0.25, blue: 0.42),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            .overlay(
                RoundedRectangle(cornerRadius: Layout.cornerRadius)
                    .strokeBorder(
                        isSelected ? Color.white : (isPlayingClip ? Color.orange : Color(red: 0.35, green: 0.62, blue: 0.94).opacity(0.6)),
                        lineWidth: isSelected ? 2 : 1
                    )
            )
            .cornerRadius(Layout.cornerRadius)
            .contentShape(Rectangle())
            .onTapGesture {
                let flags = NSEvent.modifierFlags
                onSelect(flags.contains(.command), flags.contains(.shift))
            }
            .gesture(
                DragGesture(minimumDistance: 6)
                    .onChanged { value in
                        bodyDragOffsetX = value.translation.width
                        onReorderChanged(value.translation.width)
                    }
                    .onEnded { value in
                        bodyDragOffsetX = 0
                        onReorderEnded(value.translation.width)
                    }
            )

            // Left Edge Trim Handle
            trimHandle(isLeft: true)
                .offset(x: 0)

            // Right Edge Trim Handle
            trimHandle(isLeft: false)
                .offset(x: max(0, width - 2 - Layout.trimHandleWidth))
        }
        .frame(width: max(1, width - 2), height: height)
        .offset(x: bodyDragOffsetX * 0.25)
    }

    private func trimHandle(isLeft: Bool) -> some View {
        Rectangle()
            .fill(Color.white.opacity(0.001))
            .overlay(
                RoundedRectangle(cornerRadius: 1)
                    .fill(Color.white.opacity(0.55))
                    .frame(width: 2, height: height * 0.48)
            )
            .frame(width: Layout.trimHandleWidth, height: height)
            .contentShape(Rectangle())
            .highPriorityGesture(
                DragGesture(minimumDistance: 1)
                    .onChanged { value in
                        if trimAnchorStart == nil || trimAnchorEnd == nil {
                            trimAnchorStart = clip.trimStartSeconds
                            trimAnchorEnd = clip.trimEndSeconds
                        }
                        let baseStart = trimAnchorStart ?? clip.trimStartSeconds
                        let baseEnd = trimAnchorEnd ?? clip.trimEndSeconds
                        let deltaSec = Double(value.translation.width / max(pixelsPerSecond, 1))
                        if isLeft {
                            onTrim(baseStart + deltaSec, baseEnd, false)
                        } else {
                            onTrim(baseStart, baseEnd + deltaSec, false)
                        }
                    }
                    .onEnded { value in
                        let baseStart = trimAnchorStart ?? clip.trimStartSeconds
                        let baseEnd = trimAnchorEnd ?? clip.trimEndSeconds
                        let deltaSec = Double(value.translation.width / max(pixelsPerSecond, 1))
                        trimAnchorStart = nil
                        trimAnchorEnd = nil
                        if isLeft {
                            onTrim(baseStart + deltaSec, baseEnd, true)
                        } else {
                            onTrim(baseStart, baseEnd + deltaSec, true)
                        }
                    }
            )
            .help(isLeft ? "Drag left edge to trim In" : "Drag right edge to trim Out")
    }
}

// MARK: - A1 Linked Audio Block

private struct TimelineAudioClipView: View {
    let title: String
    let width: CGFloat
    let height: CGFloat
    let isSelected: Bool
    let isMuted: Bool

    var body: some View {
        ZStack(alignment: .leading) {
            HStack(spacing: 2) {
                let barCount = max(4, min(64, Int((width - 8) / 4)))
                ForEach(0..<barCount, id: \.self) { idx in
                    let hFrac = 0.25 + 0.55 * abs(sin(Double(idx) * 0.72 + 0.4))
                    RoundedRectangle(cornerRadius: 1)
                        .fill(Color(red: 0.35, green: 0.88, blue: 0.80).opacity(isMuted ? 0.25 : 0.65))
                        .frame(width: 2, height: height * CGFloat(hFrac))
                }
            }
            .padding(.horizontal, 4)

            Text(title)
                .font(.system(size: 8.5, weight: .medium))
                .foregroundStyle(Color.white.opacity(isMuted ? 0.4 : 0.85))
                .lineLimit(1)
                .padding(.horizontal, 6)
        }
        .frame(width: max(1, width - 2), height: height, alignment: .leading)
        .background(
            Color(red: 0.08, green: 0.34, blue: 0.32).opacity(isMuted ? 0.35 : 0.9)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 3)
                .strokeBorder(
                    isSelected ? Color.white : Color(red: 0.18, green: 0.72, blue: 0.65).opacity(0.55),
                    lineWidth: isSelected ? 1.5 : 1
                )
        )
        .cornerRadius(3)
    }
}

private struct TrianglePlayheadCap: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.height * 0.55))
        path.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.height * 0.55))
        path.closeSubpath()
        return path
    }
}
