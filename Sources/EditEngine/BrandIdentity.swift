import Foundation

/// User-visible brand strings and data-folder naming rules.
///
/// Internal package/target/executable names, bundle identifier, and `.rawlab.json` sidecar suffix
/// intentionally keep the legacy `RawLab` spelling so existing installs and catalogs stay compatible.
/// Workspace UserDefaults read `"Moving.*"` keys first and fall back seamlessly to `"RawLab.*"` keys.
public enum BrandIdentity {
    public static let displayName = "Moving"
    public static let legacyDisplayName = "RawLab"
    public static let defaultDataFolderName = "Moving Data"
    public static let legacyDataFolderNames: [String] = ["RawLab Data"]
    public static let workspacePathDefaultsKey = "Moving.workspaceDirectoryPath"
    public static let workspaceBookmarkDefaultsKey = "Moving.workspaceDirectoryBookmark"
    public static let legacyWorkspacePathDefaultsKey = "RawLab.workspaceDirectoryPath"
    public static let legacyWorkspaceBookmarkDefaultsKey = "RawLab.workspaceDirectoryBookmark"

    /// Data folder a "create new workspace" flow should target inside `parent`.
    ///
    /// Prefers an existing `Moving Data` catalog, then an existing legacy `RawLab Data` catalog
    /// (so upgrading users reopen their library seamlessly), and otherwise the new default name.
    public static func preferredDataFolder(in parent: URL, fileManager: FileManager = .default) -> URL {
        let current = parent.appendingPathComponent(defaultDataFolderName, isDirectory: true)
        if isRecognizedDataFolder(current, fileManager: fileManager) {
            return current
        }
        for legacyName in legacyDataFolderNames {
            let legacy = parent.appendingPathComponent(legacyName, isDirectory: true)
            if isRecognizedDataFolder(legacy, fileManager: fileManager) {
                return legacy
            }
        }
        return current
    }

    /// A data folder is recognized when it already contains a catalog index.
    public static func isRecognizedDataFolder(_ url: URL, fileManager: FileManager = .default) -> Bool {
        fileManager.fileExists(atPath: CatalogStore.catalogURL(in: url).path)
    }
}
