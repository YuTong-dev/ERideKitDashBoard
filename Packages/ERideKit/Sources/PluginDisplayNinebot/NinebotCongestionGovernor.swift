import Foundation

/// UDP 5013 heartbeat pacer and RTT tracker.
public struct NinebotHeartbeatPacer: Sendable {
    public private(set) var counter: UInt32 = 0
    private var sentTimestamps: [UInt32: TimeInterval] = [:]
    public private(set) var lastRTTMs: Double?
    public private(set) var smoothedRTTMs: Double?
    public private(set) var lastReplyUptime: TimeInterval?
    private var nextSendUptime: TimeInterval = 0

    public init() {}

    public mutating func reset(initialCounter: UInt32 = 0) {
        counter = initialCounter
        sentTimestamps.removeAll()
        lastRTTMs = nil
        smoothedRTTMs = nil
        lastReplyUptime = nil
        nextSendUptime = 0
    }

    public mutating func pollCounterToSend(at now: TimeInterval, interval: TimeInterval = 1.0) -> UInt32? {
        guard now >= nextSendUptime else { return nil }
        nextSendUptime = now + interval
        counter &+= 1
        sentTimestamps[counter] = now
        if sentTimestamps.count > 16 {
            let cutoff = now - 12.0
            sentTimestamps = sentTimestamps.filter { $0.value >= cutoff }
        }
        return counter
    }

    public mutating func recordReply(replyCounter: UInt32, at now: TimeInterval) -> Bool {
        guard counter &- replyCounter < 8 else { return false }
        lastReplyUptime = now
        if let sent = sentTimestamps.removeValue(forKey: replyCounter) {
            let rttMs = max(0.5, (now - sent) * 1_000.0)
            lastRTTMs = rttMs
            if let prev = smoothedRTTMs {
                smoothedRTTMs = prev * 0.7 + rttMs * 0.3
            } else {
                smoothedRTTMs = rttMs
            }
        }
        return true
    }

    public func isDashboardAlive(at now: TimeInterval, timeout: TimeInterval = 4.0) -> Bool {
        guard let lastReplyUptime else { return false }
        return (now - lastReplyUptime) < timeout
    }
}

/// Pure, deterministic micro-batch UDP packet pacing calculator spreading frame packets evenly
/// across <= 60% of a frame period to prevent Wi-Fi AP TX-queue bursts without delaying the next frame.
public struct NinebotUDPPacingPlan: Equatable, Sendable {
    public let batchSize: Int
    public let interBatchDelayMicroseconds: UInt32
    public let totalPacingWindowSeconds: TimeInterval

    public init(batchSize: Int, interBatchDelayMicroseconds: UInt32, totalPacingWindowSeconds: TimeInterval) {
        self.batchSize = batchSize
        self.interBatchDelayMicroseconds = interBatchDelayMicroseconds
        self.totalPacingWindowSeconds = totalPacingWindowSeconds
    }

    public static func compute(
        packetCount: Int,
        frameIntervalSeconds: TimeInterval
    ) -> NinebotUDPPacingPlan {
        guard packetCount > 3 else {
            return NinebotUDPPacingPlan(
                batchSize: max(1, packetCount),
                interBatchDelayMicroseconds: 0,
                totalPacingWindowSeconds: 0.0
            )
        }
        let safeInterval = max(0.015, min(0.250, frameIntervalSeconds.isFinite ? frameIntervalSeconds : (1.0 / 15.0)))
        let batchSize = packetCount <= 10 ? 2 : 3
        let batchCount = (packetCount + batchSize - 1) / batchSize
        let gapCount = max(1, batchCount - 1)

        // Target 45% of the frame interval, hard-capped at <= 60% of the frame period.
        let targetWindow = safeInterval * 0.45
        let hardMaxWindow = safeInterval * 0.60
        let rawDelayUs = Int((targetWindow * 1_000_000.0) / Double(gapCount))
        let cappedDelayUs = max(0, min(3_500, rawDelayUs))
        let maxAllowedPerGapUs = Int((hardMaxWindow * 1_000_000.0) / Double(gapCount))
        let finalDelayUs = min(cappedDelayUs, max(0, maxAllowedPerGapUs))
        let totalWindow = Double(finalDelayUs * gapCount) / 1_000_000.0

        return NinebotUDPPacingPlan(
            batchSize: batchSize,
            interBatchDelayMicroseconds: UInt32(finalDelayUs),
            totalPacingWindowSeconds: totalWindow
        )
    }
}

/// AIMD congestion governor managing bitrate adaptation, stepwise FPS cap downshift/recovery,
/// DVFS idle-wakeup ramp-up, and vehicle decoder cooldown draining on RTT spikes or UDP backpressure.
public struct NinebotCongestionGovernor: Sendable {
    public static let fpsLadder: [Int] = [12, 18, 24, 30]

    public private(set) var skippedCongestionFrames: Int = 0
    public private(set) var consecutiveTransientDrops: Int = 0
    public private(set) var targetBitrateBps: Int
    public private(set) var maxTargetFPS: Int
    public private(set) var effectiveFPSCap: Int
    public private(set) var needsRecoveryKeyframe: Bool = false
    public private(set) var lastRTTMs: Double?

    public let initialBitrateBps: Int
    public let minBitrateBps: Int
    public let maxBitrateBps: Int
    public let maxKeyframePackets: Int
    public let maxPFramePackets: Int

    private var cooldownUntil: TimeInterval = 0
    private var highRTTStreak: Int = 0
    private var mildRTTStreak: Int = 0
    private var healthyStreak: Int = 0
    private var oversizedFrameStreak: Int = 0
    private var wasInSevereCongestion: Bool = false
    private var lastBitrateAdjustUptime: TimeInterval = -Double.infinity
    private var lastFPSAdjustUptime: TimeInterval = -Double.infinity
    private var lastCongestionEventUptime: TimeInterval = -Double.infinity
    private var lastAcceptedFrameUptime: TimeInterval = -Double.infinity
    private var dvfsRampStartUptime: TimeInterval = -Double.infinity

    public init(
        initialBitrateBps: Int = 1_200_000,
        minBitrateBps: Int = 550_000,
        maxBitrateBps: Int = 1_450_000,
        maxTargetFPS: Int = 30,
        maxKeyframePackets: Int = 45,
        maxPFramePackets: Int = 18
    ) {
        let safeMin = max(250_000, minBitrateBps)
        let safeMax = max(safeMin, maxBitrateBps)
        let safeInit = max(safeMin, min(safeMax, initialBitrateBps))
        let safeFPS = max(1, min(30, maxTargetFPS))

        self.minBitrateBps = safeMin
        self.maxBitrateBps = safeMax
        self.initialBitrateBps = safeInit
        self.targetBitrateBps = safeInit
        self.maxTargetFPS = safeFPS
        self.effectiveFPSCap = safeFPS
        self.maxKeyframePackets = max(8, maxKeyframePackets)
        self.maxPFramePackets = max(4, maxPFramePackets)
    }

    public mutating func reset() {
        skippedCongestionFrames = 0
        consecutiveTransientDrops = 0
        targetBitrateBps = initialBitrateBps
        effectiveFPSCap = maxTargetFPS
        needsRecoveryKeyframe = false
        lastRTTMs = nil
        cooldownUntil = 0
        highRTTStreak = 0
        mildRTTStreak = 0
        healthyStreak = 0
        oversizedFrameStreak = 0
        wasInSevereCongestion = false
        lastBitrateAdjustUptime = -Double.infinity
        lastFPSAdjustUptime = -Double.infinity
        lastCongestionEventUptime = -Double.infinity
        lastAcceptedFrameUptime = -Double.infinity
        dvfsRampStartUptime = -Double.infinity
    }

    public mutating func setMaxTargetFPS(_ fps: Int) {
        let clamped = max(1, min(30, fps))
        let wasUnthrottled = effectiveFPSCap >= maxTargetFPS
        maxTargetFPS = clamped
        if wasUnthrottled {
            effectiveFPSCap = clamped
        } else {
            effectiveFPSCap = min(effectiveFPSCap, clamped)
        }
    }

    public func isInCooldown(at now: TimeInterval) -> Bool {
        now < cooldownUntil
    }

    /// Returns the instantaneous target bitrate accounting for DVFS idle-wakeup ramp-up
    /// (`70% -> 100%` over `0.40s` after any frame gap `> 0.25s`).
    public func effectiveBitrateBps(at now: TimeInterval) -> Int {
        guard now.isFinite, dvfsRampStartUptime.isFinite else {
            return targetBitrateBps
        }
        let elapsed = now - dvfsRampStartUptime
        guard elapsed >= 0.0 && elapsed < 0.40 else {
            return targetBitrateBps
        }
        let rampFactor = 0.70 + 0.30 * (elapsed / 0.40)
        return max(minBitrateBps, Int((Double(targetBitrateBps) * rampFactor).rounded()))
    }

    /// Defers periodic IDR keyframes during the first `0.25s` after an idle-wakeup transition
    /// so wakeup frames do not stack a large keyframe onto the DVFS clock ramp-up burst.
    public func shouldDeferPeriodicKeyframe(at now: TimeInterval) -> Bool {
        guard now.isFinite, dvfsRampStartUptime.isFinite else { return false }
        let elapsed = now - dvfsRampStartUptime
        return elapsed >= 0.0 && elapsed < 0.25
    }

    /// Consumes a one-shot recovery keyframe signal raised when RTT recovers from severe congestion.
    public mutating func consumeRecoveryKeyframeRequest() -> Bool {
        guard needsRecoveryKeyframe else { return false }
        needsRecoveryKeyframe = false
        return true
    }

    public mutating func observeRTT(_ rttMs: Double, at now: TimeInterval) {
        guard rttMs.isFinite, now.isFinite else { return }
        lastRTTMs = rttMs

        if rttMs > 180.0 {
            highRTTStreak += 1
            mildRTTStreak = 0
            healthyStreak = 0
            if highRTTStreak >= 2 {
                cooldownUntil = max(cooldownUntil, now + 0.12)
                lastCongestionEventUptime = now
                wasInSevereCongestion = true
                applyMultiplicativeBitrateCut(factor: 0.80, minInterval: 0.8, at: now)
                stepDownFPSCap(minInterval: 1.5, at: now)
            }
        } else if rttMs > 100.0 {
            highRTTStreak = 0
            mildRTTStreak += 1
            healthyStreak = 0
            if mildRTTStreak >= 2 {
                lastCongestionEventUptime = now
                applyMultiplicativeBitrateCut(factor: 0.85, minInterval: 1.0, at: now)
            }
        } else if rttMs < 70.0 {
            if wasInSevereCongestion {
                needsRecoveryKeyframe = true
                wasInSevereCongestion = false
            }
            highRTTStreak = 0
            mildRTTStreak = 0
            healthyStreak += 1
            if healthyStreak >= 3 && (now - lastCongestionEventUptime) >= 3.0 {
                if (now - lastBitrateAdjustUptime) >= 1.5 && targetBitrateBps < maxBitrateBps {
                    targetBitrateBps = min(maxBitrateBps, targetBitrateBps + 50_000)
                    lastBitrateAdjustUptime = now
                }
                let midpointBitrate = (minBitrateBps + maxBitrateBps) / 2
                if effectiveFPSCap < maxTargetFPS && targetBitrateBps >= midpointBitrate {
                    stepUpFPSCap(minInterval: 4.0, at: now)
                }
            }
        } else {
            highRTTStreak = 0
            mildRTTStreak = 0
        }
    }

    public mutating func recordTransientSendDrop(at now: TimeInterval) {
        consecutiveTransientDrops += 1
        let backoff = min(0.25, 0.04 * Double(consecutiveTransientDrops))
        cooldownUntil = max(cooldownUntil, now + backoff)
        lastCongestionEventUptime = now
        healthyStreak = 0
        wasInSevereCongestion = true
        applyMultiplicativeBitrateCut(factor: 0.80, minInterval: 0.5, at: now)
        if consecutiveTransientDrops >= 2 {
            stepDownFPSCap(minInterval: 1.2, at: now)
        }
    }

    /// Detects consecutive oversized encoded frames and trims bitrate cleanly before AP queue overflows.
    public mutating func recordEncodedFrame(packetCount: Int, isKeyframe: Bool, at now: TimeInterval) {
        let oversized = isKeyframe ? (packetCount > maxKeyframePackets) : (packetCount > maxPFramePackets)
        if oversized {
            oversizedFrameStreak += 1
            if oversizedFrameStreak >= 2 {
                oversizedFrameStreak = 0
                lastCongestionEventUptime = now
                healthyStreak = 0
                applyMultiplicativeBitrateCut(factor: 0.85, minInterval: 1.0, at: now)
            }
        } else {
            oversizedFrameStreak = 0
        }
    }

    public mutating func recordFrameSent() {
        consecutiveTransientDrops = 0
    }

    public mutating func shouldSendFrame(at now: TimeInterval) -> Bool {
        if now < cooldownUntil {
            skippedCongestionFrames += 1
            return false
        }
        // Only enforce congestion FPS pacing when downshifted below the user's configured maxTargetFPS.
        if effectiveFPSCap < maxTargetFPS, lastAcceptedFrameUptime.isFinite {
            let minSpacing = (1.0 / Double(max(1, effectiveFPSCap))) * 0.90
            if (now - lastAcceptedFrameUptime) < minSpacing {
                skippedCongestionFrames += 1
                return false
            }
        }
        if lastAcceptedFrameUptime.isFinite && (now - lastAcceptedFrameUptime) > 0.25 {
            dvfsRampStartUptime = now
        }
        lastAcceptedFrameUptime = now
        return true
    }

    // MARK: - Private AIMD & Stepwise Cap Helpers

    private mutating func applyMultiplicativeBitrateCut(factor: Double, minInterval: TimeInterval, at now: TimeInterval) {
        guard (now - lastBitrateAdjustUptime) >= minInterval else { return }
        let reduced = Int((Double(targetBitrateBps) * factor).rounded())
        let clamped = max(minBitrateBps, reduced)
        if clamped != targetBitrateBps {
            targetBitrateBps = clamped
            lastBitrateAdjustUptime = now
        }
    }

    private mutating func stepDownFPSCap(minInterval: TimeInterval, at now: TimeInterval) {
        guard (now - lastFPSAdjustUptime) >= minInterval else { return }
        let floorFPS = min(Self.fpsLadder[0], maxTargetFPS)
        guard effectiveFPSCap > floorFPS else { return }
        // Step down to the highest ladder rung strictly below effectiveFPSCap.
        var nextFPS = floorFPS
        for rung in Self.fpsLadder where rung < effectiveFPSCap {
            nextFPS = max(nextFPS, rung)
        }
        if nextFPS != effectiveFPSCap {
            effectiveFPSCap = nextFPS
            lastFPSAdjustUptime = now
        }
    }

    private mutating func stepUpFPSCap(minInterval: TimeInterval, at now: TimeInterval) {
        guard (now - lastFPSAdjustUptime) >= minInterval else { return }
        guard effectiveFPSCap < maxTargetFPS else { return }
        // Step up to the lowest ladder rung strictly above effectiveFPSCap, capped by maxTargetFPS.
        var nextFPS = maxTargetFPS
        for rung in Self.fpsLadder where rung > effectiveFPSCap {
            nextFPS = min(maxTargetFPS, rung)
            break
        }
        if nextFPS != effectiveFPSCap {
            effectiveFPSCap = nextFPS
            lastFPSAdjustUptime = now
        }
    }
}
