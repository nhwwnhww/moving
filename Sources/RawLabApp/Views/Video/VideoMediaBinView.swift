import AppKit
import DevelopPanels
import EditEngine
import SwiftUI
import VideoEngine

/// Left-side Media Bin in Video Develop `Edit` mode.
/// Supports capture-timestamp sorting, smooth Hover Scrub preview, and dragging clips onto the V1 timeline.
struct VideoMediaBinView: View {
    private enum Layout {
        static let headerHeight: CGFloat = 34
        static let cardSpacing: CGFloat = 8
        static let padding: CGFloat = 10
    }

    @ObservedObject var workspace: VideoWorkspaceState

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider().background(DevelopTheme.divider)

            if workspace.videos.isEmpty {
                VStack(spacing: 8) {
                    Spacer()
                    Image(systemName: "film.stack")
                        .font(.system(size: 24))
                        .foregroundStyle(DevelopTheme.labelMuted)
                    Text("No Media Imported")
                        .font(DevelopTheme.labelFont)
                        .foregroundStyle(DevelopTheme.labelSecondary)
                    Button("Import…") {
                        workspace.requestImport()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView(.vertical) {
                    LazyVStack(spacing: Layout.cardSpacing) {
                        ForEach(workspace.sortedBinVideos) { clip in
                            MediaBinClipCard(
                                clip: clip,
                                hoverScrubService: workspace.hoverScrubService,
                                isActive: workspace.activeVideoID == clip.id,
                                isOnTimeline: workspace.timeline.v1Clips.contains(where: { $0.sourceVideoID == clip.id }),
                                onSelect: {
                                    workspace.selectVideo(clip)
                                },
                                onAppendToTimeline: {
                                    workspace.appendVideoToTimeline(clip)
                                }
                            )
                        }
                    }
                    .padding(Layout.padding)
                }
            }
        }
        .background(DevelopTheme.panelBackground)
    }

    private var headerBar: some View {
        HStack(spacing: 6) {
            Text("Media Bin")
                .font(DevelopTheme.subheaderFont)
                .foregroundStyle(DevelopTheme.labelPrimary)

            Text("\(workspace.videos.count)")
                .font(DevelopTheme.valueFont)
                .foregroundStyle(DevelopTheme.labelMuted)
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .background(DevelopTheme.fieldBackground)
                .cornerRadius(3)

            Spacer()

            Menu {
                ForEach(MediaBinSortOrder.allCases) { order in
                    Button {
                        workspace.mediaBinSortOrder = order
                    } label: {
                        if workspace.mediaBinSortOrder == order {
                            Label(order.displayName, systemImage: "checkmark")
                        } else {
                            Text(order.displayName)
                        }
                    }
                }
            } label: {
                Image(systemName: "arrow.up.arrow.down")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(DevelopTheme.labelSecondary)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("Sort Media Bin (\(workspace.mediaBinSortOrder.displayName))")

            Button {
                workspace.requestImport()
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(DevelopTheme.labelSecondary)
            }
            .buttonStyle(.plain)
            .help("Import Video Clips")
        }
        .padding(.horizontal, Layout.padding)
        .frame(height: Layout.headerHeight)
        .background(DevelopTheme.sectionHeaderBackground)
    }
}

private struct MediaBinClipCard: View {
    private enum Layout {
        static let aspectRatio: CGFloat = 16.0 / 9.0
        static let scrubBucketCount: Int = 16
        static let cornerRadius: CGFloat = 5
    }

    private static let timeFormatter: DateFormatter = {
        let fmt = DateFormatter()
        fmt.dateStyle = .none
        fmt.timeStyle = .short
        return fmt
    }()

    @ObservedObject var clip: VideoItem
    let hoverScrubService: VideoHoverScrubService
    let isActive: Bool
    let isOnTimeline: Bool
    let onSelect: () -> Void
    let onAppendToTimeline: () -> Void

    @State private var isHovering = false
    @State private var hoverFraction: Double = 0
    @State private var scrubImage: CGImage?
    @State private var scrubTask: Task<Void, Never>?
    @State private var lastRequestedBucket: Int = -1

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            ZStack(alignment: .bottomLeading) {
                GeometryReader { geo in
                    let width = max(geo.size.width, 1)
                    let displayImage = (isHovering ? scrubImage : nil) ?? clip.thumbnail
                    ZStack {
                        Color.black
                        if let displayImage {
                            Image(decorative: displayImage, scale: 1.0, orientation: .up)
                                .resizable()
                                .aspectRatio(contentMode: .fill)
                                .frame(width: geo.size.width, height: geo.size.height)
                                .clipped()
                        } else {
                            Image(systemName: "film")
                                .font(.system(size: 18))
                                .foregroundStyle(DevelopTheme.labelMuted)
                        }

                        if isHovering {
                            Rectangle()
                                .fill(Color.orange)
                                .frame(width: 1.5, height: geo.size.height)
                                .position(x: CGFloat(hoverFraction) * width, y: geo.size.height * 0.5)
                                .allowsHitTesting(false)
                        }
                    }
                    .onContinuousHover { phase in
                        handleHover(phase, width: width)
                    }
                }
                .aspectRatio(Layout.aspectRatio, contentMode: .fit)
                .clipped()

                HStack(spacing: 4) {
                    if let meta = clip.metadata {
                        Text(VideoMetadataDisplay.shortDuration(meta.durationSeconds))
                            .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1.5)
                            .background(Color.black.opacity(0.75))
                            .cornerRadius(3)
                    }

                    if clip.grade.inputSpace.isLog || (clip.metadata?.logProfileHint ?? .none) != .none {
                        Text("C-Log3")
                            .font(.system(size: 8.5, weight: .bold))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1.5)
                            .background(Color.orange)
                            .cornerRadius(3)
                    }

                    Spacer()

                    if isOnTimeline {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(DevelopTheme.accent)
                            .background(Circle().fill(Color.black.opacity(0.6)))
                    }
                }
                .padding(4)
                .allowsHitTesting(false)
            }
            .cornerRadius(4)

            HStack(spacing: 6) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(clip.filename)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(DevelopTheme.labelPrimary)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    HStack(spacing: 4) {
                        Text(Self.timeFormatter.string(from: clip.metadata?.captureDate ?? clip.importedAt))
                            .font(.system(size: 9.5, design: .monospaced))
                            .foregroundStyle(DevelopTheme.labelMuted)
                        if let meta = clip.metadata {
                            Text("·")
                                .foregroundStyle(DevelopTheme.labelMuted)
                            Text(VideoMetadataDisplay.fpsLabel(meta.nominalFrameRate))
                                .font(.system(size: 9.5, design: .monospaced))
                                .foregroundStyle(DevelopTheme.labelSecondary)
                        }
                    }
                }

                Spacer(minLength: 4)

                Button {
                    onAppendToTimeline()
                } label: {
                    Image(systemName: "plus.square.on.square")
                        .font(.system(size: 12))
                        .foregroundStyle(DevelopTheme.labelSecondary)
                }
                .buttonStyle(.plain)
                .help("Append to V1 Timeline")
            }
        }
        .padding(6)
        .background(Color(white: 0.16))
        .overlay(
            RoundedRectangle(cornerRadius: Layout.cornerRadius)
                .stroke(isActive ? DevelopTheme.accent : DevelopTheme.border, lineWidth: isActive ? 1.5 : 1)
        )
        .cornerRadius(Layout.cornerRadius)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            onAppendToTimeline()
        }
        .onTapGesture {
            onSelect()
        }
        .onDrag {
            NSItemProvider(object: clip.id.uuidString as NSString)
        }
        .onDisappear {
            stopHoverScrub()
        }
    }

    private func handleHover(_ phase: HoverPhase, width: CGFloat) {
        switch phase {
        case .active(let location):
            let fraction = min(max(Double(location.x / width), 0), 1)
            isHovering = true
            hoverFraction = fraction
            guard !clip.isMissing,
                  let duration = clip.metadata?.durationSeconds,
                  duration.isFinite, duration > 0 else { return }
            let bucket = min(Layout.scrubBucketCount - 1, max(0, Int(fraction * Double(Layout.scrubBucketCount))))
            guard bucket != lastRequestedBucket else { return }
            lastRequestedBucket = bucket
            scrubTask?.cancel()
            let clipID = clip.id
            let clipURL = clip.url
            scrubTask = Task {
                let frame = await hoverScrubService.scrubFrame(
                    for: clipID,
                    url: clipURL,
                    durationSeconds: duration,
                    normalizedPosition: fraction
                )
                guard !Task.isCancelled else { return }
                if let frame {
                    self.scrubImage = frame
                }
            }
        case .ended:
            stopHoverScrub()
        }
    }

    private func stopHoverScrub() {
        isHovering = false
        lastRequestedBucket = -1
        scrubTask?.cancel()
        scrubTask = nil
        scrubImage = nil
        let clipID = clip.id
        Task {
            await hoverScrubService.cancelScrub(for: clipID)
        }
    }
}
