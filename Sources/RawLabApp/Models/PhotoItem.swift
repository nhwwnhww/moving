import AppKit
import EditEngine
import Foundation
import RawCore

enum AppModule: String, CaseIterable, Identifiable {
    case library = "Library"
    case develop = "Develop"

    var id: String { rawValue }
}

enum FlagFilter: String, CaseIterable, Identifiable {
    case all = "All"
    case picked = "Picked"
    case unflagged = "Unflagged"
    case rejected = "Rejected"

    var id: String { rawValue }
}

struct EditHistoryEntry: Identifiable, Equatable {
    let id = UUID()
    let label: String
    let settings: EditSettings
    let timestamp: Date
}

@MainActor
final class PhotoItem: ObservableObject, Identifiable {
    let id: URL
    let url: URL

    var filename: String { url.lastPathComponent }

    @Published var thumbnail: CGImage?
    @Published var metadata: PhotoMetadata?
    @Published var source: RawImageSource?
    @Published var loadError: String?

    @Published var settings: EditSettings
    @Published var rating: Int
    @Published var flag: PickFlag

    @Published var history: [EditHistoryEntry]
    @Published var historyIndex: Int

    /// Reused per-photo so EditPipeline's internal decode cache remains intact across edits.
    var pipeline: EditPipeline?

    init(url: URL) {
        let standardized = url.standardizedFileURL
        self.id = standardized
        self.url = standardized
        self.settings = .default
        self.rating = 0
        self.flag = .none
        self.history = [
            EditHistoryEntry(label: "Import", settings: .default, timestamp: Date())
        ]
        self.historyIndex = 0
    }

    var canUndo: Bool { historyIndex > 0 }
    var canRedo: Bool { historyIndex < history.count - 1 }

    var isEdited: Bool { !settings.isDefault }

    var sidecarDocument: SidecarDocument {
        var doc = SidecarDocument()
        doc.settings = settings
        doc.rating = rating
        doc.flag = flag
        return doc
    }

    func applyLoadedSidecar(_ doc: SidecarDocument) {
        self.settings = doc.settings
        self.rating = max(0, min(5, doc.rating))
        self.flag = doc.flag
        self.history = [
            EditHistoryEntry(label: "Opened", settings: doc.settings, timestamp: Date())
        ]
        self.historyIndex = 0
    }

    func recordHistory(label: String, newSettings: EditSettings) {
        if historyIndex < history.count - 1 {
            history.removeSubrange((historyIndex + 1)..<history.count)
        }
        history.append(EditHistoryEntry(label: label, settings: newSettings, timestamp: Date()))
        historyIndex = history.count - 1
    }

    func undo() -> Bool {
        guard canUndo else { return false }
        historyIndex -= 1
        settings = history[historyIndex].settings
        return true
    }

    func redo() -> Bool {
        guard canRedo else { return false }
        historyIndex += 1
        settings = history[historyIndex].settings
        return true
    }

    func jumpToHistory(index: Int) -> Bool {
        guard index >= 0 && index < history.count && index != historyIndex else { return false }
        historyIndex = index
        settings = history[index].settings
        return true
    }
}

extension EditSettings {
    static func describeChange(from old: EditSettings, to new: EditSettings) -> String {
        if new.isDefault && !old.isDefault {
            return "Reset All"
        }
        var changes: [String] = []
        if old.temperature != new.temperature || old.tint != new.tint {
            changes.append("White Balance")
        }
        if old.exposure != new.exposure {
            changes.append(String(format: "Exposure %+.2f", new.exposure))
        }
        if old.contrast != new.contrast {
            changes.append(String(format: "Contrast %+.0f", new.contrast))
        }
        if old.highlights != new.highlights {
            changes.append(String(format: "Highlights %+.0f", new.highlights))
        }
        if old.shadows != new.shadows {
            changes.append(String(format: "Shadows %+.0f", new.shadows))
        }
        if old.whites != new.whites {
            changes.append(String(format: "Whites %+.0f", new.whites))
        }
        if old.blacks != new.blacks {
            changes.append(String(format: "Blacks %+.0f", new.blacks))
        }
        if old.texture != new.texture {
            changes.append(String(format: "Texture %+.0f", new.texture))
        }
        if old.clarity != new.clarity {
            changes.append(String(format: "Clarity %+.0f", new.clarity))
        }
        if old.dehaze != new.dehaze {
            changes.append(String(format: "Dehaze %+.0f", new.dehaze))
        }
        if old.vibrance != new.vibrance {
            changes.append(String(format: "Vibrance %+.0f", new.vibrance))
        }
        if old.saturation != new.saturation {
            changes.append(String(format: "Saturation %+.0f", new.saturation))
        }
        if old.toneCurve != new.toneCurve {
            changes.append("Tone Curve")
        }
        if old.hsl != new.hsl {
            changes.append("HSL")
        }
        if old.sharpening != new.sharpening {
            changes.append(String(format: "Sharpening %.0f", new.sharpening))
        }
        if old.luminanceNoiseReduction != new.luminanceNoiseReduction ||
            old.colorNoiseReduction != new.colorNoiseReduction {
            changes.append("Noise Reduction")
        }
        if old.lensCorrection != new.lensCorrection {
            changes.append("Lens Correction")
        }
        if old.vignetteAmount != new.vignetteAmount {
            changes.append(String(format: "Vignette %+.0f", new.vignetteAmount))
        }
        if old.grainAmount != new.grainAmount {
            changes.append(String(format: "Grain %.0f", new.grainAmount))
        }
        if old.crop != new.crop {
            changes.append("Crop & Rotate")
        }

        if changes.isEmpty {
            return "Edit Settings"
        } else if changes.count == 1 {
            return changes[0]
        } else if changes.count == 2 {
            return changes.joined(separator: ", ")
        } else {
            return "\(changes[0]) +\(changes.count - 1)"
        }
    }
}
