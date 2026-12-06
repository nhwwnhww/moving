import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @ObservedObject var appState: AppState
    @State private var isDropTargeted = false

    var body: some View {
        ZStack {
            VStack(spacing: 0) {
                if !appState.isFullscreenPreview {
                    TopBarView(appState: appState)
                }

                Group {
                    switch appState.activeModule {
                    case .library:
                        LibraryView(appState: appState)
                    case .develop:
                        DevelopView(appState: appState)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                if !appState.photos.isEmpty && !appState.isFullscreenPreview {
                    FilmstripView(appState: appState)
                }
            }
            .background(appState.isFullscreenPreview ? Color.black : Color(white: 0.12))

            if isDropTargeted {
                RoundedRectangle(cornerRadius: 8)
                    .stroke(Color.accentColor, lineWidth: 3)
                    .background(Color.accentColor.opacity(0.08))
                    .padding(6)
                    .allowsHitTesting(false)
            }

            KeyboardShortcutMonitor(appState: appState)
                .frame(width: 0, height: 0)
        }
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            handleDrop(providers: providers)
        }
        .sheet(isPresented: $appState.isExportSheetPresented) {
            ExportSheetView(appState: appState)
        }
        .sheet(isPresented: $appState.isWorkspaceSetupPresented) {
            WorkspaceSetupSheet(appState: appState)
        }
        .alert(
            appState.pendingDeleteTitle,
            isPresented: $appState.isDeleteConfirmationPresented
        ) {
            Button("Move to Trash", role: .destructive) {
                appState.movePhotosToTrash(appState.pendingDeletePhotos)
            }
            Button("Remove from Library") {
                appState.removePhotosFromLibrary(appState.pendingDeletePhotos)
            }
            Button("Cancel", role: .cancel) {
                appState.cancelPendingDelete()
            }
        } message: {
            let count = appState.pendingDeletePhotos.count
            Text("Remove \(count == 1 ? "this photo" : "these \(count) photos") from the RawLab library only, or move the original file\(count == 1 ? "" : "s") on disk to the Trash?")
        }
    }

    private func handleDrop(providers: [NSItemProvider]) -> Bool {
        let fileProviders = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        guard !fileProviders.isEmpty else { return false }

        Task {
            var urls: [URL] = []
            for provider in fileProviders {
                if let url = await loadFileURL(from: provider) {
                    urls.append(url)
                }
            }
            if !urls.isEmpty {
                appState.importURLs(urls)
            }
        }
        return true
    }

    private func loadFileURL(from provider: NSItemProvider) async -> URL? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                if let data = item as? Data,
                   let str = String(data: data, encoding: .utf8),
                   let url = URL(string: str) {
                    continuation.resume(returning: url)
                } else if let str = item as? String,
                          let url = URL(string: str) {
                    continuation.resume(returning: url)
                } else if let url = item as? URL {
                    continuation.resume(returning: url)
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
    }
}
