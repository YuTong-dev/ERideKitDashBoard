import ERideDomain
import Foundation

/// Vendor-neutral telemetry source classification for reactive canvas themes and hot themes.
public enum CanvasTelemetrySource: String, Equatable, Hashable, Sendable {
    case demo
    case gpsIMU
    case vehicleBLE
    case externalController

    public var isDirectBLE: Bool {
        self == .vehicleBLE || self == .externalController
    }
}

/// Vendor-neutral battery source classification for reactive canvas themes.
public enum CanvasBatterySourceKind: String, Equatable, Hashable, Sendable {
    case none
    case demo
    case vehicleBLE
    case smartBMS
    case passiveBLE
    case voltageEstimated
}

/// Weather snapshot projection with wall-clock `alertSinceSec` aligned to `snapshotClockSec(s)`.
public struct CanvasWeatherSnapshot: Equatable, Sendable {
    public let conditionText: String
    public let temperatureC: Double?
    public let rainAlert: Int
    public let alertText: String
    public let alertSinceSec: Double

    public var hasData: Bool {
        !conditionText.isEmpty || temperatureC != nil
    }

    public init(
        conditionText: String = "",
        temperatureC: Double? = nil,
        rainAlert: Int = 0,
        alertText: String = "",
        alertSinceSec: Double = 0.0
    ) {
        self.conditionText = conditionText
        self.temperatureC = temperatureC
        self.rainAlert = rainAlert
        self.alertText = alertText
        self.alertSinceSec = alertSinceSec
    }
}

/// Unified, finite-sanitized read-only telemetry projection consumed by all `DashCanvas` themes
/// and `ERideThemeEngine` host bindings.
///
/// Bridges `ERideDomain.UnifiedRideSnapshot` + `RenderSignals` while preserving honest `hasSpeed`
/// / `nil` semantics and rebasing monotonic `alertSinceUptime` into `timeIntervalSinceReferenceDate`.
public struct CanvasTelemetrySnapshot: Equatable, Sendable {
    public var speedKmh: Double
    public var hasSpeedData: Bool
    public var maxSpeedKmh: Double
    public var avgSpeedKmh: Double
    public var tripDistanceKm: Double
    public var tripDurationSec: TimeInterval
    public var vehicleTripDistanceKm: Double?
    public var vehicleRunningTimeSec: TimeInterval?
    public var altitudeMeters: Double
    public var headingDegrees: Double
    public var gpsAccuracyMeters: Double
    public var hasGPSFix: Bool
    public var longitudinalG: Double
    public var hasLongitudinalG: Bool
    public var leanAngleDeg: Double
    public var maxLeftLeanDeg: Double
    public var maxRightLeanDeg: Double
    public var telemetrySource: CanvasTelemetrySource
    public var vehiclePowerWatts: Double?
    public var peakPowerWatts: Double
    public var peakRegenWatts: Double
    public var vehicleBatteryPercent: Int?
    public var vehicleBatteryVoltage: Double?
    public var batterySourceKind: CanvasBatterySourceKind
    public var batteryNominalVoltage: Int?
    public var batteryIsEstimated: Bool
    public var vehicleRangeKm: Double?
    public var vehicleMainPowerOn: Bool?
    public var bleConnected: Bool
    /// Phone battery level `[0.0...1.0]` or `-1.0` when unavailable.
    public var batteryLevel: Double
    public var isCharging: Bool
    public var speedHistory: [Double]
    public var timestamp: Date
    /// Monotonic high-resolution render clock (`RenderSignals.nowUptime`) used to drive smooth
    /// frame-rate-independent animations (`snapshotClockSec`) without wall-clock quantization stalls.
    /// Zero when unavailable (in which case `snapshotClockSec` falls back to `timestamp`).
    public var renderUptime: Double
    public var isSimulated: Bool
    public var dashboardConnected: Bool
    public var maxScaleKmh: Double
    public var navigation: NavigationHUDState?
    public var tirePressure: TirePressureReading
    public var weather: CanvasWeatherSnapshot
    public var boost: BoostReading
    public var vehicleGear: VehicleGearReading
    public var wallpaper: WallpaperPresentation
    public var controllerTempC: Double?
    public var motorTempC: Double?
    public var busVoltageVolts: Double?
    public var lineCurrentAmps: Double?
    public var motorRPM: Int?
    public var primaryOrigin: TelemetryOrigin?

    public var displayedTripDistanceKm: Double {
        if let v = vehicleTripDistanceKm, v.isFinite, v >= 0 {
            return v
        }
        return tripDistanceKm.isFinite ? max(0, tripDistanceKm) : 0
    }

    public var displayedTripDurationSec: TimeInterval {
        if let v = vehicleRunningTimeSec, v.isFinite, v >= 0 {
            return v
        }
        return tripDurationSec.isFinite ? max(0, tripDurationSec) : 0
    }

    public var compassLabel: String {
        let dirs = ["N", "NE", "E", "SE", "S", "SW", "W", "NW"]
        guard headingDegrees.isFinite else { return "N" }
        let norm = dRem(dRem(headingDegrees, 360.0) + 360.0, 360.0)
        let rawIdx = Int(((norm + 22.5) / 45.0).rounded(.down))
        let idx = ((rawIdx % 8) + 8) % 8
        return dirs[idx]
    }

    public var formattedDuration: String {
        let total = max(0, toInt(displayedTripDurationSec))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        }
        return String(format: "%02d:%02d", m, s)
    }

    public static func formatPower(_ watts: Double?, compact: Bool = false) -> String {
        guard let w = watts, w.isFinite else { return "--" }
        let rw = roundInt(w)
        if compact && abs(rw) >= 1000 {
            return String(format: "%.1fkW", Double(rw) / 1000.0)
        }
        return "\(rw)W"
    }

    /// Caps rendered display speed at 25 km/h when `maxScaleKmh == 25`.
    public func withDashboardSpeedLimit() -> CanvasTelemetrySnapshot {
        guard maxScaleKmh == 25.0, speedKmh > maxScaleKmh else { return self }
        var copy = self
        copy.speedKmh = maxScaleKmh
        return copy
    }

    public init(signals: RenderSignals) {
        let s = signals.snapshot
        let speedDomain = s.ownership[.speed]?.domain ?? s.primaryOrigin?.domain
        let source: CanvasTelemetrySource
        if s.isSimulated || speedDomain == .simulator {
            source = .demo
        } else if speedDomain == .controller {
            source = .externalController
        } else if speedDomain == .vehicleHead {
            source = .vehicleBLE
        } else {
            source = .gpsIMU
        }

        let batDomain = s.ownership[.batteryPercent]?.domain ?? s.batteryOrigin?.domain
        let batKind: CanvasBatterySourceKind
        if s.isSimulated {
            batKind = .demo
        } else if batDomain == .batteryBMS {
            batKind = .smartBMS
        } else if batDomain == .vehicleHead {
            batKind = .vehicleBLE
        } else if s.batteryPercent != nil || s.batteryVoltageVolts != nil {
            batKind = s.batteryIsEstimated ? .voltageEstimated : .vehicleBLE
        } else {
            batKind = .none
        }

        let activeRenderUptime = (signals.nowUptime.isFinite && signals.nowUptime > 0.0) ? signals.nowUptime : 0.0
        let clockBase = activeRenderUptime > 0.0 ? activeRenderUptime : s.timestamp.timeIntervalSinceReferenceDate
        let refUptime = activeRenderUptime > 0.0
            ? activeRenderUptime
            : (s.uptime.isFinite ? s.uptime : 0.0)

        let weatherSnap: CanvasWeatherSnapshot
        if let w = s.weather {
            let rebasedSince: Double
            if w.alertSinceUptime.isFinite && w.alertSinceUptime > 0 && refUptime >= w.alertSinceUptime {
                rebasedSince = clockBase - (refUptime - w.alertSinceUptime)
            } else if w.alertSinceUptime.isFinite && w.alertSinceUptime > 0 {
                rebasedSince = clockBase
            } else {
                rebasedSince = 0.0
            }
            weatherSnap = CanvasWeatherSnapshot(
                conditionText: w.conditionText,
                temperatureC: w.temperatureC.flatMap { $0.isFinite ? $0 : nil },
                rainAlert: w.alertLevel.rawValue,
                alertText: w.alertText,
                alertSinceSec: rebasedSince
            )
        } else {
            weatherSnap = CanvasWeatherSnapshot()
        }

        let cleanSpeed = s.speedKmh.flatMap { $0.isFinite ? max(0.0, min(999.0, $0)) : nil }
        let cleanPower = s.powerWatts.flatMap { $0.isFinite ? max(-99_999.0, min(99_999.0, $0)) : nil }
        let cleanBatPct = s.batteryPercent.flatMap { $0.isFinite ? iClamp(roundInt($0), 0, 100) : nil }
        let cleanBatVolt = (s.batteryVoltageVolts ?? s.busVoltageVolts).flatMap { ($0.isFinite && $0 >= 10.0 && $0 <= 200.0) ? $0 : nil }
        let cleanNomVolt = s.batteryNominalVoltage.flatMap { ($0.isFinite && $0 >= 12.0 && $0 <= 200.0) ? roundInt($0) : nil }
        let cleanRange = s.estimatedRangeKm.flatMap { ($0.isFinite && $0 >= 0.0 && $0 <= 9999.0) ? $0 : nil }
        let cleanPeakRegen = s.peakRegenWatts.isFinite ? -abs(s.peakRegenWatts) : 0.0
        let safeScale = Double(max(25, min(999, signals.maxSpeedScale)))

        var resolvedGear = s.vehicleGear
        if !resolvedGear.hasData, let cg = s.controllerGear, cg >= 0 {
            resolvedGear = VehicleGearReading(rawValue: cg, label: "\(cg)", source: .externalController)
        }

        self.speedKmh = cleanSpeed ?? 0.0
        self.hasSpeedData = cleanSpeed != nil
        self.maxSpeedKmh = s.maxSpeedKmh.isFinite ? max(0.0, min(999.0, s.maxSpeedKmh)) : 0.0
        self.avgSpeedKmh = s.avgSpeedKmh.isFinite ? max(0.0, min(999.0, s.avgSpeedKmh)) : 0.0
        self.tripDistanceKm = s.tripDistanceKm.isFinite ? max(0.0, min(999_999.0, s.tripDistanceKm)) : 0.0
        self.tripDurationSec = s.tripDurationSec.isFinite ? max(0.0, min(99_999_999.0, s.tripDurationSec)) : 0.0
        self.vehicleTripDistanceKm = s.vehicleTripDistanceKm.flatMap { ($0.isFinite && $0 >= 0) ? min(999_999.0, $0) : nil }
        self.vehicleRunningTimeSec = s.vehicleRunningTimeSec.flatMap { ($0.isFinite && $0 >= 0) ? min(99_999_999.0, $0) : nil }
        self.altitudeMeters = s.altitudeMeters.flatMap { $0.isFinite ? $0 : nil } ?? 0.0
        self.headingDegrees = s.headingDegrees.flatMap { $0.isFinite ? $0 : nil } ?? 0.0
        self.gpsAccuracyMeters = s.gpsAccuracyMeters.flatMap { ($0.isFinite && $0 >= 0) ? $0 : nil } ?? 10.0
        self.hasGPSFix = s.hasGPSFix
        self.longitudinalG = s.longitudinalG.flatMap { $0.isFinite ? dClamp($0, -4.0, 4.0) : nil } ?? 0.0
        self.hasLongitudinalG = s.longitudinalG?.isFinite == true
        self.leanAngleDeg = s.leanAngleDeg.flatMap { $0.isFinite ? dClamp($0, -85.0, 85.0) : nil } ?? 0.0
        self.maxLeftLeanDeg = s.maxLeftLeanDeg.isFinite ? max(0.0, min(85.0, s.maxLeftLeanDeg)) : 0.0
        self.maxRightLeanDeg = s.maxRightLeanDeg.isFinite ? max(0.0, min(85.0, s.maxRightLeanDeg)) : 0.0
        self.telemetrySource = source
        self.vehiclePowerWatts = cleanPower
        self.peakPowerWatts = s.peakPowerWatts.isFinite ? max(0.0, min(99_999.0, s.peakPowerWatts)) : 0.0
        self.peakRegenWatts = max(-99_999.0, min(0.0, cleanPeakRegen))
        self.vehicleBatteryPercent = cleanBatPct
        self.vehicleBatteryVoltage = cleanBatVolt
        self.batterySourceKind = batKind
        self.batteryNominalVoltage = cleanNomVolt
        self.batteryIsEstimated = s.batteryIsEstimated
        self.vehicleRangeKm = cleanRange
        self.vehicleMainPowerOn = s.vehicleMainPowerOn
        self.bleConnected = s.vehicleHeadConnected || s.controllerConnected || s.batteryBMSConnected
        self.batteryLevel = s.phoneBatteryLevel.flatMap { $0.isFinite ? dClamp($0, 0.0, 1.0) : nil } ?? -1.0
        self.isCharging = s.phoneIsCharging
        self.speedHistory = s.speedHistory.filter(\.isFinite)
        self.timestamp = s.timestamp
        self.renderUptime = activeRenderUptime
        self.isSimulated = s.isSimulated
        self.dashboardConnected = s.displayConnected
        self.maxScaleKmh = safeScale
        self.navigation = s.navigation
        self.tirePressure = s.tirePressure ?? TirePressureReading()
        self.weather = weatherSnap
        self.boost = s.boost
        self.vehicleGear = resolvedGear
        self.wallpaper = s.wallpaper
        self.controllerTempC = s.controllerTempC.flatMap { $0.isFinite ? $0 : nil }
        self.motorTempC = s.motorTempC.flatMap { $0.isFinite ? $0 : nil }
        self.busVoltageVolts = s.busVoltageVolts.flatMap { $0.isFinite ? $0 : nil }
        self.lineCurrentAmps = s.lineCurrentAmps.flatMap { $0.isFinite ? $0 : nil }
        self.motorRPM = s.motorRPM
        self.primaryOrigin = s.primaryOrigin
    }
}

public func snapshotClockSec(_ s: CanvasTelemetrySnapshot) -> Double {
    if s.renderUptime.isFinite && s.renderUptime > 0.0 {
        return s.renderUptime
    }
    return s.timestamp.timeIntervalSinceReferenceDate
}

public func snapshotClockText(_ s: CanvasTelemetrySnapshot) -> String {
    let parts = Calendar.current.dateComponents([.hour, .minute], from: s.timestamp)
    return String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
}
