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
final class PhotoItem: ObservableObject, CatalogMediaItem {
    let id: UUID
    @Published var url: URL
    var bookmarkData: Data?
    let importedAt: Date
    private var securityScopedURL: URL?

    var filename: String { url.lastPathComponent }

    @Published var thumbnail: CGImage?
    @Published var metadata: PhotoMetadata?
    @Published var source: RawImageSource?
    @Published var loadError: String?
    @Published var isMissing: Bool = false

    @Published var settings: EditSettings
    @Published var rating: Int
    @Published var flag: PickFlag

    @Published var history: [EditHistoryEntry]
    @Published var historyIndex: Int

    /// Reused per-photo so EditPipeline's internal decode cache remains intact across edits.
    var pipeline: EditPipeline?

    init(
        id: UUID = UUID(),
        url: URL,
        bookmarkData: Data? = nil,
        importedAt: Date = Date()
    ) {
        let standardized = url.standardizedFileURL
        self.id = id
        self.url = standardized
        self.bookmarkData = bookmarkData
        self.importedAt = importedAt
        self.settings = .default
        self.rating = 0
        self.flag = .none
        self.history = [
            EditHistoryEntry(label: "Import", settings: .default, timestamp: Date())
        ]
        self.historyIndex = 0
    }

    init(
        record: CatalogPhotoRecord,
        resolvedURL: URL,
        isMissing: Bool,
        securityScopedURL: URL?
    ) {
        self.id = record.id
        self.url = resolvedURL.standardizedFileURL
        self.bookmarkData = record.bookmarkData
        self.importedAt = record.importedAt
        self.securityScopedURL = securityScopedURL
        self.isMissing = isMissing
        self.metadata = record.metadata?.toPhotoMetadata()
        self.settings = record.settings
        self.rating = max(0, min(5, record.rating))
        self.flag = record.flag
        self.history = [
            EditHistoryEntry(label: "Opened", settings: record.settings, timestamp: Date())
        ]
        self.historyIndex = 0
    }

    deinit {
        securityScopedURL?.stopAccessingSecurityScopedResource()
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

    func updateOriginalLocation(url newURL: URL, bookmarkData newBookmark: Data?, securityScopedURL newScoped: URL?) {
        if let oldScoped = securityScopedURL, oldScoped != newScoped {
            oldScoped.stopAccessingSecurityScopedResource()
        }
        self.url = newURL.standardizedFileURL
        self.bookmarkData = newBookmark
        self.securityScopedURL = newScoped
        self.isMissing = false
        self.source = nil
        self.pipeline = nil
        self.loadError = nil
    }

    func toCatalogRecord() -> CatalogPhotoRecord {
        CatalogPhotoRecord(
            id: id,
            originalPath: url.standardizedFileURL.path,
            bookmarkData: bookmarkData,
            filename: filename,
            importedAt: importedAt,
            metadata: metadata.map { CatalogMetadata(from: $0) },
            rating: rating,
            flag: flag,
            settings: settings
        )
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
        if old.lensProfileID != new.lensProfileID {
            changes.append("Lens Profile")
        }
        if old.removeChromaticAberration != new.removeChromaticAberration {
            changes.append("Chromatic Aberration")
        }
        if old.lensDistortionAmount != new.lensDistortionAmount {
            changes.append(String(format: "Lens Distortion %.0f%%", new.lensDistortionAmount))
        }
        if old.lensVignettingAmount != new.lensVignettingAmount {
            changes.append(String(format: "Lens Vignetting %.0f%%", new.lensVignettingAmount))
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
        if old.masks != new.masks {
            changes.append(describeMaskDelta(from: old.masks, to: new.masks))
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

    private static func describeMaskDelta(from old: [MaskLayer], to new: [MaskLayer]) -> String {
        if new.count > old.count, let added = new.last {
            return "Add Mask: \(added.name)"
        }
        if new.count < old.count {
            return "Delete Mask"
        }
        for (o, n) in zip(old, new) where o != n {
            if o.isInverted != n.isInverted { return "Invert Mask: \(n.name)" }
            if o.isEnabled != n.isEnabled { return n.isEnabled ? "Show Mask: \(n.name)" : "Hide Mask: \(n.name)" }
            if o.name != n.name { return "Rename Mask: \(n.name)" }
            if abs(o.feather - n.feather) > 1e-4 { return String(format: "Mask Feather %.0f", n.feather) }
            if abs(o.opacity - n.opacity) > 1e-4 { return String(format: "Mask Opacity %.0f%%", n.opacity) }
            if n.adjustments.isDefault && !o.adjustments.isDefault { return "Reset Mask: \(n.name)" }
            if o.adjustments.exposure != n.adjustments.exposure {
                return String(format: "Mask %@ (Exposure %+.2f)", n.name, n.adjustments.exposure)
            }
            return "Edit Mask: \(n.name)"
        }
        return "Edit Masks"
    }
}
