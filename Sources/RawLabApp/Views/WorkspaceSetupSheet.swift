import AppKit
import SwiftUI

struct WorkspaceSetupSheet: View {
    @ObservedObject var appState: AppState

    @State private var folderName: String = "RawLab Data"
    @State private var parentFolder: URL = {
        FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser
    }()
    @State private var errorMessage: String?

    private var trimmedFolderName: String {
        folderName.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var targetFolderURL: URL {
        parentFolder.appendingPathComponent(trimmedFolderName, isDirectory: true)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                Image(systemName: "folder.badge.gearshape")
                    .font(.system(size: 22))
                    .foregroundColor(.accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Choose RawLab Data Folder")
                        .font(.system(size: 16, weight: .semibold))
                    Text("Keep your imported photo folders completely clean.")
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)
                }
            }

            Text("RawLab stores non-destructive JSON edit settings (`Sidecars/`) and temporary cache (`Cache/`) inside a dedicated folder, never writing `.rawlab.json` files beside your RAW photos.")
                .font(.system(size: 12))
                .foregroundColor(Color(white: 0.78))
                .fixedSize(horizontal: false, vertical: true)

            GroupBox("Create New Data Folder") {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("Folder Name")
                            .font(.system(size: 12))
                            .frame(width: 90, alignment: .leading)
                        TextField("RawLab Data", text: $folderName)
                            .textFieldStyle(.roundedBorder)
                    }

                    HStack {
                        Text("Location")
                            .font(.system(size: 12))
                            .frame(width: 90, alignment: .leading)
                        Text(parentFolder.path)
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        Button("Choose…") {
                            pickParentFolder()
                        }
                        .controlSize(.small)
                    }

                    HStack(alignment: .top) {
                        Text("Full Path")
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                            .frame(width: 90, alignment: .leading)
                        Text(trimmedFolderName.isEmpty ? parentFolder.path : targetFolderURL.path)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundColor(Color(white: 0.75))
                            .lineLimit(2)
                            .truncationMode(.middle)
                    }
                }
                .padding(8)
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(.system(size: 11))
                    .foregroundColor(.red)
            }

            HStack {
                Button("Choose Existing Folder…") {
                    chooseExistingFolder()
                }

                Spacer()

                Button("Cancel", role: .cancel) {
                    appState.cancelWorkspaceSetup()
                }
                .keyboardShortcut(.cancelAction)

                Button("Create Folder & Continue") {
                    createAndContinue()
                }
                .buttonStyle(.borderedProminent)
                .disabled(trimmedFolderName.isEmpty)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 520)
        .preferredColorScheme(.dark)
    }

    private func pickParentFolder() {
        let panel = NSOpenPanel()
        panel.title = "Select Parent Folder"
        panel.prompt = "Select"
        panel.directoryURL = parentFolder
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            parentFolder = url
            errorMessage = nil
        }
    }

    private func chooseExistingFolder() {
        if let url = appState.presentWorkspaceFolderOpenPanel() {
            do {
                try appState.completeWorkspaceSetup(with: url)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func createAndContinue() {
        guard !trimmedFolderName.isEmpty else { return }
        do {
            try appState.completeWorkspaceSetup(with: targetFolderURL)
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
