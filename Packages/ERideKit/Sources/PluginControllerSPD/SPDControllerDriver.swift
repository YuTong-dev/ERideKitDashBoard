// SPDX-License-Identifier: GPL-3.0-or-later
// Clean-room SPD (Hobbywing / 好盈 `HW_`) Slot 3 MotorControllerDriver implementation.

import ERideDomain
import Foundation

/// Slot 3 (`MotorControllerDriver` + `AutoParamSyncCapability`) implementation for SPD / Hobbywing FOC controllers
/// (`F1F0` GATT service, `0A 55` + `CRC-16/MODBUS` strictly read-only protocol).
public final class SPDControllerDriver: MotorControllerDriver, AutoParamSyncCapability, @unchecked Sendable {
    public static let pluginID = "controller.spd"

    public static let settingsDescriptor = PluginSettingsDescriptor(
        pluginID: pluginID,
        slotKind: .motorController,
        displayName: "SPD / 好盈控制器",
        summary: "F1F0 0A 55 + CRC16 只读 FOC 实时遥测（原生车速与轮径微调兼容）",
        supportsBLEScanning: true,
        supportsDedicatedSettingsSheet: false
    )

    public static let knownNameKeywords: [String] = [
        "HW_", "HW-", "SPD-", "SPD_", "HOBBYWING", "好盈"
    ]

    public static let excludedNameKeywords: [String] = [
        // Vehicle heads & OEM dashboards
        "NINEBOT", "SEGWAY", "ZEEHO", "极核", "YADEA", "雅迪", "M365", "OPENCAN",
        // Other motor controller brands (Lingbo, FarDriver, APT, Yanxin, Suniu, AUSI, BST)
        "LINGBO", "LBMC", "凌博",
        "FARDRIVER", "FARD", "YUANQU", "YUNQU", "CONTROLDM", "远驱",
        "APT", "ANPEI", "安沛",
        "YANXIN", "雁鑫", "VITMC", "BLE_VIT", "VIT-",
        "SUNIU", "速牛",
        "AUSI",
        "BST-", "BST_", "BLUESTONE", "蓝石",
        // Smart BMS brands (ANT, Daly, JBD, JK, Lanbao, Luxing, TianPower, Xiaoha, Yanyang)
        "ANT@", "ANT-", "ANT_", "ANTBMS", "ANTBLE",
        "DALY", "DL-", "DL_", "DLBMS",
        "JBD", "XIAOXIANG", "小象",
        "JK-", "JK_", "JIKONG", "极空",
        "LANBAO", "蓝宝", "BLUEBABE",
        "LUXING", "陆行",
        "TIANPOWER", "TIANPWR", "TPBMS", "天邦达",
        "XIAOHA", "小哈",
        "YANYANG", "YY-", "YY_", "YYBMS", "彦阳",
        // Unrelated BLE accessories & phones/wearables
        "HBB", "LEDDMX", "APPLE", "AIRPOD", "HUAWEI", "HONOR"
    ]

    private static let pollRotation: [Data] = [
        SPDProtocol.cmdRealtimeCore,
        SPDProtocol.cmdRealtimeStatusGear,
        SPDProtocol.cmdRealtimeCore,
        SPDProtocol.cmdRealtimeFaultTemp
    ]

    private struct SessionState: Sendable {
        var hasLiveTelemetry: Bool = false
        var lastRawRPM: Int?
        var lastControllerSpeedKmh: Int?
        var motorRPM: Int?
        var speedKmh: Double?
        var busVoltageVolts: Double?
        var lineCurrentAmps: Double?
        var phaseCurrentAmps: Double?
        var powerWatts: Double?
        var controllerTempC: Double?
        var motorTempC: Double?
        var controllerFaultFlags: UInt32?
        var controllerGear: Int?
        var brakeActive: Bool?
        var throttlePercent: Int?
        var tripMileageRaw: UInt16?
        var totalMileageRaw: UInt16?
        var controllerModel: String?
        var firmwareVersion: String?
        var lastEmittedAutoParams: AutoSyncedVehicleParams?
        var lastRawFrameHex: String?

        mutating func reset() {
            self = SessionState()
        }

        mutating func recomputeDerivedMetrics(calibration: CalibrationSpec) {
            if let rawRPM = lastRawRPM {
                let speed = SPDProtocol.computeSpeed(
                    rawRPM: rawRPM,
                    controllerSpeedKmh: lastControllerSpeedKmh,
                    calibration: calibration
                )
                motorRPM = speed.motorRPM
                speedKmh = speed.speedKmh
            } else {
                motorRPM = nil
                speedKmh = nil
            }
            if let volts = busVoltageVolts, let amps = lineCurrentAmps {
                let watts = volts * amps
                powerWatts = watts.isFinite ? watts : nil
            } else {
                powerWatts = nil
            }
        }

        mutating func nextAutoParamsIfChanged(pluginID: String) -> AutoSyncedVehicleParams? {
            let candidate = AutoSyncedVehicleParams(
                pluginID: pluginID,
                controllerModelName: controllerModel,
                firmwareVersion: firmwareVersion
            )
            guard candidate.hasAnyValue, candidate != lastEmittedAutoParams else {
                return nil
            }
            lastEmittedAutoParams = candidate
            return candidate
        }

        func makeObservation(
            origin: TelemetryOrigin,
            timestamp: Date,
            uptime: TimeInterval,
            config: SPDVehicleConfig,
            validFrames: Int,
            checksumErrors: Int,
            sourceTag: String
        ) -> TelemetryObservation {
            let powerEvidence: PowerEvidence?
            if hasLiveTelemetry {
                if config.isAlwaysPowered {
                    let rpmActive = (motorRPM ?? 0) != 0
                    let powerActive = powerWatts.map { $0.isFinite && abs($0) >= 30.0 } ?? false
                    let speedActive = speedKmh.map { $0.isFinite && $0 >= 2.0 } ?? false
                    let isActive = rpmActive || powerActive || speedActive
                    powerEvidence = PowerEvidence(
                        origin: origin,
                        state: isActive ? .on : .off,
                        tier: .motionDerived,
                        observedUptime: uptime,
                        reason: isActive ? "always_powered_motion" : "always_powered_idle"
                    )
                } else {
                    powerEvidence = PowerEvidence(
                        origin: origin,
                        state: .on,
                        tier: .ignitionSwitched,
                        observedUptime: uptime,
                        reason: "spd_telemetry_frame"
                    )
                }
            } else {
                powerEvidence = nil
            }

            let autoSummary: String? = {
                let params = AutoSyncedVehicleParams(
                    pluginID: origin.pluginID,
                    controllerModelName: controllerModel,
                    firmwareVersion: firmwareVersion
                )
                let text = params.userSummaryText
                return text.isEmpty ? nil : text
            }()

            let summary = ControllerTelemetrySummary(
                protocolLabel: SPDProtocol.protocolLabel,
                controllerModel: controllerModel,
                firmwareVersion: firmwareVersion,
                brakeActive: brakeActive,
                throttleDisplayText: throttlePercent.map { "\($0)%" },
                faultSummary: SPDProtocol.formatFaultSummary(controllerFaultFlags),
                rawFrameHex: lastRawFrameHex,
                validFrames: validFrames,
                checksumErrors: checksumErrors,
                autoSyncedSummary: autoSummary,
                hasFault: (controllerFaultFlags ?? 0) != 0
            )

            var diagnostics: [String: String] = [
                "spd.protocol": SPDProtocol.protocolLabel,
                "spd.source": sourceTag
            ]
            if let hex = lastRawFrameHex {
                diagnostics["spd.rawHex"] = hex
            }
            if let brake = brakeActive {
                diagnostics["spd.brake"] = brake ? "1" : "0"
            }
            if let throttle = throttlePercent {
                diagnostics["spd.throttlePercent"] = "\(throttle)"
            }
            if let model = controllerModel {
                diagnostics["spd.model"] = model
            }
            if let fw = firmwareVersion {
                diagnostics["spd.firmware"] = fw
            }

            return TelemetryObservation(
                origin: origin,
                observedUptime: uptime,
                timestamp: timestamp,
                speedKmh: speedKmh,
                motorRPM: motorRPM,
                busVoltageVolts: busVoltageVolts,
                lineCurrentAmps: lineCurrentAmps,
                phaseCurrentAmps: phaseCurrentAmps,
                powerWatts: powerWatts,
                controllerTempC: controllerTempC,
                motorTempC: motorTempC,
                controllerFaultFlags: controllerFaultFlags,
                controllerGear: controllerGear,
                batteryVoltageVolts: busVoltageVolts,
                powerEvidence: powerEvidence,
                diagnostics: diagnostics,
                controllerSummary: summary
            )
        }
    }

    public let pluginID: String = SPDControllerDriver.pluginID
    public let displayName: String = "SPD / 好盈控制器"
    public let commandGuard: any CommandGuardPolicy = SPDCommandGuardPolicy()

    private let lock = NSLock()
    private var config: SPDVehicleConfig
    private var calibration: CalibrationSpec
    private var accumulator = SPDFrameAccumulator()
    private var pollCursor: Int = 0
    private var sessionState = SessionState()
    private var _onAutoParamsDiscovered: (@Sendable (AutoSyncedVehicleParams) -> Void)?

    public init(
        config: SPDVehicleConfig = SPDVehicleConfig(),
        calibration: CalibrationSpec = CalibrationSpec()
    ) {
        self.config = config
        self.calibration = calibration
    }

    public var onAutoParamsDiscovered: (@Sendable (AutoSyncedVehicleParams) -> Void)? {
        get { lock.withLock { _onAutoParamsDiscovered } }
        set { lock.withLock { _onAutoParamsDiscovered = newValue } }
    }

    public var currentConfig: SPDVehicleConfig {
        lock.withLock { config }
    }

    public var currentCalibration: CalibrationSpec {
        lock.withLock { calibration }
    }

    public var frameStats: (validFrames: Int, checksumErrors: Int, droppedBytes: Int) {
        lock.withLock { (accumulator.validFrames, accumulator.checksumErrors, accumulator.droppedBytes) }
    }

    public var defaultPollIntervalMs: Int {
        SPDProtocol.defaultTickIntervalMs
    }

    public var autoConnectEnabled: Bool {
        lock.withLock { config.autoConnect }
    }

    public var capabilities: ControllerCapabilityProfile {
        ControllerCapabilityProfile(
            supportsAutoParamSync: false,
            usesPolePairsForSpeed: false,
            usesWheelGeometryForSpeed: true,
            supportsSpeedCalibrationFactor: true,
            passwordPolicy: .none,
            usesRandomAddressPerBoot: true,
            supportsAdaptivePolling: false,
            supportsProtocolModeSelection: false
        )
    }

    public var extraHandshakeGraceSeconds: TimeInterval {
        2.0
    }

    public var supportsWriteModeAutoFlip: Bool {
        true
    }

    public var linkProfile: BLELinkProfile {
        let cfg = lock.withLock { config }
        return BLELinkProfile(
            slotID: .controller,
            pluginID: pluginID,
            serviceUUIDs: [SPDProtocol.primaryServiceUUIDString],
            excludedServiceUUIDs: [
                SPDProtocol.excludedNordicNUSServiceUUID,
                SPDProtocol.excludedNinebotNUSServiceUUID
            ],
            excludedNameKeywords: Self.excludedNameKeywords,
            notifyCharacteristicUUIDs: [SPDProtocol.notifyF1F2UUIDString],
            writeCharacteristicUUIDs: [SPDProtocol.writeF1F1UUIDString],
            readCharacteristicUUIDs: [],
            preSubscribeAuthWrite: nil,
            isAlwaysPowered: cfg.isAlwaysPowered,
            gattSettleDelaySeconds: 0.1,
            requiresUnfilteredForegroundScan: false,
            silentWriteFlipTimeoutSeconds: 2.5,
            additionalChannels: [
                BLEGATTChannel(
                    serviceUUID: SPDProtocol.primaryServiceUUIDString,
                    writeCharacteristicUUID: SPDProtocol.notifyF1F2UUIDString,
                    notifyCharacteristicUUID: SPDProtocol.writeF1F1UUIDString
                ),
                BLEGATTChannel(
                    serviceUUID: SPDProtocol.ffe0ServiceUUIDString,
                    writeCharacteristicUUID: SPDProtocol.ffe2CharacteristicUUIDString,
                    notifyCharacteristicUUID: SPDProtocol.ffe1CharacteristicUUIDString
                ),
                BLEGATTChannel(
                    serviceUUID: SPDProtocol.ffe0ServiceUUIDString,
                    writeCharacteristicUUID: SPDProtocol.ffe1CharacteristicUUIDString,
                    notifyCharacteristicUUID: SPDProtocol.ffe1CharacteristicUUIDString
                ),
                BLEGATTChannel(
                    serviceUUID: SPDProtocol.fff0ServiceUUIDString,
                    writeCharacteristicUUID: SPDProtocol.fff2CharacteristicUUIDString,
                    notifyCharacteristicUUID: SPDProtocol.fff1CharacteristicUUIDString
                ),
                BLEGATTChannel(
                    serviceUUID: SPDProtocol.ff00ServiceUUIDString,
                    writeCharacteristicUUID: SPDProtocol.ff02CharacteristicUUIDString,
                    notifyCharacteristicUUID: SPDProtocol.ff01CharacteristicUUIDString
                )
            ],
            allowGenericEndpointFallback: true,
            usesRandomAddressPerBoot: true
        )
    }

    public static func looksLikeSPDDeviceName(_ rawName: String) -> Bool {
        let upper = rawName.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard !upper.isEmpty else { return false }
        if excludedNameKeywords.contains(where: { upper.contains($0) }) {
            return false
        }
        if knownNameKeywords.contains(where: { upper.contains($0) }) {
            return true
        }
        var tokens: [String] = []
        var current = ""
        for scalar in upper.unicodeScalars {
            let isAlnum = (scalar.value >= 48 && scalar.value <= 57)
                || (scalar.value >= 65 && scalar.value <= 90)
            if isAlnum {
                current.unicodeScalars.append(scalar)
            } else if !current.isEmpty {
                tokens.append(current)
                current.removeAll(keepingCapacity: true)
            }
        }
        if !current.isEmpty {
            tokens.append(current)
        }
        if tokens.contains("SPD") || tokens.first?.hasPrefix("SPD") == true {
            return true
        }
        return false
    }

    public func matchConfidence(for peripheral: BLEDiscoveredPeripheral, boundPeripheralID: UUID?) -> Int {
        let normalizedServices = Set(peripheral.advertisedServiceUUIDs.map(Self.normalizeServiceUUID))
        if normalizedServices.contains(where: { $0.hasPrefix("6E400001") }) {
            return 0
        }

        let candidateNames = [peripheral.name, peripheral.localName ?? ""]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() }
            .filter { !$0.isEmpty }

        for upper in candidateNames {
            if Self.excludedNameKeywords.contains(where: { upper.contains($0) }) {
                return 0
            }
        }

        if let boundPeripheralID, boundPeripheralID == peripheral.id {
            return 100
        }

        let hasF1F0Service = normalizedServices.contains(SPDProtocol.primaryServiceUUIDString)
            || normalizedServices.contains("F1F0")

        let customKeywords = lock.withLock { config.whitelistedNameKeywords }
        let matchesName = candidateNames.contains { upper in
            Self.looksLikeSPDDeviceName(upper)
                || customKeywords.contains(where: { !$0.isEmpty && upper.contains($0) })
        }

        if hasF1F0Service && matchesName {
            return 95
        }
        if hasF1F0Service || matchesName {
            return 85
        }
        return 0
    }

    public func configure(profile: VehicleProfile) {
        let decoded = SPDVehicleConfig.decode(from: profile, pluginID: pluginID)
        let cal = profile.calibration
        lock.withLock {
            self.config = decoded
            self.calibration = cal
            self.sessionState.recomputeDerivedMetrics(calibration: cal)
        }
    }

    public func configure(profile: VehicleProfile, secret: String?) {
        _ = secret
        configure(profile: profile)
    }

    public func requiresSessionReconnect(
        from oldProfile: VehicleProfile,
        oldSecret: String?,
        to newProfile: VehicleProfile,
        newSecret: String?
    ) -> Bool {
        _ = oldSecret
        _ = newSecret
        return oldProfile.controllerPluginID != newProfile.controllerPluginID
    }

    public func initialHandshakeCommands() -> [Data] {
        [
            SPDProtocol.cmdInfoModel,
            SPDProtocol.cmdInfoSoftVersion,
            SPDProtocol.cmdRealtimeCore
        ]
    }

    public func initialHandshakeFrames() -> [ControllerOutboundFrame] {
        [
            ControllerOutboundFrame(data: SPDProtocol.cmdInfoModel, delayAfterMs: 120),
            ControllerOutboundFrame(data: SPDProtocol.cmdInfoSoftVersion, delayAfterMs: 120),
            ControllerOutboundFrame(data: SPDProtocol.cmdRealtimeCore, delayAfterMs: 0)
        ]
    }

    public func onWriteModeFlipped(uptime: TimeInterval) -> [ControllerOutboundFrame] {
        _ = uptime
        lock.withLock {
            accumulator.reset()
            pollCursor = 0
        }
        return initialHandshakeFrames()
    }

    public func pollCommand(
        speedKmh: Double?,
        powerWatts: Double?,
        nowUptime: TimeInterval
    ) -> (command: Data, suggestedIntervalMs: Int)? {
        _ = powerWatts
        _ = nowUptime
        let isIdle = speedKmh.map { $0.isFinite && $0 < SPDProtocol.idleSpeedThresholdKmh } ?? false
        let intervalMs = isIdle ? SPDProtocol.idlePollIntervalMs : SPDProtocol.activePollIntervalMs
        let command = lock.withLock { () -> Data in
            let pkt = Self.pollRotation[pollCursor % Self.pollRotation.count]
            pollCursor = (pollCursor + 1) % Self.pollRotation.count
            return pkt
        }
        return (command, intervalMs)
    }

    public func nextPollPlan(
        speedKmh: Double?,
        powerWatts: Double?,
        nowUptime: TimeInterval,
        connectedAtUptime: TimeInterval,
        lastRealtimeUptime: TimeInterval?,
        lastWriteUptime: TimeInterval?
    ) -> ControllerTickPlan {
        _ = powerWatts
        if connectedAtUptime > 0,
           nowUptime >= connectedAtUptime,
           (nowUptime - connectedAtUptime) < SPDProtocol.initialPollGraceSeconds {
            return .none
        }

        let resolvedSpeed = (speedKmh?.isFinite == true) ? (speedKmh ?? 0.0) : 0.0
        let isStationaryIdle = (lastRealtimeUptime != nil) && (resolvedSpeed < SPDProtocol.idleSpeedThresholdKmh)
        let intervalMs = isStationaryIdle ? SPDProtocol.idlePollIntervalMs : SPDProtocol.activePollIntervalMs
        let intervalSec = Double(intervalMs) / 1000.0

        if let lastTx = lastWriteUptime,
           nowUptime >= lastTx,
           (nowUptime - lastTx) < (intervalSec - 0.01) {
            return .none
        }

        let packet = lock.withLock { () -> Data in
            let pkt = Self.pollRotation[pollCursor % Self.pollRotation.count]
            pollCursor = (pollCursor + 1) % Self.pollRotation.count
            return pkt
        }

        return ControllerTickPlan(
            frames: [ControllerOutboundFrame(data: packet, delayAfterMs: 0)],
            nextPollIntervalMs: intervalMs
        )
    }

    public func ingestNotification(
        data: Data,
        characteristicUUID: String,
        timestamp: Date,
        uptime: TimeInterval
    ) -> [TelemetryObservation] {
        let normalizedChar = Self.normalizeServiceUUID(characteristicUUID)
        if normalizedChar.hasPrefix("6E40000") {
            return []
        }

        let frames: [[UInt8]]
        let snapshotCfg: SPDVehicleConfig
        let snapshotCal: CalibrationSpec
        let snapshotValidFrames: Int
        let snapshotChecksumErrors: Int
        let autoParamCallback: (@Sendable (AutoSyncedVehicleParams) -> Void)?

        lock.lock()
        let feedResult = accumulator.feed(data)
        frames = feedResult.frames
        snapshotCfg = config
        snapshotCal = calibration
        snapshotValidFrames = accumulator.validFrames
        snapshotChecksumErrors = accumulator.checksumErrors
        autoParamCallback = _onAutoParamsDiscovered
        lock.unlock()

        guard !frames.isEmpty else { return [] }

        let origin = TelemetryOrigin(domain: .controller, pluginID: pluginID, displayLabel: displayName)
        var observations: [TelemetryObservation] = []
        var pendingAutoParams: [AutoSyncedVehicleParams] = []

        for frameBytes in frames {
            guard let parsed = SPDProtocol.parseReplyFrame(frameBytes) else {
                continue
            }

            let observationOrNil: TelemetryObservation? = lock.withLock {
                var shouldEmitObservation = false
                var emittedAutoParams: AutoSyncedVehicleParams?

                switch parsed.packet {
                case .infoModel(let model):
                    sessionState.controllerModel = model
                    sessionState.lastRawFrameHex = parsed.frame.rawHex
                    emittedAutoParams = sessionState.nextAutoParamsIfChanged(pluginID: pluginID)
                    shouldEmitObservation = sessionState.hasLiveTelemetry

                case .infoSoftwareVersion(let fw):
                    sessionState.firmwareVersion = fw
                    sessionState.lastRawFrameHex = parsed.frame.rawHex
                    emittedAutoParams = sessionState.nextAutoParamsIfChanged(pluginID: pluginID)
                    shouldEmitObservation = sessionState.hasLiveTelemetry

                case .realtimeCore(let core):
                    sessionState.hasLiveTelemetry = true
                    sessionState.lastRawRPM = core.rawRPM
                    sessionState.lastControllerSpeedKmh = core.controllerSpeedKmh
                    sessionState.busVoltageVolts = core.busVoltageVolts
                    sessionState.lineCurrentAmps = core.busCurrentAmps
                    if let phase = core.phaseCurrentAmps {
                        sessionState.phaseCurrentAmps = phase
                    }
                    sessionState.controllerTempC = core.mosTempC
                    sessionState.lastRawFrameHex = parsed.frame.rawHex
                    sessionState.recomputeDerivedMetrics(calibration: snapshotCal)
                    shouldEmitObservation = true

                case .realtimeFaultTemp(let reading):
                    if let motorTemp = reading.motorTempC {
                        sessionState.motorTempC = motorTemp
                    }
                    sessionState.controllerFaultFlags = reading.faultFlags
                    sessionState.lastRawFrameHex = parsed.frame.rawHex
                    shouldEmitObservation = true

                case .realtimeStatusGear(let reading):
                    sessionState.brakeActive = reading.brakeActive
                    if let gear = reading.gear {
                        sessionState.controllerGear = gear
                    }
                    if let throttle = reading.throttlePercent {
                        sessionState.throttlePercent = throttle
                    }
                    sessionState.lastRawFrameHex = parsed.frame.rawHex
                    shouldEmitObservation = true

                case .realtimeMileage(let reading):
                    sessionState.tripMileageRaw = reading.tripRaw
                    sessionState.totalMileageRaw = reading.totalRaw
                    sessionState.lastRawFrameHex = parsed.frame.rawHex

                case .controlNotice, .other:
                    break
                }

                if let autoParams = emittedAutoParams {
                    pendingAutoParams.append(autoParams)
                }

                guard shouldEmitObservation else {
                    return nil
                }

                return sessionState.makeObservation(
                    origin: origin,
                    timestamp: timestamp,
                    uptime: uptime,
                    config: snapshotCfg,
                    validFrames: snapshotValidFrames,
                    checksumErrors: snapshotChecksumErrors,
                    sourceTag: String(format: "0x%02X:0x%02X", parsed.frame.command, parsed.frame.featureID)
                )
            }

            if let obs = observationOrNil {
                observations.append(obs)
            }
        }

        if let autoParamCallback, !pendingAutoParams.isEmpty {
            for params in pendingAutoParams {
                autoParamCallback(params)
            }
        }

        return observations
    }

    public func recomputeDerivedObservationIfPossible(
        timestamp: Date,
        uptime: TimeInterval
    ) -> TelemetryObservation? {
        let origin = TelemetryOrigin(domain: .controller, pluginID: pluginID, displayLabel: displayName)
        return lock.withLock {
            guard sessionState.hasLiveTelemetry else { return nil }
            sessionState.recomputeDerivedMetrics(calibration: calibration)
            return sessionState.makeObservation(
                origin: origin,
                timestamp: timestamp,
                uptime: uptime,
                config: config,
                validFrames: accumulator.validFrames,
                checksumErrors: accumulator.checksumErrors,
                sourceTag: "recomputed"
            )
        }
    }

    public func requestReSyncAutoParams() {
        let (callback, params) = lock.withLock { () -> ((@Sendable (AutoSyncedVehicleParams) -> Void)?, AutoSyncedVehicleParams?) in
            sessionState.lastEmittedAutoParams = nil
            let next = sessionState.nextAutoParamsIfChanged(pluginID: pluginID)
            return (_onAutoParamsDiscovered, next)
        }
        if let callback, let params {
            callback(params)
        }
    }

    public func resetSession() {
        lock.withLock {
            accumulator.reset()
            pollCursor = 0
            sessionState.reset()
        }
    }

    private static func normalizeServiceUUID(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if trimmed.count == 4 {
            return "0000\(trimmed)-0000-1000-8000-00805F9B34FB"
        }
        return trimmed
    }
}
