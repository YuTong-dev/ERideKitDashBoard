import Foundation
import ERideDomain

/// Result of voltage-based battery state-of-charge estimation.
public struct VoltageBatteryEstimate: Equatable, Sendable {
    public var percent: Double
    public var nominalVoltage: Double
    public var compensatedVoltage: Double
    public var estimatedRangeKm: Double
    public var isAvailable: Bool

    public init(
        percent: Double,
        nominalVoltage: Double,
        compensatedVoltage: Double,
        estimatedRangeKm: Double,
        isAvailable: Bool
    ) {
        self.percent = percent
        self.nominalVoltage = nominalVoltage
        self.compensatedVoltage = compensatedVoltage
        self.estimatedRangeKm = estimatedRangeKm
        self.isAvailable = isAvailable
    }
}

/// Hybrid bus-voltage + energy-integration SOC estimator supporting 48V–96V platforms × NCM / LFP / LeadAcid
/// chemistries, capacity-scaled internal-resistance sag compensation, settled rest OCV re-anchoring,
/// and chemistry-aware auto-platform lock with hysteresis and low-load guard.
public struct VoltageBatteryEstimator: Sendable {
    public static let minValidVoltage: Double = 20.0
    public static let maxValidVoltage: Double = 135.0

    private var lockedAutoNominalVoltage: Double?
    private var filteredPercent: Double?
    private var filteredVoltage: Double?
    private var lastUpdateUptime: TimeInterval?
    private var restSinceUptime: TimeInterval?
    private var lastPlatform: BatteryVoltagePlatform?
    private var lastChemistry: BatteryChemistry?

    public init() {}

    public mutating func reset() {
        lockedAutoNominalVoltage = nil
        filteredPercent = nil
        filteredVoltage = nil
        lastUpdateUptime = nil
        restSinceUptime = nil
        lastPlatform = nil
        lastChemistry = nil
    }

    public mutating func estimate(
        voltage: Double,
        currentAmps: Double,
        platform: BatteryVoltagePlatform,
        chemistry: BatteryChemistry,
        capacityAh: Double,
        whPerKm: Double,
        uptime: TimeInterval? = nil
    ) -> VoltageBatteryEstimate {
        guard voltage.isFinite,
              voltage > Self.minValidVoltage,
              voltage < Self.maxValidVoltage else {
            return VoltageBatteryEstimate(
                percent: 0,
                nominalVoltage: Double(platform == .auto ? 48 : platform.rawValue),
                compensatedVoltage: voltage.isFinite ? voltage : 0,
                estimatedRangeKm: 0,
                isAvailable: false
            )
        }

        if lastPlatform != platform || lastChemistry != chemistry {
            lockedAutoNominalVoltage = nil
            filteredPercent = nil
            filteredVoltage = nil
            lastUpdateUptime = nil
            restSinceUptime = nil
            lastPlatform = platform
            lastChemistry = chemistry
        }

        let safeCurrent = currentAmps.isFinite ? currentAmps : 0.0
        let safeCapacityAh = min(max(capacityAh.isFinite ? capacityAh : 30.0, 5.0), 300.0)
        let powerWatts = voltage * safeCurrent
        let absPower = abs(powerWatts)
        let isLowLoad = absPower < 80.0

        let validUptime = uptime.flatMap { $0.isFinite ? $0 : nil }
        let dt: Double
        if let now = validUptime {
            if let prevUptime = lastUpdateUptime {
                dt = min(max(now - prevUptime, 0.0), 2.5)
            } else {
                dt = 0.0
            }
            lastUpdateUptime = now
            if isLowLoad {
                if restSinceUptime == nil {
                    restSinceUptime = now
                }
            } else {
                restSinceUptime = nil
            }
        } else {
            dt = 0.0
        }
        let restDuration: Double = {
            guard let now = validUptime, let since = restSinceUptime else { return 0.0 }
            return max(0.0, now - since)
        }()

        let prevLocked = lockedAutoNominalVoltage
        let nominal = resolveNominalVoltage(
            voltage: voltage,
            platform: platform,
            chemistry: chemistry,
            isLowLoad: isLowLoad
        )
        if platform == .auto, prevLocked != nil, prevLocked != nominal {
            filteredPercent = nil
            filteredVoltage = nil
            restSinceUptime = validUptime.flatMap { isLowLoad ? $0 : nil }
        }

        // Smooth filtered voltage for clean rest OCV anchoring
        let filtV: Double
        if let prevV = filteredVoltage, dt > 0 {
            let vTau = absPower < 20.0 ? 6.0 : 1.2
            let vAlpha = 1.0 - exp(-dt / vTau)
            filtV = prevV + (voltage - prevV) * vAlpha
        } else {
            filtV = voltage
        }
        filteredVoltage = filtV

        // Capacity-scaled internal resistance sag compensation
        let rInt = Self.estimatedInternalResistanceOhms(
            nominalVoltage: nominal,
            chemistry: chemistry,
            capacityAh: safeCapacityAh
        )
        let maxComp = nominal * 0.125
        let restVoltage: Double
        if absPower >= 20.0 || abs(safeCurrent) >= 0.25 {
            let sagCompensation = min(maxComp, max(-maxComp, safeCurrent * rInt))
            restVoltage = voltage + sagCompensation
        } else {
            restVoltage = filtV
        }

        let rawPercent = Self.lookupPercent(restVoltage: restVoltage, nominal: nominal, chemistry: chemistry)
        let smoothed: Double
        if let prev = filteredPercent {
            if validUptime != nil && dt > 0 {
                // Hybrid energy integration (94% discharge efficiency, 80% regen recovery)
                let totalWh = max(120.0, nominal * safeCapacityAh)
                let effectiveWatts = powerWatts >= 0 ? (powerWatts / 0.94) : (powerWatts * 0.80)
                let deltaWh = effectiveWatts * (dt / 3600.0)
                let deltaSoc = -(deltaWh / totalWh) * 100.0
                var soc = min(max(prev + deltaSoc, 0.0), 100.0)

                if isLowLoad && restDuration >= 4.0 {
                    // Settled at rest: fast upward snap after charging (diff > 8% -> tau 2.5s), gentle drift otherwise
                    let restOcv = Self.lookupPercent(restVoltage: filtV, nominal: nominal, chemistry: chemistry)
                    let diff = restOcv - soc
                    let tau = diff > 8.0 ? 2.5 : 22.0
                    let alpha = 1.0 - exp(-dt / tau)
                    soc += diff * alpha
                } else {
                    // Under load or unsettled: slow OCV anchor (tau = 180s) to suppress sag swings
                    let alpha = 1.0 - exp(-dt / 180.0)
                    soc += (rawPercent - soc) * alpha
                }
                smoothed = min(max(soc, 0.0), 100.0)
            } else {
                let alpha = abs(safeCurrent) > 5.0 ? 0.04 : 0.14
                smoothed = min(max(prev + (rawPercent - prev) * alpha, 0.0), 100.0)
            }
        } else {
            smoothed = min(max(rawPercent, 0.0), 100.0)
        }
        filteredPercent = smoothed

        let totalWh = nominal * safeCapacityAh
        let remainingWh = totalWh * (smoothed / 100.0)
        let rangeKm = remainingWh / max(8.0, whPerKm.isFinite ? whPerKm : 28.0)

        return VoltageBatteryEstimate(
            percent: smoothed,
            nominalVoltage: nominal,
            compensatedVoltage: restVoltage,
            estimatedRangeKm: max(0, rangeKm),
            isAvailable: true
        )
    }

    /// Capacity-scaled pack internal resistance estimate (Ohms) across 48V–96V and all chemistries.
    public static func estimatedInternalResistanceOhms(
        nominalVoltage: Double,
        chemistry: BatteryChemistry,
        capacityAh: Double
    ) -> Double {
        let safeNominal: Int
        if nominalVoltage.isFinite {
            let clamped = min(max(nominalVoltage, 24.0), 120.0)
            safeNominal = Int(clamped.rounded())
        } else {
            safeNominal = 72
        }
        let baseAt24Ah: Double
        switch (safeNominal, chemistry) {
        case (48, .ncm):      baseAt24Ah = 0.095
        case (60, .ncm):      baseAt24Ah = 0.120
        case (72, .ncm):      baseAt24Ah = 0.145
        case (84, .ncm):      baseAt24Ah = 0.170
        case (_, .ncm):       baseAt24Ah = 0.195
        case (48, .lfp):      baseAt24Ah = 0.085
        case (60, .lfp):      baseAt24Ah = 0.105
        case (72, .lfp):      baseAt24Ah = 0.130
        case (84, .lfp):      baseAt24Ah = 0.150
        case (_, .lfp):       baseAt24Ah = 0.175
        case (48, .leadAcid): baseAt24Ah = 0.180
        case (60, .leadAcid): baseAt24Ah = 0.225
        case (72, .leadAcid): baseAt24Ah = 0.270
        case (84, .leadAcid): baseAt24Ah = 0.315
        default:              baseAt24Ah = 0.360
        }
        let safeCap = max(10.0, capacityAh.isFinite ? capacityAh : 30.0)
        return baseAt24Ah * (24.0 / safeCap)
    }

    /// Pure chemistry-aware 48V–96V nominal voltage classifier.
    public static func detectNominalVoltage(
        voltage: Double,
        chemistry: BatteryChemistry = .ncm
    ) -> Double {
        let (cut60, cut72, cut84, cut96) = autoPlatformThresholds(for: chemistry)
        if voltage >= cut96 { return 96.0 }
        if voltage >= cut84 { return 84.0 }
        if voltage >= cut72 { return 72.0 }
        if voltage >= cut60 { return 60.0 }
        return 48.0
    }

    private static func autoPlatformThresholds(
        for chemistry: BatteryChemistry
    ) -> (cut60: Double, cut72: Double, cut84: Double, cut96: Double) {
        switch chemistry {
        case .ncm:
            // 13S (39.0..54.6V) | 16S-17S (51.0..71.0V) | 20S (60.0..84.0V) | 23S-24S (70.0..97.5V) | 27S (80.0..111.5V)
            return (55.5, 68.5, 85.5, 98.0)
        case .lfp:
            // 16S (44.8..56.0V) | 20S (56.0..70.0V) | 24S (67.2..84.0V) | 28S (78.4..98.0V) | 32S (89.6..112.0V)
            return (56.8, 71.0, 85.5, 99.0)
        case .leadAcid:
            // 4-block (42.5..52.8V) | 5-block (53.0..66.0V) | 6-block (63.5..79.2V) | 7-block (74.2..92.4V) | 8-block (85.0..105.6V)
            return (54.5, 67.0, 80.5, 93.5)
        }
    }

    private static func upperUnlockThreshold(for lockedNominal: Int, chemistry: BatteryChemistry) -> Double {
        switch (lockedNominal, chemistry) {
        case (48, .ncm):      return 57.5
        case (60, .ncm):      return 73.0
        case (72, .ncm):      return 85.5
        case (84, .ncm):      return 98.0
        case (48, .lfp):      return 58.5
        case (60, .lfp):      return 73.0
        case (72, .lfp):      return 86.0
        case (84, .lfp):      return 99.5
        case (48, .leadAcid): return 56.0
        case (60, .leadAcid): return 68.5
        case (72, .leadAcid): return 82.0
        case (84, .leadAcid): return 95.0
        default:              return Self.maxValidVoltage
        }
    }

    public mutating func resolveNominalVoltage(
        voltage: Double,
        platform: BatteryVoltagePlatform,
        chemistry: BatteryChemistry = .ncm,
        isLowLoad: Bool = true
    ) -> Double {
        if platform != .auto {
            return Double(platform.rawValue)
        }
        if let locked = lockedAutoNominalVoltage {
            // Low-load guard: never flip a locked platform during active discharge sag or regen spike.
            if !isLowLoad {
                return locked
            }
            let safeLocked = locked.isFinite ? Int(min(max(locked, 0.0), 1000.0).rounded()) : 72
            let upperUnlock = Self.upperUnlockThreshold(for: safeLocked, chemistry: chemistry)
            if voltage > (locked - 18.0) && voltage < upperUnlock {
                return locked
            }
        }
        let detected = Self.detectNominalVoltage(voltage: voltage, chemistry: chemistry)
        lockedAutoNominalVoltage = detected
        return detected
    }

    /// Piecewise-linear OCV lookup table mapping resting pack voltage (V) to SOC (%) across 48V–96V.
    public static func lookupPercent(
        restVoltage: Double,
        nominal: Double,
        chemistry: BatteryChemistry
    ) -> Double {
        let curve: [(v: Double, pct: Double)]
        switch (Int(nominal), chemistry) {
        // NCM (3.0V .. 4.2V/cell)
        case (48, .ncm):
            curve = [(39.0, 0), (42.9, 10), (45.2, 20), (46.8, 35), (48.1, 50), (49.7, 70), (51.5, 85), (53.2, 95), (54.4, 100)]
        case (60, .ncm):
            curve = [(51.0, 0), (55.0, 10), (58.0, 20), (60.5, 35), (62.5, 50), (64.8, 70), (67.2, 85), (69.5, 95), (71.0, 100)]
        case (72, .ncm):
            curve = [(60.0, 0), (66.0, 10), (69.5, 20), (72.0, 35), (74.0, 50), (76.8, 70), (79.5, 85), (82.0, 95), (83.6, 100)]
        case (84, .ncm):
            curve = [(70.0, 0), (77.0, 10), (81.1, 20), (84.0, 35), (86.3, 50), (89.6, 70), (92.7, 85), (95.7, 95), (97.5, 100)]
        case (96, .ncm):
            curve = [(80.0, 0), (88.0, 10), (92.7, 20), (96.0, 35), (98.7, 50), (102.4, 70), (106.0, 85), (109.3, 95), (111.5, 100)]

        // LFP (2.8V .. 3.55V/cell)
        case (48, .lfp):
            curve = [(44.8, 0), (48.8, 10), (51.0, 20), (51.8, 40), (52.4, 60), (53.1, 80), (54.0, 92), (55.5, 100)]
        case (60, .lfp):
            curve = [(56.0, 0), (61.0, 10), (63.8, 20), (64.8, 40), (65.6, 60), (66.4, 80), (67.5, 92), (69.5, 100)]
        case (72, .lfp):
            curve = [(67.2, 0), (73.2, 10), (76.5, 20), (77.8, 40), (78.8, 60), (79.8, 80), (81.2, 92), (83.5, 100)]
        case (84, .lfp):
            curve = [(78.4, 0), (85.4, 10), (89.2, 20), (90.7, 40), (91.9, 60), (93.1, 80), (94.7, 92), (97.4, 100)]
        case (96, .lfp):
            curve = [(89.6, 0), (97.6, 10), (102.0, 20), (103.6, 40), (105.0, 60), (106.4, 80), (108.2, 92), (111.0, 100)]

        // Lead-acid / Graphene (4/5/6/7/8 × 12V)
        case (48, .leadAcid):
            curve = [(42.5, 0), (45.6, 15), (47.2, 30), (48.4, 50), (49.6, 70), (50.8, 88), (52.0, 100)]
        case (60, .leadAcid):
            curve = [(53.0, 0), (57.0, 15), (59.0, 30), (60.5, 50), (62.0, 70), (63.5, 88), (65.0, 100)]
        case (72, .leadAcid):
            curve = [(63.5, 0), (68.4, 15), (70.8, 30), (72.6, 50), (74.4, 70), (76.2, 88), (78.0, 100)]
        case (84, .leadAcid):
            curve = [(74.2, 0), (79.8, 15), (82.6, 30), (84.7, 50), (86.8, 70), (88.9, 88), (91.0, 100)]
        default: // 96V LeadAcid
            curve = [(85.0, 0), (91.2, 15), (94.4, 30), (96.8, 50), (99.2, 70), (101.6, 88), (104.0, 100)]
        }

        guard let first = curve.first, let last = curve.last else { return 0 }
        if restVoltage <= first.v { return 0 }
        if restVoltage >= last.v { return 100 }
        for i in 0..<(curve.count - 1) {
            let a = curve[i]
            let b = curve[i + 1]
            if restVoltage >= a.v && restVoltage <= b.v {
                let ratio = (restVoltage - a.v) / max(0.001, b.v - a.v)
                return a.pct + (b.pct - a.pct) * ratio
            }
        }
        return 0
    }
}

/// Decoupled battery SOC + voltage + remaining-range output from `BatteryResolver`.
public struct BatteryResolution: Equatable, Sendable {
    public var percent: Double?
    public var voltageVolts: Double?
    public var nominalVoltage: Double?
    public var compensatedVoltage: Double?
    public var estimatedRangeKm: Double?
    public var batteryIsEstimated: Bool
    public var rangeMode: RangeCalculationMode

    public init(
        percent: Double? = nil,
        voltageVolts: Double? = nil,
        nominalVoltage: Double? = nil,
        compensatedVoltage: Double? = nil,
        estimatedRangeKm: Double? = nil,
        batteryIsEstimated: Bool = true,
        rangeMode: RangeCalculationMode = .dynamicMeasuredWhPerKm
    ) {
        self.percent = percent
        self.voltageVolts = voltageVolts
        self.nominalVoltage = nominalVoltage
        self.compensatedVoltage = compensatedVoltage
        self.estimatedRangeKm = estimatedRangeKm
        self.batteryIsEstimated = batteryIsEstimated
        self.rangeMode = rangeMode
    }
}

/// Resolves battery `%`, `V`, `batteryIsEstimated`, and remaining range across all 3 `RangeCalculationMode`s.
public struct BatteryResolver: Sendable {
    private var estimator = VoltageBatteryEstimator()

    public init() {}

    public mutating func reset() {
        estimator.reset()
    }

    public mutating func resolve(
        arbitratedPercent: Double?,
        arbitratedVoltage: Double?,
        currentAmps: Double?,
        arbitratedRangeKm: Double?,
        packSpec: BatteryPackSpec,
        fieldAuthority: FieldAuthorityPolicy,
        rangePolicy: RangePolicy,
        effectiveWhPerKm: Double,
        uptime: TimeInterval? = nil
    ) -> BatteryResolution {
        let validVoltage: Double? = arbitratedVoltage.flatMap {
            ($0.isFinite && $0 > 0.1) ? $0 : nil
        }

        let voltageEstimate: VoltageBatteryEstimate? = validVoltage.flatMap { v in
            let est = estimator.estimate(
                voltage: v,
                currentAmps: currentAmps ?? 0,
                platform: packSpec.platform,
                chemistry: packSpec.chemistry,
                capacityAh: packSpec.capacityAh,
                whPerKm: effectiveWhPerKm,
                uptime: uptime
            )
            return est.isAvailable ? est : nil
        }

        let nominalVoltage: Double? = {
            if packSpec.platform != .auto {
                return Double(packSpec.platform.rawValue)
            }
            if let est = voltageEstimate {
                return est.nominalVoltage
            }
            return nil
        }()

        let validArbitratedPercent: Double? = arbitratedPercent.flatMap { pct in
            guard pct.isFinite else { return nil }
            return max(0.0, min(100.0, pct))
        }

        let resolvedPercent: Double?
        let isEstimated: Bool
        switch packSpec.batteryPercentSourcePreference {
        case .voltageEstimatedOnly:
            resolvedPercent = voltageEstimate?.percent
            isEstimated = true
        case .automatic, .preferVehicleOrBMS:
            if let pct = validArbitratedPercent {
                resolvedPercent = pct
                isEstimated = false
            } else if fieldAuthority.allowVoltageEstimatedSOCFallback, let est = voltageEstimate {
                resolvedPercent = est.percent
                isEstimated = true
            } else {
                resolvedPercent = nil
                isEstimated = true
            }
        }

        let calcNominal = nominalVoltage ?? 48.0
        let totalWh = calcNominal * max(5.0, packSpec.capacityAh)
        let remainingWh: Double? = resolvedPercent.map { totalWh * ($0 / 100.0) }
        let safeEffectiveWhPerKm = max(8.0, effectiveWhPerKm.isFinite ? effectiveWhPerKm : packSpec.baseWhPerKm)
        let safeFixedWhPerKm = max(8.0, packSpec.baseWhPerKm.isFinite ? packSpec.baseWhPerKm : 28.0)

        let validReportedRange: Double? = arbitratedRangeKm.flatMap { r in
            (r.isFinite && r > 0 && r < 500.0) ? r : nil
        }

        let resolvedRange: Double?
        switch rangePolicy.mode {
        case .dynamicMeasuredWhPerKm:
            resolvedRange = remainingWh.map { max(0.0, $0 / safeEffectiveWhPerKm) }
        case .fixedWhPerKm:
            resolvedRange = remainingWh.map { max(0.0, $0 / safeFixedWhPerKm) }
        case .vehicleReported:
            if let reported = validReportedRange {
                resolvedRange = reported
            } else if rangePolicy.fallbackToCalculatedWhenVehicleUnavailable {
                resolvedRange = remainingWh.map { max(0.0, $0 / safeEffectiveWhPerKm) }
            } else {
                resolvedRange = nil
            }
        }

        return BatteryResolution(
            percent: resolvedPercent,
            voltageVolts: validVoltage,
            nominalVoltage: nominalVoltage,
            compensatedVoltage: voltageEstimate?.compensatedVoltage,
            estimatedRangeKm: resolvedRange,
            batteryIsEstimated: isEstimated,
            rangeMode: rangePolicy.mode
        )
    }
}
