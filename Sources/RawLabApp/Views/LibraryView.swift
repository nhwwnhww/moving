import AppKit
import EditEngine
import RawCore
import SwiftUI

struct LibraryView: View {
    @ObservedObject var appState: AppState

    var body: some View {
        VStack(spacing: 0) {
            LibraryFilterBar(
                flagFilter: $appState.flagFilter,
                minimumRating: $appState.minimumRating,
                thumbnailSize: $appState.thumbnailSize,
                totalCount: appState.photos.count,
                filteredCount: appState.filteredPhotos.count,
                selectedCount: appState.selectedPhotoIDs.count,
                rejectedCount: appState.rejectedPhotos.count,
                itemNounPlural: "Photos",
                sizeIconSystemName: "photo",
                onDeleteSelected: { appState.requestDeleteSelectedPhotos() },
                onDeleteRejected: { appState.requestDeleteRejectedPhotos() }
            )
            Divider().background(Color(white: 0.1))

            if appState.photos.isEmpty {
                MediaEmptyStateView(
                    systemImage: "photo.on.rectangle.angled",
                    title: "No Photos Imported",
                    subtitle: "Import a folder or drag and drop Canon .CR3, RAW, JPEG, HEIC, or TIFF files here.",
                    actionTitle: "Import Folder or Photos…",
                    actionSystemImage: "folder.badge.plus",
                    isProminent: true,
                    action: { appState.importViaPanel() }
                )
            } else if appState.filteredPhotos.isEmpty {
                MediaEmptyStateView(
                    systemImage: "line.3.horizontal.decrease.circle",
                    title: "No photos match the current filter",
                    subtitle: "",
                    actionTitle: "Reset Filters",
                    actionSystemImage: nil,
                    isProminent: false,
                    action: {
                        appState.flagFilter = .all
                        appState.minimumRating = 0
                    }
                )
            } else {
                gridContent
            }
        }
        .background(Color(white: 0.12))
    }

    private var gridContent: some View {
        let cellSize = appState.thumbnailSize
        let columns = [GridItem(.adaptive(minimum: cellSize, maximum: cellSize + 50), spacing: 12)]

        return ScrollView {
            LazyVGrid(columns: columns, spacing: 12) {
                ForEach(appState.filteredPhotos) { photo in
                    LibraryThumbnailCell(
                        photo: photo,
                        cellSize: cellSize,
                        isSelected: appState.selectedPhotoIDs.contains(photo.id),
                        isActive: appState.activePhotoID == photo.id,
                        onSelect: { cmd, shift in
                            appState.selectPhoto(photo, commandDown: cmd, shiftDown: shift)
                        },
                        onDoubleClick: {
                            appState.openInDevelop(photo)
                        },
                        onSetRating: { rating in
                            appState.setRating(rating, for: photo)
                        },
                        onCycleFlag: {
                            let next: PickFlag = switch photo.flag {
                            case .none: .pick
                            case .pick: .reject
                            case .reject: .none
                            }
                            appState.setFlag(next, for: photo)
                        },
                        contextTargets: {
                            appState.contextTargets(for: photo)
                        },
                        onRemoveFromLibrary: { targets in
                            appState.removePhotosFromLibrary(targets)
                        },
                        onRequestMoveToTrash: { targets in
                            appState.requestDeletePhotos(targets)
                        },
                        onLocateOriginal: { target in
                            appState.relocateMissingPhoto(target)
                        }
                    )
                }
            }
            .padding(16)
        }
    }
}

struct LibraryThumbnailCell: View {
    @ObservedObject var photo: PhotoItem
    let cellSize: Double
    let isSelected: Bool
    let isActive: Bool
    let onSelect: (Bool, Bool) -> Void
    let onDoubleClick: () -> Void
    let onSetRating: (Int) -> Void
    let onCycleFlag: () -> Void
    let contextTargets: () -> [PhotoItem]
    let onRemoveFromLibrary: ([PhotoItem]) -> Void
    let onRequestMoveToTrash: ([PhotoItem]) -> Void
    let onLocateOriginal: (PhotoItem) -> Void

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Color(white: 0.18)

                if let cgImage = photo.thumbnail {
                    Image(decorative: cgImage, scale: 1.0, orientation: .up)
                        .resizable()
                        .scaledToFit()
                        .padding(6)
                        .opacity(photo.isMissing ? 0.55 : 1.0)
                } else if photo.isMissing {
                    VStack(spacing: 4) {
                        Image(systemName: "questionmark.folder")
                            .font(.system(size: 20))
                            .foregroundColor(.orange)
                        Text("Original Missing")
                            .font(.system(size: 10))
                            .foregroundColor(Color(white: 0.7))
                    }
                } else if photo.loadError != nil {
                    VStack(spacing: 4) {
                        Image(systemName: "exclamationmark.triangle")
                            .font(.system(size: 20))
                            .foregroundColor(.orange)
                        Text("Decode Error")
                            .font(.system(size: 10))
                            .foregroundColor(Color(white: 0.6))
                    }
                } else {
                    ProgressView()
                        .controlSize(.small)
                }

                // Top badges
                VStack {
                    HStack {
                        Button(action: onCycleFlag) {
                            MediaFlagBadgeView(flag: photo.flag)
                        }
                        .buttonStyle(.plain)

                        Spacer()

                        if photo.isMissing {
                            Label("Missing", systemImage: "exclamationmark.triangle.fill")
                                .font(.system(size: 8, weight: .semibold))
                                .foregroundColor(.black)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 2)
                                .background(Color.orange)
                                .cornerRadius(4)
                                .help("Original file missing at \(photo.url.path)")
                        }
                        if photo.isEdited {
                            Image(systemName: "slider.horizontal.3")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundColor(.white)
                                .padding(4)
                                .background(Color.black.opacity(0.65))
                                .cornerRadius(4)
                        }
                        if let mode = photo.source?.mode, mode != .nativeRAW {
                            Text(mode == .embeddedPreview ? "PRV" : "IMG")
                                .font(.system(size: 8, weight: .semibold))
                                .foregroundColor(.orange)
                                .padding(.horizontal, 4)
                                .padding(.vertical, 2)
                                .background(Color.black.opacity(0.7))
                                .cornerRadius(3)
                                .help(photo.source?.nativeDecodeFailureReason ?? (mode == .embeddedPreview ? "Embedded preview" : "Bitmap image"))
                        }
                    }
                    .padding(6)
                    Spacer()
                }
            }
            .frame(maxWidth: .infinity)
            .aspectRatio(1, contentMode: .fit)
            .clipped()
            .opacity(photo.flag == .reject ? 0.42 : 1.0)

            // Bottom metadata + stars overlay
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    Text(photo.filename)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(.white)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    MediaStarRatingRow(rating: photo.rating, onSetRating: onSetRating)
                }

                if let meta = photo.metadata {
                    Text(exifSummary(meta))
                        .font(.system(size: 10))
                        .foregroundColor(Color(white: 0.62))
                        .lineLimit(1)
                        .truncationMode(.tail)
                } else {
                    Text("Loading metadata…")
                        .font(.system(size: 10))
                        .foregroundColor(Color(white: 0.45))
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(Color(white: 0.16))
        }
        .cornerRadius(6)
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .stroke(
                    isActive ? Color.accentColor : (isSelected ? Color(white: 0.65) : Color(white: 0.24)),
                    lineWidth: isActive ? 2.5 : (isSelected ? 1.5 : 1)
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
            MediaContextMenuContent(
                item: photo,
                contextTargets: contextTargets,
                onLocateOriginal: onLocateOriginal,
                onRemoveFromLibrary: onRemoveFromLibrary,
                onRequestMoveToTrash: onRequestMoveToTrash
            )
        }
    }

    private func exifSummary(_ meta: PhotoMetadata) -> String {
        var parts: [String] = []
        if let model = meta.cameraModel, !model.isEmpty {
            parts.append(model)
        }
        if let iso = meta.iso {
            parts.append("ISO \(iso)")
        }
        if let shutter = meta.shutterSpeedDescription {
            parts.append("\(shutter)s")
        }
        if let f = meta.fNumber {
            parts.append(String(format: "f/%.1f", f))
        }
        return parts.isEmpty ? "\(meta.pixelWidth)×\(meta.pixelHeight)" : parts.joined(separator: " · ")
    }
}
