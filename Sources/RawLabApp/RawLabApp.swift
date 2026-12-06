import AppKit
import SwiftUI

@main
struct RawLabApp: App {
    @StateObject private var appState = AppState()

    init() {
        NSApplication.shared.setActivationPolicy(.regular)
        NSApplication.shared.activate(ignoringOtherApps: true)
    }

    var body: some Scene {
        WindowGroup("RawLab") {
            ContentView(appState: appState)
                .frame(minWidth: 1080, minHeight: 700)
                .preferredColorScheme(.dark)
        }
        .defaultSize(width: 1440, height: 900)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Import Folder or Photos…") {
                    appState.importViaPanel()
                }
                .keyboardShortcut("o", modifiers: [.command])

                Button("Export…") {
                    appState.isExportSheetPresented = true
                }
                .keyboardShortcut("e", modifiers: [.command, .shift])
                .disabled(appState.exportTargets.isEmpty)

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
                    appState.undo()
                }
                .keyboardShortcut("z", modifiers: [.command])
                .disabled(!(appState.activePhoto?.canUndo ?? false))

                Button("Redo") {
                    appState.redo()
                }
                .keyboardShortcut("z", modifiers: [.command, .shift])
                .disabled(!(appState.activePhoto?.canRedo ?? false))

                Divider()

                Button("Copy Edit Settings") {
                    appState.copySettings()
                }
                .keyboardShortcut("c", modifiers: [.command, .shift])
                .disabled(appState.activePhoto == nil)

                Button("Paste Edit Settings") {
                    appState.pasteSettings()
                }
                .keyboardShortcut("v", modifiers: [.command, .shift])
                .disabled(appState.copiedSettings == nil || appState.targetPhotosForBatchAction.isEmpty)

                Button("Reset All Settings") {
                    appState.resetAllSettings()
                }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(appState.targetPhotosForBatchAction.isEmpty)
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
                    appState.toggleFitOr100()
                }
                .disabled(appState.activeModule != .develop || appState.isCropToolActive)

                Button("Zoom In") {
                    guard !(NSApp.currentEvent?.type == .keyDown &&
                            (NSApp.keyWindow?.firstResponder is NSText ||
                             appState.isExportSheetPresented ||
                             appState.isDeleteConfirmationPresented ||
                             appState.isWorkspaceSetupPresented)) else { return }
                    appState.zoomIn()
                }
                .keyboardShortcut("=", modifiers: [.command])
                .disabled(appState.activeModule != .develop || appState.isCropToolActive)

                Button("Zoom Out") {
                    guard !(NSApp.currentEvent?.type == .keyDown &&
                            (NSApp.keyWindow?.firstResponder is NSText ||
                             appState.isExportSheetPresented ||
                             appState.isDeleteConfirmationPresented ||
                             appState.isWorkspaceSetupPresented)) else { return }
                    appState.zoomOut()
                }
                .keyboardShortcut("-", modifiers: [.command])
                .disabled(appState.activeModule != .develop || appState.isCropToolActive)

                Button("Zoom to Fit") {
                    guard !(NSApp.currentEvent?.type == .keyDown &&
                            (NSApp.keyWindow?.firstResponder is NSText ||
                             appState.isExportSheetPresented ||
                             appState.isDeleteConfirmationPresented ||
                             appState.isWorkspaceSetupPresented)) else { return }
                    appState.resetZoom()
                }
                .keyboardShortcut("0", modifiers: [.command])
                .disabled(appState.activeModule != .develop || appState.isCropToolActive)
                Button("Toggle Before / After") {
                    appState.showBeforeAfter.toggle()
                }
                .disabled(appState.activeModule != .develop)
                Button("Toggle Clipping Warnings (J)") {
                    appState.toggleClippingOverlay()
                }
                .disabled(appState.activeModule != .develop)
                Button("Toggle Sidebars (Tab)") {
                    appState.areSidebarsHidden.toggle()
                }
                .disabled(appState.activeModule != .develop)
                Button("Toggle Fullscreen Preview (F)") {
                    appState.isFullscreenPreview.toggle()
                }
                .disabled(appState.activeModule != .develop)
                Button("Toggle Masking Panel (Shift+W)") {
                    appState.toggleMaskingMode()
                }
                .disabled(appState.activeModule != .develop)
                Button("Toggle Mask Overlay (O)") {
                    appState.toggleMaskOverlay()
                }
                .disabled(appState.activeModule != .develop)
                Button("Toggle Crop Tool") {
                    appState.isCropToolActive.toggle()
                }
                .disabled(appState.activeModule != .develop)
            }

            CommandMenu("Photo") {
                Button("Previous Photo") {
                    appState.selectPreviousPhoto()
                }
                Button("Next Photo") {
                    appState.selectNextPhoto()
                }
                Divider()
                Button("Rotate Right (90° CW)") {
                    guard !(NSApp.currentEvent?.type == .keyDown &&
                            (NSApp.keyWindow?.firstResponder is NSText ||
                             appState.isExportSheetPresented ||
                             appState.isWorkspaceSetupPresented)) else { return }
                    appState.rotateClockwise()
                }
                .keyboardShortcut("]", modifiers: [.command])
                .disabled(appState.targetPhotosForBatchAction.isEmpty)

                Button("Rotate Left (90° CCW)") {
                    guard !(NSApp.currentEvent?.type == .keyDown &&
                            (NSApp.keyWindow?.firstResponder is NSText ||
                             appState.isExportSheetPresented ||
                             appState.isWorkspaceSetupPresented)) else { return }
                    appState.rotateCounterClockwise()
                }
                .keyboardShortcut("[", modifiers: [.command])
                .disabled(appState.targetPhotosForBatchAction.isEmpty)

                Divider()
                Button("Pick (Flag)") {
                    appState.setFlag(.pick)
                }
                Button("Reject") {
                    appState.setFlag(.reject)
                }
                Button("Unflag") {
                    appState.setFlag(.none)
                }
                Divider()
                ForEach(0...5, id: \.self) { stars in
                    Button("Set Rating \(stars)") {
                        appState.setRating(stars)
                    }
                }
                Divider()
                Toggle("Auto-Advance (or Hold Caps Lock)", isOn: $appState.autoAdvanceEnabled)
                Divider()
                Button("Delete Selected…") {
                    guard !(NSApp.currentEvent?.type == .keyDown &&
                            (NSApp.keyWindow?.firstResponder is NSText ||
                             appState.isExportSheetPresented ||
                             appState.isDeleteConfirmationPresented ||
                             appState.isWorkspaceSetupPresented)) else { return }
                    appState.requestDeleteSelectedPhotos()
                }
                .keyboardShortcut(.delete, modifiers: [.command])
                .disabled(appState.targetPhotosForBatchAction.isEmpty)

                Button("Delete Rejected Photos…") {
                    appState.requestDeleteRejectedPhotos()
                }
                .disabled(!appState.hasRejectedPhotos)
            }
        }
    }
}
