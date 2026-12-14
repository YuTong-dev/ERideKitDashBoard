import ERideDomain
import Foundation

/// Adaptive render frame gate that throttles idle frames at standstill (3 FPS static, 6 FPS ambient)
/// to avoid H.264 queue backlog while instantly waking up to 120 FPS on throttle, speed, UI events,
/// gear shifts, navigation transitions, weather banners, or boost decay tails.
public struct DashboardFrameGate: Sendable {
    public static let minFPS = 1
    public static let maxFPS = 120

    private struct VisualStateKey: Equatable, Sendable {
        var themeID: String
        var speedTenth: Int
        var powerBucket: Int
        var gBucket: Int
        var batteryBucket: Int
        var rangeTenth: Int
        var navStatus: NavigationStatus?
        var navManeuver: NavigationManeuverKind?
        var navTurnDistBucket: Int
        var navBackdropToken: Int
        var weatherKey: String
        var gearKey: String
        var boostActive: Bool
        var boostBucket: Int
        var wallpaperActive: Bool
    }

    private var lastAllowedUptime: TimeInterval = -Double.infinity
    private var lastForcedWakeUptime: TimeInterval = -Double.infinity
    private var lastEffectiveInterval: TimeInterval = 1.0 / 15.0
    private var lastVisualKey: VisualStateKey?
    private var lastPowerActiveUptime: TimeInterval = -Double.infinity
    private var lastBoostActiveUptime: TimeInterval = -Double.infinity
    private var lastGearKey: String = ""
    private var lastGearChangeUptime: TimeInterval = -Double.infinity
    private var lastNavActive: Bool = false
    private var lastNavChangeUptime: TimeInterval = -Double.infinity

    public init() {}

    public mutating func reset() {
        lastAllowedUptime = -Double.infinity
        lastForcedWakeUptime = -Double.infinity
        lastEffectiveInterval = 1.0 / 15.0
        lastVisualKey = nil
        lastPowerActiveUptime = -Double.infinity
        lastBoostActiveUptime = -Double.infinity
        lastGearKey = ""
        lastGearChangeUptime = -Double.infinity
        lastNavActive = false
        lastNavChangeUptime = -Double.infinity
    }

    public mutating func wakeImmediately(at now: TimeInterval) {
        guard now.isFinite else { return }
        lastForcedWakeUptime = now
    }

    /// Computes a beat-jitter-free delay until the next frame deadline relative to `now`,
    /// bounded cleanly for both active high-FPS streaming and low-power idle wakeup polling.
    public func nextFrameDelay(
        at now: TimeInterval,
        minDelay: TimeInterval = 0.002,
        maxIdlePollDelay: TimeInterval = 0.050
    ) -> TimeInterval {
        guard now.isFinite, lastAllowedUptime.isFinite, lastEffectiveInterval.isFinite, lastEffectiveInterval > 0 else {
            return minDelay
        }
        let targetDeadline = lastAllowedUptime + lastEffectiveInterval
        let remaining = targetDeadline - now
        if remaining <= minDelay {
            return minDelay
        }
        // For active frame rates (>= 10 FPS), sleep straight to the exact next frame boundary
        // so 15/20/24/30/60 FPS schedules have zero 16ms beat jitter. For low idle rates (< 10 FPS),
        // cap sleep at `maxIdlePollDelay` so sudden telemetry changes still wake promptly.
        if lastEffectiveInterval <= 0.105 {
            return min(remaining, lastEffectiveInterval)
        }
        return min(remaining, max(minDelay, maxIdlePollDelay))
    }

    /// Legacy scalar frame gate preserved for 100% E2E compatibility.
    public mutating func shouldRenderFrame(
        at now: TimeInterval,
        targetFPS: Int,
        idleGateEnabled: Bool,
        speedKmh: Double?,
        powerWatts: Double?,
        themeHasAmbientAnimation: Bool
    ) -> Bool {
        guard now.isFinite else { return false }

        let clampedFPS = max(Self.minFPS, min(Self.maxFPS, targetFPS))
        let speed = speedKmh.flatMap { $0.isFinite ? $0 : nil } ?? 0
        let power = powerWatts.flatMap { $0.isFinite ? $0 : nil } ?? 0

        let isActive = !idleGateEnabled
            || speed >= 0.6
            || abs(power) >= 80.0
            || (now - lastForcedWakeUptime) < 2.0

        let effectiveFPS: Double
        if isActive {
            effectiveFPS = Double(clampedFPS)
        } else {
            effectiveFPS = themeHasAmbientAnimation
                ? min(Double(clampedFPS), 6.0)
                : min(Double(clampedFPS), 3.0)
        }

        let interval = 1.0 / effectiveFPS
        lastEffectiveInterval = interval
        guard now - lastAllowedUptime >= interval * 0.92 else { return false }
        lastAllowedUptime = now
        return true
    }

    /// Visual-state-aware frame gate keeping full FPS across gear shifts (0.9s), peak-hold power decay (1.8s),
    /// boost fade-out (0.85s), navigation mount/unmount transitions (0.65s), and active weather banners.
    public mutating func shouldRenderVisualState(
        at now: TimeInterval,
        targetFPS: Int,
        idleGateEnabled: Bool,
        snapshot: UnifiedRideSnapshot,
        themeID: String,
        themeHasAmbientAnimation: Bool,
        antiPreempt: Bool = false
    ) -> Bool {
        guard now.isFinite else { return false }

        let speed = snapshot.speedKmh.flatMap { $0.isFinite ? max(0, $0) : nil } ?? 0
        let power = snapshot.powerWatts.flatMap { $0.isFinite ? $0 : nil } ?? 0
        if abs(power) >= 25.0 { lastPowerActiveUptime = now }

        let boostNow = snapshot.boost.isEnabled && snapshot.boost.isActive
        if boostNow { lastBoostActiveUptime = now }

        let gearKey = snapshot.vehicleGear.hasData ? "\(snapshot.vehicleGear.label)#\(snapshot.vehicleGear.rawValue ?? -1)" : ""
        if !lastGearKey.isEmpty && gearKey != lastGearKey {
            lastGearChangeUptime = now
        }
        lastGearKey = gearKey

        let navActive = isNavigationSessionActive(snapshot.navigation)
        if navActive != lastNavActive {
            lastNavChangeUptime = now
        }
        lastNavActive = navActive

        let weatherActive = (snapshot.weather?.bannerAlpha(atUptime: now) ?? 0) > 0.01
        let visualKey = VisualStateKey(
            themeID: themeID,
            speedTenth: roundInt(speed * 10.0),
            powerBucket: roundInt(power / 15.0),
            gBucket: abs(snapshot.longitudinalG ?? 0) > 0.08 ? roundInt((snapshot.longitudinalG ?? 0) * 20.0) : 0,
            batteryBucket: snapshot.batteryPercent.map { roundInt($0) } ?? -1,
            rangeTenth: snapshot.estimatedRangeKm.map { roundInt($0 * 10.0) } ?? -1,
            navStatus: snapshot.navigation?.status,
            navManeuver: snapshot.navigation?.maneuver,
            navTurnDistBucket: roundInt((snapshot.navigation?.distanceToManeuverMeters ?? 0) / 5.0),
            navBackdropToken: snapshot.navigation?.mapBackdropToken ?? 0,
            weatherKey: weatherActive ? (snapshot.weather?.alertText ?? "") : "",
            gearKey: gearKey,
            boostActive: boostNow,
            boostBucket: roundInt(snapshot.boost.levelPercent / 2.0),
            wallpaperActive: snapshot.wallpaper.hasWallpaper
        )

        let stateChanged = (visualKey != lastVisualKey)
        let inTransitionTail = (now - lastPowerActiveUptime) < 1.8
            || (now - lastBoostActiveUptime) < 0.85
            || (now - lastGearChangeUptime) < 0.90
            || (now - lastNavChangeUptime) < 0.65
            || weatherActive

        if stateChanged || inTransitionTail {
            lastForcedWakeUptime = max(lastForcedWakeUptime, now)
        }

        let clampedFPS = max(Self.minFPS, min(Self.maxFPS, targetFPS))
        let isActive = !idleGateEnabled
            || speed >= 0.6
            || abs(power) >= 80.0
            || stateChanged
            || inTransitionTail
            || (now - lastForcedWakeUptime) < 2.0

        let effectiveFPS: Double
        if isActive {
            effectiveFPS = Double(clampedFPS)
        } else if themeHasAmbientAnimation {
            effectiveFPS = min(Double(clampedFPS), 12.5)
        } else if antiPreempt {
            effectiveFPS = min(Double(clampedFPS), 5.0)
        } else {
            effectiveFPS = min(Double(clampedFPS), 3.0)
        }

        let interval = 1.0 / effectiveFPS
        lastEffectiveInterval = interval
        guard now - lastAllowedUptime >= interval * 0.92 else { return false }
        lastAllowedUptime = now
        lastVisualKey = visualKey
        return true
    }
}
