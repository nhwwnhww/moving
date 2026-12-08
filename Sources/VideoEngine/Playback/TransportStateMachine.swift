import EditEngine
import Foundation

/// Pure, deterministic state machine governing `Space`, `J/K/L` shuttle speeds (`-4x,-2x,-1x,0,1x,2x,4x`),
/// frame stepping, capability clamping, `I/O` range invariants, and Long-GOP stepped-reverse fallback.
public struct TransportStateMachine: Equatable, Sendable {
    public static let forwardSpeeds: [Float] = [1.0, 2.0, 4.0]
    public static let reverseSpeeds: [Float] = [-1.0, -2.0, -4.0]
    public static let defaultTimescale: Int32 = 600
    public static let boundaryEpsilonSeconds: Double = 0.015

    public private(set) var rate: Float
    public private(set) var durationSeconds: Double
    public private(set) var range: VideoClipRange
    public private(set) var isLoopEnabled: Bool
    public var capabilities: PlaybackCapabilities

    public init(
        durationSeconds: Double = 0,
        range: VideoClipRange = .full,
        isLoopEnabled: Bool = false,
        capabilities: PlaybackCapabilities = .allSupported
    ) {
        self.rate = 0
        self.durationSeconds = durationSeconds.isFinite ? max(0, durationSeconds) : 0
        self.range = range
        self.isLoopEnabled = isLoopEnabled
        self.capabilities = capabilities
    }

    public var isPlaying: Bool { rate != 0 }

    public var effectiveInSeconds: Double {
        guard let inPoint = range.inPoint else { return 0 }
        return min(max(inPoint.seconds, 0), durationSeconds)
    }

    public var effectiveOutSeconds: Double {
        guard let outPoint = range.outPoint else { return durationSeconds }
        return min(max(outPoint.seconds, effectiveInSeconds), durationSeconds)
    }

    public mutating func reset(
        durationSeconds: Double,
        range: VideoClipRange,
        capabilities: PlaybackCapabilities = .allSupported
    ) {
        self.rate = 0
        self.durationSeconds = durationSeconds.isFinite ? max(0, durationSeconds) : 0
        self.range = range
        self.capabilities = capabilities
    }

    public mutating func updateDuration(_ durationSeconds: Double) {
        self.durationSeconds = durationSeconds.isFinite ? max(0, durationSeconds) : 0
    }

    public mutating func setExternalRate(_ newRate: Float) {
        self.rate = newRate.isFinite ? newRate : 0
    }

    public mutating func handle(
        _ command: TransportCommand,
        currentSeconds: Double
    ) -> TransportAction {
        let clampedTime = clampedSeconds(currentSeconds)

        switch command {
        case .togglePlayPause:
            if rate != 0 {
                rate = 0
                return .setRate(0)
            }
            if hasPlayableRange,
               clampedTime >= effectiveOutSeconds - Self.boundaryEpsilonSeconds {
                rate = 1.0
                return .seekAndSetRate(seconds: effectiveInSeconds, rate: 1.0)
            }
            rate = 1.0
            return .setRate(1.0)

        case .shuttleForward:
            let wasStoppedOrReverse = rate <= 0
            let nextRequested: Float
            if rate <= 0 {
                nextRequested = Self.forwardSpeeds[0]
            } else if rate < Self.forwardSpeeds[1] {
                nextRequested = Self.forwardSpeeds[1]
            } else {
                nextRequested = Self.forwardSpeeds[2]
            }
            let targetRate = clampedRate(nextRequested)
            rate = targetRate
            if wasStoppedOrReverse,
               hasPlayableRange,
               clampedTime >= effectiveOutSeconds - Self.boundaryEpsilonSeconds {
                return .seekAndSetRate(seconds: effectiveInSeconds, rate: targetRate)
            }
            return .setRate(targetRate)

        case .shuttleReverse:
            let nextRequested: Float
            if rate >= 0 {
                nextRequested = Self.reverseSpeeds[0]
            } else if rate > Self.reverseSpeeds[1] {
                nextRequested = Self.reverseSpeeds[1]
            } else {
                nextRequested = Self.reverseSpeeds[2]
            }
            let targetRate = clampedRate(nextRequested)
            rate = targetRate
            if !capabilities.canPlayReverse {
                return .steppedReverse(speed: targetRate)
            }
            return .setRate(targetRate)

        case .pause:
            rate = 0
            return .setRate(0)

        case .stepFrame(let delta):
            rate = 0
            guard delta != 0 else { return .setRate(0) }
            return .stepFrames(delta)

        case .markIn:
            return setInPoint(seconds: clampedTime)

        case .markOut:
            return setOutPoint(seconds: clampedTime)

        case .clearInOut:
            range = .full
            return .updateRange(.full)

        case .toggleLoop:
            isLoopEnabled.toggle()
            return .setLoopEnabled(isLoopEnabled)
        }
    }

    public mutating func setInPoint(seconds: Double?) -> TransportAction {
        guard let seconds else {
            range.inPoint = nil
            return .updateRange(range)
        }
        let clamped = clampedSeconds(seconds)
        let tc = Self.timecode(forSeconds: clamped)
        if let existingOut = range.outPoint, tc.seconds >= existingOut.seconds {
            range.outPoint = nil
        }
        range.inPoint = tc
        return .updateRange(range)
    }

    public mutating func setOutPoint(seconds: Double?) -> TransportAction {
        guard let seconds else {
            range.outPoint = nil
            return .updateRange(range)
        }
        let clamped = clampedSeconds(seconds)
        let tc = Self.timecode(forSeconds: clamped)
        if let existingIn = range.inPoint, tc.seconds <= existingIn.seconds {
            range.inPoint = nil
        }
        range.outPoint = tc
        return .updateRange(range)
    }

    public mutating func checkBoundary(currentSeconds: Double) -> TransportAction {
        guard rate != 0, durationSeconds > 0, currentSeconds.isFinite else {
            return .none
        }

        if rate > 0 {
            let outSec = effectiveOutSeconds
            guard currentSeconds >= outSec - Self.boundaryEpsilonSeconds else {
                return .none
            }
            if isLoopEnabled && hasPlayableRange {
                return .seekAndSetRate(seconds: effectiveInSeconds, rate: rate)
            }
            rate = 0
            if range.outPoint != nil && currentSeconds > outSec + Self.boundaryEpsilonSeconds {
                return .seekAndSetRate(seconds: outSec, rate: 0)
            }
            return .setRate(0)
        } else {
            let inSec = effectiveInSeconds
            guard currentSeconds <= inSec + Self.boundaryEpsilonSeconds else {
                return .none
            }
            if isLoopEnabled && hasPlayableRange {
                return .seekAndSetRate(seconds: effectiveOutSeconds, rate: rate)
            }
            rate = 0
            if range.inPoint != nil && currentSeconds < inSec - Self.boundaryEpsilonSeconds {
                return .seekAndSetRate(seconds: inSec, rate: 0)
            }
            return .setRate(0)
        }
    }

    public func clampedRate(_ requested: Float) -> Float {
        guard requested.isFinite, requested != 0 else { return 0 }
        if requested > 0 {
            if requested > 1.0 && !capabilities.canPlayFastForward {
                return 1.0
            }
            return requested
        }
        if capabilities.canPlayReverse {
            if requested < -1.0 && !capabilities.canPlayFastReverse {
                return -1.0
            }
        }
        return requested
    }

    public static func timecode(
        forSeconds seconds: Double,
        timescale: Int32 = TransportStateMachine.defaultTimescale
    ) -> VideoTimecode {
        let safeSeconds = seconds.isFinite ? max(0, seconds) : 0
        let safeScale = max(1, timescale)
        let value = Int64((safeSeconds * Double(safeScale)).rounded())
        return VideoTimecode(value: value, timescale: safeScale)
    }

    private var hasPlayableRange: Bool {
        durationSeconds > 0 && effectiveOutSeconds > effectiveInSeconds + Self.boundaryEpsilonSeconds
    }

    private func clampedSeconds(_ seconds: Double) -> Double {
        let safe = seconds.isFinite ? max(0, seconds) : 0
        return durationSeconds > 0 ? min(safe, durationSeconds) : safe
    }
}
