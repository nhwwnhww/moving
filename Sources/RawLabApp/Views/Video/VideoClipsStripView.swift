import AppKit
import DevelopPanels
import EditEngine
import SwiftUI
import VideoEngine

/// Bottom Clips strip for Video Mode reusing `MediaStripContainer`.
struct VideoClipsStripView: View {
    @ObservedObject var workspace: VideoWorkspaceState

    var body: some View {
        let items = workspace.filteredVideos.isEmpty ? workspace.videos : workspace.filteredVideos
        MediaStripContainer(items: items, activeID: workspace.activeVideoID) { clip in
            VideoStripCell(
                clip: clip,
                isSelected: workspace.selectedVideoIDs.contains(clip.id),
                isActive: workspace.activeVideoID == clip.id,
                onSelect: { cmd, shift in
                    workspace.selectVideo(clip, commandDown: cmd, shiftDown: shift)
                },
                onDoubleClick: {
                    workspace.openInDevelop(clip)
                },
                contextTargets: {
                    workspace.contextTargets(for: clip)
                },
                onRemoveFromLibrary: { targets in
                    workspace.removeVideosFromLibrary(targets)
                },
                onRequestMoveToTrash: { targets in
                    workspace.requestDeleteVideos(targets)
                },
                onLocateOriginal: { target in
                    workspace.relocateMissingVideo(target)
                }
            )
        }
    }
}

private struct VideoStripCell: View {
    private enum Layout {
        static let thumbWidth: CGFloat = 104
        static let thumbHeight: CGFloat = 58
        static let cellPadding: CGFloat = 3
        static let cornerRadius: CGFloat = 5
        static let badgeFontSize: CGFloat = 7.5
        static let durationFontSize: CGFloat = 8.5
    }

    @ObservedObject var clip: VideoItem
    let isSelected: Bool
    let isActive: Bool
    let onSelect: (Bool, Bool) -> Void
    let onDoubleClick: () -> Void
    let contextTargets: () -> [VideoItem]
    let onRemoveFromLibrary: ([VideoItem]) -> Void
    let onRequestMoveToTrash: ([VideoItem]) -> Void
    let onLocateOriginal: (VideoItem) -> Void

    var body: some View {
        VStack(spacing: 3) {
            ZStack {
                Color(white: 0.2)

                if let cgImage = clip.thumbnail {
                    Image(decorative: cgImage, scale: 1.0, orientation: .up)
                        .resizable()
                        .scaledToFill()
                        .frame(width: Layout.thumbWidth, height: Layout.thumbHeight)
                        .clipped()
                        .opacity(clip.isMissing ? 0.5 : 1.0)
                } else {
                    Image(systemName: clip.isMissing ? "questionmark.folder" : "film")
                        .font(.system(size: 16))
                        .foregroundColor(clip.isMissing ? .orange : Color(white: 0.4))
                }
            }
            .frame(width: Layout.thumbWidth, height: Layout.thumbHeight)
            .clipped()
            .overlay(alignment: .topLeading) {
                HStack(spacing: 3) {
                    if clip.flag == .pick {
                        Image(systemName: "flag.fill")
                            .font(.system(size: 8))
                            .foregroundColor(.green)
                    } else if clip.flag == .reject {
                        Image(systemName: "xmark")
                            .font(.system(size: 8, weight: .bold))
                            .foregroundColor(.red)
                    }
                    if clip.isEdited {
                        Image(systemName: "slider.horizontal.3")
                            .font(.system(size: 8, weight: .bold))
                            .foregroundColor(.white)
                    }
                    Spacer()
                    if clip.isMissing {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 9))
                            .foregroundColor(.orange)
                    } else if let badge = logBadgeLabel {
                        Text(badge)
                            .font(.system(size: Layout.badgeFontSize, weight: .bold))
                            .foregroundColor(.black)
                            .padding(.horizontal, 3)
                            .padding(.vertical, 1)
                            .background(Color.orange.opacity(0.92))
                            .cornerRadius(2)
                    }
                }
                .padding(3)
            }
            .overlay(alignment: .bottomTrailing) {
                if let meta = clip.metadata {
                    Text(VideoMetadataDisplay.shortDuration(meta.durationSeconds))
                        .font(.system(size: Layout.durationFontSize, weight: .medium, design: .monospaced))
                        .monospacedDigit()
                        .foregroundColor(.white)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(Color.black.opacity(0.72))
                        .cornerRadius(2)
                        .padding(3)
                }
            }
            .opacity(clip.flag == .reject ? 0.45 : 1.0)

            HStack(spacing: 3) {
                Text(clip.filename)
                    .font(.system(size: 9))
                    .foregroundColor(isActive ? .white : Color(white: 0.65))
                    .lineLimit(1)
                    .truncationMode(.middle)
                if clip.rating > 0 {
                    Text("★\(clip.rating)")
                        .font(.system(size: 8))
                        .foregroundColor(.yellow)
                }
            }
            .frame(width: Layout.thumbWidth)
        }
        .padding(Layout.cellPadding)
        .background(isActive ? Color(white: 0.28) : (isSelected ? Color(white: 0.22) : Color(white: 0.16)))
        .cornerRadius(Layout.cornerRadius)
        .overlay(
            RoundedRectangle(cornerRadius: Layout.cornerRadius)
                .stroke(
                    isActive ? Color.accentColor : (isSelected ? Color(white: 0.6) : Color.clear),
                    lineWidth: 1.5
                )
        )
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            onDoubleClick()
        }
        .onTapGesture {
            let flags = NSEvent.modifierFlags
            onSelect(flags.contains(.command), flags.contains(.shift))
        }
        .contextMenu {
            Button("Open in Develop") {
                onDoubleClick()
            }
            Divider()
            MediaContextMenuContent(
                item: clip,
                contextTargets: contextTargets,
                onLocateOriginal: onLocateOriginal,
                onRemoveFromLibrary: onRemoveFromLibrary,
                onRequestMoveToTrash: onRequestMoveToTrash
            )
        }
    }

    private var logBadgeLabel: String? {
        if clip.grade.inputSpace.isLog {
            return "C-Log3"
        }
        return clip.metadata?.logProfileHint.badgeText
    }
}
