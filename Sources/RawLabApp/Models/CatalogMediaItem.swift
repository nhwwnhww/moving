import CoreGraphics
import EditEngine
import Foundation

/// Shared contract conformed to by both `PhotoItem` and `VideoItem` so filtering, selection,
/// library chrome, and strip presentation share one implementation without copy-pasting.
@MainActor
protocol CatalogMediaItem: AnyObject, Identifiable where ID == UUID {
    var id: UUID { get }
    var url: URL { get }
    var filename: String { get }
    var thumbnail: CGImage? { get }
    var isMissing: Bool { get }
    var loadError: String? { get }
    var rating: Int { get }
    var flag: PickFlag { get }
    var isEdited: Bool { get }
}

/// Shared library filtering, selection, navigation, and bookmark resolution helpers for Photo and Video modes.
enum MediaFilterEngine {
    @MainActor
    static func filter<Item: CatalogMediaItem>(
        _ items: [Item],
        flagFilter: FlagFilter,
        minimumRating: Int
    ) -> [Item] {
        items.filter { item in
            let flagMatch: Bool = switch flagFilter {
            case .all: true
            case .picked: item.flag == .pick
            case .unflagged: item.flag == .none
            case .rejected: item.flag == .reject
            }
            return flagMatch && item.rating >= minimumRating
        }
    }

    @MainActor
    static func applySelection<Item: CatalogMediaItem>(
        item: Item,
        in list: [Item],
        selectedIDs: inout Set<UUID>,
        activeID: inout UUID?,
        commandDown: Bool,
        shiftDown: Bool
    ) {
        if shiftDown,
           let anchorID = activeID,
           let anchorIndex = list.firstIndex(where: { $0.id == anchorID }),
           let targetIndex = list.firstIndex(where: { $0.id == item.id }) {
            let range = min(anchorIndex, targetIndex)...max(anchorIndex, targetIndex)
            selectedIDs.formUnion(list[range].map(\.id))
            activeID = item.id
        } else if commandDown {
            if selectedIDs.contains(item.id) {
                selectedIDs.remove(item.id)
                if activeID == item.id {
                    activeID = selectedIDs.first ?? item.id
                }
            } else {
                selectedIDs.insert(item.id)
                activeID = item.id
            }
        } else {
            selectedIDs = [item.id]
            activeID = item.id
        }
    }

    @MainActor
    static func selectAll<Item: CatalogMediaItem>(
        in list: [Item],
        selectedIDs: inout Set<UUID>,
        activeID: inout UUID?
    ) {
        guard !list.isEmpty else { return }
        let allIDs = Set(list.map(\.id))
        selectedIDs = allIDs
        if let current = activeID, allIDs.contains(current) {
            return
        }
        activeID = list.first?.id
    }

    @MainActor
    static func neighborItem<Item: CatalogMediaItem>(
        offset: Int,
        in filtered: [Item],
        all: [Item],
        activeID: UUID?
    ) -> Item? {
        let list = filtered.isEmpty ? all : filtered
        guard !list.isEmpty else { return nil }
        guard let activeID,
              let idx = list.firstIndex(where: { $0.id == activeID }) else {
            return list.first
        }
        let targetIdx = max(0, min(list.count - 1, idx + offset))
        return targetIdx == idx ? nil : list[targetIdx]
    }

    @MainActor
    static func contextTargets<Item: CatalogMediaItem>(
        for item: Item,
        in all: [Item],
        selectedIDs: Set<UUID>
    ) -> [Item] {
        if selectedIDs.contains(item.id) {
            let selected = all.filter { selectedIDs.contains($0.id) }
            if !selected.isEmpty { return selected }
        }
        return [item]
    }

    @MainActor
    static func nextActiveAfterRemoving<Item: CatalogMediaItem>(
        targetIDs: Set<UUID>,
        filtered: [Item],
        all: [Item],
        activeID: UUID?,
        preferFallbackInAll: Bool
    ) -> UUID? {
        guard let oldID = activeID, targetIDs.contains(oldID) else {
            return activeID
        }
        var nextID: UUID?
        if let oldIdx = filtered.firstIndex(where: { $0.id == oldID }) {
            let after = filtered[(oldIdx + 1)...].first(where: { !targetIDs.contains($0.id) })
            let before = filtered[..<oldIdx].last(where: { !targetIDs.contains($0.id) })
            nextID = after?.id ?? before?.id
        } else {
            nextID = filtered.first(where: { !targetIDs.contains($0.id) })?.id
        }
        if nextID == nil && preferFallbackInAll {
            nextID = all.first(where: { !targetIDs.contains($0.id) })?.id
        }
        return nextID
    }
}

/// Shared security-scoped bookmark resolution for cataloged photo and video records.
enum MediaBookmarkResolver {
    struct ResolvedRecord {
        let url: URL
        let refreshedBookmark: Data?
        let securityScopedURL: URL?
        let isMissing: Bool
    }

    static func resolve(
        originalPath: String,
        bookmarkData: Data?,
        fileManager: FileManager = .default
    ) -> ResolvedRecord {
        var resolvedURL = URL(fileURLWithPath: originalPath).standardizedFileURL
        var scopedURL: URL?
        var refreshedBookmark = bookmarkData

        if let bookmark = bookmarkData,
           let resolved = CatalogStore.resolveBookmark(bookmark) {
            if resolved.isSecurityScoped && resolved.url.startAccessingSecurityScopedResource() {
                scopedURL = resolved.url
            }
            resolvedURL = resolved.url.standardizedFileURL
            if resolved.isStale,
               fileManager.fileExists(atPath: resolvedURL.path),
               let updated = CatalogStore.createBookmark(for: resolvedURL) {
                refreshedBookmark = updated
            }
        }

        let exists = fileManager.fileExists(atPath: resolvedURL.path)
        return ResolvedRecord(
            url: resolvedURL,
            refreshedBookmark: refreshedBookmark,
            securityScopedURL: scopedURL,
            isMissing: !exists
        )
    }
}
