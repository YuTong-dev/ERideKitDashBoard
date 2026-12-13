import ERideDomain
import Foundation

public enum BoostTriggerMode: String, CaseIterable, Codable, Equatable, Sendable {
    case auto
    case algorithmOnly
    case hardwareOnly
}

public enum BoostSensitivity: String, CaseIterable, Codable, Equatable, Sendable {
    case gentle
    case balanced
    case aggressive
    case extreme

    var powerThresholdFrac: Double {
        switch self {
        case .gentle:     return 0.88
        case .balanced:   return 0.78
        case .aggressive: return 0.68
        case .extreme:    return 0.56
        }
    }

    var gThreshold: Double {
        switch self {
        case .gentle:     return 0.42
        case .balanced:   return 0.32
        case .aggressive: return 0.24
        case .extreme:    return 0.18
        }
    }
}

public struct BoostEngineConfig: Codable, Equatable, Sendable {
    public var isEnabled: Bool
    public var triggerMode: BoostTriggerMode
    public var sensitivity: BoostSensitivity
    public var virtualTankEnabled: Bool
    public var colorId: String
    public var strobeDelaySec: Double

    public init(
        isEnabled: Bool = false,
        triggerMode: BoostTriggerMode = .auto,
        sensitivity: BoostSensitivity = .balanced,
        virtualTankEnabled: Bool = true,
        colorId: String = "cyan",
        strobeDelaySec: Double = 0.0
    ) {
        self.isEnabled = isEnabled
        self.triggerMode = triggerMode
        self.sensitivity = sensitivity
        self.virtualTankEnabled = virtualTankEnabled
        self.colorId = colorId.isEmpty ? "cyan" : colorId
        self.strobeDelaySec = strobeDelaySec.isFinite ? max(0, min(3.0, strobeDelaySec)) : 0.0
    }
}

/// Cross-power adaptive boost / overdrive state machine (Pure Foundation, vendor-neutral).
/// Supports hardware boost registers (when provided by a vehicle plugin) and adaptive algorithmic
/// overdrive across commuter and high-power controller builds.
public final class BoostEngine: @unchecked Sendable {
    private let lock = NSLock()
    private var config: BoostEngineConfig
    private var lastUptime: TimeInterval = -1
    private var peakObservedWatts: Double = 1500.0
    private var virtualTankPercent: Double = 100.0
    private var sustainElapsed: Double = 0
    private var releaseHoldRemaining: Double = 0
    private var isAlgorithmActive: Bool = false
    private var smoothedIntensity: Double = 0

    public init(config: BoostEngineConfig = BoostEngineConfig()) {
        self.config = config
    }

    public func updateConfig(_ newConfig: BoostEngineConfig) {
        lock.withLock {
            config = newConfig
            if !newConfig.isEnabled {
                isAlgorithmActive = false
                sustainElapsed = 0
                releaseHoldRemaining = 0
                smoothedIntensity = 0
            }
        }
    }

    public func reset() {
        lock.withLock {
            lastUptime = -1
            peakObservedWatts = 1500.0
            virtualTankPercent = 100.0
            sustainElapsed = 0
            releaseHoldRemaining = 0
            isAlgorithmActive = false
            smoothedIntensity = 0
        }
    }

    public func step(
        nowUptime: TimeInterval,
        speedKmh: Double?,
        powerWatts: Double?,
        longitudinalG: Double?,
        hardwareBoostActive: Bool? = nil,
        hardwareTankPercent: Double? = nil
    ) -> BoostReading {
        lock.withLock {
            let cfg = config
            guard cfg.isEnabled else {
                return BoostReading(isEnabled: false, colorId: cfg.colorId, strobeDelaySec: cfg.strobeDelaySec)
            }

            let safeNow = nowUptime.isFinite ? nowUptime : max(0, lastUptime)
            let dt: Double
            if lastUptime < 0 || safeNow <= lastUptime || (safeNow - lastUptime) > 2.0 {
                dt = 1.0 / 30.0
            } else {
                dt = max(0.004, min(0.2, safeNow - lastUptime))
            }
            lastUptime = safeNow

            let speed = speedKmh.flatMap { $0.isFinite ? max(0, $0) : nil } ?? 0
            let hasPower = powerWatts?.isFinite == true
            let watts = powerWatts.flatMap { $0.isFinite ? $0 : nil } ?? 0
            let lonG = longitudinalG.flatMap { $0.isFinite ? $0 : nil } ?? 0

            // Hardware boost path (when available and permitted by triggerMode)
            if cfg.triggerMode != .algorithmOnly, let hwActive = hardwareBoostActive {
                let tankPct = hardwareTankPercent.flatMap { $0.isFinite ? max(0, min(100, $0)) : nil } ?? (hwActive ? 80 : 100)
                let intensity = hwActive ? 1.0 : 0.0
                return BoostReading(
                    isEnabled: true,
                    hasTank: hardwareTankPercent != nil,
                    isOpen: tankPct > 10.0,
                    isActive: hwActive,
                    levelPercent: tankPct,
                    intensity: intensity,
                    isHardwareSource: true,
                    colorId: cfg.colorId,
                    strobeDelaySec: cfg.strobeDelaySec
                )
            }

            if cfg.triggerMode == .hardwareOnly {
                return BoostReading(
                    isEnabled: true,
                    hasTank: false,
                    isOpen: false,
                    isActive: false,
                    levelPercent: 0,
                    intensity: 0,
                    isHardwareSource: true,
                    colorId: cfg.colorId,
                    strobeDelaySec: cfg.strobeDelaySec
                )
            }

            // Algorithmic cross-power boost path
            if hasPower && watts > peakObservedWatts {
                peakObservedWatts = watts
            }
            let powerFrac = hasPower ? max(0, min(1.5, watts / max(500.0, peakObservedWatts))) : 0
            let burstDemand: Double
            if hasPower {
                let thr = cfg.sensitivity.powerThresholdFrac
                burstDemand = (speed >= 8.0 && watts > 300.0 && powerFrac >= thr)
                    ? max(0, min(1, (powerFrac - thr) / max(0.05, 1.0 - thr)))
                    : 0
            } else {
                let thr = cfg.sensitivity.gThreshold
                burstDemand = (speed >= 8.0 && lonG >= thr)
                    ? max(0, min(1, (lonG - thr) / max(0.08, 0.70 - thr)))
                    : 0
            }

            let tankCanIgnite = !cfg.virtualTankEnabled || virtualTankPercent >= 22.0
            let tankCanSustain = !cfg.virtualTankEnabled || virtualTankPercent >= 2.0

            if isAlgorithmActive {
                if burstDemand > 0.05 && tankCanSustain && speed >= 5.0 {
                    releaseHoldRemaining = 0.45
                } else {
                    releaseHoldRemaining = max(0, releaseHoldRemaining - dt)
                    if releaseHoldRemaining <= 0 || !tankCanSustain || speed < 3.0 {
                        isAlgorithmActive = false
                    }
                }
            } else {
                if burstDemand > 0.15 && tankCanIgnite {
                    sustainElapsed += dt
                    if sustainElapsed >= 0.35 {
                        isAlgorithmActive = true
                        releaseHoldRemaining = 0.60
                        sustainElapsed = 0
                    }
                } else {
                    sustainElapsed = max(0, sustainElapsed - dt * 1.5)
                }
            }

            if cfg.virtualTankEnabled {
                if isAlgorithmActive {
                    virtualTankPercent = max(0, virtualTankPercent - dt * 11.5)
                } else {
                    let regenBonus = (hasPower && watts < -80.0) ? 14.0 : 0.0
                    virtualTankPercent = min(100.0, virtualTankPercent + dt * (6.5 + regenBonus))
                }
            } else {
                virtualTankPercent = 100.0
            }

            let targetIntensity = isAlgorithmActive ? max(0.75, min(1.0, 0.75 + 0.25 * burstDemand)) : 0.0
            let alpha = 1.0 - exp(-dt / (isAlgorithmActive ? 0.12 : 0.22))
            smoothedIntensity += (targetIntensity - smoothedIntensity) * alpha
            if !isAlgorithmActive && smoothedIntensity < 0.01 {
                smoothedIntensity = 0
            }

            return BoostReading(
                isEnabled: true,
                hasTank: cfg.virtualTankEnabled,
                isOpen: tankCanIgnite,
                isActive: isAlgorithmActive,
                levelPercent: virtualTankPercent,
                intensity: smoothedIntensity,
                isHardwareSource: false,
                colorId: cfg.colorId,
                strobeDelaySec: cfg.strobeDelaySec
            )
        }
    }
}
