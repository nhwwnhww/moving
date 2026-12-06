import AppKit
import EditEngine
import RawCore
import SwiftUI

struct LibraryView: View {
    @ObservedObject var appState: AppState

    var body: some View {
        VStack(spacing: 0) {
            filterToolbar
            Divider().background(Color(white: 0.1))

            if appState.photos.isEmpty {
                emptyState
            } else if appState.filteredPhotos.isEmpty {
                noMatchesState
            } else {
                gridContent
            }
        }
        .background(Color(white: 0.12))
    }

    private var filterToolbar: some View {
        HStack(spacing: 16) {
            // Flag filter
            HStack(spacing: 4) {
                Text("Flag:")
                    .font(.system(size: 11))
                    .foregroundColor(Color(white: 0.6))
                ForEach(FlagFilter.allCases) { filter in
                    let active = appState.flagFilter == filter
                    Button {
                        appState.flagFilter = filter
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

            // Star rating filter
            HStack(spacing: 4) {
                Text("Rating ≥")
                    .font(.system(size: 11))
                    .foregroundColor(Color(white: 0.6))
                HStack(spacing: 2) {
                    ForEach(1...5, id: \.self) { star in
                        Button {
                            appState.minimumRating = (appState.minimumRating == star) ? 0 : star
                        } label: {
                            Image(systemName: star <= appState.minimumRating ? "star.fill" : "star")
                                .font(.system(size: 11))
                                .foregroundColor(star <= appState.minimumRating ? .yellow : Color(white: 0.45))
                        }
                        .buttonStyle(.plain)
                    }
                }
                if appState.minimumRating > 0 {
                    Button("Clear") {
                        appState.minimumRating = 0
                    }
                    .font(.system(size: 10))
                    .foregroundColor(Color(white: 0.65))
                    .buttonStyle(.plain)
                }
            }

            Spacer()

            if !appState.photos.isEmpty {
                Text("\(appState.filteredPhotos.count) of \(appState.photos.count) shown · \(appState.selectedPhotoIDs.count) selected")
                    .font(.system(size: 11))
                    .foregroundColor(Color(white: 0.58))

                Divider()
                    .frame(height: 16)
                    .background(Color(white: 0.22))

                Button {
                    appState.requestDeleteSelectedPhotos()
                } label: {
                    Label("Delete", systemImage: "trash")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(appState.selectedPhotoIDs.isEmpty ? Color(white: 0.4) : Color(white: 0.85))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color(white: 0.20))
                        .cornerRadius(4)
                }
                .buttonStyle(.plain)
                .disabled(appState.selectedPhotoIDs.isEmpty)
                .help("Delete Selected Photos (Delete / Cmd+Delete)")

                if appState.hasRejectedPhotos {
                    Button {
                        appState.requestDeleteRejectedPhotos()
                    } label: {
                        Label("Delete Rejected (\(appState.rejectedPhotos.count))", systemImage: "trash.slash")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundColor(.orange)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Color(white: 0.20))
                            .cornerRadius(4)
                    }
                    .buttonStyle(.plain)
                    .help("Delete All Rejected Photos")
                }
            }

            // Thumbnail size slider
            HStack(spacing: 6) {
                Image(systemName: "photo")
                    .font(.system(size: 10))
                    .foregroundColor(Color(white: 0.55))
                Slider(value: $appState.thumbnailSize, in: 120...340, step: 10)
                    .frame(width: 110)
                    .controlSize(.small)
                Image(systemName: "photo")
                    .font(.system(size: 14))
                    .foregroundColor(Color(white: 0.55))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color(white: 0.15))
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            Spacer()
            Image(systemName: "photo.on.rectangle.angled")
                .font(.system(size: 46))
                .foregroundColor(Color(white: 0.4))
            Text("No Photos Imported")
                .font(.system(size: 16, weight: .semibold))
                .foregroundColor(Color(white: 0.85))
            Text("Import a folder or drag and drop Canon .CR3, RAW, JPEG, HEIC, or TIFF files here.")
                .font(.system(size: 12))
                .foregroundColor(Color(white: 0.55))
            Button {
                appState.importViaPanel()
            } label: {
                Label("Import Folder or Photos…", systemImage: "folder.badge.plus")
                    .font(.system(size: 13, weight: .medium))
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .background(Color.accentColor)
                    .foregroundColor(.white)
                    .cornerRadius(6)
            }
            .buttonStyle(.plain)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var noMatchesState: some View {
        VStack(spacing: 10) {
            Spacer()
            Image(systemName: "line.3.horizontal.decrease.circle")
                .font(.system(size: 34))
                .foregroundColor(Color(white: 0.45))
            Text("No photos match the current filter")
                .font(.system(size: 14, weight: .medium))
                .foregroundColor(Color(white: 0.78))
            Button("Reset Filters") {
                appState.flagFilter = .all
                appState.minimumRating = 0
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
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
                            flagBadge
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
                    starRow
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
            let targets = contextTargets()
            let count = targets.count
            if photo.isMissing {
                Button("Locate Original…") {
                    onLocateOriginal(photo)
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

    @ViewBuilder
    private var flagBadge: some View {
        switch photo.flag {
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

    private var starRow: some View {
        HStack(spacing: 1) {
            ForEach(1...5, id: \.self) { star in
                Button {
                    onSetRating(photo.rating == star ? 0 : star)
                } label: {
                    Image(systemName: star <= photo.rating ? "star.fill" : "star")
                        .font(.system(size: 9))
                        .foregroundColor(star <= photo.rating ? .yellow : Color(white: 0.42))
                }
                .buttonStyle(.plain)
            }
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
