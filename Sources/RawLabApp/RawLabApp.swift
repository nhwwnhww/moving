import AppKit
import EditEngine
import SwiftUI

@main
struct RawLabApp: App {
    @StateObject private var appState = AppState()

    init() {
        NSApplication.shared.setActivationPolicy(.regular)
        NSApplication.shared.activate(ignoringOtherApps: true)
    }

    private var isVideoMode: Bool {
        appState.mediaMode == .video
    }

    private var shouldIgnoreKeyShortcut: Bool {
        NSApp.currentEvent?.type == .keyDown &&
            (NSApp.keyWindow?.firstResponder is NSText ||
             appState.isExportSheetPresented ||
             appState.isDeleteConfirmationPresented ||
             appState.isWorkspaceSetupPresented)
    }

    var body: some Scene {
        WindowGroup(BrandIdentity.displayName) {
            ContentView(appState: appState)
                .frame(minWidth: 1080, minHeight: 700)
                .preferredColorScheme(.dark)
        }
        .defaultSize(width: 1440, height: 900)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Import Media or Folder…") {
                    appState.importViaPanel()
                }
                .keyboardShortcut("o", modifiers: [.command])

                Button("Export…") {
                    guard !shouldIgnoreKeyShortcut else { return }
                    if isVideoMode {
                        appState.setModule(.develop)
                        appState.videoWorkspace.developTab = .export
                    } else {
                        appState.isExportSheetPresented = true
                    }
                }
                .keyboardShortcut("e", modifiers: [.command, .shift])
                .disabled(
                    isVideoMode
                        ? !appState.videoWorkspace.canExportTimeline
                        : appState.exportTargets.isEmpty
                )

                Divider()

                Button("Change Data Folder…") {
                    appState.chooseWorkspaceDirectoryViaPanel()
                }

                Button("Reveal Data Folder in Finder") {
                    appState.revealWorkspaceDirectoryInFinder()
                }
                .disabled(appState.workspaceDirectory == nil)
            }

            CommandGroup(replacing: .undoRedo) {
                Button("Undo") {
                    if isVideoMode {
                        appState.videoWorkspace.undoTimeline()
                    } else {
                        appState.undo()
                    }
                }
                .keyboardShortcut("z", modifiers: [.command])
                .disabled(
                    isVideoMode
                        ? (appState.activeModule != .develop || !appState.videoWorkspace.canUndoTimeline)
                        : !(appState.activePhoto?.canUndo ?? false)
                )

                Button("Redo") {
                    if isVideoMode {
                        appState.videoWorkspace.redoTimeline()
                    } else {
                        appState.redo()
                    }
                }
                .keyboardShortcut("z", modifiers: [.command, .shift])
                .disabled(
                    isVideoMode
                        ? (appState.activeModule != .develop || !appState.videoWorkspace.canRedoTimeline)
                        : !(appState.activePhoto?.canRedo ?? false)
                )

                Divider()

                Button("Copy Edit Settings") {
                    guard !isVideoMode else { return }
                    appState.copySettings()
                }
                .keyboardShortcut("c", modifiers: [.command, .shift])
                .disabled(isVideoMode || appState.activePhoto == nil)

                Button("Paste Edit Settings") {
                    guard !isVideoMode else { return }
                    appState.pasteSettings()
                }
                .keyboardShortcut("v", modifiers: [.command, .shift])
                .disabled(isVideoMode || appState.copiedSettings == nil || appState.targetPhotosForBatchAction.isEmpty)

                Button("Reset All Settings") {
                    if isVideoMode {
                        appState.videoWorkspace.resetActiveGrade()
                    } else {
                        appState.resetAllSettings()
                    }
                }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(isVideoMode ? appState.videoWorkspace.activeVideo == nil : appState.targetPhotosForBatchAction.isEmpty)
            }

            CommandMenu("View") {
                Button("Library") {
                    appState.setModule(.library)
                }
                Button("Develop") {
                    appState.setModule(.develop)
                }
                Divider()
                Button("Toggle Fit / 100% Zoom") {
                    guard !isVideoMode else { return }
                    appState.toggleFitOr100()
                }
                .disabled(isVideoMode || appState.activeModule != .develop || appState.isCropToolActive)

                Button("Zoom In") {
                    guard !isVideoMode, !shouldIgnoreKeyShortcut else { return }
                    appState.zoomIn()
                }
                .keyboardShortcut("=", modifiers: [.command])
                .disabled(isVideoMode || appState.activeModule != .develop || appState.isCropToolActive)

                Button("Zoom Out") {
                    guard !isVideoMode, !shouldIgnoreKeyShortcut else { return }
                    appState.zoomOut()
                }
                .keyboardShortcut("-", modifiers: [.command])
                .disabled(isVideoMode || appState.activeModule != .develop || appState.isCropToolActive)

                Button("Zoom to Fit") {
                    guard !isVideoMode, !shouldIgnoreKeyShortcut else { return }
                    appState.resetZoom()
                }
                .keyboardShortcut("0", modifiers: [.command])
                .disabled(isVideoMode || appState.activeModule != .develop || appState.isCropToolActive)

                Button("Toggle Before / After") {
                    guard !isVideoMode else { return }
                    appState.showBeforeAfter.toggle()
                }
                .disabled(isVideoMode || appState.activeModule != .develop)

                Button("Toggle Clipping Warnings (J)") {
                    guard !isVideoMode else { return }
                    appState.toggleClippingOverlay()
                }
                .disabled(isVideoMode || appState.activeModule != .develop)

                Button("Toggle Sidebars (Tab)") {
                    appState.areSidebarsHidden.toggle()
                }
                .disabled(appState.activeModule != .develop)

                Button("Toggle Fullscreen Preview (F)") {
                    appState.isFullscreenPreview.toggle()
                }
                .disabled(appState.activeModule != .develop)

                Button("Toggle Masking Panel (Shift+W)") {
                    guard !isVideoMode else { return }
                    appState.toggleMaskingMode()
                }
                .disabled(isVideoMode || appState.activeModule != .develop)

                Button("Toggle Mask Overlay (O)") {
                    guard !isVideoMode else { return }
                    appState.toggleMaskOverlay()
                }
                .disabled(isVideoMode || appState.activeModule != .develop)

                Button("Toggle Crop Tool") {
                    guard !isVideoMode else { return }
                    appState.isCropToolActive.toggle()
                }
                .disabled(isVideoMode || appState.activeModule != .develop)
            }

            CommandMenu("Media") {
                Button(isVideoMode ? "Previous Clip" : "Previous Photo") {
                    if isVideoMode {
                        appState.videoWorkspace.selectPreviousVideo()
                    } else {
                        appState.selectPreviousPhoto()
                    }
                }
                Button(isVideoMode ? "Next Clip" : "Next Photo") {
                    if isVideoMode {
                        appState.videoWorkspace.selectNextVideo()
                    } else {
                        appState.selectNextPhoto()
                    }
                }
                Button(isVideoMode ? "Select All Clips" : "Select All Photos") {
                    appState.selectAllMedia()
                }
                .disabled(!appState.canSelectAllMedia)
                Divider()
                Button("Rotate Right (90° CW)") {
                    guard !isVideoMode else { return }
                    guard !(NSApp.currentEvent?.type == .keyDown &&
                            (NSApp.keyWindow?.firstResponder is NSText ||
                             appState.isExportSheetPresented ||
                             appState.isWorkspaceSetupPresented)) else { return }
                    appState.rotateClockwise()
                }
                .keyboardShortcut("]", modifiers: [.command])
                .disabled(isVideoMode || appState.targetPhotosForBatchAction.isEmpty)

                Button("Rotate Left (90° CCW)") {
                    guard !isVideoMode else { return }
                    guard !(NSApp.currentEvent?.type == .keyDown &&
                            (NSApp.keyWindow?.firstResponder is NSText ||
                             appState.isExportSheetPresented ||
                             appState.isWorkspaceSetupPresented)) else { return }
                    appState.rotateCounterClockwise()
                }
                .keyboardShortcut("[", modifiers: [.command])
                .disabled(isVideoMode || appState.targetPhotosForBatchAction.isEmpty)

                Divider()
                Button("Pick (Flag)") {
                    if isVideoMode {
                        appState.videoWorkspace.setFlag(.pick)
                    } else {
                        appState.setFlag(.pick)
                    }
                }
                Button("Reject") {
                    if isVideoMode {
                        appState.videoWorkspace.setFlag(.reject)
                    } else {
                        appState.setFlag(.reject)
                    }
                }
                Button("Unflag") {
                    if isVideoMode {
                        appState.videoWorkspace.setFlag(.none)
                    } else {
                        appState.setFlag(.none)
                    }
                }
                Divider()
                ForEach(0...5, id: \.self) { stars in
                    Button("Set Rating \(stars)") {
                        if isVideoMode {
                            appState.videoWorkspace.setRating(stars)
                        } else {
                            appState.setRating(stars)
                        }
                    }
                }
                Divider()
                Toggle("Auto-Advance (or Hold Caps Lock)", isOn: $appState.autoAdvanceEnabled)
                    .disabled(isVideoMode)
                Divider()
                Button(
                    (isVideoMode && appState.activeModule == .develop)
                        ? "Remove Selected from Timeline"
                        : "Delete Selected…"
                ) {
                    guard !shouldIgnoreKeyShortcut else { return }
                    if isVideoMode {
                        if appState.activeModule == .develop {
                            appState.videoWorkspace.removeSelectedTimelineClips()
                        } else {
                            appState.videoWorkspace.requestDeleteSelectedVideos()
                        }
                    } else {
                        appState.requestDeleteSelectedPhotos()
                    }
                }
                .keyboardShortcut(.delete, modifiers: [.command])
                .disabled(
                    isVideoMode
                        ? (appState.activeModule == .develop
                            ? (appState.videoWorkspace.selectedTimelineClipIDs.isEmpty && appState.videoWorkspace.activeTimelineClipID == nil)
                            : appState.videoWorkspace.targetVideosForBatchAction.isEmpty)
                        : appState.targetPhotosForBatchAction.isEmpty
                )

                Button(isVideoMode ? "Delete Rejected Clips…" : "Delete Rejected Photos…") {
                    if isVideoMode {
                        appState.videoWorkspace.requestDeleteRejectedVideos()
                    } else {
                        appState.requestDeleteRejectedPhotos()
                    }
                }
                .disabled(
                    isVideoMode
                        ? !appState.videoWorkspace.hasRejectedVideos
                        : !appState.hasRejectedPhotos
                )
            }
        }
    }
}
