import AppKit
import EditEngine
import SwiftUI
import VideoEngine

struct KeyboardShortcutMonitor: NSViewRepresentable {
    @ObservedObject var appState: AppState

    func makeCoordinator() -> Coordinator {
        Coordinator(appState: appState)
    }

    func makeNSView(context: Context) -> NSView {
        context.coordinator.install()
        return NSView(frame: .zero)
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.appState = appState
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.uninstall()
    }

    @MainActor
    final class Coordinator {
        var appState: AppState
        private var monitor: Any?
        private var resignObserver: NSObjectProtocol?
        private var isHoldingBeforeAfter: Bool = false
        private var priorBeforeAfterState: Bool = false

        init(appState: AppState) {
            self.appState = appState
        }

        func install() {
            if monitor == nil {
                monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] event in
                    guard let self else { return event }
                    switch event.type {
                    case .keyDown:
                        return self.handleKeyDown(event) ? nil : event
                    case .keyUp:
                        return self.handleKeyUp(event) ? nil : event
                    default:
                        return event
                    }
                }
            }
            if resignObserver == nil {
                resignObserver = NotificationCenter.default.addObserver(
                    forName: NSWindow.didResignKeyNotification,
                    object: nil,
                    queue: .main
                ) { [weak self] _ in
                    Task { @MainActor [weak self] in
                        self?.releaseHeldBeforeAfterIfNeeded()
                    }
                }
            }
        }

        func uninstall() {
            releaseHeldBeforeAfterIfNeeded()
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
            if let resignObserver {
                NotificationCenter.default.removeObserver(resignObserver)
                self.resignObserver = nil
            }
        }

        private func releaseHeldBeforeAfterIfNeeded() {
            if isHoldingBeforeAfter {
                isHoldingBeforeAfter = false
                if appState.showBeforeAfter != priorBeforeAfterState {
                    appState.showBeforeAfter = priorBeforeAfterState
                }
            }
        }

        private func handleKeyUp(_ event: NSEvent) -> Bool {
            guard appState.mediaMode == .photo,
                  isHoldingBeforeAfter,
                  let chars = event.charactersIgnoringModifiers,
                  chars == "\\" else {
                return false
            }
            releaseHeldBeforeAfterIfNeeded()
            return true
        }

        private func handleKeyDown(_ event: NSEvent) -> Bool {
            // Do not intercept while a modal sheet/dialog is open or while typing in any text field.
            if appState.isExportSheetPresented ||
                appState.isDeleteConfirmationPresented ||
                appState.isWorkspaceSetupPresented {
                return false
            }
            if let responder = NSApp.keyWindow?.firstResponder, responder is NSText {
                return false
            }

            let mods = event.modifierFlags.intersection([.command, .control, .option])
            let hasShift = event.modifierFlags.contains(.shift)

            if (event.keyCode == 51 || event.keyCode == 117),
               (mods.isEmpty || mods == [.command]) {
                switch appState.mediaMode {
                case .photo:
                    appState.requestDeleteSelectedPhotos()
                case .video:
                    if appState.activeModule == .develop {
                        if !event.isARepeat {
                            appState.videoWorkspace.removeSelectedTimelineClips()
                        }
                    } else {
                        appState.videoWorkspace.requestDeleteSelectedVideos()
                    }
                }
                return true
            }

            if mods == [.command],
               !hasShift,
               event.charactersIgnoringModifiers?.lowercased() == "a" {
                if !event.isARepeat {
                    appState.selectAllMedia()
                }
                return true
            }

            switch appState.mediaMode {
            case .photo:
                return handlePhotoKeyDown(event, mods: mods, hasShift: hasShift)
            case .video:
                return handleVideoKeyDown(event, mods: mods, hasShift: hasShift)
            }
        }

        private func handleVideoKeyDown(_ event: NSEvent, mods: NSEvent.ModifierFlags, hasShift: Bool) -> Bool {
            let workspace = appState.videoWorkspace

            if (mods == [.command] || mods == [.control]),
               let chars = event.charactersIgnoringModifiers?.lowercased(),
               chars == "z",
               appState.activeModule == .develop {
                if !event.isARepeat {
                    if hasShift {
                        workspace.redoTimeline()
                    } else {
                        workspace.undoTimeline()
                    }
                }
                return true
            }

            if mods == [.command] {
                switch event.keyCode {
                case 123: // Cmd+Left: previous clip
                    workspace.selectPreviousVideo()
                    return true
                case 124: // Cmd+Right: next clip
                    workspace.selectNextVideo()
                    return true
                default:
                    return false
                }
            }

            if mods == [.option] {
                if appState.activeModule == .develop,
                   event.charactersIgnoringModifiers?.lowercased() == "x" {
                    if !event.isARepeat {
                        workspace.handleTransport(.clearInOut)
                    }
                    return true
                }
                return false
            }

            guard mods.isEmpty else { return false }

            switch event.keyCode {
            case 48: // Tab: toggle sidebars in Develop
                if appState.activeModule == .develop {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        appState.areSidebarsHidden.toggle()
                    }
                    return true
                }
                return false
            case 36, 76: // Return / Enter: confirm Crop editing when active
                if appState.activeModule == .develop && workspace.isEditingCrop {
                    if !event.isARepeat {
                        workspace.setCropEditing(false)
                    }
                    return true
                }
                return false
            case 53: // Escape: exit Crop editing or fullscreen preview
                if appState.activeModule == .develop && workspace.isEditingCrop {
                    workspace.setCropEditing(false)
                    return true
                }
                if appState.isFullscreenPreview {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        appState.isFullscreenPreview = false
                    }
                    return true
                }
                return false
            case 49: // Space (ignore key repeat)
                if !event.isARepeat {
                    switch appState.activeModule {
                    case .library:
                        if let active = workspace.activeVideo {
                            workspace.openInDevelop(active)
                        }
                    case .develop:
                        workspace.handleTransport(.togglePlayPause)
                    }
                }
                return true
            case 123: // Left arrow (key repeat allowed for frame-step)
                switch appState.activeModule {
                case .library:
                    workspace.selectPreviousVideo()
                case .develop:
                    workspace.handleTransport(.stepFrame(-1))
                }
                return true
            case 124: // Right arrow (key repeat allowed for frame-step)
                switch appState.activeModule {
                case .library:
                    workspace.selectNextVideo()
                case .develop:
                    workspace.handleTransport(.stepFrame(1))
                }
                return true
            default:
                break
            }

            guard let chars = event.charactersIgnoringModifiers?.lowercased(), !chars.isEmpty else {
                return false
            }

            switch chars {
            case "g":
                appState.setModule(.library)
                return true
            case "d":
                appState.setModule(.develop)
                return true
            case "f":
                if appState.activeModule == .develop {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        appState.isFullscreenPreview.toggle()
                    }
                    return true
                }
                return false
            case "c":
                if appState.activeModule == .develop && workspace.developTab == .edit && !hasShift {
                    if !event.isARepeat {
                        workspace.toggleCropEditing()
                    }
                    return true
                }
                return false
            case "j":
                guard appState.activeModule == .develop else { return false }
                if !event.isARepeat {
                    workspace.handleTransport(.shuttleReverse)
                }
                return true
            case "k":
                guard appState.activeModule == .develop else { return false }
                if !event.isARepeat {
                    workspace.handleTransport(.pause)
                }
                return true
            case "l":
                guard appState.activeModule == .develop else { return false }
                if !event.isARepeat {
                    workspace.handleTransport(.shuttleForward)
                }
                return true
            case "i":
                guard appState.activeModule == .develop && !hasShift else { return false }
                if !event.isARepeat {
                    workspace.handleTransport(.markIn)
                }
                return true
            case "o":
                guard appState.activeModule == .develop && !hasShift else { return false }
                if !event.isARepeat {
                    workspace.handleTransport(.markOut)
                }
                return true
            case "0", "1", "2", "3", "4", "5":
                if let rating = Int(chars) {
                    workspace.setRating(rating)
                }
                return true
            case "p":
                workspace.setFlag(.pick)
                return true
            case "x":
                workspace.setFlag(.reject)
                return true
            case "u":
                workspace.setFlag(.none)
                return true
            default:
                return false
            }
        }

        private func handlePhotoKeyDown(_ event: NSEvent, mods: NSEvent.ModifierFlags, hasShift: Bool) -> Bool {
            // Cmd/Ctrl + Z (Undo) and Cmd/Ctrl + Shift + Z (Redo)
            if (mods == [.command] || mods == [.control]),
               let chars = event.charactersIgnoringModifiers?.lowercased(),
               chars == "z" {
                if hasShift {
                    appState.redo()
                } else {
                    appState.undo()
                }
                return true
            }

            if mods == [.command],
               let chars = event.charactersIgnoringModifiers {
                if chars == "]" && !hasShift {
                    appState.rotateClockwise()
                    return true
                } else if chars == "[" && !hasShift {
                    appState.rotateCounterClockwise()
                    return true
                } else if appState.activeModule == .develop && !appState.isCropToolActive {
                    if chars == "=" || chars == "+" {
                        appState.zoomIn()
                        return true
                    } else if chars == "-" && !hasShift {
                        appState.zoomOut()
                        return true
                    } else if chars == "0" && !hasShift {
                        appState.resetZoom()
                        return true
                    }
                }
            }

            guard mods.isEmpty else { return false }

            // Non-character navigation & layout keys
            switch event.keyCode {
            case 48: // Tab: toggle sidebars in Develop
                if appState.activeModule == .develop {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        appState.areSidebarsHidden.toggle()
                    }
                    return true
                }
                return false
            case 53: // Escape: exit fullscreen preview
                if appState.isFullscreenPreview {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        appState.isFullscreenPreview = false
                    }
                    return true
                }
                return false
            case 123: // Left arrow
                appState.selectPreviousPhoto()
                return true
            case 124: // Right arrow
                appState.selectNextPhoto()
                return true
            default:
                break
            }

            guard let chars = event.charactersIgnoringModifiers?.lowercased(), !chars.isEmpty else {
                return false
            }

            switch chars {
            case "g":
                appState.setModule(.library)
                return true
            case "d":
                appState.setModule(.develop)
                return true
            case "f":
                if appState.activeModule == .develop {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        appState.isFullscreenPreview.toggle()
                    }
                    return true
                }
                return false
            case "j":
                if appState.activeModule == .develop {
                    appState.toggleClippingOverlay()
                    return true
                }
                return false
            case "w":
                if hasShift && appState.activeModule == .develop {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        appState.toggleMaskingMode()
                    }
                    return true
                }
                return false
            case "o":
                if !hasShift && appState.activeModule == .develop {
                    appState.toggleMaskOverlay()
                    return true
                }
                return false
            case "0", "1", "2", "3", "4", "5":
                if let rating = Int(chars) {
                    appState.setRating(rating, allowAutoAdvance: true)
                }
                return true
            case "p":
                appState.setFlag(.pick, allowAutoAdvance: true)
                return true
            case "x":
                appState.setFlag(.reject, allowAutoAdvance: true)
                return true
            case "u":
                appState.setFlag(.none, allowAutoAdvance: true)
                return true
            case "z":
                if appState.activeModule == .develop && !appState.isCropToolActive {
                    appState.toggleFitOr100()
                    return true
                }
                return false
            case "\\":
                if appState.activeModule == .develop {
                    if !event.isARepeat && !isHoldingBeforeAfter {
                        priorBeforeAfterState = appState.showBeforeAfter
                        isHoldingBeforeAfter = true
                        appState.showBeforeAfter = true
                    }
                    return true
                }
                return false
            default:
                return false
            }
        }
    }
}
