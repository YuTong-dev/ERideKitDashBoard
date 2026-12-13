import Foundation

/// Lifecycle state of an accessory display wake capability.
public enum DisplayWakeState: Equatable, Sendable {
    case disabled
    case standby
    case waking(modeID: String)
    case active(modeID: String, rttMs: Double?)
    case exitedByVehicle
    case failed(String)

    public var isActive: Bool {
        if case .active = self { return true }
        return false
    }

    public var isActiveOrWaking: Bool {
        switch self {
        case .active, .waking:
            return true
        case .disabled, .standby, .exitedByVehicle, .failed:
            return false
        }
    }
}

/// Optional capability exposed by a vehicle head plugin that can wake/sleep an onboard display.
public protocol DisplayWakeCapability: AnyObject, Sendable {
    var isDisplayWakeEnabled: Bool { get }
    var displayWakeState: DisplayWakeState { get }
    var onDisplayWakeStateChanged: (@Sendable (DisplayWakeState) -> Void)? { get set }
    var onVehicleExitedDisplay: (@Sendable () -> Void)? { get set }

    func requestDisplayWake(modeID: String?, forceIfAuthenticated: Bool)
    func requestDisplaySleep()
}

/// Optional capability for plugins that can synchronize vehicle native overlay light/dark appearance.
public protocol NativeOverlayAppearanceCapability: AnyObject, Sendable {
    func setNativeOverlayLightAppearance(_ isLight: Bool)
}

/// Optional capability for plugins that adjust internal behavior when field ownership shifts.
public protocol FieldYieldSubscriber: AnyObject, Sendable {
    func fieldOwnershipDidChange(_ ownership: FieldOwnershipMap)
}

/// Hardware parameters automatically discovered from a controller or vehicle head plugin.
public struct AutoSyncedVehicleParams: Equatable, Sendable {
    public var pluginID: String
    public var polePairs: Int?
    public var wheelDiameterInches: Double?
    public var gearRatio: Double?
    public var suggestedCircumferenceMeters: Double?
    public var controllerModelName: String?
    public var tireSpecText: String?
    public var ratedVoltageVolts: Double?
    public var maxLineCurrentAmps: Double?
    public var ratedBatteryCapacityAh: Double?
    public var firmwareVersion: String?

    public init(
        pluginID: String,
        polePairs: Int? = nil,
        wheelDiameterInches: Double? = nil,
        gearRatio: Double? = nil,
        suggestedCircumferenceMeters: Double? = nil,
        controllerModelName: String? = nil,
        tireSpecText: String? = nil,
        ratedVoltageVolts: Double? = nil,
        maxLineCurrentAmps: Double? = nil,
        ratedBatteryCapacityAh: Double? = nil,
        firmwareVersion: String? = nil
    ) {
        self.pluginID = pluginID
        self.polePairs = polePairs
        self.wheelDiameterInches = wheelDiameterInches
        self.gearRatio = gearRatio
        self.suggestedCircumferenceMeters = suggestedCircumferenceMeters
        self.controllerModelName = controllerModelName
        self.tireSpecText = tireSpecText
        self.ratedVoltageVolts = ratedVoltageVolts
        self.maxLineCurrentAmps = maxLineCurrentAmps
        self.ratedBatteryCapacityAh = ratedBatteryCapacityAh
        self.firmwareVersion = firmwareVersion
    }

    /// Returns `true` when at least one valid hardware parameter or identity field is present.
    public var hasAnyValue: Bool {
        if let p = polePairs, (1...64).contains(p) { return true }
        if let inches = wheelDiameterInches, inches.isFinite, inches >= 4.0, inches <= 40.0 { return true }
        if let ratio = gearRatio, ratio.isFinite, ratio >= 0.2, ratio <= 20.0 { return true }
        if let circ = suggestedCircumferenceMeters, circ.isFinite, circ >= 0.20, circ <= 3.50 { return true }
        if let model = controllerModelName?.trimmingCharacters(in: .whitespacesAndNewlines), !model.isEmpty { return true }
        if let tire = tireSpecText?.trimmingCharacters(in: .whitespacesAndNewlines), !tire.isEmpty { return true }
        if let v = ratedVoltageVolts, v.isFinite, v > 0 { return true }
        if let cur = maxLineCurrentAmps, cur.isFinite, cur > 0 { return true }
        if let cap = ratedBatteryCapacityAh, cap.isFinite, cap > 0 { return true }
        if let fw = firmwareVersion?.trimmingCharacters(in: .whitespacesAndNewlines), !fw.isEmpty { return true }
        return false
    }

    /// Concise user-facing Chinese summary of discovered controller parameters.
    public var userSummaryText: String {
        var parts: [String] = []
        if let model = controllerModelName?.trimmingCharacters(in: .whitespacesAndNewlines), !model.isEmpty {
            if let fw = firmwareVersion?.trimmingCharacters(in: .whitespacesAndNewlines), !fw.isEmpty {
                parts.append("\(model) (\(fw))")
            } else {
                parts.append(model)
            }
        } else if let fw = firmwareVersion?.trimmingCharacters(in: .whitespacesAndNewlines), !fw.isEmpty {
            parts.append("固件 \(fw)")
        }
        if let tire = tireSpecText?.trimmingCharacters(in: .whitespacesAndNewlines), !tire.isEmpty {
            parts.append("轮胎 \(tire)")
        } else if let inches = wheelDiameterInches, inches.isFinite, inches >= 4.0, inches <= 40.0 {
            let rounded = (inches * 10.0).rounded() / 10.0
            if abs(rounded - rounded.rounded()) < 0.05 {
                parts.append(String(format: "%.0f寸轮径", rounded))
            } else {
                parts.append(String(format: "%.1f寸轮径", rounded))
            }
        }
        if let circ = suggestedCircumferenceMeters, circ.isFinite, circ >= 0.20, circ <= 3.50 {
            parts.append(String(format: "周长 %.2fm", circ))
        }
        if let p = polePairs, (1...64).contains(p) {
            parts.append("\(p)极对")
        }
        if let ratio = gearRatio, ratio.isFinite, ratio >= 0.2, ratio <= 20.0 {
            parts.append(String(format: "传动比 %.2f", ratio))
        }
        if let v = ratedVoltageVolts, v.isFinite, v > 0, v <= 1000 {
            parts.append(String(format: "%.0fV", v))
        }
        if let cur = maxLineCurrentAmps, cur.isFinite, cur > 0, cur <= 5000 {
            parts.append(String(format: "母线限流 %.0fA", cur))
        }
        if let cap = ratedBatteryCapacityAh, cap.isFinite, cap > 0, cap <= 5000 {
            parts.append(String(format: "%.0fAh", cap))
        }
        return parts.joined(separator: " · ")
    }
}

/// Optional capability for controller plugins that emit discovered hardware geometry parameters.
public protocol AutoParamSyncCapability: AnyObject, Sendable {
    var onAutoParamsDiscovered: (@Sendable (AutoSyncedVehicleParams) -> Void)? { get set }
}
