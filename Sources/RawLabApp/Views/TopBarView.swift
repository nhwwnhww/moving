import AppKit
import EditEngine
import SwiftUI

struct TopBarView: View {
    @ObservedObject var appState: AppState

    var body: some View {
        HStack(spacing: 16) {
            // Left: Moving Brand, Photo | Video Toggle, Counts & Toast
            HStack(spacing: 10) {
                HStack(spacing: 6) {
                    Image(systemName: "camera.aperture")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundColor(.orange)
                    Text(BrandIdentity.displayName)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(.white)
                }
                .fixedSize()

                // Global Plan-A Mode Switch (Photo | Video)
                HStack(spacing: 2) {
                    ForEach(MediaMode.allCases) { mode in
                        let isSelected = appState.mediaMode == mode
                        Button {
                            appState.setMediaMode(mode)
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: mode == .photo ? "photo" : "film")
                                    .font(.system(size: 10, weight: .medium))
                                Text(mode.displayName)
                                    .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                            }
                            .foregroundColor(isSelected ? .white : Color(white: 0.65))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(isSelected ? Color(white: 0.32) : Color.clear)
                            .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .help("Switch to \(mode.displayName) Mode")
                    }
                }
                .padding(2)
                .background(Color(white: 0.12))
                .clipShape(Capsule())
                .overlay(
                    Capsule()
                        .stroke(Color(white: 0.22), lineWidth: 1)
                )
                .fixedSize()

                mediaCountBadge

                if let status = appState.statusMessage {
                    Text(status)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(Color(white: 0.9))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color(white: 0.25))
                        .cornerRadius(4)
                        .lineLimit(1)
                        .transition(.opacity)
                }
            }
            .frame(minWidth: 260, alignment: .leading)

            Spacer()

            // Center: Library | Develop module switch
            HStack(spacing: 2) {
                ForEach(AppModule.allCases) { module in
                    let isSelected = appState.activeModule == module
                    Button {
                        appState.setModule(module)
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: module == .library ? "square.grid.2x2" : "slider.horizontal.3")
                                .font(.system(size: 11, weight: .medium))
                            Text(module.rawValue)
                                .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
                        }
                        .foregroundColor(isSelected ? .white : Color(white: 0.68))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 5)
                        .background(isSelected ? Color(white: 0.30) : Color.clear)
                        .cornerRadius(5)
                    }
                    .buttonStyle(.plain)
                    .help(module == .library ? "Library (G)" : "Develop (D)")
                }
            }
            .padding(2)
            .background(Color(white: 0.14))
            .cornerRadius(7)

            Spacer()

            // Right: Data Folder, Import & Export
            HStack(spacing: 8) {
                if let workspaceDir = appState.workspaceDirectory {
                    Menu {
                        Button("Reveal in Finder") {
                            appState.revealWorkspaceDirectoryInFinder()
                        }
                        Button("Change Data Folder…") {
                            appState.chooseWorkspaceDirectoryViaPanel()
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "folder")
                                .font(.system(size: 10))
                            Text(workspaceDir.lastPathComponent)
                                .font(.system(size: 11))
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        .foregroundColor(Color(white: 0.72))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(Color(white: 0.20))
                        .cornerRadius(5)
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .help("\(BrandIdentity.displayName) Data Folder: \(workspaceDir.path)")
                }

                if appState.mediaMode == .photo || appState.activeModule == .library {
                    Button {
                        appState.importViaPanel()
                    } label: {
                        Label("Import…", systemImage: "square.and.arrow.down")
                            .font(.system(size: 12, weight: .medium))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color(white: 0.24))
                            .foregroundColor(.white)
                            .cornerRadius(5)
                    }
                    .buttonStyle(.plain)
                    .help("Import Media or Folder (Cmd+O)")
                }

                if appState.mediaMode == .photo {
                    let exportDisabled = appState.exportTargets.isEmpty
                    Button {
                        appState.isExportSheetPresented = true
                    } label: {
                        Label("Export…", systemImage: "square.and.arrow.up")
                            .font(.system(size: 12, weight: .medium))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(exportDisabled ? Color(white: 0.20) : Color.accentColor)
                            .foregroundColor(exportDisabled ? Color(white: 0.5) : .white)
                            .cornerRadius(5)
                    }
                    .buttonStyle(.plain)
                    .disabled(exportDisabled)
                    .help("Export Selected Photos (Cmd+Shift+E)")
                }
            }
            .frame(minWidth: 260, alignment: .trailing)
        }
        .padding(.horizontal, 14)
        .frame(height: 44)
        .background(Color(white: 0.17))
        .overlay(
            Rectangle()
                .frame(height: 1)
                .foregroundColor(Color(white: 0.08)),
            alignment: .bottom
        )
    }

    @ViewBuilder
    private var mediaCountBadge: some View {
        switch appState.mediaMode {
        case .photo:
            if !appState.photos.isEmpty {
                Text("\(appState.photos.count) photo\(appState.photos.count == 1 ? "" : "s")")
                    .font(.system(size: 11))
                    .foregroundColor(Color(white: 0.6))
                    .padding(.leading, 2)
                    .fixedSize()
            }
        case .video:
            let count = appState.videoWorkspace.videos.count
            if count > 0 {
                Text("\(count) clip\(count == 1 ? "" : "s")")
                    .font(.system(size: 11))
                    .foregroundColor(Color(white: 0.6))
                    .padding(.leading, 2)
                    .fixedSize()
            }
        }
    }
}
