import AppKit
import EditEngine
import SwiftUI

struct FilmstripView: View {
    @ObservedObject var appState: AppState

    var body: some View {
        let items = appState.filteredPhotos.isEmpty ? appState.photos : appState.filteredPhotos

        MediaStripContainer(items: items, activeID: appState.activePhotoID) { photo in
            FilmstripItemView(
                photo: photo,
                isSelected: appState.selectedPhotoIDs.contains(photo.id),
                isActive: appState.activePhotoID == photo.id,
                onSelect: { cmd, shift in
                    appState.selectPhoto(photo, commandDown: cmd, shiftDown: shift)
                },
                onDoubleClick: {
                    appState.openInDevelop(photo)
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
}

private struct FilmstripItemView: View {
    @ObservedObject var photo: PhotoItem
    let isSelected: Bool
    let isActive: Bool
    let onSelect: (Bool, Bool) -> Void
    let onDoubleClick: () -> Void
    let contextTargets: () -> [PhotoItem]
    let onRemoveFromLibrary: ([PhotoItem]) -> Void
    let onRequestMoveToTrash: ([PhotoItem]) -> Void
    let onLocateOriginal: (PhotoItem) -> Void

    var body: some View {
        VStack(spacing: 2) {
            ZStack {
                Color(white: 0.2)

                if let cgImage = photo.thumbnail {
                    Image(decorative: cgImage, scale: 1.0, orientation: .up)
                        .resizable()
                        .scaledToFit()
                        .padding(3)
                        .opacity(photo.isMissing ? 0.5 : 1.0)
                } else {
                    Image(systemName: photo.isMissing ? "questionmark.folder" : "photo")
                        .font(.system(size: 16))
                        .foregroundColor(photo.isMissing ? .orange : Color(white: 0.4))
                }
            }
            .frame(width: 66, height: 66)
            .clipped()
            .overlay(alignment: .topLeading) {
                HStack {
                    if photo.flag == .pick {
                        Image(systemName: "flag.fill")
                            .font(.system(size: 8))
                            .foregroundColor(.green)
                    } else if photo.flag == .reject {
                        Image(systemName: "xmark")
                            .font(.system(size: 8, weight: .bold))
                            .foregroundColor(.red)
                    }
                    Spacer()
                    if photo.isMissing {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 9))
                            .foregroundColor(.orange)
                    }
                }
                .padding(3)
            }
            .opacity(photo.flag == .reject ? 0.45 : 1.0)

            HStack(spacing: 2) {
                Text(photo.filename)
                    .font(.system(size: 9))
                    .foregroundColor(isActive ? .white : Color(white: 0.65))
                    .lineLimit(1)
                    .truncationMode(.middle)
                if photo.rating > 0 {
                    Text("★\(photo.rating)")
                        .font(.system(size: 8))
                        .foregroundColor(.yellow)
                }
            }
            .frame(width: 70)
        }
        .padding(3)
        .background(isActive ? Color(white: 0.28) : (isSelected ? Color(white: 0.22) : Color(white: 0.16)))
        .cornerRadius(5)
        .overlay(
            RoundedRectangle(cornerRadius: 5)
                .stroke(isActive ? Color.accentColor : (isSelected ? Color(white: 0.6) : Color.clear), lineWidth: 1.5)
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
}
