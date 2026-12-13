import ERideDomain
import Foundation
import XCTest
@testable import ERideCore

final class AnimatorAndBoostTests: XCTestCase {
    func testDisplayTelemetryAnimatorCriticallyDampedSpringAndFastControllerTracking() {
        let animator = DisplayTelemetryAnimator()

        // 1. GPS/IMU jump glides monotonically without overshoot or instant teleport
        let start = UnifiedRideSnapshot(
            primaryOrigin: TelemetryOrigin(domain: .phoneSensor, pluginID: "gps", displayLabel: "GPS"),
            speedKmh: 0.0,
            longitudinalG: 0.0
        )
        _ = animator.step(target: start, dt: 1.0 / 30.0)

        let jumped = UnifiedRideSnapshot(
            primaryOrigin: TelemetryOrigin(domain: .phoneSensor, pluginID: "gps", displayLabel: "GPS"),
            speedKmh: 36.0,
            longitudinalG: 0.4
        )
        var prevSpeed = 0.0
        for stepIdx in 1...40 {
            let out = animator.step(target: jumped, dt: 1.0 / 30.0)
            let s = out.speedKmh ?? -1
            if stepIdx == 1 {
                XCTAssertLessThan(s, 10.0, "GPS jump must glide across multiple frames instead of teleporting")
            }
            XCTAssertGreaterThanOrEqual(s + 1e-6, prevSpeed, "Critically-damped spring must not oscillate backwards")
            XCTAssertLessThanOrEqual(s, 36.05, "Critically-damped spring must not overshoot target speed")
            prevSpeed = s
        }
        XCTAssertEqual(prevSpeed, 36.0, accuracy: 0.5)

        // 2. Controller source tracks crisply (~22ms tau) and preserves nil optionality when absent
        animator.reset()
        let ctrlInit = UnifiedRideSnapshot(
            primaryOrigin: TelemetryOrigin(domain: .controller, pluginID: "ctrl", displayLabel: "CTRL"),
            speedKmh: 20.0,
            powerWatts: 1000.0
        )
        _ = animator.step(target: ctrlInit, dt: 1.0 / 30.0)
        let ctrlNext = UnifiedRideSnapshot(
            primaryOrigin: TelemetryOrigin(domain: .controller, pluginID: "ctrl", displayLabel: "CTRL"),
            speedKmh: 30.0,
            powerWatts: 2200.0
        )
        let fastOut = animator.step(target: ctrlNext, dt: 0.05)
        XCTAssertGreaterThan(fastOut.speedKmh ?? 0, 28.0)

        // 3. Non-finite inputs stay finite
        let bad = UnifiedRideSnapshot(speedKmh: .nan, powerWatts: .infinity, leanAngleDeg: -.infinity, longitudinalG: .nan)
        let safeOut = animator.step(target: bad, dt: .nan)
        XCTAssertNil(safeOut.speedKmh)
        XCTAssertNil(safeOut.powerWatts)
    }

    func testBoostEngineAlgorithmicTriggerDrainAndHardwareMode() {
        let engine = BoostEngine(config: BoostEngineConfig(isEnabled: false))
        let off = engine.step(nowUptime: 1.0, speedKmh: 50, powerWatts: 3000, longitudinalG: 0.5)
        XCTAssertFalse(off.isEnabled)
        XCTAssertFalse(off.isActive)

        engine.updateConfig(BoostEngineConfig(isEnabled: true, triggerMode: .algorithmOnly, sensitivity: .aggressive, virtualTankEnabled: true, colorId: "purple", strobeDelaySec: 0.4))
        var triggered = false
        for i in 0..<45 {
            let t = 2.0 + Double(i) * 0.05
            let r = engine.step(nowUptime: t, speedKmh: 45, powerWatts: 2400, longitudinalG: 0.35)
            if r.isActive {
                triggered = true
                XCTAssertEqual(r.colorId, "purple")
                XCTAssertEqual(r.strobeDelaySec, 0.4, accuracy: 0.001)
            }
        }
        XCTAssertTrue(triggered, "Sustained high power should engage algorithmic boost")

        // Hardware-only mode responds directly to hardware flag
        engine.updateConfig(BoostEngineConfig(isEnabled: true, triggerMode: .hardwareOnly))
        let hwOn = engine.step(nowUptime: 10.0, speedKmh: 30, powerWatts: 500, longitudinalG: 0.0, hardwareBoostActive: true, hardwareTankPercent: 64.0)
        XCTAssertTrue(hwOn.isActive)
        XCTAssertEqual(hwOn.levelPercent, 64.0, accuracy: 0.5)
        let hwOff = engine.step(nowUptime: 10.1, speedKmh: 60, powerWatts: 3500, longitudinalG: 0.8, hardwareBoostActive: false, hardwareTankPercent: 64.0)
        XCTAssertFalse(hwOff.isActive)
    }

    func testAppPreferencesStoreFavoritesHiDPIAndBoostPersistence() {
        let suiteName = "com.eridekit.tests.prefs.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = AppPreferencesStore(defaults: defaults)
        XCTAssertTrue(store.phoneDashboardHiDPIEnabled)
        XCTAssertFalse(store.boostEnabled)
        XCTAssertTrue(store.favoriteThemeIDs.isEmpty)

        XCTAssertTrue(store.toggleFavoriteTheme("cockpit"))
        XCTAssertTrue(store.isFavoriteTheme("cockpit"))
        XCTAssertTrue(store.toggleFavoriteTheme("navhud"))
        XCTAssertEqual(store.favoriteThemeIDs, ["navhud", "cockpit"])
        XCTAssertFalse(store.toggleFavoriteTheme("cockpit"))
        XCTAssertEqual(store.favoriteThemeIDs, ["navhud"])

        store.phoneDashboardHiDPIEnabled = false
        store.boostEnabled = true
        store.boostColorID = "crimson"
        store.boostStrobeDelaySec = 0.8

        let reloaded = AppPreferencesStore(defaults: defaults)
        XCTAssertEqual(reloaded.favoriteThemeIDs, ["navhud"])
        XCTAssertFalse(reloaded.phoneDashboardHiDPIEnabled)
        XCTAssertTrue(reloaded.boostEnabled)
        XCTAssertEqual(reloaded.boostColorID, "crimson")
        XCTAssertEqual(reloaded.boostStrobeDelaySec, 0.8, accuracy: 0.001)
    }
}
