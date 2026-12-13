import Foundation

/// Logical hardware/sensor domain producing telemetry observations.
public enum TelemetryDomain: String, CaseIterable, Codable, Hashable, Sendable {
    case vehicleHead
    case controller
    case batteryBMS
    case phoneSensor
    case simulator
    case unknown

    public var displayName: String {
        switch self {
        case .vehicleHead: return "原厂车机"
        case .controller: return "电机控制器"
        case .batteryBMS: return "智能 BMS"
        case .phoneSensor: return "手机传感"
        case .simulator: return "演示模拟"
        case .unknown: return "未知来源"
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = (try? container.decode(String.self)) ?? ""
        self = TelemetryDomain(rawValue: raw) ?? .unknown
    }
}

/// Identifies the concrete plugin instance and domain that produced an observation.
public struct TelemetryOrigin: Codable, Equatable, Hashable, Sendable {
    public var domain: TelemetryDomain
    public var pluginID: String
    public var displayLabel: String

    public init(domain: TelemetryDomain, pluginID: String, displayLabel: String) {
        self.domain = domain
        self.pluginID = pluginID
        self.displayLabel = displayLabel
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.domain = (try? container.decodeIfPresent(TelemetryDomain.self, forKey: .domain)) ?? .unknown
        self.pluginID = (try? container.decodeIfPresent(String.self, forKey: .pluginID)) ?? ""
        self.displayLabel = (try? container.decodeIfPresent(String.self, forKey: .displayLabel)) ?? self.domain.displayName
    }
}

/// Power load classification level used by themes and power feedback bars.
public enum PowerLevel: String, Codable, Equatable, Sendable {
    case regen = "REGEN"
    case idle = "READY"
    case eco = "ECO"
    case sport = "SPORT"
    case boost = "BOOST"
    case max = "MAX"

    public var chineseLabel: String {
        switch self {
        case .regen: return "动能回收"
        case .idle: return "待命"
        case .eco: return "节能"
        case .sport: return "运动"
        case .boost: return "增压"
        case .max: return "全速爆发"
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = (try? container.decode(String.self)) ?? ""
        self = PowerLevel(rawValue: raw) ?? .idle
    }
}

/// Authoritative power state evidence submitted by plugins for auto-ride gating.
public struct PowerEvidence: Codable, Equatable, Sendable {
    public enum State: String, Codable, Equatable, Sendable {
        case on
        case off
        case unknown

        public init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            let raw = (try? container.decode(String.self)) ?? ""
            self = State(rawValue: raw) ?? .unknown
        }
    }

    public enum EligibilityTier: String, Codable, Equatable, Sendable {
        /// Tier 1: ignition-switched controller telemetry or vehicle unlocked/ready state.
        case ignitionSwitched
        /// Tier 1B: always-powered controller active RPM/power motion evidence.
        case motionDerived
        /// Tier 2: active display projection heartbeat.
        case displayLink
        /// Non-triggering source (smart BMS, passive broadcast, phone GPS, standby BLE).
        case ineligible
        case unknown

        public init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            let raw = (try? container.decode(String.self)) ?? ""
            self = EligibilityTier(rawValue: raw) ?? .unknown
        }
    }

    public var origin: TelemetryOrigin
    public var state: State
    public var tier: EligibilityTier
    public var observedUptime: TimeInterval
    public var reason: String

    public init(
        origin: TelemetryOrigin,
        state: State,
        tier: EligibilityTier,
        observedUptime: TimeInterval,
        reason: String = ""
    ) {
        self.origin = origin
        self.state = state
        self.tier = tier
        self.observedUptime = observedUptime
        self.reason = reason
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.origin = (try? container.decodeIfPresent(TelemetryOrigin.self, forKey: .origin))
            ?? TelemetryOrigin(domain: .unknown, pluginID: "", displayLabel: "未知来源")
        self.state = (try? container.decodeIfPresent(State.self, forKey: .state)) ?? .unknown
        self.tier = (try? container.decodeIfPresent(EligibilityTier.self, forKey: .tier)) ?? .unknown
        let uptime = (try? container.decodeIfPresent(TimeInterval.self, forKey: .observedUptime)) ?? 0
        self.observedUptime = uptime.isFinite ? uptime : 0
        self.reason = (try? container.decodeIfPresent(String.self, forKey: .reason)) ?? ""
    }
}

/// Tire pressure and temperature reading with standard alert thresholds.
public struct TirePressureReading: Equatable, Codable, Sendable {
    public static let lowPressureBarThreshold: Double = 1.8
    public static let highPressureBarThreshold: Double = 3.2
    public static let highTempCThreshold: Double = 60.0

    public var frontPressureBar: Double?
    public var frontTemperatureC: Double?
    public var rearPressureBar: Double?
    public var rearTemperatureC: Double?

    public init(
        frontPressureBar: Double? = nil,
        frontTemperatureC: Double? = nil,
        rearPressureBar: Double? = nil,
        rearTemperatureC: Double? = nil
    ) {
        self.frontPressureBar = frontPressureBar
        self.frontTemperatureC = frontTemperatureC
        self.rearPressureBar = rearPressureBar
        self.rearTemperatureC = rearTemperatureC
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.frontPressureBar = (try? container.decodeIfPresent(Double.self, forKey: .frontPressureBar)) ?? nil
        self.frontTemperatureC = (try? container.decodeIfPresent(Double.self, forKey: .frontTemperatureC)) ?? nil
        self.rearPressureBar = (try? container.decodeIfPresent(Double.self, forKey: .rearPressureBar)) ?? nil
        self.rearTemperatureC = (try? container.decodeIfPresent(Double.self, forKey: .rearTemperatureC)) ?? nil
    }

    public var hasSamples: Bool {
        frontPressureBar != nil || frontTemperatureC != nil
            || rearPressureBar != nil || rearTemperatureC != nil
    }

    public var isFrontPressureAlert: Bool {
        guard let p = frontPressureBar else { return false }
        return p < Self.lowPressureBarThreshold || p > Self.highPressureBarThreshold
    }

    public var isRearPressureAlert: Bool {
        guard let p = rearPressureBar else { return false }
        return p < Self.lowPressureBarThreshold || p > Self.highPressureBarThreshold
    }

    public var isFrontTempAlert: Bool {
        guard let t = frontTemperatureC else { return false }
        return t >= Self.highTempCThreshold
    }

    public var isRearTempAlert: Bool {
        guard let t = rearTemperatureC else { return false }
        return t >= Self.highTempCThreshold
    }

    public var hasAnyAlert: Bool {
        isFrontPressureAlert || isRearPressureAlert || isFrontTempAlert || isRearTempAlert
    }

    public var compactBarSummary: String {
        let f = frontPressureBar.flatMap { $0.isFinite ? String(format: "%.1f", $0) : nil } ?? "--"
        let r = rearPressureBar.flatMap { $0.isFinite ? String(format: "%.1f", $0) : nil } ?? "--"
        return "前 \(f) · 后 \(r) bar"
    }

    public var detailedSummary: String {
        let fp = frontPressureBar.flatMap { $0.isFinite ? String(format: "%.1f bar", $0) : nil } ?? "--"
        let ft = frontTemperatureC.flatMap { $0.isFinite ? String(format: " %.0f°C", $0) : nil } ?? ""
        let rp = rearPressureBar.flatMap { $0.isFinite ? String(format: "%.1f bar", $0) : nil } ?? "--"
        let rt = rearTemperatureC.flatMap { $0.isFinite ? String(format: " %.0f°C", $0) : nil } ?? ""
        return "前 \(fp)\(ft)  |  后 \(rp)\(rt)"
    }

    public static let samplePreview = TirePressureReading(
        frontPressureBar: 2.4,
        frontTemperatureC: 26,
        rearPressureBar: 2.6,
        rearTemperatureC: 29
    )
}

/// Source domain for vehicle gear / riding-mode readout.
public enum VehicleGearSource: String, Codable, Equatable, Hashable, Sendable {
    case none
    case vehicleHead
    case externalController
    case demo

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = (try? container.decode(String.self)) ?? ""
        self = VehicleGearSource(rawValue: raw) ?? .none
    }
}

/// Real-time vehicle riding-mode / gear reading (e.g., A / E / D / S / X1 / X2).
public struct VehicleGearReading: Codable, Equatable, Hashable, Sendable {
    public var rawValue: Int?
    public var label: String
    public var source: VehicleGearSource
    public var isSamplePreview: Bool

    public var hasData: Bool {
        source != .none && !label.isEmpty
    }

    public init(
        rawValue: Int? = nil,
        label: String = "",
        source: VehicleGearSource = .none,
        isSamplePreview: Bool = false
    ) {
        self.rawValue = rawValue
        self.label = label
        self.source = source
        self.isSamplePreview = isSamplePreview
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.rawValue = (try? container.decodeIfPresent(Int.self, forKey: .rawValue)) ?? nil
        self.label = (try? container.decodeIfPresent(String.self, forKey: .label)) ?? ""
        self.source = (try? container.decodeIfPresent(VehicleGearSource.self, forKey: .source)) ?? .none
        self.isSamplePreview = (try? container.decodeIfPresent(Bool.self, forKey: .isSamplePreview)) ?? false
    }

    public static let samplePreview = VehicleGearReading(
        rawValue: 3,
        label: "S",
        source: .demo,
        isSamplePreview: true
    )
}

/// Vendor-neutral boost / overdrive telemetry & visual state (hardware or algorithmic).
public struct BoostReading: Codable, Equatable, Hashable, Sendable {
    public var isEnabled: Bool
    public var hasTank: Bool
    public var isOpen: Bool
    public var isActive: Bool
    public var levelPercent: Double
    public var intensity: Double
    public var isHardwareSource: Bool
    public var colorId: String
    public var strobeDelaySec: Double

    public init(
        isEnabled: Bool = false,
        hasTank: Bool = false,
        isOpen: Bool = false,
        isActive: Bool = false,
        levelPercent: Double = 0,
        intensity: Double = 0,
        isHardwareSource: Bool = false,
        colorId: String = "cyan",
        strobeDelaySec: Double = 0.0
    ) {
        self.isEnabled = isEnabled
        self.hasTank = hasTank
        self.isOpen = isOpen
        self.isActive = isActive
        self.levelPercent = levelPercent.isFinite ? max(0, min(100, levelPercent)) : 0
        self.intensity = intensity.isFinite ? max(0, min(1, intensity)) : 0
        self.isHardwareSource = isHardwareSource
        self.colorId = colorId.isEmpty ? "cyan" : colorId
        self.strobeDelaySec = strobeDelaySec.isFinite ? max(0, min(3.0, strobeDelaySec)) : 0.0
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            isEnabled: (try? container.decodeIfPresent(Bool.self, forKey: .isEnabled)) ?? false,
            hasTank: (try? container.decodeIfPresent(Bool.self, forKey: .hasTank)) ?? false,
            isOpen: (try? container.decodeIfPresent(Bool.self, forKey: .isOpen)) ?? false,
            isActive: (try? container.decodeIfPresent(Bool.self, forKey: .isActive)) ?? false,
            levelPercent: (try? container.decodeIfPresent(Double.self, forKey: .levelPercent)) ?? 0,
            intensity: (try? container.decodeIfPresent(Double.self, forKey: .intensity)) ?? 0,
            isHardwareSource: (try? container.decodeIfPresent(Bool.self, forKey: .isHardwareSource)) ?? false,
            colorId: (try? container.decodeIfPresent(String.self, forKey: .colorId)) ?? "cyan",
            strobeDelaySec: (try? container.decodeIfPresent(Double.self, forKey: .strobeDelaySec)) ?? 0.0
        )
    }
}

/// Read-only per-frame wallpaper presentation parameters exposed to themes.
public struct WallpaperPresentation: Codable, Equatable, Hashable, Sendable {
    public var hasWallpaper: Bool
    public var dimStrength: Double
    public var imageLuminance: Double
    public var dynamicRidingVeil: Bool

    public init(
        hasWallpaper: Bool = false,
        dimStrength: Double = 0.48,
        imageLuminance: Double = 0.45,
        dynamicRidingVeil: Bool = true
    ) {
        self.hasWallpaper = hasWallpaper
        self.dimStrength = dimStrength.isFinite ? max(0.0, min(0.85, dimStrength)) : 0.48
        self.imageLuminance = imageLuminance.isFinite ? max(0.0, min(1.0, imageLuminance)) : 0.45
        self.dynamicRidingVeil = dynamicRidingVeil
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            hasWallpaper: (try? container.decodeIfPresent(Bool.self, forKey: .hasWallpaper)) ?? false,
            dimStrength: (try? container.decodeIfPresent(Double.self, forKey: .dimStrength)) ?? 0.48,
            imageLuminance: (try? container.decodeIfPresent(Double.self, forKey: .imageLuminance)) ?? 0.45,
            dynamicRidingVeil: (try? container.decodeIfPresent(Bool.self, forKey: .dynamicRidingVeil)) ?? true
        )
    }
}

/// Persisted per-theme static wallpaper framing & readability configuration.
public struct CustomWallpaperConfig: Codable, Equatable, Hashable, Sendable {
    public static let minZoom: Double = 1.0
    public static let maxZoom: Double = 4.0

    public var isEnabled: Bool
    public var zoom: Double
    public var offsetX: Double
    public var offsetY: Double
    public var dimStrength: Double
    public var imageLuminance: Double
    public var dynamicRidingVeil: Bool

    public init(
        isEnabled: Bool = false,
        zoom: Double = 1.0,
        offsetX: Double = 0.0,
        offsetY: Double = 0.0,
        dimStrength: Double = 0.48,
        imageLuminance: Double = 0.45,
        dynamicRidingVeil: Bool = true
    ) {
        self.isEnabled = isEnabled
        self.zoom = zoom
        self.offsetX = offsetX
        self.offsetY = offsetY
        self.dimStrength = dimStrength
        self.imageLuminance = imageLuminance
        self.dynamicRidingVeil = dynamicRidingVeil
    }

    public func clamped() -> CustomWallpaperConfig {
        CustomWallpaperConfig(
            isEnabled: isEnabled,
            zoom: zoom.isFinite ? max(Self.minZoom, min(Self.maxZoom, zoom)) : 1.0,
            offsetX: offsetX.isFinite ? max(-1.0, min(1.0, offsetX)) : 0.0,
            offsetY: offsetY.isFinite ? max(-1.0, min(1.0, offsetY)) : 0.0,
            dimStrength: dimStrength.isFinite ? max(0.0, min(0.85, dimStrength)) : 0.48,
            imageLuminance: imageLuminance.isFinite ? max(0.0, min(1.0, imageLuminance)) : 0.45,
            dynamicRidingVeil: dynamicRidingVeil
        )
    }

    public func toPresentation(hasImage: Bool) -> WallpaperPresentation {
        let c = clamped()
        return WallpaperPresentation(
            hasWallpaper: c.isEnabled && hasImage,
            dimStrength: c.dimStrength,
            imageLuminance: c.imageLuminance,
            dynamicRidingVeil: c.dynamicRidingVeil
        )
    }
}

/// Vendor-neutral structured battery management system diagnostics summary.
public struct BMSTelemetrySummary: Codable, Equatable, Sendable {
    public var cellCount: Int?
    public var cellVoltagesVolts: [Double]
    public var minCellVolts: Double?
    public var maxCellVolts: Double?
    public var deltaCellMillivolts: Int?
    public var remainingCapacityAh: Double?
    public var designCapacityAh: Double?
    public var cycleCount: Int?
    public var sohPercent: Double?
    public var cellTemperaturesC: [Double]
    public var mosfetTempC: Double?
    public var chargeMosfetOn: Bool?
    public var dischargeMosfetOn: Bool?
    public var balancingActive: Bool?
    public var faultCode: UInt64
    public var faultSummary: String?
    public var protocolLabel: String?
    public var deviceModel: String?
    public var firmwareVersion: String?

    public init(
        cellCount: Int? = nil,
        cellVoltagesVolts: [Double] = [],
        minCellVolts: Double? = nil,
        maxCellVolts: Double? = nil,
        deltaCellMillivolts: Int? = nil,
        remainingCapacityAh: Double? = nil,
        designCapacityAh: Double? = nil,
        cycleCount: Int? = nil,
        sohPercent: Double? = nil,
        cellTemperaturesC: [Double] = [],
        mosfetTempC: Double? = nil,
        chargeMosfetOn: Bool? = nil,
        dischargeMosfetOn: Bool? = nil,
        balancingActive: Bool? = nil,
        faultCode: UInt64 = 0,
        faultSummary: String? = nil,
        protocolLabel: String? = nil,
        deviceModel: String? = nil,
        firmwareVersion: String? = nil
    ) {
        self.cellCount = cellCount
        self.cellVoltagesVolts = cellVoltagesVolts.filter(\.isFinite)
        self.minCellVolts = minCellVolts.flatMap { $0.isFinite ? $0 : nil }
        self.maxCellVolts = maxCellVolts.flatMap { $0.isFinite ? $0 : nil }
        self.deltaCellMillivolts = deltaCellMillivolts
        self.remainingCapacityAh = remainingCapacityAh.flatMap { $0.isFinite ? $0 : nil }
        self.designCapacityAh = designCapacityAh.flatMap { $0.isFinite ? $0 : nil }
        self.cycleCount = cycleCount
        self.sohPercent = sohPercent.flatMap { $0.isFinite ? $0 : nil }
        self.cellTemperaturesC = cellTemperaturesC.filter(\.isFinite)
        self.mosfetTempC = mosfetTempC.flatMap { $0.isFinite ? $0 : nil }
        self.chargeMosfetOn = chargeMosfetOn
        self.dischargeMosfetOn = dischargeMosfetOn
        self.balancingActive = balancingActive
        self.faultCode = faultCode
        self.faultSummary = faultSummary
        self.protocolLabel = protocolLabel
        self.deviceModel = deviceModel
        self.firmwareVersion = firmwareVersion
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.cellCount = container.lossyDecode(Int.self, forKey: .cellCount)
        self.cellVoltagesVolts = (container.lossyDecodeArray(Double.self, forKey: .cellVoltagesVolts) ?? []).filter(\.isFinite)
        self.minCellVolts = container.lossyDecodeFiniteDouble(forKey: .minCellVolts)
        self.maxCellVolts = container.lossyDecodeFiniteDouble(forKey: .maxCellVolts)
        self.deltaCellMillivolts = container.lossyDecode(Int.self, forKey: .deltaCellMillivolts)
        self.remainingCapacityAh = container.lossyDecodeFiniteDouble(forKey: .remainingCapacityAh)
        self.designCapacityAh = container.lossyDecodeFiniteDouble(forKey: .designCapacityAh)
        self.cycleCount = container.lossyDecode(Int.self, forKey: .cycleCount)
        self.sohPercent = container.lossyDecodeFiniteDouble(forKey: .sohPercent)
        self.cellTemperaturesC = (container.lossyDecodeArray(Double.self, forKey: .cellTemperaturesC) ?? []).filter(\.isFinite)
        self.mosfetTempC = container.lossyDecodeFiniteDouble(forKey: .mosfetTempC)
        self.chargeMosfetOn = container.lossyDecode(Bool.self, forKey: .chargeMosfetOn)
        self.dischargeMosfetOn = container.lossyDecode(Bool.self, forKey: .dischargeMosfetOn)
        self.balancingActive = container.lossyDecode(Bool.self, forKey: .balancingActive)
        self.faultCode = container.lossyDecode(UInt64.self, forKey: .faultCode) ?? 0
        self.faultSummary = container.lossyDecode(String.self, forKey: .faultSummary)
        self.protocolLabel = container.lossyDecode(String.self, forKey: .protocolLabel)
        self.deviceModel = container.lossyDecode(String.self, forKey: .deviceModel)
        self.firmwareVersion = container.lossyDecode(String.self, forKey: .firmwareVersion)
    }

    public var resolvedCellCount: Int? {
        if let cellCount, cellCount > 0 { return cellCount }
        return cellVoltagesVolts.isEmpty ? nil : cellVoltagesVolts.count
    }

    public var resolvedMinCellVolts: Double? {
        minCellVolts ?? cellVoltagesVolts.min()
    }

    public var resolvedMaxCellVolts: Double? {
        maxCellVolts ?? cellVoltagesVolts.max()
    }

    public var resolvedDeltaCellMillivolts: Int? {
        if let deltaCellMillivolts { return deltaCellMillivolts }
        guard let minV = resolvedMinCellVolts, let maxV = resolvedMaxCellVolts else { return nil }
        let diffMv = (maxV - minV) * 1000.0
        guard diffMv.isFinite else { return nil }
        if diffMv <= 0 { return 0 }
        if diffMv >= Double(Int.max / 2) { return Int.max / 2 }
        return Int(diffMv.rounded())
    }

    public var maxCellTemperatureC: Double? {
        cellTemperaturesC.max()
    }

    public var hasFault: Bool {
        if faultCode != 0 { return true }
        if let summary = faultSummary, !summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return true
        }
        return false
    }
}

/// Vendor-neutral structured motor-controller diagnostics summary.
public struct ControllerTelemetrySummary: Codable, Equatable, Sendable {
    public var protocolLabel: String?
    public var controllerModel: String?
    public var firmwareVersion: String?
    public var brakeActive: Bool?
    public var throttleDisplayText: String?
    public var faultSummary: String?
    public var rawFrameHex: String?
    public var validFrames: Int?
    public var checksumErrors: Int?
    public var autoSyncedSummary: String?
    public var hasFault: Bool

    public init(
        protocolLabel: String? = nil,
        controllerModel: String? = nil,
        firmwareVersion: String? = nil,
        brakeActive: Bool? = nil,
        throttleDisplayText: String? = nil,
        faultSummary: String? = nil,
        rawFrameHex: String? = nil,
        validFrames: Int? = nil,
        checksumErrors: Int? = nil,
        autoSyncedSummary: String? = nil,
        hasFault: Bool? = nil
    ) {
        self.protocolLabel = Self.nonEmpty(protocolLabel)
        self.controllerModel = Self.nonEmpty(controllerModel)
        self.firmwareVersion = Self.nonEmpty(firmwareVersion)
        self.brakeActive = brakeActive
        self.throttleDisplayText = Self.nonEmpty(throttleDisplayText)
        self.faultSummary = Self.nonEmpty(faultSummary)
        self.rawFrameHex = Self.nonEmpty(rawFrameHex)
        self.validFrames = validFrames.map { max(0, $0) }
        self.checksumErrors = checksumErrors.map { max(0, $0) }
        self.autoSyncedSummary = Self.nonEmpty(autoSyncedSummary)
        let inferredFault = self.faultSummary != nil
        self.hasFault = hasFault ?? inferredFault
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            protocolLabel: container.lossyDecode(String.self, forKey: .protocolLabel),
            controllerModel: container.lossyDecode(String.self, forKey: .controllerModel),
            firmwareVersion: container.lossyDecode(String.self, forKey: .firmwareVersion),
            brakeActive: container.lossyDecode(Bool.self, forKey: .brakeActive),
            throttleDisplayText: container.lossyDecode(String.self, forKey: .throttleDisplayText),
            faultSummary: container.lossyDecode(String.self, forKey: .faultSummary),
            rawFrameHex: container.lossyDecode(String.self, forKey: .rawFrameHex),
            validFrames: container.lossyDecode(Int.self, forKey: .validFrames),
            checksumErrors: container.lossyDecode(Int.self, forKey: .checksumErrors),
            autoSyncedSummary: container.lossyDecode(String.self, forKey: .autoSyncedSummary),
            hasFault: container.lossyDecode(Bool.self, forKey: .hasFault)
        )
    }

    private static func nonEmpty(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }
}

/// Sanitized telemetry observation produced by a single domain plugin or sensor adapter.
public struct TelemetryObservation: Equatable, Sendable {
    public var origin: TelemetryOrigin
    public var observedUptime: TimeInterval
    public var timestamp: Date

    // Motion / GPS
    public var speedKmh: Double?
    public var altitudeMeters: Double?
    public var headingDegrees: Double?
    public var gpsAccuracyMeters: Double?
    public var hasGPSFix: Bool?
    public var latitudeWGS84: Double?
    public var longitudeWGS84: Double?
    public var leanAngleDeg: Double?
    public var longitudinalG: Double?
    public var lateralG: Double?

    // Powertrain / Controller
    public var motorRPM: Int?
    public var busVoltageVolts: Double?
    public var lineCurrentAmps: Double?
    public var phaseCurrentAmps: Double?
    public var powerWatts: Double?
    public var controllerTempC: Double?
    public var motorTempC: Double?
    public var controllerFaultFlags: UInt32?
    public var controllerGear: Int?
    public var frameRateHz: Double?

    // Battery / Range
    public var batteryPercent: Double?
    public var batteryVoltageVolts: Double?
    public var estimatedRangeKm: Double?

    // Vehicle / Chassis
    public var tirePressure: TirePressureReading?
    public var vehicleMainPowerOn: Bool?
    public var vehicleStatusRaw: UInt16?
    public var referenceSpeedKmh: Double?

    // Evidence & Diagnostics
    public var powerEvidence: PowerEvidence?
    public var diagnostics: [String: String]
    public var bmsSummary: BMSTelemetrySummary?
    public var controllerSummary: ControllerTelemetrySummary?

    public init(
        origin: TelemetryOrigin,
        observedUptime: TimeInterval,
        timestamp: Date = Date(),
        speedKmh: Double? = nil,
        altitudeMeters: Double? = nil,
        headingDegrees: Double? = nil,
        gpsAccuracyMeters: Double? = nil,
        hasGPSFix: Bool? = nil,
        latitudeWGS84: Double? = nil,
        longitudeWGS84: Double? = nil,
        leanAngleDeg: Double? = nil,
        longitudinalG: Double? = nil,
        lateralG: Double? = nil,
        motorRPM: Int? = nil,
        busVoltageVolts: Double? = nil,
        lineCurrentAmps: Double? = nil,
        phaseCurrentAmps: Double? = nil,
        powerWatts: Double? = nil,
        controllerTempC: Double? = nil,
        motorTempC: Double? = nil,
        controllerFaultFlags: UInt32? = nil,
        controllerGear: Int? = nil,
        frameRateHz: Double? = nil,
        batteryPercent: Double? = nil,
        batteryVoltageVolts: Double? = nil,
        estimatedRangeKm: Double? = nil,
        tirePressure: TirePressureReading? = nil,
        vehicleMainPowerOn: Bool? = nil,
        vehicleStatusRaw: UInt16? = nil,
        referenceSpeedKmh: Double? = nil,
        powerEvidence: PowerEvidence? = nil,
        diagnostics: [String: String] = [:],
        bmsSummary: BMSTelemetrySummary? = nil,
        controllerSummary: ControllerTelemetrySummary? = nil
    ) {
        self.origin = origin
        self.observedUptime = observedUptime
        self.timestamp = timestamp
        self.speedKmh = speedKmh
        self.altitudeMeters = altitudeMeters
        self.headingDegrees = headingDegrees
        self.gpsAccuracyMeters = gpsAccuracyMeters
        self.hasGPSFix = hasGPSFix
        self.latitudeWGS84 = latitudeWGS84
        self.longitudeWGS84 = longitudeWGS84
        self.leanAngleDeg = leanAngleDeg
        self.longitudinalG = longitudinalG
        self.lateralG = lateralG
        self.motorRPM = motorRPM
        self.busVoltageVolts = busVoltageVolts
        self.lineCurrentAmps = lineCurrentAmps
        self.phaseCurrentAmps = phaseCurrentAmps
        self.powerWatts = powerWatts
        self.controllerTempC = controllerTempC
        self.motorTempC = motorTempC
        self.controllerFaultFlags = controllerFaultFlags
        self.controllerGear = controllerGear
        self.frameRateHz = frameRateHz
        self.batteryPercent = batteryPercent
        self.batteryVoltageVolts = batteryVoltageVolts
        self.estimatedRangeKm = estimatedRangeKm
        self.tirePressure = tirePressure
        self.vehicleMainPowerOn = vehicleMainPowerOn
        self.vehicleStatusRaw = vehicleStatusRaw
        self.referenceSpeedKmh = referenceSpeedKmh
        self.powerEvidence = powerEvidence
        self.diagnostics = diagnostics
        self.bmsSummary = bmsSummary
        self.controllerSummary = controllerSummary
    }
}

/// Arbitrated telemetry field identifiers shown in ownership maps and waterfalls.
public enum TelemetryField: String, CaseIterable, Codable, Hashable, Sendable {
    case speed
    case power
    case batteryPercent
    case batteryVoltage
    case range
    case controllerTemp
    case motorTemp
    case tirePressure
    case powerEvidence

    public var title: String {
        switch self {
        case .speed: return "车速"
        case .power: return "功率"
        case .batteryPercent: return "电量 %"
        case .batteryVoltage: return "电压 V"
        case .range: return "续航"
        case .controllerTemp: return "控温"
        case .motorTemp: return "电机温"
        case .tirePressure: return "胎压"
        case .powerEvidence: return "启停触发"
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = (try? container.decode(String.self)) ?? ""
        self = TelemetryField(rawValue: raw) ?? .speed
    }
}

/// Records which plugin origin currently owns each arbitrated telemetry field.
public struct FieldOwnershipMap: Equatable, Sendable {
    public var owners: [TelemetryField: TelemetryOrigin]

    public init(owners: [TelemetryField: TelemetryOrigin] = [:]) {
        self.owners = owners
    }

    public subscript(field: TelemetryField) -> TelemetryOrigin? {
        owners[field]
    }
}

/// Single row in the live/preview data-source waterfall UI.
public struct FieldWaterfallRow: Identifiable, Codable, Equatable, Sendable {
    public var id: TelemetryField { field }
    public var field: TelemetryField
    public var activeSourceLabel: String
    public var activeDomain: TelemetryDomain?
    public var activePluginID: String?
    public var isLive: Bool
    public var fallbackChain: [String]

    public init(
        field: TelemetryField,
        activeSourceLabel: String,
        activeDomain: TelemetryDomain? = nil,
        activePluginID: String? = nil,
        isLive: Bool,
        fallbackChain: [String]
    ) {
        self.field = field
        self.activeSourceLabel = activeSourceLabel
        self.activeDomain = activeDomain
        self.activePluginID = activePluginID
        self.isLive = isLive
        self.fallbackChain = fallbackChain
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.field = container.lossyDecode(TelemetryField.self, forKey: .field) ?? .speed
        self.activeSourceLabel = container.lossyDecode(String.self, forKey: .activeSourceLabel) ?? ""
        self.activeDomain = container.lossyDecode(TelemetryDomain.self, forKey: .activeDomain)
        self.activePluginID = container.lossyDecode(String.self, forKey: .activePluginID)
        self.isLive = container.lossyDecode(Bool.self, forKey: .isLive) ?? false
        self.fallbackChain = container.lossyDecodeArray(String.self, forKey: .fallbackChain) ?? []
    }
}

/// Complete data-source waterfall snapshot generated by the field arbiter.
public struct DataSourceWaterfall: Codable, Equatable, Sendable {
    public var rows: [FieldWaterfallRow]
    public var generatedAtUptime: TimeInterval

    public init(rows: [FieldWaterfallRow] = [], generatedAtUptime: TimeInterval = 0) {
        self.rows = rows
        self.generatedAtUptime = generatedAtUptime
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.rows = container.lossyDecodeArray(FieldWaterfallRow.self, forKey: .rows) ?? []
        self.generatedAtUptime = container.lossyDecodeFiniteDouble(forKey: .generatedAtUptime) ?? 0
    }
}

/// Unified arbitrated ride telemetry snapshot with optional hardware fields for fixed-skeleton themes.
public struct UnifiedRideSnapshot: Equatable, Sendable {
    // Session & Computed Counters (non-optional)
    public var timestamp: Date
    public var uptime: TimeInterval
    public var isSimulated: Bool
    public var tripDistanceKm: Double
    public var tripDurationSec: TimeInterval
    public var maxSpeedKmh: Double
    public var avgSpeedKmh: Double
    public var peakPowerWatts: Double
    public var peakRegenWatts: Double
    public var tripEnergyWh: Double
    public var effectiveWhPerKm: Double
    public var circumferenceMeters: Double
    public var speedHistory: [Double]
    public var primaryOrigin: TelemetryOrigin?
    public var ownership: FieldOwnershipMap

    // Hardware & Sensor Fields (all Optional for fixed-skeleton `--` rendering)
    public var speedKmh: Double?
    public var powerWatts: Double?
    public var powerLevel: PowerLevel
    public var motorRPM: Int?
    public var busVoltageVolts: Double?
    public var lineCurrentAmps: Double?
    public var phaseCurrentAmps: Double?
    public var controllerTempC: Double?
    public var motorTempC: Double?
    public var controllerFaultFlags: UInt32?
    public var controllerGear: Int?

    public var batteryPercent: Double?
    public var batteryVoltageVolts: Double?
    public var batteryNominalVoltage: Double?
    public var batteryIsEstimated: Bool
    public var batteryOrigin: TelemetryOrigin?
    public var estimatedRangeKm: Double?
    public var rangeMode: RangeCalculationMode

    public var altitudeMeters: Double?
    public var headingDegrees: Double?
    public var gpsAccuracyMeters: Double?
    public var hasGPSFix: Bool
    public var latitudeWGS84: Double?
    public var longitudeWGS84: Double?
    public var leanAngleDeg: Double?
    public var longitudinalG: Double?
    public var lateralG: Double?

    public var vehicleHeadConnected: Bool
    public var controllerConnected: Bool
    public var controllerDeviceName: String?
    public var controllerFrameRateHz: Double?
    public var batteryBMSConnected: Bool
    public var displayConnected: Bool
    public var displayProjectionActive: Bool
    public var displayStatusText: String
    public var vehicleMainPowerOn: Bool?
    public var vehicleStatusRaw: UInt16?

    public var tirePressure: TirePressureReading?
    public var navigation: NavigationHUDState?
    public var weather: WeatherReading?
    public var bmsSummary: BMSTelemetrySummary?
    public var controllerSummary: ControllerTelemetrySummary?

    // Extended Dashboard / Multi-Theme Channels (all defaulted for full backward compatibility)
    public var vehicleTripDistanceKm: Double?
    public var vehicleRunningTimeSec: TimeInterval?
    public var maxLeftLeanDeg: Double
    public var maxRightLeanDeg: Double
    public var phoneBatteryLevel: Double?
    public var phoneIsCharging: Bool
    public var vehicleGear: VehicleGearReading
    public var boost: BoostReading
    public var wallpaper: WallpaperPresentation

    /// Preferred trip distance for display (vehicle-reported trip mileage first, falling back to session distance).
    public var displayedTripDistanceKm: Double {
        if let v = vehicleTripDistanceKm, v.isFinite, v >= 0 {
            return v
        }
        return tripDistanceKm.isFinite ? max(0, tripDistanceKm) : 0
    }

    /// Preferred trip duration for display (vehicle runtime first, falling back to session duration).
    public var displayedTripDurationSec: TimeInterval {
        if let v = vehicleRunningTimeSec, v.isFinite, v >= 0 {
            return v
        }
        return tripDurationSec.isFinite ? max(0, tripDurationSec) : 0
    }

    public init(
        timestamp: Date = Date(),
        uptime: TimeInterval = 0,
        isSimulated: Bool = false,
        tripDistanceKm: Double = 0,
        tripDurationSec: TimeInterval = 0,
        maxSpeedKmh: Double = 0,
        avgSpeedKmh: Double = 0,
        peakPowerWatts: Double = 0,
        peakRegenWatts: Double = 0,
        tripEnergyWh: Double = 0,
        effectiveWhPerKm: Double = 28.0,
        circumferenceMeters: Double = 0.8286,
        speedHistory: [Double] = [],
        primaryOrigin: TelemetryOrigin? = nil,
        ownership: FieldOwnershipMap = FieldOwnershipMap(),
        speedKmh: Double? = nil,
        powerWatts: Double? = nil,
        powerLevel: PowerLevel = .idle,
        motorRPM: Int? = nil,
        busVoltageVolts: Double? = nil,
        lineCurrentAmps: Double? = nil,
        phaseCurrentAmps: Double? = nil,
        controllerTempC: Double? = nil,
        motorTempC: Double? = nil,
        controllerFaultFlags: UInt32? = nil,
        controllerGear: Int? = nil,
        batteryPercent: Double? = nil,
        batteryVoltageVolts: Double? = nil,
        batteryNominalVoltage: Double? = nil,
        batteryIsEstimated: Bool = true,
        batteryOrigin: TelemetryOrigin? = nil,
        estimatedRangeKm: Double? = nil,
        rangeMode: RangeCalculationMode = .dynamicMeasuredWhPerKm,
        altitudeMeters: Double? = nil,
        headingDegrees: Double? = nil,
        gpsAccuracyMeters: Double? = nil,
        hasGPSFix: Bool = false,
        latitudeWGS84: Double? = nil,
        longitudeWGS84: Double? = nil,
        leanAngleDeg: Double? = nil,
        longitudinalG: Double? = nil,
        lateralG: Double? = nil,
        vehicleHeadConnected: Bool = false,
        controllerConnected: Bool = false,
        controllerDeviceName: String? = nil,
        controllerFrameRateHz: Double? = nil,
        batteryBMSConnected: Bool = false,
        displayConnected: Bool = false,
        displayProjectionActive: Bool = false,
        displayStatusText: String = "未推流",
        vehicleMainPowerOn: Bool? = nil,
        vehicleStatusRaw: UInt16? = nil,
        tirePressure: TirePressureReading? = nil,
        navigation: NavigationHUDState? = nil,
        weather: WeatherReading? = nil,
        bmsSummary: BMSTelemetrySummary? = nil,
        vehicleTripDistanceKm: Double? = nil,
        vehicleRunningTimeSec: TimeInterval? = nil,
        maxLeftLeanDeg: Double = 0,
        maxRightLeanDeg: Double = 0,
        phoneBatteryLevel: Double? = nil,
        phoneIsCharging: Bool = false,
        vehicleGear: VehicleGearReading = VehicleGearReading(),
        boost: BoostReading = BoostReading(),
        wallpaper: WallpaperPresentation = WallpaperPresentation(),
        controllerSummary: ControllerTelemetrySummary? = nil
    ) {
        self.timestamp = timestamp
        self.uptime = uptime
        self.isSimulated = isSimulated
        self.tripDistanceKm = tripDistanceKm
        self.tripDurationSec = tripDurationSec
        self.maxSpeedKmh = maxSpeedKmh
        self.avgSpeedKmh = avgSpeedKmh
        self.peakPowerWatts = peakPowerWatts
        self.peakRegenWatts = peakRegenWatts
        self.tripEnergyWh = tripEnergyWh
        self.effectiveWhPerKm = effectiveWhPerKm
        self.circumferenceMeters = circumferenceMeters
        self.speedHistory = speedHistory
        self.primaryOrigin = primaryOrigin
        self.ownership = ownership
        self.speedKmh = speedKmh
        self.powerWatts = powerWatts
        self.powerLevel = powerLevel
        self.motorRPM = motorRPM
        self.busVoltageVolts = busVoltageVolts
        self.lineCurrentAmps = lineCurrentAmps
        self.phaseCurrentAmps = phaseCurrentAmps
        self.controllerTempC = controllerTempC
        self.motorTempC = motorTempC
        self.controllerFaultFlags = controllerFaultFlags
        self.controllerGear = controllerGear
        self.batteryPercent = batteryPercent
        self.batteryVoltageVolts = batteryVoltageVolts
        self.batteryNominalVoltage = batteryNominalVoltage
        self.batteryIsEstimated = batteryIsEstimated
        self.batteryOrigin = batteryOrigin
        self.estimatedRangeKm = estimatedRangeKm
        self.rangeMode = rangeMode
        self.altitudeMeters = altitudeMeters
        self.headingDegrees = headingDegrees
        self.gpsAccuracyMeters = gpsAccuracyMeters
        self.hasGPSFix = hasGPSFix
        self.latitudeWGS84 = latitudeWGS84
        self.longitudeWGS84 = longitudeWGS84
        self.leanAngleDeg = leanAngleDeg
        self.longitudinalG = longitudinalG
        self.lateralG = lateralG
        self.vehicleHeadConnected = vehicleHeadConnected
        self.controllerConnected = controllerConnected
        self.controllerDeviceName = controllerDeviceName
        self.controllerFrameRateHz = controllerFrameRateHz
        self.batteryBMSConnected = batteryBMSConnected
        self.displayConnected = displayConnected
        self.displayProjectionActive = displayProjectionActive
        self.displayStatusText = displayStatusText
        self.vehicleMainPowerOn = vehicleMainPowerOn
        self.vehicleStatusRaw = vehicleStatusRaw
        self.tirePressure = tirePressure
        self.navigation = navigation
        self.weather = weather
        self.bmsSummary = bmsSummary
        self.controllerSummary = controllerSummary
        self.vehicleTripDistanceKm = vehicleTripDistanceKm
        self.vehicleRunningTimeSec = vehicleRunningTimeSec
        self.maxLeftLeanDeg = maxLeftLeanDeg
        self.maxRightLeanDeg = maxRightLeanDeg
        self.phoneBatteryLevel = phoneBatteryLevel
        self.phoneIsCharging = phoneIsCharging
        self.vehicleGear = vehicleGear
        self.boost = boost
        self.wallpaper = wallpaper
    }

    /// Cardinal direction shorthand (N / NE / E / SE / S / SW / W / NW) or `--` if heading is unavailable.
    public var cardinalHeading: String {
        guard let headingDegrees, headingDegrees.isFinite else { return "--" }
        let dirs = ["N", "NE", "E", "SE", "S", "SW", "W", "NW"]
        let normalized = ((headingDegrees.truncatingRemainder(dividingBy: 360)) + 360)
            .truncatingRemainder(dividingBy: 360)
        let index = Int((normalized + 22.5) / 45.0) % 8
        return dirs[index]
    }

    public var headingFormatted: String {
        guard let headingDegrees, headingDegrees.isFinite else { return "--" }
        let deg = Int(((headingDegrees.truncatingRemainder(dividingBy: 360)) + 360)
            .truncatingRemainder(dividingBy: 360).rounded()) % 360
        return "\(cardinalHeading) \(deg)°"
    }

    public var durationFormatted: String {
        guard tripDurationSec.isFinite, tripDurationSec >= 0 else { return "00:00" }
        let clamped = min(tripDurationSec, Double(Int.max / 2))
        let total = Int(clamped)
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        }
        return String(format: "%02d:%02d", m, s)
    }

    public var batteryStatusWord: String {
        guard let pct = batteryPercent else { return "待读取" }
        if pct >= 60 { return "充足" }
        if pct >= 30 { return "正常" }
        if pct >= 15 { return "偏低" }
        return "低电"
    }
}
