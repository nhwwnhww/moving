import AppKit
import EditEngine
import SwiftUI

/// Shared Library filter toolbar used by both Photo `LibraryView` and Video `VideoLibraryView`.
/// Full refactor of `LibraryView` owned by `hydrogen-3`; consumed by `hydrogen-4`.
struct LibraryFilterBar: View {
    @Binding var flagFilter: FlagFilter
    @Binding var minimumRating: Int
    @Binding var thumbnailSize: Double

    let totalCount: Int
    let filteredCount: Int
    let selectedCount: Int
    let rejectedCount: Int
    let itemNounPlural: String
    let sizeIconSystemName: String
    let onDeleteSelected: () -> Void
    let onDeleteRejected: () -> Void

    var body: some View {
        HStack(spacing: 16) {
            HStack(spacing: 4) {
                Text("Flag:")
                    .font(.system(size: 11))
                    .foregroundColor(Color(white: 0.6))
                ForEach(FlagFilter.allCases) { filter in
                    let active = flagFilter == filter
                    Button {
                        flagFilter = filter
                    } label: {
                        Text(filter.rawValue)
                            .font(.system(size: 11, weight: active ? .semibold : .regular))
                            .foregroundColor(active ? .white : Color(white: 0.68))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(active ? Color(white: 0.28) : Color(white: 0.18))
                            .cornerRadius(4)
                    }
                    .buttonStyle(.plain)
                }
            }

            Divider()
                .frame(height: 16)
                .background(Color(white: 0.22))

            HStack(spacing: 4) {
                Text("Rating ≥")
                    .font(.system(size: 11))
                    .foregroundColor(Color(white: 0.6))
                HStack(spacing: 2) {
                    ForEach(1...5, id: \.self) { star in
                        Button {
                            minimumRating = (minimumRating == star) ? 0 : star
                        } label: {
                            Image(systemName: star <= minimumRating ? "star.fill" : "star")
                                .font(.system(size: 11))
                                .foregroundColor(star <= minimumRating ? .yellow : Color(white: 0.45))
                        }
                        .buttonStyle(.plain)
                    }
                }
                if minimumRating > 0 {
                    Button("Clear") {
                        minimumRating = 0
                    }
                    .font(.system(size: 10))
                    .foregroundColor(Color(white: 0.65))
                    .buttonStyle(.plain)
                }
            }

            Spacer()

            if totalCount > 0 {
                Text("\(filteredCount) of \(totalCount) shown · \(selectedCount) selected")
                    .font(.system(size: 11))
                    .foregroundColor(Color(white: 0.58))

                Divider()
                    .frame(height: 16)
                    .background(Color(white: 0.22))

                Button(action: onDeleteSelected) {
                    Label("Delete", systemImage: "trash")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(selectedCount == 0 ? Color(white: 0.4) : Color(white: 0.85))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color(white: 0.20))
                        .cornerRadius(4)
                }
                .buttonStyle(.plain)
                .disabled(selectedCount == 0)
                .help("Delete Selected \(itemNounPlural) (Delete / Cmd+Delete)")

                if rejectedCount > 0 {
                    Button(action: onDeleteRejected) {
                        Label("Delete Rejected (\(rejectedCount))", systemImage: "trash.slash")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundColor(.orange)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Color(white: 0.20))
                            .cornerRadius(4)
                    }
                    .buttonStyle(.plain)
                    .help("Delete All Rejected \(itemNounPlural)")
                }
            }

            HStack(spacing: 6) {
                Image(systemName: sizeIconSystemName)
                    .font(.system(size: 10))
                    .foregroundColor(Color(white: 0.55))
                Slider(value: $thumbnailSize, in: 120...340, step: 10)
                    .frame(width: 110)
                    .controlSize(.small)
                Image(systemName: sizeIconSystemName)
                    .font(.system(size: 14))
                    .foregroundColor(Color(white: 0.55))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color(white: 0.15))
    }
}

/// Shared flag icon badge used on Photo and Video library cards.
struct MediaFlagBadgeView: View {
    let flag: PickFlag

    var body: some View {
        switch flag {
        case .pick:
            Image(systemName: "flag.fill")
                .font(.system(size: 10))
                .foregroundColor(.white)
                .padding(4)
                .background(Color.green.opacity(0.75))
                .cornerRadius(4)
        case .reject:
            Image(systemName: "xmark")
                .font(.system(size: 10, weight: .bold))
                .foregroundColor(.white)
                .padding(4)
                .background(Color.red.opacity(0.8))
                .cornerRadius(4)
        case .none:
            Image(systemName: "flag")
                .font(.system(size: 10))
                .foregroundColor(Color(white: 0.75))
                .padding(4)
                .background(Color.black.opacity(0.45))
                .cornerRadius(4)
        }
    }
}

/// Shared 5-star interactive rating row used on Photo and Video library cards.
struct MediaStarRatingRow: View {
    let rating: Int
    let onSetRating: (Int) -> Void

    var body: some View {
        HStack(spacing: 1) {
            ForEach(1...5, id: \.self) { star in
                Button {
                    onSetRating(rating == star ? 0 : star)
                } label: {
                    Image(systemName: star <= rating ? "star.fill" : "star")
                        .font(.system(size: 9))
                        .foregroundColor(star <= rating ? .yellow : Color(white: 0.42))
                }
                .buttonStyle(.plain)
            }
        }
    }
}

/// Shared empty-library and no-filter-matches views for Photo and Video modes.
struct MediaEmptyStateView: View {
    let systemImage: String
    let title: String
    let subtitle: String
    let actionTitle: String
    let actionSystemImage: String?
    let isProminent: Bool
    let action: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            Spacer()
            Image(systemName: systemImage)
                .font(.system(size: isProminent ? 46 : 34))
                .foregroundColor(Color(white: isProminent ? 0.4 : 0.45))
            Text(title)
                .font(.system(size: isProminent ? 16 : 14, weight: isProminent ? .semibold : .medium))
                .foregroundColor(Color(white: isProminent ? 0.85 : 0.78))
            if !subtitle.isEmpty {
                Text(subtitle)
                    .font(.system(size: 12))
                    .foregroundColor(Color(white: 0.55))
            }
            if isProminent {
                Button(action: action) {
                    if let actionSystemImage {
                        Label(actionTitle, systemImage: actionSystemImage)
                            .font(.system(size: 13, weight: .medium))
                            .padding(.horizontal, 16)
                            .padding(.vertical, 8)
                            .background(Color.accentColor)
                            .foregroundColor(.white)
                            .cornerRadius(6)
                    } else {
                        Text(actionTitle)
                            .font(.system(size: 13, weight: .medium))
                            .padding(.horizontal, 16)
                            .padding(.vertical, 8)
                            .background(Color.accentColor)
                            .foregroundColor(.white)
                            .cornerRadius(6)
                    }
                }
                .buttonStyle(.plain)
            } else {
                Button(actionTitle, action: action)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Shared right-click context menu body for Photo and Video library cards / strip cells.
struct MediaContextMenuContent<Item: CatalogMediaItem>: View {
    let item: Item
    let contextTargets: () -> [Item]
    let onLocateOriginal: (Item) -> Void
    let onRemoveFromLibrary: ([Item]) -> Void
    let onRequestMoveToTrash: ([Item]) -> Void

    var body: some View {
        let targets = contextTargets()
        let count = targets.count
        if item.isMissing {
            Button("Locate Original…") {
                onLocateOriginal(item)
            }
            Divider()
        }
        Button("Remove from Library\(count > 1 ? " (\(count))" : "")") {
            onRemoveFromLibrary(targets)
        }
        Button("Move to Trash…\(count > 1 ? " (\(count))" : "")", role: .destructive) {
            onRequestMoveToTrash(targets)
        }
        let onlineURLs = targets.filter { !$0.isMissing }.map(\.url)
        if !onlineURLs.isEmpty {
            Divider()
            Button("Reveal in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting(onlineURLs)
            }
        }
    }
}
