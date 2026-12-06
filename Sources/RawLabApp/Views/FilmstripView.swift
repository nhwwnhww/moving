import AppKit
import EditEngine
import SwiftUI

struct FilmstripView: View {
    @ObservedObject var appState: AppState

    var body: some View {
        let items = appState.filteredPhotos.isEmpty ? appState.photos : appState.filteredPhotos

        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: true) {
                LazyHStack(spacing: 8) {
                    ForEach(items) { photo in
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
                            }
                        )
                        .id(photo.id)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            }
            .onChange(of: appState.activePhotoID) { _, newID in
                if let newID {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        proxy.scrollTo(newID, anchor: .center)
                    }
                }
            }
        }
        .frame(height: 102)
        .background(Color(white: 0.14))
        .overlay(
            Rectangle()
                .frame(height: 1)
                .foregroundColor(Color(white: 0.08)),
            alignment: .top
        )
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

    var body: some View {
        VStack(spacing: 2) {
            ZStack(alignment: .topLeading) {
                Color(white: 0.2)

                if let cgImage = photo.thumbnail {
                    Image(decorative: cgImage, scale: 1.0, orientation: .up)
                        .resizable()
                        .scaledToFit()
                        .padding(3)
                } else {
                    Image(systemName: "photo")
                        .font(.system(size: 16))
                        .foregroundColor(Color(white: 0.4))
                }

                if photo.flag == .pick {
                    Image(systemName: "flag.fill")
                        .font(.system(size: 8))
                        .foregroundColor(.green)
                        .padding(3)
                } else if photo.flag == .reject {
                    Image(systemName: "xmark")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundColor(.red)
                        .padding(3)
                }
            }
            .frame(width: 66, height: 66)
            .clipped()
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
            let targets = contextTargets()
            let count = targets.count
            Button("Remove from Library\(count > 1 ? " (\(count))" : "")") {
                onRemoveFromLibrary(targets)
            }
            Button("Move to Trash…\(count > 1 ? " (\(count))" : "")", role: .destructive) {
                onRequestMoveToTrash(targets)
            }
            Divider()
            Button("Reveal in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting(targets.map(\.url))
            }
        }
    }
}
