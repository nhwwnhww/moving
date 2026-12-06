import Foundation
import RawCore

/// Manages Adobe `.lcp` / Lensfun XML optical profiles, EXIF fuzzy matching,
/// and zoom/aperture linear interpolation.
public final class LensProfileManager: @unchecked Sendable {
    public static let shared = LensProfileManager()

    public static let disabledProfileID = "__none__"
    public static let builtInRAWProfileID = "__builtin_raw__"

    private let lock = NSLock()
    private var loadedProfiles: [LensProfile]

    private init() {
        self.loadedProfiles = Self.builtInFallbackProfiles()
    }

    public static func profilesDirectory(in baseDirectory: URL) -> URL {
        baseDirectory.appendingPathComponent("LensProfiles", isDirectory: true)
    }

    public var allProfiles: [LensProfile] {
        lock.lock()
        defer { lock.unlock() }
        return loadedProfiles
    }

    public func reload(from baseDirectory: URL?) {
        var userProfiles: [LensProfile] = []
        if let baseDirectory {
            let dir = Self.profilesDirectory(in: baseDirectory)
            userProfiles = Self.scanProfiles(in: dir)
        }

        let builtIns = Self.builtInFallbackProfiles()
        var merged = userProfiles + builtIns

        // Sort: Adobe LCP first, then user Lensfun XML, then built-in fallback
        merged.sort { a, b in
            if a.source != b.source {
                return Self.sourceRank(a.source) < Self.sourceRank(b.source)
            }
            if (a.filePath != nil) != (b.filePath != nil) {
                return a.filePath != nil
            }
            return a.displayName.localizedCaseInsensitiveCompare(b.displayName) == .orderedAscending
        }

        lock.lock()
        self.loadedProfiles = merged
        lock.unlock()
    }

    /// Imports `.lcp` or `.xml` files (or directories containing them) into `<baseDirectory>/LensProfiles/`.
    @discardableResult
    public func importProfiles(from urls: [URL], into baseDirectory: URL) throws -> Int {
        let destDir = Self.profilesDirectory(in: baseDirectory)
        let fm = FileManager.default
        try fm.createDirectory(at: destDir, withIntermediateDirectories: true)

        var filesToCopy: [URL] = []
        for url in urls {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { continue }
            if isDir.boolValue {
                if let enumerator = fm.enumerator(
                    at: url,
                    includingPropertiesForKeys: [.isRegularFileKey],
                    options: [.skipsHiddenFiles]
                ) {
                    for case let child as URL in enumerator {
                        let ext = child.pathExtension.lowercased()
                        if ext == "lcp" || ext == "xml" {
                            filesToCopy.append(child)
                        }
                    }
                }
            } else {
                let ext = url.pathExtension.lowercased()
                if ext == "lcp" || ext == "xml" {
                    filesToCopy.append(url)
                }
            }
        }

        var importedCount = 0
        for fileURL in filesToCopy {
            let parsed = LensProfileParser.parseFile(at: fileURL)
            guard !parsed.isEmpty else { continue }
            let target = destDir.appendingPathComponent(fileURL.lastPathComponent, isDirectory: false)
            if fm.fileExists(atPath: target.path) {
                try? fm.removeItem(at: target)
            }
            try fm.copyItem(at: fileURL, to: target)
            importedCount += 1
        }

        reload(from: baseDirectory)
        return importedCount
    }

    /// Resolves the active optical profile and interpolated parameters for a photo.
    public func resolveMatch(
        for metadata: PhotoMetadata?,
        preferredProfileID: String?,
        supportsBuiltInRAW: Bool,
        usingCustomProfiles overrideProfiles: [LensProfile]? = nil
    ) -> ResolvedLensProfileMatch? {
        if preferredProfileID == Self.disabledProfileID {
            return nil
        }

        if preferredProfileID == Self.builtInRAWProfileID {
            guard supportsBuiltInRAW else { return nil }
            let builtIn = LensProfile(
                id: Self.builtInRAWProfileID,
                source: .builtInRAW,
                displayName: "Built-in RAW Profile",
                make: metadata?.cameraMake,
                cameraModel: metadata?.cameraModel,
                lensModel: metadata?.lensModel ?? "Built-in RAW Profile",
                calibrations: []
            )
            return ResolvedLensProfileMatch(
                profile: builtIn,
                parameters: .identity,
                isAutoMatched: false
            )
        }

        let candidates = overrideProfiles ?? allProfiles

        if let preferredProfileID,
           let exact = candidates.first(where: { $0.id == preferredProfileID }) {
            let params = Self.interpolate(
                profile: exact,
                focalLength: metadata?.focalLength,
                fNumber: metadata?.fNumber
            )
            return ResolvedLensProfileMatch(profile: exact, parameters: params, isAutoMatched: false)
        }

        if let best = Self.bestAutoMatch(for: metadata, among: candidates) {
            let params = Self.interpolate(
                profile: best,
                focalLength: metadata?.focalLength,
                fNumber: metadata?.fNumber
            )
            return ResolvedLensProfileMatch(profile: best, parameters: params, isAutoMatched: true)
        }

        if supportsBuiltInRAW {
            let builtIn = LensProfile(
                id: Self.builtInRAWProfileID,
                source: .builtInRAW,
                displayName: "Built-in RAW Profile",
                make: metadata?.cameraMake,
                cameraModel: metadata?.cameraModel,
                lensModel: metadata?.lensModel ?? "Built-in RAW Profile",
                calibrations: []
            )
            return ResolvedLensProfileMatch(
                profile: builtIn,
                parameters: .identity,
                isAutoMatched: true
            )
        }

        return nil
    }

    // MARK: - Fuzzy EXIF Matching

    private static func bestAutoMatch(for metadata: PhotoMetadata?, among profiles: [LensProfile]) -> LensProfile? {
        guard let rawLens = metadata?.lensModel,
              !rawLens.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }

        let normShotLens = normalizeToken(rawLens)
        let shotWords = Set(tokenize(rawLens))
        let normShotMake = normalizeToken(metadata?.cameraMake ?? "")
        let normShotCamera = normalizeToken(metadata?.cameraModel ?? "")

        var bestScore = 0
        var bestProfile: LensProfile?

        for profile in profiles {
            let normProfLens = normalizeToken(profile.lensModel)
            let normProfDisplay = normalizeToken(profile.displayName)
            var score = 0

            if normShotLens == normProfLens || normShotLens == normProfDisplay {
                score += 1000
            } else if !normShotLens.isEmpty && (normProfLens.contains(normShotLens) || normShotLens.contains(normProfLens)) {
                score += 750
            } else {
                let profWords = Set(tokenize(profile.lensModel))
                let overlap = shotWords.intersection(profWords).count
                guard overlap >= 2 else { continue }
                score += overlap * 180
            }

            if profile.source == .adobeLCP {
                score += 200
            } else if profile.source == .lensfunXML && profile.filePath != nil {
                score += 80
            }

            if let profMake = profile.make, !normShotMake.isEmpty,
               normalizeToken(profMake) == normShotMake {
                score += 40
            }
            if let profCam = profile.cameraModel, !normShotCamera.isEmpty,
               normalizeToken(profCam).contains(normShotCamera) || normShotCamera.contains(normalizeToken(profCam)) {
                score += 60
            }

            if score > bestScore {
                bestScore = score
                bestProfile = profile
            }
        }

        return bestScore >= 400 ? bestProfile : nil
    }

    // MARK: - Focal Length & Aperture Linear Interpolation

    public static func interpolate(
        profile: LensProfile,
        focalLength: Double?,
        fNumber: Double?
    ) -> ResolvedLensParameters {
        guard !profile.calibrations.isEmpty else { return .identity }
        let sorted = profile.calibrations.sorted { $0.focalLength < $1.focalLength }

        let targetFocal = focalLength ?? sorted[sorted.count / 2].focalLength
        let uniqueFocals = Array(Set(sorted.map { $0.focalLength })).sorted()
        guard let firstF = uniqueFocals.first else { return .identity }

        let lowerFocal: Double
        let upperFocal: Double
        let focalT: Double

        if targetFocal <= firstF {
            lowerFocal = firstF
            upperFocal = firstF
            focalT = 0
        } else if let lastF = uniqueFocals.last, targetFocal >= lastF {
            lowerFocal = lastF
            upperFocal = lastF
            focalT = 0
        } else {
            var lo = firstF
            var hi = firstF
            for idx in 0..<(uniqueFocals.count - 1) {
                if uniqueFocals[idx] <= targetFocal && targetFocal <= uniqueFocals[idx + 1] {
                    lo = uniqueFocals[idx]
                    hi = uniqueFocals[idx + 1]
                    break
                }
            }
            lowerFocal = lo
            upperFocal = hi
            focalT = (hi > lo) ? (targetFocal - lo) / (hi - lo) : 0
        }

        let pLow = resolveAtFocal(sorted.filter { abs($0.focalLength - lowerFocal) < 1e-4 }, fNumber: fNumber)
        if abs(upperFocal - lowerFocal) < 1e-4 || focalT <= 1e-6 {
            return pLow
        }
        let pHigh = resolveAtFocal(sorted.filter { abs($0.focalLength - upperFocal) < 1e-4 }, fNumber: fNumber)
        return lerpParameters(pLow, pHigh, t: focalT)
    }

    private static func resolveAtFocal(_ entries: [LensCalibrationPoint], fNumber: Double?) -> ResolvedLensParameters {
        guard let first = entries.first else { return .identity }
        if entries.count == 1 || fNumber == nil {
            return toResolved(first)
        }
        let targetF = fNumber ?? 4.0
        let withAperture = entries.filter { $0.fNumber != nil }.sorted { ($0.fNumber ?? 0) < ($1.fNumber ?? 0) }
        guard !withAperture.isEmpty else { return toResolved(first) }
        guard let minA = withAperture.first, let maxA = withAperture.last else { return toResolved(first) }

        if targetF <= (minA.fNumber ?? targetF) {
            return toResolved(minA)
        }
        if targetF >= (maxA.fNumber ?? targetF) {
            return toResolved(maxA)
        }
        for i in 0..<(withAperture.count - 1) {
            let a = withAperture[i]
            let b = withAperture[i + 1]
            let fa = a.fNumber ?? targetF
            let fb = b.fNumber ?? targetF
            if fa <= targetF && targetF <= fb {
                let t = (fb > fa) ? (targetF - fa) / (fb - fa) : 0
                return lerpParameters(toResolved(a), toResolved(b), t: t)
            }
        }
        return toResolved(minA)
    }

    private static func toResolved(_ c: LensCalibrationPoint) -> ResolvedLensParameters {
        ResolvedLensParameters(
            focalLengthX: c.focalLengthX,
            focalLengthY: c.focalLengthY,
            imageXCenter: c.imageXCenter,
            imageYCenter: c.imageYCenter,
            k1: c.k1,
            k2: c.k2,
            k3: c.k3,
            v1: c.v1,
            v2: c.v2,
            v3: c.v3,
            caRedScale: c.caRedScale,
            caRedK1: c.caRedK1,
            caRedK2: c.caRedK2,
            caBlueScale: c.caBlueScale,
            caBlueK1: c.caBlueK1,
            caBlueK2: c.caBlueK2
        )
    }

    private static func lerpParameters(
        _ a: ResolvedLensParameters,
        _ b: ResolvedLensParameters,
        t: Double
    ) -> ResolvedLensParameters {
        func lerp(_ x: Double, _ y: Double) -> Double { x + (y - x) * t }
        return ResolvedLensParameters(
            focalLengthX: lerp(a.focalLengthX, b.focalLengthX),
            focalLengthY: lerp(a.focalLengthY, b.focalLengthY),
            imageXCenter: lerp(a.imageXCenter, b.imageXCenter),
            imageYCenter: lerp(a.imageYCenter, b.imageYCenter),
            k1: lerp(a.k1, b.k1),
            k2: lerp(a.k2, b.k2),
            k3: lerp(a.k3, b.k3),
            v1: lerp(a.v1, b.v1),
            v2: lerp(a.v2, b.v2),
            v3: lerp(a.v3, b.v3),
            caRedScale: lerp(a.caRedScale, b.caRedScale),
            caRedK1: lerp(a.caRedK1, b.caRedK1),
            caRedK2: lerp(a.caRedK2, b.caRedK2),
            caBlueScale: lerp(a.caBlueScale, b.caBlueScale),
            caBlueK1: lerp(a.caBlueK1, b.caBlueK1),
            caBlueK2: lerp(a.caBlueK2, b.caBlueK2)
        )
    }

    // MARK: - Helpers & Built-in Fallback Library

    private static func sourceRank(_ s: LensProfileSource) -> Int {
        switch s {
        case .adobeLCP: return 0
        case .lensfunXML: return 1
        case .builtInRAW: return 2
        }
    }

    private static func scanProfiles(in dir: URL) -> [LensProfile] {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: dir.path, isDirectory: &isDir), isDir.boolValue,
              let enumerator = fm.enumerator(
                at: dir,
                includingPropertiesForKeys: [.isRegularFileKey],
                options: [.skipsHiddenFiles]
              ) else {
            return []
        }

        var found: [LensProfile] = []
        for case let fileURL as URL in enumerator {
            let ext = fileURL.pathExtension.lowercased()
            if ext == "lcp" || ext == "xml" {
                found.append(contentsOf: LensProfileParser.parseFile(at: fileURL))
            }
        }
        return found
    }

    private static func normalizeToken(_ input: String) -> String {
        String(input.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })
    }

    private static func tokenize(_ input: String) -> [String] {
        input.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { $0.count >= 2 }
    }

    private static func builtInFallbackProfiles() -> [LensProfile] {
        [
            LensProfile(
                id: "builtin:canon-ef-24-70-f2.8l-ii",
                source: .lensfunXML,
                displayName: "Canon EF 24-70mm f/2.8L II USM",
                make: "Canon",
                cameraModel: nil,
                lensModel: "EF24-70mm f/2.8L II USM",
                cropFactor: 1.0,
                calibrations: [
                    LensCalibrationPoint(
                        focalLength: 24.0, fNumber: 2.8, focalLengthX: 0.67, focalLengthY: 0.67,
                        k1: -0.026, k2: 0.011, k3: -0.002,
                        v1: -0.42, v2: 0.14, v3: -0.02,
                        caRedScale: 1.00028, caBlueScale: 0.99972
                    ),
                    LensCalibrationPoint(
                        focalLength: 24.0, fNumber: 5.6, focalLengthX: 0.67, focalLengthY: 0.67,
                        k1: -0.026, k2: 0.011, k3: -0.002,
                        v1: -0.22, v2: 0.06, v3: 0.0,
                        caRedScale: 1.00028, caBlueScale: 0.99972
                    ),
                    LensCalibrationPoint(
                        focalLength: 35.0, fNumber: 2.8, focalLengthX: 0.97, focalLengthY: 0.97,
                        k1: -0.009, k2: 0.004, k3: 0.0,
                        v1: -0.34, v2: 0.10, v3: 0.0,
                        caRedScale: 1.00018, caBlueScale: 0.99985
                    ),
                    LensCalibrationPoint(
                        focalLength: 50.0, fNumber: 2.8, focalLengthX: 1.39, focalLengthY: 1.39,
                        k1: 0.008, k2: -0.002, k3: 0.0,
                        v1: -0.32, v2: 0.09, v3: 0.0,
                        caRedScale: 1.00010, caBlueScale: 0.99990
                    ),
                    LensCalibrationPoint(
                        focalLength: 70.0, fNumber: 2.8, focalLengthX: 1.94, focalLengthY: 1.94,
                        k1: 0.014, k2: -0.003, k3: 0.0,
                        v1: -0.36, v2: 0.11, v3: -0.01,
                        caRedScale: 1.00016, caBlueScale: 0.99984
                    ),
                    LensCalibrationPoint(
                        focalLength: 70.0, fNumber: 5.6, focalLengthX: 1.94, focalLengthY: 1.94,
                        k1: 0.014, k2: -0.003, k3: 0.0,
                        v1: -0.20, v2: 0.05, v3: 0.0,
                        caRedScale: 1.00016, caBlueScale: 0.99984
                    )
                ]
            ),
            LensProfile(
                id: "builtin:canon-rf-24-70-f2.8l-is",
                source: .lensfunXML,
                displayName: "Canon RF 24-70mm F2.8 L IS USM",
                make: "Canon",
                lensModel: "RF24-70mm F2.8 L IS USM",
                cropFactor: 1.0,
                calibrations: [
                    LensCalibrationPoint(
                        focalLength: 24.0, fNumber: 2.8, focalLengthX: 0.67, focalLengthY: 0.67,
                        k1: -0.042, k2: 0.015, v1: -0.48, v2: 0.16,
                        caRedScale: 1.00030, caBlueScale: 0.99970
                    ),
                    LensCalibrationPoint(
                        focalLength: 50.0, fNumber: 2.8, focalLengthX: 1.39, focalLengthY: 1.39,
                        k1: 0.006, k2: 0.0, v1: -0.32, v2: 0.08,
                        caRedScale: 1.00012, caBlueScale: 0.99988
                    ),
                    LensCalibrationPoint(
                        focalLength: 70.0, fNumber: 2.8, focalLengthX: 1.94, focalLengthY: 1.94,
                        k1: 0.015, k2: -0.004, v1: -0.36, v2: 0.10,
                        caRedScale: 1.00016, caBlueScale: 0.99984
                    )
                ]
            ),
            LensProfile(
                id: "builtin:canon-rf-24-105-f4l-is",
                source: .lensfunXML,
                displayName: "Canon RF 24-105mm F4 L IS USM",
                make: "Canon",
                lensModel: "RF24-105mm F4 L IS USM",
                cropFactor: 1.0,
                calibrations: [
                    LensCalibrationPoint(
                        focalLength: 24.0, fNumber: 4.0, focalLengthX: 0.67, focalLengthY: 0.67,
                        k1: -0.048, k2: 0.016, v1: -0.45, v2: 0.14,
                        caRedScale: 1.00032, caBlueScale: 0.99968
                    ),
                    LensCalibrationPoint(
                        focalLength: 50.0, fNumber: 4.0, focalLengthX: 1.39, focalLengthY: 1.39,
                        k1: 0.008, k2: 0.0, v1: -0.28, v2: 0.07,
                        caRedScale: 1.00012, caBlueScale: 0.99988
                    ),
                    LensCalibrationPoint(
                        focalLength: 105.0, fNumber: 4.0, focalLengthX: 2.91, focalLengthY: 2.91,
                        k1: 0.018, k2: -0.005, v1: -0.34, v2: 0.09,
                        caRedScale: 1.00018, caBlueScale: 0.99982
                    )
                ]
            ),
            LensProfile(
                id: "builtin:canon-rf-50-f1.8-stm",
                source: .lensfunXML,
                displayName: "Canon RF 50mm F1.8 STM",
                make: "Canon",
                lensModel: "RF50mm F1.8 STM",
                cropFactor: 1.0,
                calibrations: [
                    LensCalibrationPoint(
                        focalLength: 50.0, fNumber: 1.8, focalLengthX: 1.39, focalLengthY: 1.39,
                        k1: -0.012, k2: 0.004, v1: -0.52, v2: 0.18,
                        caRedScale: 1.00015, caBlueScale: 0.99986
                    ),
                    LensCalibrationPoint(
                        focalLength: 50.0, fNumber: 4.0, focalLengthX: 1.39, focalLengthY: 1.39,
                        k1: -0.012, k2: 0.004, v1: -0.24, v2: 0.06,
                        caRedScale: 1.00015, caBlueScale: 0.99986
                    )
                ]
            ),
            LensProfile(
                id: "builtin:sony-fe-24-70-f2.8-gm",
                source: .lensfunXML,
                displayName: "Sony FE 24-70mm F2.8 GM",
                make: "Sony",
                lensModel: "FE 24-70mm F2.8 GM",
                cropFactor: 1.0,
                calibrations: [
                    LensCalibrationPoint(
                        focalLength: 24.0, fNumber: 2.8, focalLengthX: 0.67, focalLengthY: 0.67,
                        k1: -0.024, k2: 0.009, v1: -0.44, v2: 0.14,
                        caRedScale: 1.00024, caBlueScale: 0.99976
                    ),
                    LensCalibrationPoint(
                        focalLength: 70.0, fNumber: 2.8, focalLengthX: 1.94, focalLengthY: 1.94,
                        k1: 0.016, k2: -0.003, v1: -0.35, v2: 0.10,
                        caRedScale: 1.00015, caBlueScale: 0.99985
                    )
                ]
            ),
            LensProfile(
                id: "builtin:nikon-z-24-70-f2.8s",
                source: .lensfunXML,
                displayName: "Nikon NIKKOR Z 24-70mm f/2.8 S",
                make: "Nikon",
                lensModel: "NIKKOR Z 24-70mm f/2.8 S",
                cropFactor: 1.0,
                calibrations: [
                    LensCalibrationPoint(
                        focalLength: 24.0, fNumber: 2.8, focalLengthX: 0.67, focalLengthY: 0.67,
                        k1: -0.018, k2: 0.007, v1: -0.40, v2: 0.12,
                        caRedScale: 1.00020, caBlueScale: 0.99980
                    ),
                    LensCalibrationPoint(
                        focalLength: 70.0, fNumber: 2.8, focalLengthX: 1.94, focalLengthY: 1.94,
                        k1: 0.012, k2: -0.002, v1: -0.32, v2: 0.09,
                        caRedScale: 1.00012, caBlueScale: 0.99988
                    )
                ]
            )
        ]
    }
}
