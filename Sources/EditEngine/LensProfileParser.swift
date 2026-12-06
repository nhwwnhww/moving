import Foundation

/// Parses Adobe `.lcp` (XMP/RDF XML) and open-source Lensfun XML lens profile files.
public enum LensProfileParser {
    public static func parseFile(at url: URL) -> [LensProfile] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        let ext = url.pathExtension.lowercased()
        if ext == "lcp" {
            return parseAdobeLCP(data: data, fileURL: url)
        }
        if ext == "xml" {
            let lensfun = parseLensfunXML(data: data, fileURL: url)
            if !lensfun.isEmpty {
                return lensfun
            }
            return parseAdobeLCP(data: data, fileURL: url)
        }
        return []
    }

    public static func parseAdobeLCP(data: Data, fileURL: URL? = nil) -> [LensProfile] {
        let delegate = AdobeLCPXMLDelegate(fileURL: fileURL)
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.shouldProcessNamespaces = false
        guard parser.parse() else { return [] }
        return delegate.buildProfiles()
    }

    public static func parseLensfunXML(data: Data, fileURL: URL? = nil) -> [LensProfile] {
        let delegate = LensfunXMLDelegate(fileURL: fileURL)
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.shouldProcessNamespaces = false
        guard parser.parse() else { return [] }
        return delegate.profiles
    }
}

// MARK: - Adobe LCP XML Delegate

private final class AdobeLCPXMLDelegate: NSObject, XMLParserDelegate {
    private struct RawCalibrationEntry {
        var make: String?
        var model: String?
        var lens: String?
        var lensPrettyName: String?
        var cameraRawProfile: Bool = true
        var cropFactor: Double = 1.0
        var calibration = LensCalibrationPoint(focalLength: 50.0)
    }

    private enum SubSection {
        case none
        case perspective
        case vignette
        case chromaticRedGreen
        case chromaticBlueGreen
    }

    private let fileURL: URL?
    private var inCameraProfilesSeq = false
    private var currentEntry: RawCalibrationEntry?
    private var currentSubSection: SubSection = .none
    private var currentText = ""
    private var entries: [RawCalibrationEntry] = []

    init(fileURL: URL?) {
        self.fileURL = fileURL
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        let local = localTagName(elementName)
        currentText = ""

        if local == "CameraProfiles" {
            inCameraProfilesSeq = true
            return
        }

        if inCameraProfilesSeq && local == "li" {
            var entry = RawCalibrationEntry()
            applyAttributes(attributeDict, to: &entry, subSection: .none)
            currentEntry = entry
            currentSubSection = .none
            return
        }

        guard var entry = currentEntry else { return }

        switch local {
        case "PerspectiveModel":
            currentSubSection = .perspective
            applyAttributes(attributeDict, to: &entry, subSection: .perspective)
        case "VignetteModel":
            currentSubSection = .vignette
            applyAttributes(attributeDict, to: &entry, subSection: .vignette)
        case "ChromaticRedGreenModel":
            currentSubSection = .chromaticRedGreen
            applyAttributes(attributeDict, to: &entry, subSection: .chromaticRedGreen)
        case "ChromaticBlueGreenModel":
            currentSubSection = .chromaticBlueGreen
            applyAttributes(attributeDict, to: &entry, subSection: .chromaticBlueGreen)
        default:
            applyAttributes(attributeDict, to: &entry, subSection: currentSubSection)
        }
        currentEntry = entry
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        currentText += string
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        let local = localTagName(elementName)
        let trimmed = currentText.trimmingCharacters(in: .whitespacesAndNewlines)

        if var entry = currentEntry, !trimmed.isEmpty {
            applyKeyValue(local, value: trimmed, to: &entry, subSection: currentSubSection)
            currentEntry = entry
        }
        currentText = ""

        switch local {
        case "PerspectiveModel", "VignetteModel", "ChromaticRedGreenModel", "ChromaticBlueGreenModel":
            currentSubSection = .none
        case "li":
            if let finished = currentEntry {
                entries.append(finished)
                currentEntry = nil
            }
            currentSubSection = .none
        case "CameraProfiles":
            inCameraProfilesSeq = false
        default:
            break
        }
    }

    func buildProfiles() -> [LensProfile] {
        var grouped: [String: [RawCalibrationEntry]] = [:]
        var orderedKeys: [String] = []

        for entry in entries {
            let lens = entry.lens ?? entry.lensPrettyName ?? fileURL?.deletingPathExtension().lastPathComponent ?? ""
            guard !lens.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            let make = entry.make ?? ""
            let model = entry.model ?? ""
            let rawFlag = entry.cameraRawProfile ? "raw" : "rgb"
            let groupKey = "\(make)|\(model)|\(lens)|\(rawFlag)"
            if grouped[groupKey] == nil {
                orderedKeys.append(groupKey)
                grouped[groupKey] = []
            }
            grouped[groupKey]?.append(entry)
        }

        return orderedKeys.compactMap { key -> LensProfile? in
            guard let items = grouped[key], let first = items.first else { return nil }
            let lensName = first.lensPrettyName ?? first.lens ?? fileURL?.deletingPathExtension().lastPathComponent ?? "Unknown Lens"
            let lensModel = first.lens ?? first.lensPrettyName ?? lensName
            let displayName: String = {
                if let make = first.make, !make.isEmpty,
                   !lensName.localizedCaseInsensitiveContains(make) {
                    return "\(make) \(lensName)"
                }
                return lensName
            }()
            let sortedCalibrations = items.map(\.calibration).sorted { a, b in
                if a.focalLength != b.focalLength { return a.focalLength < b.focalLength }
                return (a.fNumber ?? 0) < (b.fNumber ?? 0)
            }
            let id = "lcp:\(fileURL?.lastPathComponent ?? displayName):\(key)"
            return LensProfile(
                id: id,
                source: .adobeLCP,
                displayName: displayName,
                make: first.make,
                cameraModel: first.model,
                lensModel: lensModel,
                cropFactor: first.cropFactor,
                isRawProfile: first.cameraRawProfile,
                filePath: fileURL?.path,
                calibrations: sortedCalibrations
            )
        }
    }

    private func applyAttributes(
        _ attrs: [String: String],
        to entry: inout RawCalibrationEntry,
        subSection: SubSection
    ) {
        for (k, v) in attrs {
            applyKeyValue(localTagName(k), value: v, to: &entry, subSection: subSection)
        }
    }

    private func applyKeyValue(
        _ key: String,
        value: String,
        to entry: inout RawCalibrationEntry,
        subSection: SubSection
    ) {
        switch key {
        case "Make":
            entry.make = value
        case "Model":
            entry.model = value
        case "Lens":
            entry.lens = value
        case "LensPrettyName":
            entry.lensPrettyName = value
        case "CameraRawProfile":
            entry.cameraRawProfile = (value.lowercased() == "true" || value == "1")
        case "SensorFormatFactor":
            if let d = Double(value), d > 0 { entry.cropFactor = d }
        case "FocalLength":
            if let d = Double(value), d > 0 { entry.calibration.focalLength = d }
        case "ApertureValue":
            if let av = Double(value) {
                entry.calibration.fNumber = pow(2.0, av / 2.0)
            }
        case "FocusDistance":
            if let d = Double(value), d > 0 { entry.calibration.focusDistance = d }
        case "FocalLengthX":
            if let d = Double(value), d > 0 { entry.calibration.focalLengthX = d }
        case "FocalLengthY":
            if let d = Double(value), d > 0 { entry.calibration.focalLengthY = d }
        case "ImageXCenter":
            if let d = Double(value) { entry.calibration.imageXCenter = d }
        case "ImageYCenter":
            if let d = Double(value) { entry.calibration.imageYCenter = d }
        case "ScaleFactor":
            if let d = Double(value), d > 0 {
                if subSection == .chromaticRedGreen {
                    entry.calibration.caRedScale = d
                } else if subSection == .chromaticBlueGreen {
                    entry.calibration.caBlueScale = d
                }
            }
        case "RadialDistortParam1":
            if let d = Double(value) {
                switch subSection {
                case .perspective, .none:
                    entry.calibration.k1 = d
                case .chromaticRedGreen:
                    entry.calibration.caRedK1 = d
                case .chromaticBlueGreen:
                    entry.calibration.caBlueK1 = d
                case .vignette:
                    break
                }
            }
        case "RadialDistortParam2":
            if let d = Double(value) {
                switch subSection {
                case .perspective, .none:
                    entry.calibration.k2 = d
                case .chromaticRedGreen:
                    entry.calibration.caRedK2 = d
                case .chromaticBlueGreen:
                    entry.calibration.caBlueK2 = d
                case .vignette:
                    break
                }
            }
        case "RadialDistortParam3":
            if let d = Double(value), subSection == .perspective || subSection == .none {
                entry.calibration.k3 = d
            }
        case "VignetteModelParam1":
            if let d = Double(value) { entry.calibration.v1 = d }
        case "VignetteModelParam2":
            if let d = Double(value) { entry.calibration.v2 = d }
        case "VignetteModelParam3":
            if let d = Double(value) { entry.calibration.v3 = d }
        default:
            break
        }
    }

    private func localTagName(_ name: String) -> String {
        if let colon = name.lastIndex(of: ":") {
            return String(name[name.index(after: colon)...])
        }
        return name
    }
}

// MARK: - Lensfun XML Delegate

private final class LensfunXMLDelegate: NSObject, XMLParserDelegate {
    private let fileURL: URL?
    var profiles: [LensProfile] = []

    private var inLens = false
    private var inCalibration = false
    private var maker: String?
    private var model: String?
    private var cropFactor: Double = 1.0
    private var distortionEntries: [(focal: Double, k1: Double, k2: Double, k3: Double)] = []
    private var vignetteEntries: [(focal: Double, aperture: Double, v1: Double, v2: Double, v3: Double)] = []
    private var tcaEntries: [(focal: Double, vr: Double, vb: Double, br: Double, bb: Double)] = []
    private var currentText = ""

    init(fileURL: URL?) {
        self.fileURL = fileURL
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        currentText = ""
        let lower = elementName.lowercased()

        switch lower {
        case "lens":
            inLens = true
            maker = nil
            model = nil
            cropFactor = 1.0
            distortionEntries = []
            vignetteEntries = []
            tcaEntries = []
        case "calibration" where inLens:
            inCalibration = true
        case "distortion" where inLens && inCalibration:
            guard let focalStr = attributeDict["focal"], let focal = Double(focalStr) else { return }
            let distModel = (attributeDict["model"] ?? "poly3").lowercased()
            if distModel == "ptlens" {
                let a = Double(attributeDict["a"] ?? "0") ?? 0
                let b = Double(attributeDict["b"] ?? "0") ?? 0
                let c = Double(attributeDict["c"] ?? "0") ?? 0
                // Approximate PTLens radial coefficients into Brown-Conrady polynomial
                distortionEntries.append((focal, b + c, a, 0.0))
            } else if distModel == "poly5" {
                let k1 = Double(attributeDict["k1"] ?? "0") ?? 0
                let k2 = Double(attributeDict["k2"] ?? "0") ?? 0
                distortionEntries.append((focal, k1, k2, 0.0))
            } else {
                let k1 = Double(attributeDict["k1"] ?? "0") ?? 0
                distortionEntries.append((focal, k1, 0.0, 0.0))
            }
        case "vignetting" where inLens && inCalibration:
            guard let focalStr = attributeDict["focal"], let focal = Double(focalStr),
                  let apertureStr = attributeDict["aperture"], let aperture = Double(apertureStr) else {
                return
            }
            let v1 = Double(attributeDict["k1"] ?? "0") ?? 0
            let v2 = Double(attributeDict["k2"] ?? "0") ?? 0
            let v3 = Double(attributeDict["k3"] ?? "0") ?? 0
            vignetteEntries.append((focal, aperture, v1, v2, v3))
        case "tca" where inLens && inCalibration:
            guard let focalStr = attributeDict["focal"], let focal = Double(focalStr) else { return }
            let vr = Double(attributeDict["vr"] ?? "1.0") ?? 1.0
            let vb = Double(attributeDict["vb"] ?? "1.0") ?? 1.0
            let br = Double(attributeDict["br"] ?? "0.0") ?? 0.0
            let bb = Double(attributeDict["bb"] ?? "0.0") ?? 0.0
            tcaEntries.append((focal, vr, vb, br, bb))
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        currentText += string
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        let lower = elementName.lowercased()
        let trimmed = currentText.trimmingCharacters(in: .whitespacesAndNewlines)
        currentText = ""

        if inLens && !inCalibration {
            switch lower {
            case "maker":
                if !trimmed.isEmpty { maker = trimmed }
            case "model":
                if !trimmed.isEmpty { model = trimmed }
            case "cropfactor":
                if let cf = Double(trimmed), cf > 0 { cropFactor = cf }
            default:
                break
            }
        }

        if lower == "calibration" {
            inCalibration = false
        } else if lower == "lens" && inLens {
            inLens = false
            finalizeLens()
        }
    }

    private func finalizeLens() {
        guard let lensModel = model, !lensModel.isEmpty else { return }
        var calibrations: [LensCalibrationPoint] = []

        var allFocals = Set(distortionEntries.map(\.focal))
        allFocals.formUnion(vignetteEntries.map(\.focal))
        allFocals.formUnion(tcaEntries.map(\.focal))

        for focal in allFocals.sorted() {
            let dist = distortionEntries.min(by: { abs($0.focal - focal) < abs($1.focal - focal) })
            let tca = tcaEntries.min(by: { abs($0.focal - focal) < abs($1.focal - focal) })
            let matchingVig = vignetteEntries.filter { abs($0.focal - focal) < 0.1 }

            if matchingVig.isEmpty {
                calibrations.append(LensCalibrationPoint(
                    focalLength: focal,
                    focalLengthX: 0.65,
                    focalLengthY: 0.65,
                    k1: dist?.k1 ?? 0,
                    k2: dist?.k2 ?? 0,
                    k3: dist?.k3 ?? 0,
                    caRedScale: tca?.vr ?? 1.0,
                    caRedK1: tca?.br ?? 0.0,
                    caBlueScale: tca?.vb ?? 1.0,
                    caBlueK1: tca?.bb ?? 0.0
                ))
            } else {
                for vig in matchingVig {
                    calibrations.append(LensCalibrationPoint(
                        focalLength: focal,
                        fNumber: vig.aperture,
                        focalLengthX: 0.65,
                        focalLengthY: 0.65,
                        k1: dist?.k1 ?? 0,
                        k2: dist?.k2 ?? 0,
                        k3: dist?.k3 ?? 0,
                        v1: vig.v1,
                        v2: vig.v2,
                        v3: vig.v3,
                        caRedScale: tca?.vr ?? 1.0,
                        caRedK1: tca?.br ?? 0.0,
                        caBlueScale: tca?.vb ?? 1.0,
                        caBlueK1: tca?.bb ?? 0.0
                    ))
                }
            }
        }

        guard !calibrations.isEmpty else { return }
        let displayName: String = {
            if let maker, !lensModel.localizedCaseInsensitiveContains(maker) {
                return "\(maker) \(lensModel)"
            }
            return lensModel
        }()

        profiles.append(LensProfile(
            id: "lensfun:\(fileURL?.lastPathComponent ?? "embedded"):\(displayName)",
            source: .lensfunXML,
            displayName: displayName,
            make: maker,
            cameraModel: nil,
            lensModel: lensModel,
            cropFactor: cropFactor,
            isRawProfile: true,
            filePath: fileURL?.path,
            calibrations: calibrations
        ))
    }
}
