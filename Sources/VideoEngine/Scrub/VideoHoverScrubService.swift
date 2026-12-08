import AVFoundation
import CoreGraphics
import CoreMedia
import Foundation

/// Memory-bounded (~50 MB ceiling at 96×480×270 BGRA), globally single-active-clip hover-scrub
/// frame generator for Video Library cards.
/// Reuses one `AVAssetImageGenerator` across buckets `0..<16` on the active card, cancels/releases
/// any previous card's generator immediately on switch, and guards actor re-entrancy via a monotonic token.
public actor VideoHoverScrubService: VideoHoverScrubbing {
    public static let defaultBucketCount = 16
    public static let defaultMaxCacheEntries = 96
    public static let defaultMaxPixelWidth = 480
    public static let defaultMaxPixelHeight = 270
    public static let defaultKeyframeToleranceSeconds: Double = 0.25
    public static let edgePaddingFraction: Double = 0.03
    private static let scrubTimescale: Int32 = 600

    private struct CacheKey: Hashable {
        let videoID: UUID
        let bucket: Int
    }

    public let bucketCount: Int
    public let maxCacheEntries: Int

    private var activeVideoID: UUID?
    private var activeGenerator: AVAssetImageGenerator?
    private var activeRequestToken: UInt64 = 0

    private var cache: [CacheKey: CGImage] = [:]
    private var lruOrder: [CacheKey] = []

    /// Diagnostic readouts for tests verifying the global 1-active-generator cap & LRU bound.
    public var activeClipID: UUID? { activeVideoID }
    public var hasActiveGenerator: Bool { activeGenerator != nil }
    public var cachedEntryCount: Int { cache.count }

    public init(
        bucketCount: Int = VideoHoverScrubService.defaultBucketCount,
        maxCacheEntries: Int = VideoHoverScrubService.defaultMaxCacheEntries
    ) {
        self.bucketCount = max(2, bucketCount)
        self.maxCacheEntries = max(16, maxCacheEntries)
    }

    public nonisolated static func bucketIndex(for normalizedPosition: Double, bucketCount: Int) -> Int {
        guard normalizedPosition.isFinite, bucketCount > 0 else { return 0 }
        let clamped = min(max(normalizedPosition, 0.0), 1.0)
        return min(bucketCount - 1, Int(clamped * Double(bucketCount)))
    }

    public func scrubFrame(
        for videoID: UUID,
        url: URL,
        durationSeconds: Double,
        normalizedPosition: Double
    ) async -> CGImage? {
        guard durationSeconds.isFinite, durationSeconds > 0 else {
            return nil
        }

        let bucket = Self.bucketIndex(for: normalizedPosition, bucketCount: bucketCount)
        let key = CacheKey(videoID: videoID, bucket: bucket)

        if activeVideoID != videoID {
            releaseActiveGenerator()
            activeVideoID = videoID
        }

        if let cached = cache[key] {
            promoteLRU(key)
            return cached
        }

        activeRequestToken &+= 1
        let requestToken = activeRequestToken

        let generator: AVAssetImageGenerator
        if let existing = activeGenerator, activeVideoID == videoID {
            generator = existing
        } else {
            let asset = AVURLAsset(url: url)
            let created = AVAssetImageGenerator(asset: asset)
            created.appliesPreferredTrackTransform = true
            created.maximumSize = CGSize(
                width: Self.defaultMaxPixelWidth,
                height: Self.defaultMaxPixelHeight
            )
            let tolerance = CMTime(
                seconds: Self.defaultKeyframeToleranceSeconds,
                preferredTimescale: Self.scrubTimescale
            )
            created.requestedTimeToleranceBefore = tolerance
            created.requestedTimeToleranceAfter = tolerance
            activeGenerator = created
            generator = created
        }

        let bucketFraction = bucketCount > 1
            ? Double(bucket) / Double(bucketCount - 1)
            : 0.0
        let paddedFraction = Self.edgePaddingFraction +
            bucketFraction * (1.0 - 2.0 * Self.edgePaddingFraction)
        let targetSeconds = max(0.0, min(durationSeconds, durationSeconds * paddedFraction))
        let targetTime = CMTime(seconds: targetSeconds, preferredTimescale: Self.scrubTimescale)

        guard let result = try? await generator.image(at: targetTime) else {
            return nil
        }

        guard !Task.isCancelled,
              activeRequestToken == requestToken,
              activeVideoID == videoID else {
            return nil
        }

        insertIntoCache(result.image, for: key)
        return result.image
    }

    public func cancelScrub(for videoID: UUID) {
        guard activeVideoID == videoID else { return }
        activeRequestToken &+= 1
        releaseActiveGenerator()
        activeVideoID = nil
    }

    public func invalidate(videoID: UUID) {
        cancelScrub(for: videoID)
        let keysToRemove = lruOrder.filter { $0.videoID == videoID }
        for key in keysToRemove {
            cache.removeValue(forKey: key)
        }
        lruOrder.removeAll { $0.videoID == videoID }
    }

    public func clearAll() {
        activeRequestToken &+= 1
        releaseActiveGenerator()
        activeVideoID = nil
        cache.removeAll()
        lruOrder.removeAll()
    }

    // MARK: - Private Helpers

    private func releaseActiveGenerator() {
        activeGenerator?.cancelAllCGImageGeneration()
        activeGenerator = nil
    }

    private func promoteLRU(_ key: CacheKey) {
        lruOrder.removeAll { $0 == key }
        lruOrder.append(key)
    }

    private func insertIntoCache(_ image: CGImage, for key: CacheKey) {
        if cache[key] != nil {
            cache[key] = image
            promoteLRU(key)
            return
        }
        while cache.count >= maxCacheEntries, let oldest = lruOrder.first {
            lruOrder.removeFirst()
            cache.removeValue(forKey: oldest)
        }
        cache[key] = image
        lruOrder.append(key)
    }
}
