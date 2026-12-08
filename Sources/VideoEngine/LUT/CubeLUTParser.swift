import Foundation
import Metal
import os
import simd

/// Parses Adobe / DaVinci Resolve `.cube` 3D LUT files and uploads them as `.rgba16Float` 3D Metal textures.
public enum CubeLUTParser {
    public static let minDimension = 2
    public static let maxDimension = 65

    public static func parse(url: URL) throws -> CubeLUTData {
        let text: String
        do {
            text = try String(contentsOf: url, encoding: .utf8)
        } catch {
            throw CubeLUTError.fileReadFailed(error.localizedDescription)
        }
        return try parse(contents: text)
    }

    public static func parse(contents: String) throws -> CubeLUTData {
        var title: String?
        var dimension: Int?
        var domainMin = SIMD3<Float>(0, 0, 0)
        var domainMax = SIMD3<Float>(1, 1, 1)
        var entries: [SIMD3<Float>] = []

        let lines = contents.components(separatedBy: .newlines)
        for (zeroBasedIndex, rawLine) in lines.enumerated() {
            let lineNumber = zeroBasedIndex + 1
            let stripped: Substring
            if let commentStart = rawLine.firstIndex(of: "#") {
                stripped = rawLine[..<commentStart]
            } else {
                stripped = rawLine[...]
            }
            let trimmed = stripped.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                continue
            }

            let tokens = trimmed.split(whereSeparator: { $0.isWhitespace })
            guard let first = tokens.first else { continue }
            let keyword = first.uppercased()

            switch keyword {
            case "TITLE":
                let remainder = trimmed.dropFirst(first.count).trimmingCharacters(in: .whitespaces)
                if remainder.hasPrefix("\""), remainder.hasSuffix("\""), remainder.count >= 2 {
                    title = String(remainder.dropFirst().dropLast())
                } else if !remainder.isEmpty {
                    title = remainder
                }

            case "LUT_1D_SIZE":
                throw CubeLUTError.unsupported1DLUT

            case "LUT_3D_SIZE":
                guard tokens.count == 2, let n = Int(tokens[1]) else {
                    throw CubeLUTError.malformedLine(lineNumber, rawLine)
                }
                guard (minDimension...maxDimension).contains(n) else {
                    throw CubeLUTError.invalidLUTSize(n)
                }
                guard dimension == nil else {
                    throw CubeLUTError.malformedLine(lineNumber, rawLine)
                }
                dimension = n
                entries.reserveCapacity(n * n * n)

            case "DOMAIN_MIN":
                domainMin = try parseTriplet(tokens: Array(tokens.dropFirst()), errorProvider: {
                    CubeLUTError.invalidDomain("Malformed DOMAIN_MIN on line \(lineNumber).")
                })

            case "DOMAIN_MAX":
                domainMax = try parseTriplet(tokens: Array(tokens.dropFirst()), errorProvider: {
                    CubeLUTError.invalidDomain("Malformed DOMAIN_MAX on line \(lineNumber).")
                })

            case "LUT_3D_INPUT_RANGE", "LUT_1D_INPUT_RANGE":
                continue

            default:
                let rgb = try parseTriplet(tokens: tokens, errorProvider: {
                    CubeLUTError.malformedLine(lineNumber, trimmed)
                })
                entries.append(rgb)
            }
        }

        guard let resolvedDimension = dimension else {
            throw CubeLUTError.missingLUT3DSize
        }

        guard domainMax.x > domainMin.x,
              domainMax.y > domainMin.y,
              domainMax.z > domainMin.z else {
            throw CubeLUTError.invalidDomain("DOMAIN_MAX must exceed DOMAIN_MIN on all axes.")
        }

        let expectedCount = resolvedDimension * resolvedDimension * resolvedDimension
        guard entries.count == expectedCount else {
            throw CubeLUTError.entryCountMismatch(expected: expectedCount, actual: entries.count)
        }

        return CubeLUTData(
            title: title,
            dimension: resolvedDimension,
            domainMin: domainMin,
            domainMax: domainMax,
            entries: entries
        )
    }

    /// Uploads parsed 3D LUT triplets (R fastest, then G, then B) to a `.type3D` `.rgba16Float` `MTLTexture`.
    public static func makeMetalTexture(from lut: CubeLUTData, device: MTLDevice) throws -> MTLTexture {
        let dim = lut.dimension
        guard (minDimension...maxDimension).contains(dim),
              lut.entries.count == dim * dim * dim else {
            throw CubeLUTError.gpuUploadFailed
        }

        let descriptor = MTLTextureDescriptor()
        descriptor.textureType = .type3D
        descriptor.pixelFormat = .rgba16Float
        descriptor.width = dim
        descriptor.height = dim
        descriptor.depth = dim
        descriptor.mipmapLevelCount = 1
        descriptor.usage = [.shaderRead]
        descriptor.storageMode = .shared

        guard let texture = device.makeTexture(descriptor: descriptor) else {
            throw CubeLUTError.gpuUploadFailed
        }
        texture.label = lut.title.map { "Moving.LUT.\($0)" } ?? "Moving.LUT.\(dim)"

        let channelCount = 4
        var halfPixels = [UInt16](repeating: 0, count: lut.entries.count * channelCount)
        let oneHalfBits = floatToHalf(1.0)
        for (idx, rgb) in lut.entries.enumerated() {
            let base = idx * channelCount
            halfPixels[base] = floatToHalf(rgb.x)
            halfPixels[base + 1] = floatToHalf(rgb.y)
            halfPixels[base + 2] = floatToHalf(rgb.z)
            halfPixels[base + 3] = oneHalfBits
        }

        let bytesPerTexel = channelCount * MemoryLayout<UInt16>.stride
        let bytesPerRow = dim * bytesPerTexel
        let bytesPerImage = dim * bytesPerRow
        let region = MTLRegionMake3D(0, 0, 0, dim, dim, dim)

        halfPixels.withUnsafeBytes { rawBuffer in
            if let baseAddress = rawBuffer.baseAddress {
                texture.replace(
                    region: region,
                    mipmapLevel: 0,
                    slice: 0,
                    withBytes: baseAddress,
                    bytesPerRow: bytesPerRow,
                    bytesPerImage: bytesPerImage
                )
            }
        }

        return texture
    }

    private static func parseTriplet<S: Collection>(
        tokens: S,
        errorProvider: () -> CubeLUTError
    ) throws -> SIMD3<Float> where S.Element == Substring {
        guard tokens.count == 3 else {
            throw errorProvider()
        }
        var iterator = tokens.makeIterator()
        guard let s0 = iterator.next(),
              let s1 = iterator.next(),
              let s2 = iterator.next(),
              let r = Float(s0), r.isFinite,
              let g = Float(s1), g.isFinite,
              let b = Float(s2), b.isFinite else {
            throw errorProvider()
        }
        return SIMD3<Float>(r, g, b)
    }

    /// IEEE-754 binary32 -> binary16 conversion with round-to-nearest-even.
    public static func floatToHalf(_ value: Float) -> UInt16 {
        let bits = value.bitPattern
        let sign = UInt16((bits >> 16) & 0x8000)
        let exponent = Int((bits >> 23) & 0xFF)
        let mantissa = bits & 0x007F_FFFF

        if exponent == 0xFF {
            if mantissa == 0 {
                return sign | 0x7C00
            }
            let payload = UInt16(max(1, mantissa >> 13))
            return sign | 0x7C00 | payload
        }

        let unbiased = exponent - 127
        if unbiased > 15 {
            return sign | 0x7C00
        }
        if unbiased < -14 {
            if unbiased < -24 {
                return sign
            }
            let sig = mantissa | 0x0080_0000
            let shift = -14 - unbiased + 13
            let halfMantissa = UInt16(sig >> shift)
            return sign | halfMantissa
        }

        let halfExp = UInt16((unbiased + 15) << 10)
        let halfMantissa = UInt16(mantissa >> 13)
        let roundBit = (mantissa >> 12) & 1
        let stickyBits = mantissa & 0x0FFF
        var result = sign | halfExp | halfMantissa
        if roundBit != 0 && (stickyBits != 0 || (halfMantissa & 1) != 0) {
            result &+= 1
        }
        return result
    }
}

/// Bounded LRU cache of uploaded 3D LUT GPU textures keyed by standardized path with modification-date validation.
public final class CubeLUTTextureCache: @unchecked Sendable {
    public static let defaultMaxEntries = 16

    public struct CachedLUT: @unchecked Sendable {
        public let texture: MTLTexture
        public let domainMin: SIMD3<Float>
        public let domainMax: SIMD3<Float>
        public let dimension: Int

        public init(texture: MTLTexture, domainMin: SIMD3<Float>, domainMax: SIMD3<Float>, dimension: Int) {
            self.texture = texture
            self.domainMin = domainMin
            self.domainMax = domainMax
            self.dimension = dimension
        }
    }

    private struct CacheState {
        struct Entry {
            let lut: CachedLUT
            let modificationDate: Date?
            var lastUsedTick: UInt64
        }

        var entries: [String: Entry] = [:]
        var tick: UInt64 = 0
    }

    private let device: MTLDevice
    public let maxEntries: Int
    private let lock = OSAllocatedUnfairLock<CacheState>(initialState: CacheState())

    public init(device: MTLDevice, maxEntries: Int = CubeLUTTextureCache.defaultMaxEntries) {
        self.device = device
        self.maxEntries = max(1, maxEntries)
    }

    public var count: Int {
        lock.withLock { $0.entries.count }
    }

    /// Non-blocking in-memory cache lookup for use on the Metal render queue.
    public func cachedTexture(for url: URL) -> CachedLUT? {
        let key = url.standardizedFileURL.path
        return lock.withLock { state in
            guard var entry = state.entries[key] else { return nil }
            state.tick &+= 1
            entry.lastUsedTick = state.tick
            state.entries[key] = entry
            return entry.lut
        }
    }

    /// Parses, uploads, and caches the LUT if absent or if the file's modification date changed on disk.
    public func texture(for url: URL) throws -> CachedLUT {
        let standardized = url.standardizedFileURL
        let key = standardized.path
        let diskMTime = (try? standardized.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate

        if let hit = lock.withLock({ state -> CachedLUT? in
            guard var entry = state.entries[key] else { return nil }
            if entry.modificationDate == diskMTime {
                state.tick &+= 1
                entry.lastUsedTick = state.tick
                state.entries[key] = entry
                return entry.lut
            }
            return nil
        }) {
            return hit
        }

        let parsed = try CubeLUTParser.parse(url: standardized)
        let tex = try CubeLUTParser.makeMetalTexture(from: parsed, device: device)
        let cached = CachedLUT(
            texture: tex,
            domainMin: parsed.domainMin,
            domainMax: parsed.domainMax,
            dimension: parsed.dimension
        )

        lock.withLock { state in
            state.tick &+= 1
            if state.entries[key] == nil && state.entries.count >= maxEntries {
                if let lruKey = state.entries.min(by: { $0.value.lastUsedTick < $1.value.lastUsedTick })?.key {
                    state.entries.removeValue(forKey: lruKey)
                }
            }
            state.entries[key] = CacheState.Entry(
                lut: cached,
                modificationDate: diskMTime,
                lastUsedTick: state.tick
            )
        }
        return cached
    }

    public func invalidate(url: URL) {
        let key = url.standardizedFileURL.path
        lock.withLock { _ = $0.entries.removeValue(forKey: key) }
    }

    public func clear() {
        lock.withLock { $0.entries.removeAll() }
    }
}
