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

        init(appState: AppState) {
            self.appState = appState
        }

        func install() {
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self else { return event }
                return self.handleKeyDown(event) ? nil : event
            }
        }

        func uninstall() {
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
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

            if (event.keyCode == 51 || event.keyCode == 117),
               (mods.isEmpty || mods == [.command]) {
                appState.requestDeleteSelectedPhotos()
                return true
            }

            if mods == [.command] || mods == [.command, .shift],
               let chars = event.charactersIgnoringModifiers {
                if mods == [.command], chars == "]" {
                    appState.rotateClockwise()
                    return true
                } else if mods == [.command], chars == "[" {
                    appState.rotateCounterClockwise()
                    return true
                } else if appState.activeModule == .develop && !appState.isCropToolActive {
                    if chars == "=" || chars == "+" {
                        appState.zoomIn()
                        return true
                    } else if mods == [.command], chars == "-" {
                        appState.zoomOut()
                        return true
                    } else if mods == [.command], chars == "0" {
                        appState.resetZoom()
                        return true
                    }
                }
            }

            guard mods.isEmpty else { return false }

            // Arrow keys for previous / next photo
            switch event.keyCode {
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
            case "0":
                appState.setRating(0)
                return true
            case "1":
                appState.setRating(1)
                return true
            case "2":
                appState.setRating(2)
                return true
            case "3":
                appState.setRating(3)
                return true
            case "4":
                appState.setRating(4)
                return true
            case "5":
                appState.setRating(5)
                return true
            case "p":
                appState.setFlag(.pick)
                return true
            case "x":
                appState.setFlag(.reject)
                return true
            case "u":
                appState.setFlag(.none)
                return true
            case "z":
                if appState.activeModule == .develop && !appState.isCropToolActive {
                    appState.toggleFitOr100()
                    return true
                }
                return false
            case "\\":
                if appState.activeModule == .develop {
                    appState.showBeforeAfter.toggle()
                    return true
                }
                return false
            default:
                return false
            }
        }
    }
}
