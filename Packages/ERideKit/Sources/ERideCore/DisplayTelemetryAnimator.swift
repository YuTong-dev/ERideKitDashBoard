import ERideDomain
import Foundation

/// Critically-damped display-layer telemetry animator separating raw arbitrated sensor truth
/// from silky visual gauge presentation.
///
/// - External motor controller: ultra-crisp 22 ms first-order tracking.
/// - Direct vehicle head BLE: low-latency 40 ms first-order tracking.
/// - Phone GPS/IMU, Demo, or mid-ride source switch: exact analytical critically-damped
///   second-order spring (`zeta = 1.0`, zero overshoot) with slew ceiling so sudden GPS jumps
///   glide across multiple frames instead of teleporting bars/needles.
public final class DisplayTelemetryAnimator: @unchecked Sendable {
    private let lock = NSLock()
    private var initialized = false
    private var displayedSpeedKmh: Double = 0
    private var speedVelocityKmhPerSec: Double = 0
    private var displayedG: Double = 0
    private var displayedPowerWatts: Double?
    private var displayedLeanDeg: Double = 0
    private var lastSpeedDomain: TelemetryDomain?
    private var sourceBlendRemaining: TimeInterval = 0

    /// Natural angular frequency (rad/s) for critically-damped GPS+IMU speed spring.
    public var speedSpringOmega: Double = 14.5
    /// Visual sweep ceilings (km/h per second) for GPS+IMU anti-jump spring.
    public var maxSpeedSlewUpKmhPerSec: Double = 46.0
    public var maxSpeedSlewDownKmhPerSec: Double = 60.0
    /// Low-latency first-order smoothing time constants (seconds) for direct vehicle / controller telemetry.
    public var vehicleHeadSpeedTau: Double = 0.040
    public var controllerSpeedTau: Double = 0.022
    /// Motor power attack/release time constants (seconds).
    public var powerAttackTau: Double = 0.035
    public var powerReleaseTau: Double = 0.160

    public init() {}

    public func reset() {
        lock.withLock {
            initialized = false
            displayedSpeedKmh = 0
            speedVelocityKmhPerSec = 0
            displayedG = 0
            displayedPowerWatts = nil
            displayedLeanDeg = 0
            lastSpeedDomain = nil
            sourceBlendRemaining = 0
        }
    }

    /// Advances display smoothing by `dt` seconds toward `target` and returns a presentation copy.
    /// Preserves `nil` optionality on `speedKmh` and `powerWatts` when no live source owns them.
    public func step(target: UnifiedRideSnapshot, dt rawDt: TimeInterval) -> UnifiedRideSnapshot {
        lock.withLock {
            let dt = rawDt.isFinite ? min(max(rawDt, 0.004), 0.12) : (1.0 / 30.0)
            let speedDomain = target.ownership[.speed]?.domain ?? target.primaryOrigin?.domain ?? (target.isSimulated ? .simulator : .phoneSensor)

            let hasSpeed = target.speedKmh?.isFinite == true
            let targetSpeed = target.speedKmh.flatMap { $0.isFinite ? max(0, $0) : nil } ?? 0
            let targetG = target.longitudinalG.flatMap { $0.isFinite ? $0 : nil } ?? 0
            let targetPower = target.powerWatts.flatMap { $0.isFinite ? $0 : nil }
            let targetLean = target.leanAngleDeg.flatMap { $0.isFinite ? $0 : nil } ?? 0

            if !initialized {
                initialized = true
                displayedSpeedKmh = targetSpeed
                speedVelocityKmhPerSec = 0
                displayedG = targetG
                displayedPowerWatts = targetPower
                displayedLeanDeg = targetLean
                lastSpeedDomain = speedDomain
                sourceBlendRemaining = 0
                var initialOut = target
                initialOut.speedKmh = hasSpeed ? targetSpeed : nil
                initialOut.longitudinalG = (target.longitudinalG?.isFinite == true) ? targetG : nil
                initialOut.powerWatts = targetPower
                initialOut.leanAngleDeg = (target.leanAngleDeg?.isFinite == true) ? targetLean : nil
                return initialOut
            }

            let prevDisplayed = displayedSpeedKmh
            if let prevDomain = lastSpeedDomain, prevDomain != speedDomain {
                speedVelocityKmhPerSec = 0
                if abs(targetSpeed - displayedSpeedKmh) > 2.5 {
                    sourceBlendRemaining = 0.22
                } else {
                    sourceBlendRemaining = 0
                }
            }
            lastSpeedDomain = speedDomain

            let isDirectHardware = (speedDomain == .controller || speedDomain == .vehicleHead)
            if isDirectHardware && sourceBlendRemaining <= 0 {
                let tau = (speedDomain == .controller) ? controllerSpeedTau : vehicleHeadSpeedTau
                let alpha = 1.0 - exp(-dt / max(0.005, tau))
                displayedSpeedKmh = max(0, displayedSpeedKmh + (targetSpeed - displayedSpeedKmh) * alpha)
                speedVelocityKmhPerSec = (displayedSpeedKmh - prevDisplayed) / dt
                if targetSpeed < 0.4 && displayedSpeedKmh < 1.5 {
                    displayedSpeedKmh = 0
                    speedVelocityKmhPerSec = 0
                }
            } else {
                if sourceBlendRemaining > 0 {
                    sourceBlendRemaining = max(0, sourceBlendRemaining - dt)
                    if abs(targetSpeed - displayedSpeedKmh) < 1.0 {
                        sourceBlendRemaining = 0
                    }
                }
                let error = targetSpeed - displayedSpeedKmh
                let w = speedSpringOmega
                let expFactor = exp(-w * dt)
                let c1 = -error
                let c2 = speedVelocityKmhPerSec - w * error
                let newError = -(c1 + c2 * dt) * expFactor
                var proposedSpeed = targetSpeed - newError
                var proposedVel = (c2 - w * (c1 + c2 * dt)) * expFactor

                let delta = proposedSpeed - displayedSpeedKmh
                let maxUp = maxSpeedSlewUpKmhPerSec * dt
                let maxDown = maxSpeedSlewDownKmhPerSec * dt
                if delta > maxUp {
                    proposedSpeed = displayedSpeedKmh + maxUp
                    proposedVel = maxSpeedSlewUpKmhPerSec
                } else if delta < -maxDown {
                    proposedSpeed = displayedSpeedKmh - maxDown
                    proposedVel = -maxSpeedSlewDownKmhPerSec
                }

                displayedSpeedKmh = max(0, proposedSpeed)
                speedVelocityKmhPerSec = proposedVel

                if targetSpeed < 0.6 && displayedSpeedKmh < 0.9 {
                    displayedSpeedKmh = 0
                    speedVelocityKmhPerSec = 0
                }
            }

            let gAlpha = 1.0 - exp(-dt / 0.07)
            displayedG += (targetG - displayedG) * gAlpha

            if let tp = targetPower {
                if let cp = displayedPowerWatts {
                    let tau = tp > cp ? powerAttackTau : powerReleaseTau
                    let pAlpha = 1.0 - exp(-dt / max(0.005, tau))
                    displayedPowerWatts = cp + (tp - cp) * pAlpha
                } else {
                    displayedPowerWatts = tp
                }
            } else {
                displayedPowerWatts = nil
            }

            let leanAlpha = 1.0 - exp(-dt / 0.06)
            displayedLeanDeg += (targetLean - displayedLeanDeg) * leanAlpha

            var out = target
            out.speedKmh = hasSpeed ? displayedSpeedKmh : nil
            out.longitudinalG = (target.longitudinalG?.isFinite == true) ? displayedG : nil
            out.powerWatts = displayedPowerWatts
            out.leanAngleDeg = (target.leanAngleDeg?.isFinite == true) ? displayedLeanDeg : nil
            return out
        }
    }
}
