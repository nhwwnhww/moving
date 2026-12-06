import AppKit
import EditEngine
import SwiftUI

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
            guard isHoldingBeforeAfter,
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
                appState.requestDeleteSelectedPhotos()
                return true
            }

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
            case "0":
                appState.setRating(0, allowAutoAdvance: true)
                return true
            case "1":
                appState.setRating(1, allowAutoAdvance: true)
                return true
            case "2":
                appState.setRating(2, allowAutoAdvance: true)
                return true
            case "3":
                appState.setRating(3, allowAutoAdvance: true)
                return true
            case "4":
                appState.setRating(4, allowAutoAdvance: true)
                return true
            case "5":
                appState.setRating(5, allowAutoAdvance: true)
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
