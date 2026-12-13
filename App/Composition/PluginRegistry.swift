import ERideCore
import ERideDomain
import ERideRendering
import Foundation
import PluginBatteryANTBMS
import PluginBatteryDalyBMS
import PluginBatteryJBDBMS
import PluginBatteryJKBMS
import PluginBatteryLanbaoBMS
import PluginBatteryLuxingBMS
import PluginBatteryTianPowerBMS
import PluginBatteryXiaohaBLE
import PluginBatteryYanyangBMS
import PluginControllerAPT
import PluginControllerAUSI
import PluginControllerBST
import PluginControllerFarDriver
import PluginControllerLingbo
import PluginControllerSPD
import PluginControllerSuniu
import PluginControllerYanxin
import PluginDisplayNinebot
import PluginDisplayOpenCast
import PluginDisplayZeeho
import PluginThemeMarketNinebot
import PluginVehicleM365
import PluginVehicleNinebot
import PluginVehicleOpenCAN

/// Central plugin registry, preset builder, and dynamic 4D hardware factory.
enum PluginRegistry {
    struct DisplayRuntimeSettings: Equatable, Sendable {
        var pluginID: String
        var screenProfile: DashScreenProfile
        var configuredScreenProfile: DashScreenProfile?
        var targetFPS: Int
        var idleFrameGateEnabled: Bool
        var allowReusePort: Bool
        var targetIPOverride: String?
        var pluginConfigData: Data?
    }
    enum QuickPreset: String, CaseIterable, Identifiable {
        case ninebotLingbo = "ninebot_lingbo"
        case ninebotStock = "ninebot_stock"
        case phoneOnly = "phone_only"

        var id: String { rawValue }

        var title: String {
            switch self {
            case .ninebotLingbo: return "九号 + 凌博"
            case .ninebotStock: return "九号原厂整车"
            case .phoneOnly: return "纯手机传感"
            }
        }

        var subtitle: String {
            switch self {
            case .ninebotLingbo: return "九号车机 + 九号仪表投屏 + 凌博 FOC 控制器"
            case .ninebotStock: return "九号车机 + 九号仪表投屏（原厂电控）"
            case .phoneOnly: return "无外接蓝牙硬件，纯 GPS + 手机惯导记录"
            }
        }
    }

    static let allDescriptors: [PluginSettingsDescriptor] = [
        NinebotTelemetrySession.settingsDescriptor,
        M365VehicleHeadPlugin.settingsDescriptor,
        OpenCANVehicleHeadPlugin.settingsDescriptor,
        NinebotDisplayPlugin.settingsDescriptor,
        ZeehoDisplayPlugin.settingsDescriptor,
        OpenCastDisplayPlugin.settingsDescriptor,
        LingboControllerDriver.settingsDescriptor,
        FarDriverControllerDriver.settingsDescriptor,
        APTControllerDriver.settingsDescriptor,
        SPDControllerDriver.settingsDescriptor,
        YanxinControllerDriver.settingsDescriptor,
        SuniuControllerDriver.settingsDescriptor,
        AUSIControllerDriver.settingsDescriptor,
        BSTControllerDriver.settingsDescriptor,
        JKBMSDriver.settingsDescriptor,
        ANTBMSDriver.settingsDescriptor,
        DalyBMSDriver.settingsDescriptor,
        JBDBMSDriver.settingsDescriptor,
        TianPowerBMSDriver.settingsDescriptor,
        YanyangBMSDriver.settingsDescriptor,
        LanbaoBMSDriver.settingsDescriptor,
        LuxingBMSDriver.settingsDescriptor,
        XiaohaBLEDriver.settingsDescriptor
    ]

    /// Theme-market compatibility dialect plugins (separate from the 4 hardware slots so
    /// `ERideThemeEngine` remains strictly vendor-neutral while supporting third-party theme markets).
    static let themeMarketDialects: [any ThemeMarketDialectPlugin] = [
        NinebotThemeMarketDialect()
    ]

    static func descriptors(for slot: PluginSlotKind) -> [PluginSettingsDescriptor] {
        let filtered = allDescriptors.filter { $0.slotKind == slot }
        guard slot == .vehicleHead else { return filtered }
        return filtered.sorted { lhs, rhs in
            let rank: (String) -> Int = { pluginID in
                switch pluginID {
                case NinebotTelemetrySession.pluginID: return 0
                case M365VehicleHeadPlugin.pluginID: return 1
                case OpenCANVehicleHeadPlugin.pluginID: return 2
                default: return 1
                }
            }
            return rank(lhs.pluginID) < rank(rhs.pluginID)
        }
    }

    static func descriptor(for pluginID: String?) -> PluginSettingsDescriptor? {
        guard let pluginID else { return nil }
        return allDescriptors.first { $0.pluginID == pluginID }
    }

    static func makePresetProfile(_ preset: QuickPreset, customName: String? = nil) -> VehicleProfile {
        let trimmedName = customName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        switch preset {
        case .ninebotLingbo:
            var configs: [String: Data] = [:]
            if let d = NinebotVehicleConfig().encodedData() {
                configs[NinebotTelemetrySession.pluginID] = d
            }
            if let d = NinebotDisplayConfig().encodedData() {
                configs[NinebotDisplayPlugin.pluginID] = d
            }
            if let d = LingboVehicleConfig().encodedData() {
                configs[LingboControllerDriver.pluginID] = d
            }
            return VehicleProfile.template(
                name: trimmedName.isEmpty ? "九号 + 凌博改装车" : trimmedName,
                vehiclePluginID: NinebotTelemetrySession.pluginID,
                displayPluginID: NinebotDisplayPlugin.pluginID,
                controllerPluginID: LingboControllerDriver.pluginID,
                batteryPluginID: nil,
                batteryPack: BatteryPackSpec(
                    platform: .auto,
                    chemistry: .ncm,
                    capacityAh: 30,
                    baseWhPerKm: 28,
                    autoLearnWhPerKm: true,
                    batteryPercentSourcePreference: .automatic
                ),
                fieldAuthority: FieldAuthorityPolicy(
                    speedPriority: [.controller, .vehicleHead, .phoneSensor],
                    powerPriority: [.controller, .vehicleHead, .batteryBMS],
                    batteryPercentPriority: [.batteryBMS, .vehicleHead, .controller],
                    batteryVoltagePriority: [.batteryBMS, .controller, .vehicleHead],
                    rangePriority: [.controller, .vehicleHead, .batteryBMS],
                    tempPriority: [.controller, .batteryBMS, .vehicleHead],
                    tirePressurePriority: [.vehicleHead, .controller],
                    allowVoltageEstimatedSOCFallback: true
                ),
                autoRide: AutoRidePolicy(
                    enabled: true,
                    autoStartProjectionOnPowerOn: true,
                    autoArchiveOnPowerOff: true
                ),
                pluginConfigs: configs
            )

        case .ninebotStock:
            var configs: [String: Data] = [:]
            if let d = NinebotVehicleConfig().encodedData() {
                configs[NinebotTelemetrySession.pluginID] = d
            }
            if let d = NinebotDisplayConfig().encodedData() {
                configs[NinebotDisplayPlugin.pluginID] = d
            }
            return VehicleProfile.template(
                name: trimmedName.isEmpty ? "九号原厂车" : trimmedName,
                vehiclePluginID: NinebotTelemetrySession.pluginID,
                displayPluginID: NinebotDisplayPlugin.pluginID,
                controllerPluginID: nil,
                batteryPluginID: nil,
                batteryPack: BatteryPackSpec(
                    platform: .auto,
                    chemistry: .ncm,
                    capacityAh: 30,
                    baseWhPerKm: 28,
                    autoLearnWhPerKm: true,
                    batteryPercentSourcePreference: .preferVehicleOrBMS
                ),
                fieldAuthority: FieldAuthorityPolicy(
                    speedPriority: [.vehicleHead, .phoneSensor],
                    powerPriority: [.vehicleHead, .batteryBMS],
                    batteryPercentPriority: [.vehicleHead, .batteryBMS],
                    batteryVoltagePriority: [.vehicleHead, .batteryBMS],
                    rangePriority: [.vehicleHead, .batteryBMS],
                    tempPriority: [.vehicleHead, .batteryBMS],
                    tirePressurePriority: [.vehicleHead],
                    allowVoltageEstimatedSOCFallback: true
                ),
                autoRide: AutoRidePolicy(
                    enabled: true,
                    autoStartProjectionOnPowerOn: true,
                    autoArchiveOnPowerOff: true
                ),
                pluginConfigs: configs
            )

        case .phoneOnly:
            return VehicleProfile.phoneOnlyPreset(
                name: trimmedName.isEmpty ? "纯手机传感骑行" : trimmedName
            )
        }
    }

    static func makeVehicleHead(for profile: VehicleProfile) -> (any VehicleHeadPlugin)? {
        switch profile.vehiclePluginID {
        case NinebotTelemetrySession.pluginID:
            let config = NinebotVehicleConfig.decode(from: profile, pluginID: NinebotTelemetrySession.pluginID)
            return NinebotTelemetrySession(config: config)
        case M365VehicleHeadPlugin.pluginID:
            let config = M365VehicleConfig.decode(from: profile, pluginID: M365VehicleHeadPlugin.pluginID)
            return M365VehicleHeadPlugin(config: config)
        case OpenCANVehicleHeadPlugin.pluginID:
            let config = OpenCANVehicleConfig.decode(from: profile, pluginID: OpenCANVehicleHeadPlugin.pluginID)
            return OpenCANVehicleHeadPlugin(config: config)
        default:
            return nil
        }
    }

    static func makeDisplayOutput(for profile: VehicleProfile) -> (any DisplayOutputPort)? {
        switch profile.displayPluginID {
        case NinebotDisplayPlugin.pluginID:
            let config = NinebotDisplayConfig.decode(from: profile, pluginID: NinebotDisplayPlugin.pluginID)
            return NinebotDisplayPlugin(config: config)
        case ZeehoDisplayPlugin.pluginID:
            let config = ZeehoDisplayConfig.decode(from: profile, pluginID: ZeehoDisplayPlugin.pluginID)
            return ZeehoDisplayPlugin(
                config: config,
                profileID: profile.id,
                secretStore: ScopedKeychainStore(),
                logger: AppLogger.shared
            )
        case OpenCastDisplayPlugin.pluginID:
            let config = OpenCastDisplayConfig.decode(from: profile, pluginID: OpenCastDisplayPlugin.pluginID)
            return OpenCastDisplayPlugin(config: config)
        default:
            return nil
        }
    }

    static func makeControllerDriver(for profile: VehicleProfile) -> (any MotorControllerDriver)? {
        switch profile.controllerPluginID {
        case LingboControllerDriver.pluginID:
            let config = LingboVehicleConfig.decode(from: profile, pluginID: LingboControllerDriver.pluginID)
            return LingboControllerDriver(
                config: config,
                circumferenceMeters: profile.calibration.circumferenceMeters,
                gearRatio: profile.calibration.gearRatio,
                speedCalibrationFactor: profile.calibration.speedCalibrationFactor
            )
        case FarDriverControllerDriver.pluginID:
            let config = FarDriverVehicleConfig.decode(from: profile, pluginID: FarDriverControllerDriver.pluginID)
            return FarDriverControllerDriver(
                config: config,
                circumferenceMeters: profile.calibration.circumferenceMeters
            )
        case APTControllerDriver.pluginID:
            let config = APTVehicleConfig.decode(from: profile, pluginID: APTControllerDriver.pluginID)
            return APTControllerDriver(
                config: config,
                circumferenceMeters: profile.calibration.circumferenceMeters
            )
        case SPDControllerDriver.pluginID:
            let config = SPDVehicleConfig.decode(from: profile, pluginID: SPDControllerDriver.pluginID)
            return SPDControllerDriver(
                config: config,
                calibration: profile.calibration
            )
        case YanxinControllerDriver.pluginID:
            let config = YanxinVehicleConfig.decode(from: profile, pluginID: YanxinControllerDriver.pluginID)
            return YanxinControllerDriver(
                config: config,
                circumferenceMeters: profile.calibration.circumferenceMeters,
                gearRatio: profile.calibration.gearRatio,
                speedCalibrationFactor: profile.calibration.speedCalibrationFactor
            )
        case SuniuControllerDriver.pluginID:
            let config = SuniuVehicleConfig.decode(from: profile, pluginID: SuniuControllerDriver.pluginID)
            return SuniuControllerDriver(
                config: config,
                circumferenceMeters: profile.calibration.circumferenceMeters,
                gearRatio: profile.calibration.gearRatio,
                speedCalibrationFactor: profile.calibration.speedCalibrationFactor
            )
        case AUSIControllerDriver.pluginID:
            let config = AUSIVehicleConfig.decode(from: profile, pluginID: AUSIControllerDriver.pluginID)
            return AUSIControllerDriver(
                config: config,
                circumferenceMeters: profile.calibration.circumferenceMeters,
                gearRatio: profile.calibration.gearRatio,
                speedCalibrationFactor: profile.calibration.speedCalibrationFactor
            )
        case BSTControllerDriver.pluginID:
            let config = BSTVehicleConfig.decode(from: profile, pluginID: BSTControllerDriver.pluginID)
            return BSTControllerDriver(
                config: config,
                speedCalibrationFactor: profile.calibration.speedCalibrationFactor
            )
        default:
            return nil
        }
    }

    static func effectiveControllerCapabilities(for driver: any MotorControllerDriver) -> ControllerCapabilityProfile {
        driver.capabilities
    }

    static func effectiveControllerCapabilities(for profile: VehicleProfile?) -> ControllerCapabilityProfile {
        guard let profile, let driver = makeControllerDriver(for: profile) else {
            return ControllerCapabilityProfile()
        }
        return effectiveControllerCapabilities(for: driver)
    }

    /// Returns the runtime profile passed to `GenericControllerClient.configure(profile:secret:)`.
    /// All password-bearing controllers (`Lingbo`, `Yanxin`) consume secrets directly in memory via
    /// `configure(profile:secret:)` and never persist credentials inside `VehicleProfile.pluginConfigs`.
    static func runtimeControllerProfile(from profile: VehicleProfile, secret: String?) -> VehicleProfile {
        _ = secret
        return profile
    }

    static func isControllerAutoConnectEnabled(for profile: VehicleProfile) -> Bool {
        guard let pluginID = profile.controllerPluginID else { return true }
        switch pluginID {
        case LingboControllerDriver.pluginID:
            return LingboVehicleConfig.decode(from: profile, pluginID: pluginID).autoConnect
        case FarDriverControllerDriver.pluginID:
            return FarDriverVehicleConfig.decode(from: profile, pluginID: pluginID).autoConnect
        case APTControllerDriver.pluginID:
            return APTVehicleConfig.decode(from: profile, pluginID: pluginID).autoConnect
        case SPDControllerDriver.pluginID:
            return SPDVehicleConfig.decode(from: profile, pluginID: pluginID).autoConnect
        case YanxinControllerDriver.pluginID:
            return YanxinVehicleConfig.decode(from: profile, pluginID: pluginID).autoConnect
        case SuniuControllerDriver.pluginID:
            return SuniuVehicleConfig.decode(from: profile, pluginID: pluginID).autoConnect
        case AUSIControllerDriver.pluginID:
            return AUSIVehicleConfig.decode(from: profile, pluginID: pluginID).autoConnect
        case BSTControllerDriver.pluginID:
            return BSTVehicleConfig.decode(from: profile, pluginID: pluginID).autoConnect
        default:
            return readBoolFlag(from: profile, pluginID: pluginID, key: "autoConnect", defaultValue: true)
        }
    }

    static func isControllerAlwaysPowered(for profile: VehicleProfile) -> Bool {
        guard let pluginID = profile.controllerPluginID else { return false }
        switch pluginID {
        case LingboControllerDriver.pluginID:
            return LingboVehicleConfig.decode(from: profile, pluginID: pluginID).isAlwaysPowered
        case FarDriverControllerDriver.pluginID:
            return FarDriverVehicleConfig.decode(from: profile, pluginID: pluginID).isAlwaysPowered
        case APTControllerDriver.pluginID:
            return APTVehicleConfig.decode(from: profile, pluginID: pluginID).isAlwaysPowered
        case SPDControllerDriver.pluginID:
            return SPDVehicleConfig.decode(from: profile, pluginID: pluginID).isAlwaysPowered
        case YanxinControllerDriver.pluginID:
            return YanxinVehicleConfig.decode(from: profile, pluginID: pluginID).isAlwaysPowered
        case SuniuControllerDriver.pluginID:
            return SuniuVehicleConfig.decode(from: profile, pluginID: pluginID).isAlwaysPowered
        case AUSIControllerDriver.pluginID:
            return AUSIVehicleConfig.decode(from: profile, pluginID: pluginID).isAlwaysPowered
        case BSTControllerDriver.pluginID:
            return BSTVehicleConfig.decode(from: profile, pluginID: pluginID).isAlwaysPowered
        default:
            return readBoolFlag(from: profile, pluginID: pluginID, key: "isAlwaysPowered", defaultValue: false)
        }
    }

    static func updateControllerCommonFlag(in profile: inout VehicleProfile, key: String, value: Bool) {
        guard let pluginID = profile.controllerPluginID else { return }
        switch pluginID {
        case LingboControllerDriver.pluginID:
            var cfg = LingboVehicleConfig.decode(from: profile, pluginID: pluginID)
            if key == "autoConnect" { cfg.autoConnect = value }
            if key == "isAlwaysPowered" { cfg.isAlwaysPowered = value }
            cfg.ffc0Password = nil
            if let data = cfg.encodedData() {
                profile.pluginConfigs[pluginID] = data
            }
        case FarDriverControllerDriver.pluginID:
            var cfg = FarDriverVehicleConfig.decode(from: profile, pluginID: pluginID)
            if key == "autoConnect" { cfg.autoConnect = value }
            if key == "isAlwaysPowered" { cfg.isAlwaysPowered = value }
            if let data = cfg.encodedData() {
                profile.pluginConfigs[pluginID] = data
            }
        case APTControllerDriver.pluginID:
            var cfg = APTVehicleConfig.decode(from: profile, pluginID: pluginID)
            if key == "autoConnect" { cfg.autoConnect = value }
            if key == "isAlwaysPowered" { cfg.isAlwaysPowered = value }
            if let data = cfg.encodedData() {
                profile.pluginConfigs[pluginID] = data
            }
        case SPDControllerDriver.pluginID:
            var cfg = SPDVehicleConfig.decode(from: profile, pluginID: pluginID)
            if key == "autoConnect" { cfg.autoConnect = value }
            if key == "isAlwaysPowered" { cfg.isAlwaysPowered = value }
            if let data = cfg.encodedData() {
                profile.pluginConfigs[pluginID] = data
            }
        case YanxinControllerDriver.pluginID:
            var cfg = YanxinVehicleConfig.decode(from: profile, pluginID: pluginID)
            if key == "autoConnect" { cfg.autoConnect = value }
            if key == "isAlwaysPowered" { cfg.isAlwaysPowered = value }
            if let data = cfg.encodedData() {
                profile.pluginConfigs[pluginID] = data
            }
        case SuniuControllerDriver.pluginID:
            var cfg = SuniuVehicleConfig.decode(from: profile, pluginID: pluginID)
            if key == "autoConnect" { cfg.autoConnect = value }
            if key == "isAlwaysPowered" { cfg.isAlwaysPowered = value }
            if let data = cfg.encodedData() {
                profile.pluginConfigs[pluginID] = data
            }
        case AUSIControllerDriver.pluginID:
            var cfg = AUSIVehicleConfig.decode(from: profile, pluginID: pluginID)
            if key == "autoConnect" { cfg.autoConnect = value }
            if key == "isAlwaysPowered" { cfg.isAlwaysPowered = value }
            if let data = cfg.encodedData() {
                profile.pluginConfigs[pluginID] = data
            }
        case BSTControllerDriver.pluginID:
            var cfg = BSTVehicleConfig.decode(from: profile, pluginID: pluginID)
            if key == "autoConnect" { cfg.autoConnect = value }
            if key == "isAlwaysPowered" { cfg.isAlwaysPowered = value }
            if let data = cfg.encodedData() {
                profile.pluginConfigs[pluginID] = data
            }
        default:
            writeJSONFlag(in: &profile, pluginID: pluginID, key: key, value: value)
        }
    }

    static func controllerAdaptivePollingConfig(for profile: VehicleProfile) -> (enabled: Bool, intervalMs: Int) {
        guard let pluginID = profile.controllerPluginID else { return (true, 200) }
        if pluginID == LingboControllerDriver.pluginID {
            let cfg = LingboVehicleConfig.decode(from: profile, pluginID: pluginID)
            return (cfg.adaptivePollingEnabled, cfg.manualPollIntervalMs)
        }
        let enabled = readBoolFlag(from: profile, pluginID: pluginID, key: "adaptivePollingEnabled", defaultValue: true)
        let interval = readIntFlag(from: profile, pluginID: pluginID, key: "manualPollIntervalMs", defaultValue: 200)
        return (enabled, max(100, min(1000, interval)))
    }

    static func updateControllerAdaptivePolling(in profile: inout VehicleProfile, enabled: Bool, intervalMs: Int) {
        guard let pluginID = profile.controllerPluginID else { return }
        let clamped = max(100, min(1000, intervalMs))
        if pluginID == LingboControllerDriver.pluginID {
            var cfg = LingboVehicleConfig.decode(from: profile, pluginID: pluginID)
            cfg.adaptivePollingEnabled = enabled
            cfg.manualPollIntervalMs = clamped
            cfg.ffc0Password = nil
            if let data = cfg.encodedData() {
                profile.pluginConfigs[pluginID] = data
            }
            return
        }
        writeJSONFlag(in: &profile, pluginID: pluginID, key: "adaptivePollingEnabled", value: enabled)
        writeJSONFlag(in: &profile, pluginID: pluginID, key: "manualPollIntervalMs", value: clamped)
    }

    static func controllerAPTProtocolMode(for profile: VehicleProfile) -> APTProtocolMode? {
        guard profile.controllerPluginID == APTControllerDriver.pluginID else { return nil }
        return APTVehicleConfig.decode(from: profile, pluginID: APTControllerDriver.pluginID).protocolMode
    }

    static func updateControllerAPTProtocolMode(in profile: inout VehicleProfile, mode: APTProtocolMode) {
        guard profile.controllerPluginID == APTControllerDriver.pluginID else { return }
        var cfg = APTVehicleConfig.decode(from: profile, pluginID: APTControllerDriver.pluginID)
        cfg.protocolMode = mode
        if let data = cfg.encodedData() {
            profile.pluginConfigs[APTControllerDriver.pluginID] = data
        }
    }

    static func controllerFarDriverKeepalive(for profile: VehicleProfile) -> Bool? {
        guard profile.controllerPluginID == FarDriverControllerDriver.pluginID else { return nil }
        return FarDriverVehicleConfig.decode(from: profile, pluginID: FarDriverControllerDriver.pluginID).sendStatusKeepalive
    }

    static func updateControllerFarDriverKeepalive(in profile: inout VehicleProfile, enabled: Bool) {
        guard profile.controllerPluginID == FarDriverControllerDriver.pluginID else { return }
        var cfg = FarDriverVehicleConfig.decode(from: profile, pluginID: FarDriverControllerDriver.pluginID)
        cfg.sendStatusKeepalive = enabled
        if let data = cfg.encodedData() {
            profile.pluginConfigs[FarDriverControllerDriver.pluginID] = data
        }
    }

    static func syncCalibrationIntoLegacyControllerConfig(_ profile: inout VehicleProfile) {
        guard let pluginID = profile.controllerPluginID else { return }
        if pluginID == FarDriverControllerDriver.pluginID {
            var cfg = FarDriverVehicleConfig.decode(from: profile, pluginID: pluginID)
            if profile.calibration.manualOverrideCircumference {
                cfg.wheelDiameterInchesOverride = nil
            }
            cfg.polePairsOverride = profile.calibration.manualOverridePolePairs ? profile.calibration.polePairs : nil
            cfg.gearRatioOverride = profile.calibration.manualOverrideGearRatio ? profile.calibration.gearRatio : nil
            if let data = cfg.encodedData() {
                profile.pluginConfigs[pluginID] = data
            }
        } else if pluginID == APTControllerDriver.pluginID {
            var cfg = APTVehicleConfig.decode(from: profile, pluginID: pluginID)
            cfg.gearRatio = profile.calibration.gearRatio
            cfg.speedCalibrationFactor = profile.calibration.speedCalibrationFactor
            if let data = cfg.encodedData() {
                profile.pluginConfigs[pluginID] = data
            }
        }
    }

    private static func readBoolFlag(from profile: VehicleProfile, pluginID: String, key: String, defaultValue: Bool) -> Bool {
        let rawData = profile.pluginConfigs[pluginID] ?? defaultConfigData(for: pluginID)
        guard let rawData,
              let dict = try? JSONSerialization.jsonObject(with: rawData) as? [String: Any],
              let num = dict[key] as? NSNumber,
              CFGetTypeID(num as CFTypeRef) == CFBooleanGetTypeID() else {
            return defaultValue
        }
        return num.boolValue
    }

    private static func readIntFlag(from profile: VehicleProfile, pluginID: String, key: String, defaultValue: Int) -> Int {
        let rawData = profile.pluginConfigs[pluginID] ?? defaultConfigData(for: pluginID)
        guard let rawData,
              let dict = try? JSONSerialization.jsonObject(with: rawData) as? [String: Any],
              let num = dict[key] as? NSNumber,
              CFGetTypeID(num as CFTypeRef) != CFBooleanGetTypeID() else {
            return defaultValue
        }
        return num.intValue
    }

    private static func writeJSONFlag(in profile: inout VehicleProfile, pluginID: String, key: String, value: Any) {
        let rawData = profile.pluginConfigs[pluginID] ?? defaultConfigData(for: pluginID)
        var dict: [String: Any] = {
            if let rawData, let obj = try? JSONSerialization.jsonObject(with: rawData) as? [String: Any] {
                return obj
            }
            return [:]
        }()
        dict[key] = value
        if let data = try? JSONSerialization.data(withJSONObject: dict, options: [.sortedKeys]) {
            profile.pluginConfigs[pluginID] = data
        }
    }

    static func makeBatteryDriver(for profile: VehicleProfile) -> (any SmartBMSDriver)? {
        switch profile.batteryPluginID {
        case JKBMSDriver.pluginID:
            let config = JKBMSConfig.decode(from: profile, pluginID: JKBMSDriver.pluginID)
            return JKBMSDriver(config: config)
        case ANTBMSDriver.pluginID:
            let config = ANTBMSConfig.decode(from: profile, pluginID: ANTBMSDriver.pluginID)
            return ANTBMSDriver(config: config)
        case DalyBMSDriver.pluginID:
            let config = DalyBMSConfig.decode(from: profile, pluginID: DalyBMSDriver.pluginID)
            return DalyBMSDriver(config: config)
        case JBDBMSDriver.pluginID:
            let config = JBDBMSConfig.decode(from: profile, pluginID: JBDBMSDriver.pluginID)
            return JBDBMSDriver(config: config)
        case TianPowerBMSDriver.pluginID:
            let config = TianPowerBMSConfig.decode(from: profile, pluginID: TianPowerBMSDriver.pluginID)
            return TianPowerBMSDriver(config: config)
        case YanyangBMSDriver.pluginID:
            let config = YanyangBMSConfig.decode(from: profile, pluginID: YanyangBMSDriver.pluginID)
            return YanyangBMSDriver(config: config)
        case LanbaoBMSDriver.pluginID:
            let config = LanbaoBMSConfig.decode(from: profile, pluginID: LanbaoBMSDriver.pluginID)
            return LanbaoBMSDriver(config: config)
        case LuxingBMSDriver.pluginID:
            let config = LuxingBMSConfig.decode(from: profile, pluginID: LuxingBMSDriver.pluginID)
            return LuxingBMSDriver(config: config)
        case XiaohaBLEDriver.pluginID:
            let config = XiaohaBLEConfig.decode(from: profile, pluginID: XiaohaBLEDriver.pluginID)
            return XiaohaBLEDriver(config: config)
        case nil:
            return nil
        default:
            return nil
        }
    }

    static func isBatteryAutoConnectEnabled(for profile: VehicleProfile) -> Bool {
        switch profile.batteryPluginID {
        case JKBMSDriver.pluginID:
            return JKBMSConfig.decode(from: profile, pluginID: JKBMSDriver.pluginID).autoConnect
        case ANTBMSDriver.pluginID:
            return ANTBMSConfig.decode(from: profile, pluginID: ANTBMSDriver.pluginID).autoConnect
        case DalyBMSDriver.pluginID:
            return DalyBMSConfig.decode(from: profile, pluginID: DalyBMSDriver.pluginID).autoConnect
        case JBDBMSDriver.pluginID:
            return JBDBMSConfig.decode(from: profile, pluginID: JBDBMSDriver.pluginID).autoConnect
        case TianPowerBMSDriver.pluginID:
            return TianPowerBMSConfig.decode(from: profile, pluginID: TianPowerBMSDriver.pluginID).autoConnect
        case YanyangBMSDriver.pluginID:
            return YanyangBMSConfig.decode(from: profile, pluginID: YanyangBMSDriver.pluginID).autoConnect
        case LanbaoBMSDriver.pluginID:
            return LanbaoBMSConfig.decode(from: profile, pluginID: LanbaoBMSDriver.pluginID).autoConnect
        case LuxingBMSDriver.pluginID:
            return LuxingBMSConfig.decode(from: profile, pluginID: LuxingBMSDriver.pluginID).autoConnect
        case XiaohaBLEDriver.pluginID:
            return XiaohaBLEConfig.decode(from: profile, pluginID: XiaohaBLEDriver.pluginID).autoConnect
        default:
            return true
        }
    }

    static func defaultLinkProfile(for slot: BLESlotID, profile: VehicleProfile?) -> BLELinkProfile? {
        switch slot {
        case .vehicleHead:
            if let profile, let head = makeVehicleHead(for: profile) {
                return head.linkProfile
            }
            return NinebotTelemetrySession().linkProfile
        case .controller:
            if let profile, let driver = makeControllerDriver(for: profile) {
                return driver.linkProfile
            }
            return LingboControllerDriver().linkProfile
        case .batteryBMS:
            if let profile, let driver = makeBatteryDriver(for: profile) {
                return driver.linkProfile
            }
            return nil
        }
    }

    static func makeSlotMatcher(
        for slot: BLESlotID,
        profile: VehicleProfile?
    ) -> (BLEDiscoveredPeripheral, UUID?) -> Int {
        switch slot {
        case .vehicleHead:
            let head = profile.flatMap { makeVehicleHead(for: $0) } ?? NinebotTelemetrySession()
            return { peripheral, boundID in
                if let boundID, peripheral.id == boundID {
                    return 100
                }
                return head.matchConfidence(for: peripheral)
            }
        case .controller:
            let driver = profile.flatMap { makeControllerDriver(for: $0) } ?? LingboControllerDriver()
            return { peripheral, boundID in
                driver.matchConfidence(for: peripheral, boundPeripheralID: boundID)
            }
        case .batteryBMS:
            guard let profile, let driver = makeBatteryDriver(for: profile) else {
                return { peripheral, boundID in
                    if let boundID, peripheral.id == boundID {
                        return 100
                    }
                    return 0
                }
            }
            return { peripheral, boundID in
                driver.matchConfidence(for: peripheral, boundPeripheralID: boundID)
            }
        }
    }

    static func defaultConfigData(for pluginID: String) -> Data? {
        switch pluginID {
        case NinebotTelemetrySession.pluginID:
            return NinebotVehicleConfig().encodedData()
        case M365VehicleHeadPlugin.pluginID:
            return M365VehicleConfig().encodedData()
        case OpenCANVehicleHeadPlugin.pluginID:
            return OpenCANVehicleConfig().encodedData()
        case NinebotDisplayPlugin.pluginID:
            return NinebotDisplayConfig().encodedData()
        case ZeehoDisplayPlugin.pluginID:
            return ZeehoDisplayConfig().encodedData()
        case OpenCastDisplayPlugin.pluginID:
            return OpenCastDisplayConfig().encodedData()
        case LingboControllerDriver.pluginID:
            return LingboVehicleConfig().encodedData()
        case FarDriverControllerDriver.pluginID:
            return FarDriverVehicleConfig().encodedData()
        case APTControllerDriver.pluginID:
            return APTVehicleConfig().encodedData()
        case SPDControllerDriver.pluginID:
            return SPDVehicleConfig().encodedData()
        case YanxinControllerDriver.pluginID:
            return YanxinVehicleConfig().encodedData()
        case SuniuControllerDriver.pluginID:
            return SuniuVehicleConfig().encodedData()
        case AUSIControllerDriver.pluginID:
            return AUSIVehicleConfig().encodedData()
        case BSTControllerDriver.pluginID:
            return BSTVehicleConfig().encodedData()
        case JKBMSDriver.pluginID:
            return JKBMSConfig().encodedData()
        case ANTBMSDriver.pluginID:
            return ANTBMSConfig().encodedData()
        case DalyBMSDriver.pluginID:
            return DalyBMSConfig().encodedData()
        case JBDBMSDriver.pluginID:
            return JBDBMSConfig().encodedData()
        case TianPowerBMSDriver.pluginID:
            return TianPowerBMSConfig().encodedData()
        case YanyangBMSDriver.pluginID:
            return YanyangBMSConfig().encodedData()
        case LanbaoBMSDriver.pluginID:
            return LanbaoBMSConfig().encodedData()
        case LuxingBMSDriver.pluginID:
            return LuxingBMSConfig().encodedData()
        case XiaohaBLEDriver.pluginID:
            return XiaohaBLEConfig().encodedData()
        default:
            return nil
        }
    }

    static func resolveDisplaySettings(
        for profile: VehicleProfile,
        display: (any DisplayOutputPort)?,
        previousSettings: DisplayRuntimeSettings? = nil
    ) -> DisplayRuntimeSettings? {
        guard let pluginID = profile.displayPluginID else { return nil }
        if pluginID == NinebotDisplayPlugin.pluginID {
            let cfg = NinebotDisplayConfig.decode(from: profile, pluginID: NinebotDisplayPlugin.pluginID)
            return DisplayRuntimeSettings(
                pluginID: pluginID,
                screenProfile: cfg.model.screenProfile,
                configuredScreenProfile: cfg.model.screenProfile,
                targetFPS: cfg.targetFPS,
                idleFrameGateEnabled: cfg.idleFrameGateEnabled,
                allowReusePort: cfg.allowReusePort,
                targetIPOverride: cfg.targetIPOverride,
                pluginConfigData: cfg.encodedData()
            )
        }
        if pluginID == ZeehoDisplayPlugin.pluginID {
            let decodedCfg = profile.pluginConfigs[pluginID].flatMap {
                try? JSONDecoder().decode(ZeehoDisplayConfig.self, from: $0)
            }
            let cfg = decodedCfg ?? ZeehoDisplayConfig()
            let configuredProfile = cfg.resolvedScreenProfile
            let effectiveScreenProfile: DashScreenProfile = {
                if let zeeho = display as? ZeehoDisplayPlugin,
                   zeeho.hasNegotiatedScreenProfile,
                   zeeho.configuredScreenProfile == configuredProfile {
                    return zeeho.currentScreenProfile
                }
                if let previousSettings,
                   previousSettings.pluginID == pluginID,
                   previousSettings.configuredScreenProfile == configuredProfile,
                   let activeDisplay = display,
                   activeDisplay.currentStats.isRunning {
                    return activeDisplay.currentScreenProfile
                }
                return configuredProfile
            }()
            return DisplayRuntimeSettings(
                pluginID: pluginID,
                screenProfile: effectiveScreenProfile,
                configuredScreenProfile: configuredProfile,
                targetFPS: cfg.targetFPS,
                idleFrameGateEnabled: cfg.idleFrameGateEnabled,
                allowReusePort: cfg.allowReusePort,
                targetIPOverride: cfg.targetIPOverride,
                pluginConfigData: cfg.encodedData()
            )
        }
        if pluginID == OpenCastDisplayPlugin.pluginID {
            let cfg = OpenCastDisplayConfig.decode(from: profile, pluginID: OpenCastDisplayPlugin.pluginID)
            let resolved = cfg.resolvedScreenProfile
            let screenProfile = (cfg.customScreenProfile == nil && cfg.customWidth == nil && cfg.customHeight == nil)
                ? (DashScreenProfiles.preset(forID: resolved.id) ?? resolved)
                : resolved
            return DisplayRuntimeSettings(
                pluginID: pluginID,
                screenProfile: screenProfile,
                configuredScreenProfile: screenProfile,
                targetFPS: cfg.targetFPS,
                idleFrameGateEnabled: cfg.idleFrameGateEnabled,
                allowReusePort: cfg.allowReusePort,
                targetIPOverride: cfg.targetIPOverride,
                pluginConfigData: cfg.encodedData()
            )
        }

        let rawData = profile.pluginConfigs[pluginID] ?? defaultConfigData(for: pluginID)
        let dict: [String: Any] = {
            guard let rawData,
                  let obj = try? JSONSerialization.jsonObject(with: rawData) as? [String: Any] else {
                return [:]
            }
            return obj
        }()

        let screenProfile: DashScreenProfile = {
            if let profileObj = dict["screenProfile"] as? [String: Any],
               let profileData = try? JSONSerialization.data(withJSONObject: profileObj),
               let decoded = try? JSONDecoder().decode(DashScreenProfile.self, from: profileData) {
                return decoded
            }
            if let profileID = dict["screenProfileID"] as? String,
               let preset = DashScreenProfiles.preset(forID: profileID) {
                return preset
            }
            return display?.currentScreenProfile ?? .standard848x480
        }()

        let fallbackFPS: Int = {
            if case .pushDriven(let fps) = display?.deliveryMode {
                return max(1, min(60, fps))
            }
            return max(1, min(30, screenProfile.maxFps))
        }()

        let targetFPS: Int = {
            if let num = dict["targetFPS"] as? NSNumber,
               CFGetTypeID(num as CFTypeRef) != CFBooleanGetTypeID() {
                return max(1, min(60, num.intValue))
            }
            return fallbackFPS
        }()

        let idleFrameGateEnabled: Bool = {
            if let num = dict["idleFrameGateEnabled"] as? NSNumber,
               CFGetTypeID(num as CFTypeRef) == CFBooleanGetTypeID() {
                return num.boolValue
            }
            return true
        }()

        let allowReusePort: Bool = {
            if let num = dict["allowReusePort"] as? NSNumber,
               CFGetTypeID(num as CFTypeRef) == CFBooleanGetTypeID() {
                return num.boolValue
            }
            return false
        }()

        let targetIPOverride: String? = {
            let candidate = (dict["targetIPOverride"] as? String) ?? (dict["targetIP"] as? String)
            guard let trimmed = candidate?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !trimmed.isEmpty,
                  LocalNetworkContext.isValidIPv4(trimmed) else {
                return nil
            }
            return trimmed
        }()

        return DisplayRuntimeSettings(
            pluginID: pluginID,
            screenProfile: screenProfile,
            configuredScreenProfile: screenProfile,
            targetFPS: targetFPS,
            idleFrameGateEnabled: idleFrameGateEnabled,
            allowReusePort: allowReusePort,
            targetIPOverride: targetIPOverride,
            pluginConfigData: rawData
        )
    }

    static func didNonRuntimeDisplayConfigChange(
        from prevSettings: DisplayRuntimeSettings?,
        to nextSettings: DisplayRuntimeSettings
    ) -> Bool {
        guard prevSettings?.pluginConfigData != nextSettings.pluginConfigData else {
            return false
        }
        guard let prevSettings else { return true }
        if nextSettings.pluginID == NinebotDisplayPlugin.pluginID {
            return prevSettings.screenProfile != nextSettings.screenProfile
                || prevSettings.allowReusePort != nextSettings.allowReusePort
                || prevSettings.targetIPOverride != nextSettings.targetIPOverride
        }
        if nextSettings.pluginID == ZeehoDisplayPlugin.pluginID {
            guard let prevData = prevSettings.pluginConfigData,
                  let nextData = nextSettings.pluginConfigData,
                  var prevCfg = try? JSONDecoder().decode(ZeehoDisplayConfig.self, from: prevData),
                  let nextCfg = try? JSONDecoder().decode(ZeehoDisplayConfig.self, from: nextData) else {
                return true
            }
            prevCfg.targetFPS = nextCfg.targetFPS
            prevCfg.idleFrameGateEnabled = nextCfg.idleFrameGateEnabled
            return prevCfg != nextCfg
        }
        if nextSettings.pluginID == OpenCastDisplayPlugin.pluginID {
            guard let prevData = prevSettings.pluginConfigData,
                  let nextData = nextSettings.pluginConfigData,
                  var prevCfg = OpenCastDisplayConfig.decode(from: prevData),
                  let nextCfg = OpenCastDisplayConfig.decode(from: nextData) else {
                return true
            }
            prevCfg.targetFPS = nextCfg.targetFPS
            prevCfg.idleFrameGateEnabled = nextCfg.idleFrameGateEnabled
            return prevCfg != nextCfg
        }
        return true
    }

    static func makeDisplayStartConfig(
        settings: DisplayRuntimeSettings,
        networkContext net: LocalNetworkContext,
        allowReusePortOverride: Bool = false
    ) -> DisplayStartConfig {
        let localIP = net.preferredLocalIP ?? ""
        let targetIP: String
        if settings.pluginID == NinebotDisplayPlugin.pluginID {
            let cfg: NinebotDisplayConfig = {
                if let data = settings.pluginConfigData,
                   let decoded = try? JSONDecoder().decode(NinebotDisplayConfig.self, from: data) {
                    return decoded
                }
                return NinebotDisplayConfig(
                    model: NinebotDashboardModel.matching(screenProfile: settings.screenProfile),
                    targetIPOverride: settings.targetIPOverride,
                    targetFPS: settings.targetFPS,
                    idleFrameGateEnabled: settings.idleFrameGateEnabled,
                    allowReusePort: settings.allowReusePort
                )
            }()
            targetIP = cfg.effectiveTargetIP(for: net)
        } else if settings.pluginID == ZeehoDisplayPlugin.pluginID {
            let decodedCfg = settings.pluginConfigData.flatMap { try? JSONDecoder().decode(ZeehoDisplayConfig.self, from: $0) }
            targetIP = settings.targetIPOverride ?? decodedCfg?.targetIPOverride ?? ZeehoDisplayPlugin.suggestedTargetIP(for: net) ?? ""
        } else {
            targetIP = settings.targetIPOverride ?? localIP
        }

        return DisplayStartConfig(
            localIP: localIP,
            targetIP: targetIP,
            screenProfile: settings.screenProfile,
            targetFPS: settings.targetFPS,
            idleFrameGateEnabled: settings.idleFrameGateEnabled,
            allowReusePort: allowReusePortOverride || settings.allowReusePort,
            pluginConfigData: settings.pluginConfigData
        )
    }

    /// Registers all persisted plugin credentials (Ninebot pairing, controller passwords,
    /// legacy unmigrated Lingbo FFC0 passwords, and Zeeho RSA/HUID secrets) with `logger`
    /// before disk log archiving or preloading begins.
    static func registerKnownPluginSecrets(
        profiles: [VehicleProfile],
        secretStore: any SecretStoreProtocol,
        logger: any RideLoggerProtocol
    ) {
        if case .loaded(let globalHUID) = secretStore.loadGlobalString(
            scope: ZeehoDisplayPlugin.pluginID,
            key: ZeehoPXCIdentityManager.huidSecretKey
        ) {
            logger.registerSecret(globalHUID)
        }
        if case .loaded(let globalDER) = secretStore.loadGlobalSecret(
            scope: ZeehoDisplayPlugin.pluginID,
            key: ZeehoPXCIdentityManager.privateKeySecretKey
        ), !globalDER.isEmpty {
            logger.registerSecret(globalDER.base64EncodedString())
            logger.registerSecret(globalDER.map { String(format: "%02x", $0) }.joined())
        }

        for profile in profiles {
            if case .loaded(let cred) = NinebotPairingSession.loadCredential(
                profileID: profile.id,
                secretStore: secretStore
            ) {
                logger.registerSecret(cred.pwdHex)
                logger.registerSecret(cred.snHex)
                logger.registerSecret(cred.authParamHex)
            }
            if let pluginID = profile.controllerPluginID,
               case .loaded(let rawPwd) = secretStore.loadProfileString(
                profileID: profile.id,
                pluginID: pluginID,
                key: ControllerSecretKeys.password
               ) {
                logger.registerSecret(rawPwd)
            }
            if profile.controllerPluginID == LingboControllerDriver.pluginID,
               let legacyPwd = LingboVehicleConfig.decode(
                from: profile,
                pluginID: LingboControllerDriver.pluginID
               ).ffc0Password?.trimmingCharacters(in: .whitespacesAndNewlines),
               !legacyPwd.isEmpty {
                logger.registerSecret(legacyPwd)
            }
            if case .loaded(let huid) = secretStore.loadProfileString(
                profileID: profile.id,
                pluginID: ZeehoDisplayPlugin.pluginID,
                key: ZeehoPXCIdentityManager.huidSecretKey
            ) {
                logger.registerSecret(huid)
            }
            if case .loaded(let der) = secretStore.loadProfileSecret(
                profileID: profile.id,
                pluginID: ZeehoDisplayPlugin.pluginID,
                key: ZeehoPXCIdentityManager.privateKeySecretKey
            ), !der.isEmpty {
                logger.registerSecret(der.base64EncodedString())
                logger.registerSecret(der.map { String(format: "%02x", $0) }.joined())
            }
        }
    }
}
