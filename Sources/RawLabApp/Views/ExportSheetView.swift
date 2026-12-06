import AppKit
import EditEngine
import RawCore
import SwiftUI

struct ExportSheetView: View {
    @ObservedObject var appState: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var options = ExportOptions()
    @State private var limitLongEdge = false
    @State private var longEdgeValue: Int = 2048
    @State private var destinationFolder: URL? = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first

    @State private var isExporting = false
    @State private var completedCount = 0
    @State private var totalCount = 0
    @State private var currentFilename = ""
    @State private var exportErrors: [String] = []
    @State private var exportedURLs: [URL] = []
    @State private var exportTask: Task<Void, Never>?

    var body: some View {
        let targets = appState.exportTargets

        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("Export \(targets.count) Photo\(targets.count == 1 ? "" : "s")")
                    .font(.system(size: 16, weight: .semibold))
                Spacer()
                Button("Close") {
                    exportTask?.cancel()
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
            }

            Form {
                Section("File Settings") {
                    Picker("Format", selection: $options.format) {
                        Text("JPEG").tag(ExportFormat.jpeg)
                        Text("HEIC").tag(ExportFormat.heic)
                        Text("16-bit TIFF").tag(ExportFormat.tiff16)
                        Text("PNG").tag(ExportFormat.png)
                    }

                    if options.format == .jpeg || options.format == .heic {
                        HStack {
                            Text("Quality")
                            Slider(value: $options.quality, in: 0.1...1.0, step: 0.05)
                            Text("\(Int((options.quality * 100).rounded()))%")
                                .monospacedDigit()
                                .frame(width: 40, alignment: .trailing)
                        }
                    }

                    Picker("Color Space", selection: $options.colorSpace) {
                        Text("sRGB").tag(ExportColorSpace.sRGB)
                        Text("Display P3").tag(ExportColorSpace.displayP3)
                        Text("Adobe RGB").tag(ExportColorSpace.adobeRGB)
                    }

                    TextField("Filename Suffix", text: $options.filenameSuffix, prompt: Text("e.g. _edit"))
                }

                Section("Image Sizing & Metadata") {
                    Toggle("Resize to fit long edge", isOn: $limitLongEdge)
                    if limitLongEdge {
                        HStack {
                            Text("Long Edge (px)")
                            TextField("Pixels", value: $longEdgeValue, format: .number)
                                .frame(width: 100)
                            Picker("", selection: $longEdgeValue) {
                                Text("1920 px").tag(1920)
                                Text("2048 px").tag(2048)
                                Text("3840 px").tag(3840)
                                Text("4096 px").tag(4096)
                            }
                            .labelsHidden()
                            .frame(width: 110)
                        }
                    }

                    Toggle("Include EXIF metadata", isOn: $options.includeMetadata)
                }

                Section("Destination") {
                    HStack {
                        Text(destinationFolder?.path ?? "Not selected")
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                            .truncationMode(.head)
                        Spacer()
                        Button("Choose Folder…") {
                            chooseDestinationFolder()
                        }
                        .disabled(isExporting)
                    }
                }
            }
            .formStyle(.grouped)

            if isExporting {
                VStack(alignment: .leading, spacing: 6) {
                    ProgressView(value: Double(completedCount), total: Double(max(1, totalCount)))
                    HStack {
                        Text("Exporting \(currentFilename)…")
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                        Spacer()
                        Text("\(completedCount) / \(totalCount)")
                            .font(.system(size: 11))
                            .monospacedDigit()
                    }
                }
            } else if !exportedURLs.isEmpty || !exportErrors.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    if !exportedURLs.isEmpty {
                        Text("Exported \(exportedURLs.count) file\(exportedURLs.count == 1 ? "" : "s") to \(destinationFolder?.lastPathComponent ?? "folder").")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(.green)
                    }
                    ForEach(exportErrors, id: \.self) { err in
                        Text(err)
                            .font(.system(size: 11))
                            .foregroundColor(.red)
                    }
                }
            }

            HStack {
                if !exportedURLs.isEmpty, let folder = destinationFolder {
                    Button("Show in Finder") {
                        NSWorkspace.shared.selectFile(exportedURLs.first?.path, inFileViewerRootedAtPath: folder.path)
                    }
                }
                Spacer()
                if isExporting {
                    Button("Cancel Export") {
                        exportTask?.cancel()
                        isExporting = false
                    }
                } else {
                    Button("Export") {
                        startExport(targets: targets)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(targets.isEmpty || destinationFolder == nil)
                }
            }
        }
        .padding(20)
        .frame(width: 480)
        .preferredColorScheme(.dark)
    }

    private func chooseDestinationFolder() {
        let panel = NSOpenPanel()
        panel.title = "Select Export Folder"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK {
            destinationFolder = panel.url
        }
    }

    private func startExport(targets: [PhotoItem]) {
        guard let folder = destinationFolder, !targets.isEmpty else { return }

        var exportOpts = options
        exportOpts.longEdge = limitLongEdge ? max(64, longEdgeValue) : nil

        isExporting = true
        completedCount = 0
        totalCount = targets.count
        exportedURLs = []
        exportErrors = []

        exportTask = Task {
            for item in targets {
                if Task.isCancelled { break }
                currentFilename = item.filename

                if item.isMissing {
                    exportErrors.append("\(item.filename): Original file is missing (offline)")
                    completedCount += 1
                    continue
                }

                if item.source == nil {
                    _ = await appState.ensureSourceLoaded(for: item)
                }
                guard let source = item.source else {
                    exportErrors.append("\(item.filename): Could not open source image")
                    completedCount += 1
                    continue
                }

                let settings = item.settings
                do {
                    let outputURL = try await Exporter.export(
                        source: source,
                        settings: settings,
                        options: exportOpts,
                        toFolder: folder
                    )
                    exportedURLs.append(outputURL)
                } catch {
                    exportErrors.append("\(item.filename): \(error.localizedDescription)")
                }
                completedCount += 1
            }

            isExporting = false
            currentFilename = ""
            if exportErrors.isEmpty && !exportedURLs.isEmpty {
                appState.showToast("Exported \(exportedURLs.count) photo\(exportedURLs.count == 1 ? "" : "s")")
            }
        }
    }
}
