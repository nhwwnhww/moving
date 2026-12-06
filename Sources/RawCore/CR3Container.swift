import Foundation

public enum CR3Container {
    private struct BoxHeader {
        let type: String
        let boxStart: Int
        let payloadStart: Int
        let boxEnd: Int
    }

    private struct SampleEntryInfo {
        let format: String
        let hasJPEGSubbox: Bool
    }

    private struct ChunkRun {
        let firstChunk: Int      // 1-based in ISO-BMFF
        let samplesPerChunk: Int
        let sampleDescriptionIndex: Int
    }

    public static func extractLargestJPEG(from url: URL) throws -> Data {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw RawDecodeError.fileNotFound
        }

        let data: Data
        do {
            data = try Data(contentsOf: url, options: .mappedIfSafe)
        } catch {
            throw RawDecodeError.decodeFailed("Unable to read CR3 file: \(error.localizedDescription)")
        }

        return try extractLargestJPEG(from: data)
    }

    static func extractLargestJPEG(from data: Data) throws -> Data {
        guard data.count >= 12 else {
            throw RawDecodeError.unsupportedFormat("File too small to be a CR3 container")
        }

        var candidates: [Data] = []
        var sawFtyp = false
        var isCR3Brand = false

        var offset = 0
        while offset < data.count {
            guard let box = readBox(in: data, at: offset, limit: data.count) else {
                break
            }

            if box.type == "ftyp" {
                sawFtyp = true
                isCR3Brand = checkCR3Brand(in: data, start: box.payloadStart, end: box.boxEnd)
            } else if box.type == "moov" {
                walkMoov(in: data, start: box.payloadStart, end: box.boxEnd, candidates: &candidates)
            } else if box.type == "uuid" {
                walkUUID(in: data, start: box.payloadStart, end: box.boxEnd, candidates: &candidates)
            }

            if box.boxEnd <= offset { break }
            offset = box.boxEnd
        }

        if sawFtyp && !isCR3Brand {
            throw RawDecodeError.unsupportedFormat("Not a Canon CR3 container")
        }
        if !sawFtyp && candidates.isEmpty {
            throw RawDecodeError.unsupportedFormat("Missing ISO-BMFF ftyp box")
        }

        guard let largest = candidates.max(by: { $0.count < $1.count }) else {
            throw RawDecodeError.decodeFailed("No embedded JPEG payload found in CR3 container")
        }
        return largest
    }

    /// Reads TIFF IFD0 tag 0x0112 (Orientation, 1...8) from the CMT1 box inside a CR3 container,
    /// falling back to `moov > trak > tkhd` 3x3 rotation matrix if CMT1 is missing or reports 1.
    public static func orientation(from url: URL) -> Int? {
        guard FileManager.default.fileExists(atPath: url.path),
              let data = try? Data(contentsOf: url, options: .mappedIfSafe) else {
            return nil
        }
        return orientation(from: data)
    }

    static func orientation(from data: Data) -> Int? {
        guard data.count >= 12 else { return nil }
        var cmt1Orientation: Int?
        var tkhdOrientation: Int?

        var offset = 0
        while offset < data.count {
            guard let box = readBox(in: data, at: offset, limit: data.count) else { break }
            if box.type == "moov" {
                let found = scanMoovForOrientation(in: data, start: box.payloadStart, end: box.boxEnd)
                if cmt1Orientation == nil {
                    cmt1Orientation = found.cmt1
                } else if let c = found.cmt1, c != 1, cmt1Orientation == 1 {
                    cmt1Orientation = c
                }
                if tkhdOrientation == nil {
                    tkhdOrientation = found.tkhd
                }
            } else if box.type == "uuid" {
                if let c = findCMT1Orientation(in: data, start: box.payloadStart + 16, end: box.boxEnd) {
                    if cmt1Orientation == nil || (c != 1 && cmt1Orientation == 1) {
                        cmt1Orientation = c
                    }
                }
            } else if box.type == "CMT1" {
                if let c = parseTIFFOrientation(in: data, start: box.payloadStart, end: box.boxEnd) {
                    if cmt1Orientation == nil || (c != 1 && cmt1Orientation == 1) {
                        cmt1Orientation = c
                    }
                }
            }
            if box.boxEnd <= offset { break }
            offset = box.boxEnd
        }

        if let c = cmt1Orientation, c != 1 {
            return c
        }
        if let t = tkhdOrientation, t != 1 {
            return t
        }
        return cmt1Orientation
    }

    private static func scanMoovForOrientation(
        in data: Data,
        start: Int,
        end: Int
    ) -> (cmt1: Int?, tkhd: Int?) {
        var cmt1: Int?
        var tkhd: Int?

        var offset = start
        while offset < end {
            guard let box = readBox(in: data, at: offset, limit: end) else { break }
            switch box.type {
            case "CMT1":
                if let c = parseTIFFOrientation(in: data, start: box.payloadStart, end: box.boxEnd) {
                    if cmt1 == nil || (c != 1 && cmt1 == 1) { cmt1 = c }
                }
            case "uuid":
                if let c = findCMT1Orientation(in: data, start: box.payloadStart + 16, end: box.boxEnd) {
                    if cmt1 == nil || (c != 1 && cmt1 == 1) { cmt1 = c }
                }
            case "udta":
                let nested = scanMoovForOrientation(in: data, start: box.payloadStart, end: box.boxEnd)
                if let c = nested.cmt1, (cmt1 == nil || (c != 1 && cmt1 == 1)) { cmt1 = c }
                if tkhd == nil { tkhd = nested.tkhd }
            case "meta":
                // ISO-BMFF `meta` can be a FullBox (4-byte version/flags) or plain container
                let childStart: Int
                if box.payloadStart + 12 <= box.boxEnd,
                   readBox(in: data, at: box.payloadStart + 4, limit: box.boxEnd) != nil {
                    childStart = box.payloadStart + 4
                } else {
                    childStart = box.payloadStart
                }
                let nested = scanMoovForOrientation(in: data, start: childStart, end: box.boxEnd)
                if let c = nested.cmt1, (cmt1 == nil || (c != 1 && cmt1 == 1)) { cmt1 = c }
                if tkhd == nil { tkhd = nested.tkhd }
            case "trak":
                let nested = scanMoovForOrientation(in: data, start: box.payloadStart, end: box.boxEnd)
                if let c = nested.cmt1, (cmt1 == nil || (c != 1 && cmt1 == 1)) { cmt1 = c }
                if tkhd == nil { tkhd = nested.tkhd }
            case "tkhd":
                if tkhd == nil {
                    tkhd = parseTkhdOrientation(in: data, start: box.payloadStart, end: box.boxEnd)
                }
            case "moov", "mdia", "minf", "stbl":
                let nested = scanMoovForOrientation(in: data, start: box.payloadStart, end: box.boxEnd)
                if let c = nested.cmt1, (cmt1 == nil || (c != 1 && cmt1 == 1)) { cmt1 = c }
                if tkhd == nil { tkhd = nested.tkhd }
            default:
                break
            }
            if box.boxEnd <= offset { break }
            offset = box.boxEnd
        }

        return (cmt1, tkhd)
    }

    private static func findCMT1Orientation(in data: Data, start: Int, end: Int) -> Int? {
        guard start < end else { return nil }
        var fallback: Int?
        var offset = start
        while offset < end {
            guard let box = readBox(in: data, at: offset, limit: end) else { break }
            switch box.type {
            case "CMT1":
                if let value = parseTIFFOrientation(in: data, start: box.payloadStart, end: box.boxEnd) {
                    if value != 1 { return value }
                    fallback = value
                }
            case "uuid":
                if let value = findCMT1Orientation(in: data, start: box.payloadStart + 16, end: box.boxEnd) {
                    if value != 1 { return value }
                    fallback = value
                }
            case "udta", "moov":
                if let value = findCMT1Orientation(in: data, start: box.payloadStart, end: box.boxEnd) {
                    if value != 1 { return value }
                    fallback = value
                }
            case "meta":
                let childStart = (box.payloadStart + 12 <= box.boxEnd &&
                    readBox(in: data, at: box.payloadStart + 4, limit: box.boxEnd) != nil)
                    ? box.payloadStart + 4 : box.payloadStart
                if let value = findCMT1Orientation(in: data, start: childStart, end: box.boxEnd) {
                    if value != 1 { return value }
                    fallback = value
                }
            default:
                break
            }
            if box.boxEnd <= offset { break }
            offset = box.boxEnd
        }
        return fallback
    }

    private static func parseTkhdOrientation(in data: Data, start: Int, end: Int) -> Int? {
        guard start + 4 <= end else { return nil }
        let version = data[start]
        let matrixOffset: Int
        if version == 0 {
            matrixOffset = start + 40
        } else if version == 1 {
            matrixOffset = start + 52
        } else {
            return nil
        }
        guard matrixOffset + 36 <= end else { return nil }

        let a = Int32(bitPattern: readUInt32BE(data, at: matrixOffset))
        let b = Int32(bitPattern: readUInt32BE(data, at: matrixOffset + 4))
        let c = Int32(bitPattern: readUInt32BE(data, at: matrixOffset + 12))
        let d = Int32(bitPattern: readUInt32BE(data, at: matrixOffset + 16))

        let one: Int32 = 0x0001_0000
        let negOne: Int32 = -0x0001_0000

        if a == 0 && b == one && c == negOne && d == 0 {
            return 6 // 90° CW
        }
        if a == 0 && b == negOne && c == one && d == 0 {
            return 8 // 90° CCW
        }
        if a == negOne && b == 0 && c == 0 && d == negOne {
            return 3 // 180°
        }
        return nil
    }

    private static func parseTIFFOrientation(in data: Data, start: Int, end: Int) -> Int? {
        guard start + 8 <= end else { return nil }
        let b0 = data[start]
        let b1 = data[start + 1]
        let littleEndian: Bool
        if b0 == 0x49 && b1 == 0x49 {        // "II"
            littleEndian = true
        } else if b0 == 0x4D && b1 == 0x4D { // "MM"
            littleEndian = false
        } else {
            return nil
        }

        let magic = readUInt16(data, at: start + 2, littleEndian: littleEndian)
        guard magic == 0x002A else { return nil }

        let ifdOffset = Int(readUInt32(data, at: start + 4, littleEndian: littleEndian))
        let ifdStart = start + ifdOffset
        guard ifdOffset >= 8, ifdStart + 2 <= end else { return nil }

        let entryCount = Int(readUInt16(data, at: ifdStart, littleEndian: littleEndian))
        let entriesStart = ifdStart + 2
        let maxEntries = min(entryCount, (end - entriesStart) / 12)
        guard maxEntries > 0 else { return nil }

        for i in 0..<maxEntries {
            let entry = entriesStart + i * 12
            let tag = readUInt16(data, at: entry, littleEndian: littleEndian)
            guard tag == 0x0112 else { continue }

            let type = readUInt16(data, at: entry + 2, littleEndian: littleEndian)
            let count = readUInt32(data, at: entry + 4, littleEndian: littleEndian)
            guard count >= 1 else { continue }

            let rawValue: Int
            switch type {
            case 3: // SHORT (2 bytes, left-aligned in 4-byte value field)
                rawValue = Int(readUInt16(data, at: entry + 8, littleEndian: littleEndian))
            case 4: // LONG (4 bytes)
                rawValue = Int(readUInt32(data, at: entry + 8, littleEndian: littleEndian))
            case 1: // BYTE
                rawValue = Int(data[entry + 8])
            default:
                continue
            }
            if (1...8).contains(rawValue) {
                return rawValue
            }
        }
        return nil
    }

    private static func readUInt16(_ data: Data, at offset: Int, littleEndian: Bool) -> UInt16 {
        if littleEndian {
            return UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
        }
        return (UInt16(data[offset]) << 8) | UInt16(data[offset + 1])
    }

    private static func readUInt32(_ data: Data, at offset: Int, littleEndian: Bool) -> UInt32 {
        if littleEndian {
            return UInt32(data[offset])
                | (UInt32(data[offset + 1]) << 8)
                | (UInt32(data[offset + 2]) << 16)
                | (UInt32(data[offset + 3]) << 24)
        }
        return readUInt32BE(data, at: offset)
    }

    // MARK: - Box Walking

    private static func walkMoov(in data: Data, start: Int, end: Int, candidates: inout [Data]) {
        var offset = start
        while offset < end {
            guard let box = readBox(in: data, at: offset, limit: end) else { break }
            switch box.type {
            case "trak":
                walkTrak(in: data, start: box.payloadStart, end: box.boxEnd, candidates: &candidates)
            case "uuid":
                walkUUID(in: data, start: box.payloadStart, end: box.boxEnd, candidates: &candidates)
            case "udta":
                walkMoov(in: data, start: box.payloadStart, end: box.boxEnd, candidates: &candidates)
            default:
                break
            }
            if box.boxEnd <= offset { break }
            offset = box.boxEnd
        }
    }

    private static func walkTrak(in data: Data, start: Int, end: Int, candidates: inout [Data]) {
        var offset = start
        while offset < end {
            guard let box = readBox(in: data, at: offset, limit: end) else { break }
            if box.type == "mdia" {
                walkMdia(in: data, start: box.payloadStart, end: box.boxEnd, candidates: &candidates)
            }
            if box.boxEnd <= offset { break }
            offset = box.boxEnd
        }
    }

    private static func walkMdia(in data: Data, start: Int, end: Int, candidates: inout [Data]) {
        var offset = start
        while offset < end {
            guard let box = readBox(in: data, at: offset, limit: end) else { break }
            if box.type == "minf" {
                walkMinf(in: data, start: box.payloadStart, end: box.boxEnd, candidates: &candidates)
            }
            if box.boxEnd <= offset { break }
            offset = box.boxEnd
        }
    }

    private static func walkMinf(in data: Data, start: Int, end: Int, candidates: inout [Data]) {
        var offset = start
        while offset < end {
            guard let box = readBox(in: data, at: offset, limit: end) else { break }
            if box.type == "stbl" {
                parseStbl(in: data, start: box.payloadStart, end: box.boxEnd, candidates: &candidates)
            }
            if box.boxEnd <= offset { break }
            offset = box.boxEnd
        }
    }

    private static func walkUUID(in data: Data, start: Int, end: Int, candidates: inout [Data]) {
        // UUID box payload starts with a 16-byte UUID followed by child boxes in Canon CR3
        let childStart = start + 16
        guard childStart < end else { return }

        var offset = childStart
        while offset < end {
            guard let box = readBox(in: data, at: offset, limit: end) else { break }
            if box.type == "PRVW" {
                if let jpeg = extractJPEGFromPRVW(in: data, start: box.payloadStart, end: box.boxEnd) {
                    candidates.append(jpeg)
                }
            } else if box.type == "THMB" {
                if let jpeg = extractJPEGByScanningMarkers(in: data, start: box.payloadStart, end: box.boxEnd, maxHeaderSkip: 32) {
                    candidates.append(jpeg)
                }
            } else if box.type == "uuid" {
                walkUUID(in: data, start: box.payloadStart, end: box.boxEnd, candidates: &candidates)
            }
            if box.boxEnd <= offset { break }
            offset = box.boxEnd
        }
    }

    // MARK: - Sample Table Parsing

    private static func parseStbl(in data: Data, start: Int, end: Int, candidates: inout [Data]) {
        var sampleEntries: [SampleEntryInfo] = []
        var sampleSizes: [Int] = []
        var chunkOffsets: [Int] = []
        var chunkRuns: [ChunkRun] = []

        var offset = start
        while offset < end {
            guard let box = readBox(in: data, at: offset, limit: end) else { break }
            switch box.type {
            case "stsd":
                sampleEntries = parseStsd(in: data, start: box.payloadStart, end: box.boxEnd)
            case "stsz":
                sampleSizes = parseStsz(in: data, start: box.payloadStart, end: box.boxEnd)
            case "stco":
                chunkOffsets = parseStco(in: data, start: box.payloadStart, end: box.boxEnd)
            case "co64":
                chunkOffsets = parseCo64(in: data, start: box.payloadStart, end: box.boxEnd)
            case "stsc":
                chunkRuns = parseStsc(in: data, start: box.payloadStart, end: box.boxEnd)
            default:
                break
            }
            if box.boxEnd <= offset { break }
            offset = box.boxEnd
        }

        guard !sampleSizes.isEmpty, !chunkOffsets.isEmpty else { return }

        // Determine if this trak has a CRAW/JPEG sample entry (or check all samples for JPEG markers)
        let _ = sampleEntries.contains {
            $0.format == "CRAW" || $0.format == "JPEG" || $0.format == "jpeg" || $0.hasJPEGSubbox
        }

        let ranges = resolveSampleRanges(sampleSizes: sampleSizes, chunkOffsets: chunkOffsets, chunkRuns: chunkRuns)
        for (sampleOffset, sampleSize) in ranges {
            guard sampleOffset >= 0, sampleSize >= 4, sampleOffset + sampleSize <= data.count else {
                continue
            }
            if let jpeg = validatedJPEGSlice(in: data, start: sampleOffset, end: sampleOffset + sampleSize) {
                candidates.append(jpeg)
            }
        }
    }

    private static func resolveSampleRanges(
        sampleSizes: [Int],
        chunkOffsets: [Int],
        chunkRuns: [ChunkRun]
    ) -> [(Int, Int)] {
        var result: [(Int, Int)] = []
        result.reserveCapacity(sampleSizes.count)

        if !chunkRuns.isEmpty {
            var sampleIndex = 0
            for chunkIdx in 0..<chunkOffsets.count {
                let oneBasedChunk = chunkIdx + 1
                var samplesInChunk = 1
                for run in chunkRuns where run.firstChunk <= oneBasedChunk {
                    samplesInChunk = run.samplesPerChunk
                }
                var cursor = chunkOffsets[chunkIdx]
                for _ in 0..<samplesInChunk {
                    guard sampleIndex < sampleSizes.count else { break }
                    let size = sampleSizes[sampleIndex]
                    result.append((cursor, size))
                    cursor += size
                    sampleIndex += 1
                }
            }
            return result
        }

        if chunkOffsets.count == sampleSizes.count {
            for i in 0..<sampleSizes.count {
                result.append((chunkOffsets[i], sampleSizes[i]))
            }
        } else if chunkOffsets.count == 1 {
            var cursor = chunkOffsets[0]
            for size in sampleSizes {
                result.append((cursor, size))
                cursor += size
            }
        } else {
            let count = min(chunkOffsets.count, sampleSizes.count)
            for i in 0..<count {
                result.append((chunkOffsets[i], sampleSizes[i]))
            }
        }
        return result
    }

    private static func parseStsd(in data: Data, start: Int, end: Int) -> [SampleEntryInfo] {
        // FullBox: 4 bytes version/flags + 4 bytes entry_count
        guard start + 8 <= end else { return [] }
        let entryCount = Int(readUInt32BE(data, at: start + 4))
        var entries: [SampleEntryInfo] = []
        var offset = start + 8

        for _ in 0..<min(entryCount, 64) {
            guard offset < end, let box = readBox(in: data, at: offset, limit: end) else { break }
            // Check inside VisualSampleEntry (typically 78 bytes of payload before child boxes) for JPEG marker/subbox
            var hasJPEG = box.type == "JPEG" || box.type == "jpeg"
            if !hasJPEG && box.payloadStart + 78 < box.boxEnd {
                var subOffset = box.payloadStart + 78
                while subOffset < box.boxEnd {
                    guard let sub = readBox(in: data, at: subOffset, limit: box.boxEnd) else { break }
                    if sub.type == "JPEG" || sub.type == "jpeg" {
                        hasJPEG = true
                    }
                    if sub.boxEnd <= subOffset { break }
                    subOffset = sub.boxEnd
                }
            }
            entries.append(SampleEntryInfo(format: box.type, hasJPEGSubbox: hasJPEG))
            if box.boxEnd <= offset { break }
            offset = box.boxEnd
        }
        return entries
    }

    private static func parseStsz(in data: Data, start: Int, end: Int) -> [Int] {
        // FullBox: 4 bytes version/flags + 4 bytes sample_size + 4 bytes sample_count
        guard start + 12 <= end else { return [] }
        let uniformSize = Int(readUInt32BE(data, at: start + 4))
        let count = Int(readUInt32BE(data, at: start + 8))
        guard count > 0, count < 10_000_000 else { return [] }

        if uniformSize > 0 {
            return Array(repeating: uniformSize, count: count)
        }

        let tableStart = start + 12
        let available = (end - tableStart) / 4
        let entryCount = min(count, available)
        var sizes: [Int] = []
        sizes.reserveCapacity(entryCount)
        for i in 0..<entryCount {
            sizes.append(Int(readUInt32BE(data, at: tableStart + i * 4)))
        }
        return sizes
    }

    private static func parseStco(in data: Data, start: Int, end: Int) -> [Int] {
        guard start + 8 <= end else { return [] }
        let count = Int(readUInt32BE(data, at: start + 4))
        let tableStart = start + 8
        let entryCount = min(count, (end - tableStart) / 4)
        var offsets: [Int] = []
        offsets.reserveCapacity(entryCount)
        for i in 0..<entryCount {
            offsets.append(Int(readUInt32BE(data, at: tableStart + i * 4)))
        }
        return offsets
    }

    private static func parseCo64(in data: Data, start: Int, end: Int) -> [Int] {
        guard start + 8 <= end else { return [] }
        let count = Int(readUInt32BE(data, at: start + 4))
        let tableStart = start + 8
        let entryCount = min(count, (end - tableStart) / 8)
        var offsets: [Int] = []
        offsets.reserveCapacity(entryCount)
        for i in 0..<entryCount {
            let val = readUInt64BE(data, at: tableStart + i * 8)
            if val <= UInt64(Int.max) {
                offsets.append(Int(val))
            }
        }
        return offsets
    }

    private static func parseStsc(in data: Data, start: Int, end: Int) -> [ChunkRun] {
        guard start + 8 <= end else { return [] }
        let count = Int(readUInt32BE(data, at: start + 4))
        let tableStart = start + 8
        let entryCount = min(count, (end - tableStart) / 12)
        var runs: [ChunkRun] = []
        runs.reserveCapacity(entryCount)
        for i in 0..<entryCount {
            let base = tableStart + i * 12
            let first = Int(readUInt32BE(data, at: base))
            let spc = Int(readUInt32BE(data, at: base + 4))
            let desc = Int(readUInt32BE(data, at: base + 8))
            runs.append(ChunkRun(firstChunk: first, samplesPerChunk: spc, sampleDescriptionIndex: desc))
        }
        return runs
    }

    // MARK: - PRVW / JPEG Extraction

    private static func extractJPEGFromPRVW(in data: Data, start: Int, end: Int) -> Data? {
        // Canon CR3 PRVW payload:
        // 4 bytes version/flags + 2 reserved + 2 width + 2 height + 2 reserved + 4 jpegSize + JPEG bytes
        if start + 16 < end {
            let jpegSize = Int(readUInt32BE(data, at: start + 12))
            let jpegStart = start + 16
            if jpegSize >= 4, jpegStart + jpegSize <= end {
                if let jpeg = validatedJPEGSlice(in: data, start: jpegStart, end: jpegStart + jpegSize) {
                    return jpeg
                }
            }
        }
        return extractJPEGByScanningMarkers(in: data, start: start, end: end, maxHeaderSkip: 64)
    }

    private static func extractJPEGByScanningMarkers(
        in data: Data,
        start: Int,
        end: Int,
        maxHeaderSkip: Int
    ) -> Data? {
        let searchLimit = min(end - 2, start + maxHeaderSkip)
        guard searchLimit >= start else { return nil }
        var soi: Int?
        for i in start...searchLimit {
            if data[i] == 0xFF && data[i + 1] == 0xD8 {
                soi = i
                break
            }
        }
        guard let jpegStart = soi else { return nil }
        return validatedJPEGSlice(in: data, start: jpegStart, end: end)
    }

    private static func validatedJPEGSlice(in data: Data, start: Int, end: Int) -> Data? {
        guard end - start >= 4 else { return nil }
        guard data[start] == 0xFF && data[start + 1] == 0xD8 else { return nil }

        // Trim trailing zero padding if any, and check for EOI (FF D9)
        var effectiveEnd = end
        while effectiveEnd - start >= 4 && data[effectiveEnd - 1] == 0x00 {
            effectiveEnd -= 1
        }
        if effectiveEnd - start >= 4 && data[effectiveEnd - 2] == 0xFF && data[effectiveEnd - 1] == 0xD9 {
            return Data(data[start..<effectiveEnd])
        }

        // Fallback: search backwards up to 16 bytes for FF D9
        let lowerBound = max(start + 2, effectiveEnd - 16)
        var idx = effectiveEnd - 2
        while idx >= lowerBound {
            if data[idx] == 0xFF && data[idx + 1] == 0xD9 {
                return Data(data[start..<(idx + 2)])
            }
            idx -= 1
        }
        return nil
    }

    // MARK: - Low-level ISO-BMFF helpers

    private static func checkCR3Brand(in data: Data, start: Int, end: Int) -> Bool {
        guard start + 4 <= end else { return false }
        if readFourCC(data, at: start) == "crx " {
            return true
        }
        var offset = start + 8
        while offset + 4 <= end {
            if readFourCC(data, at: offset) == "crx " {
                return true
            }
            offset += 4
        }
        return false
    }

    private static func readBox(in data: Data, at offset: Int, limit: Int) -> BoxHeader? {
        guard offset >= 0, offset + 8 <= limit else { return nil }
        let size32 = readUInt32BE(data, at: offset)
        let type = readFourCC(data, at: offset + 4)

        let payloadStart: Int
        let boxEnd: Int

        if size32 == 1 {
            guard offset + 16 <= limit else { return nil }
            let size64 = readUInt64BE(data, at: offset + 8)
            guard size64 >= 16, size64 <= UInt64(limit - offset) else { return nil }
            payloadStart = offset + 16
            boxEnd = offset + Int(size64)
        } else if size32 == 0 {
            payloadStart = offset + 8
            boxEnd = limit
        } else {
            guard size32 >= 8, Int(size32) <= limit - offset else { return nil }
            payloadStart = offset + 8
            boxEnd = offset + Int(size32)
        }

        return BoxHeader(type: type, boxStart: offset, payloadStart: payloadStart, boxEnd: boxEnd)
    }

    private static func readFourCC(_ data: Data, at offset: Int) -> String {
        let bytes = [data[offset], data[offset + 1], data[offset + 2], data[offset + 3]]
        return String(bytes: bytes, encoding: .isoLatin1) ?? ""
    }

    private static func readUInt32BE(_ data: Data, at offset: Int) -> UInt32 {
        (UInt32(data[offset]) << 24)
            | (UInt32(data[offset + 1]) << 16)
            | (UInt32(data[offset + 2]) << 8)
            | UInt32(data[offset + 3])
    }

    private static func readUInt64BE(_ data: Data, at offset: Int) -> UInt64 {
        (UInt64(data[offset]) << 56)
            | (UInt64(data[offset + 1]) << 48)
            | (UInt64(data[offset + 2]) << 40)
            | (UInt64(data[offset + 3]) << 32)
            | (UInt64(data[offset + 4]) << 24)
            | (UInt64(data[offset + 5]) << 16)
            | (UInt64(data[offset + 6]) << 8)
            | UInt64(data[offset + 7])
    }
}
