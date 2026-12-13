// SPDX-License-Identifier: GPL-3.0-or-later
// Clean-room FarDriver Slot 3 MotorControllerDriver + AutoParamSyncCapability implementation.

import ERideDomain
import Foundation

/// Slot 3 (`MotorControllerDriver` + `AutoParamSyncCapability`) implementation for FarDriver controllers
/// supporting both New CRC-16 LE and Legacy Sum-16 BE wire formats, hub & mid-drive speed scaling,
/// on-demand read-only keepalive, multi-channel BLE fallback, and automatic hardware parameter sync.
public final class FarDriverControllerDriver: MotorControllerDriver, AutoParamSyncCapability, @unchecked Sendable {
    public static let pluginID = "controller.fardriver"

    public static let atVersionDiagnosticMessage = "远驱蓝牙模块返回 AT+VERSION（当前未处于数据透传模式）"

    public static let keepaliveInitialSilenceSeconds: TimeInterval = 2.2
    public static let keepaliveStallSeconds: TimeInterval = 1.8
    public static let keepaliveMinGapSeconds: TimeInterval = 1.2
    private static let timingEpsilonSeconds: TimeInterval = 1e-6

    public static let settingsDescriptor = PluginSettingsDescriptor(
        pluginID: pluginID,
        slotKind: .motorController,
        displayName: "FarDriver / 远驱控制器",
        summary: "FFE0/FFEC 0xAA 新旧协议自适应只读遥测与参数自动同步",
        supportsBLEScanning: true,
        supportsDedicatedSettingsSheet: false
    )

    public static let excludedNameKeywords: [String] = [
        // Smart BMS brands
        "JK-", "JK_", "JIKONG",
        "ANT-", "ANT@", "ANT_", "ANTBLE", "ANT",
        "DALY", "DL-",
        "JBD", "XIAOXIANG",
        "XIAOHA", "小哈",
        "LANBAO", "BLUEBABE", "蓝宝",
        "LUXING", "陆行",
        "TIANPOWER", "TIANPWR", "天邦达",
        "YANYANG", "YY-", "YY_", "YYBMS", "彦阳",
        // Other motor controllers
        "LINGBO", "LBMC", "凌博",
        "SUNIU", "速牛",
        "HW_", "HW-", "HOBBYWING", "好盈", "SPD-", "SPD_",
        "VITMC", "BLE_VIT", "YANXIN", "雁鑫",
        "BST-", "BST_", "BST", "蓝石",
        "AUSI", "玉铖", "APT", "ANPEI", "安沛", "NEOPOLO",
        // Vehicle heads / OEM scooters / unrelated BLE serial peripherals
        "NINEBOT", "SEGWAY", "MISCOOTER", "AIMA", "YADEA", "YD_", "TCL_",
        "HBB", "LEDDMX", "LEDLIKE"
    ]

    public static let defaultWhitelistedNameKeywords: [String] = [
        "FARD", "FD", "YQ", "YUANQU", "YUNQU", "ND72", "ND84", "ND96", "CONTROLDM"
    ]

    /// Fallback GATT channels covering official `FFE0`/`FFEC`, split `FFE2`/`FFE1`, and alternative
    /// pass-through BLE modules (`FF00`, `FFF0`, `FF01`, `FFB0`, `FFD0`).
    public static let fallbackChannels: [BLEGATTChannel] = [
        // Primary FFE0 alternate characteristic pairs
        BLEGATTChannel(
            serviceUUID: FarDriverProtocol.serviceUUIDString,
            writeCharacteristicUUID: FarDriverProtocol.ffecCharacteristicUUIDString,
            notifyCharacteristicUUID: FarDriverProtocol.ffecCharacteristicUUIDString
        ),
        BLEGATTChannel(
            serviceUUID: FarDriverProtocol.serviceUUIDString,
            writeCharacteristicUUID: FarDriverProtocol.ffe2CharacteristicUUIDString,
            notifyCharacteristicUUID: FarDriverProtocol.notifyCharacteristicUUIDString
        ),
        BLEGATTChannel(
            serviceUUID: FarDriverProtocol.serviceUUIDString,
            writeCharacteristicUUID: FarDriverProtocol.writeCharacteristicUUIDString,
            notifyCharacteristicUUID: FarDriverProtocol.notifyCharacteristicUUIDString
        ),
        // FF00 fallback service
        BLEGATTChannel(
            serviceUUID: FarDriverProtocol.ff00ServiceUUIDString,
            writeCharacteristicUUID: FarDriverProtocol.ff02CharacteristicUUIDString,
            notifyCharacteristicUUID: FarDriverProtocol.ff01CharacteristicUUIDString
        ),
        BLEGATTChannel(
            serviceUUID: FarDriverProtocol.ff00ServiceUUIDString,
            writeCharacteristicUUID: FarDriverProtocol.ff01CharacteristicUUIDString,
            notifyCharacteristicUUID: FarDriverProtocol.ff01CharacteristicUUIDString
        ),
        // FFF0 fallback service
        BLEGATTChannel(
            serviceUUID: FarDriverProtocol.fff0ServiceUUIDString,
            writeCharacteristicUUID: FarDriverProtocol.fff2CharacteristicUUIDString,
            notifyCharacteristicUUID: FarDriverProtocol.fff1CharacteristicUUIDString
        ),
        BLEGATTChannel(
            serviceUUID: FarDriverProtocol.fff0ServiceUUIDString,
            writeCharacteristicUUID: FarDriverProtocol.fff1CharacteristicUUIDString,
            notifyCharacteristicUUID: FarDriverProtocol.fff1CharacteristicUUIDString
        ),
        // FF01 fallback service
        BLEGATTChannel(
            serviceUUID: FarDriverProtocol.ff01ServiceUUIDString,
            writeCharacteristicUUID: FarDriverProtocol.ff02CharacteristicUUIDString,
            notifyCharacteristicUUID: FarDriverProtocol.ff01CharacteristicUUIDString
        ),
        BLEGATTChannel(
            serviceUUID: FarDriverProtocol.ff01ServiceUUIDString,
            writeCharacteristicUUID: FarDriverProtocol.ff01CharacteristicUUIDString,
            notifyCharacteristicUUID: FarDriverProtocol.ff01CharacteristicUUIDString
        ),
        // FFB0 fallback service
        BLEGATTChannel(
            serviceUUID: FarDriverProtocol.ffb0ServiceUUIDString,
            writeCharacteristicUUID: FarDriverProtocol.ffe2CharacteristicUUIDString,
            notifyCharacteristicUUID: FarDriverProtocol.notifyCharacteristicUUIDString
        ),
        BLEGATTChannel(
            serviceUUID: FarDriverProtocol.ffb0ServiceUUIDString,
            writeCharacteristicUUID: FarDriverProtocol.writeCharacteristicUUIDString,
            notifyCharacteristicUUID: FarDriverProtocol.notifyCharacteristicUUIDString
        ),
        BLEGATTChannel(
            serviceUUID: FarDriverProtocol.ffb0ServiceUUIDString,
            writeCharacteristicUUID: FarDriverProtocol.ffecCharacteristicUUIDString,
            notifyCharacteristicUUID: FarDriverProtocol.ffecCharacteristicUUIDString
        ),
        BLEGATTChannel(
            serviceUUID: FarDriverProtocol.ffb0ServiceUUIDString,
            writeCharacteristicUUID: FarDriverProtocol.ff02CharacteristicUUIDString,
            notifyCharacteristicUUID: FarDriverProtocol.ff01CharacteristicUUIDString
        ),
        BLEGATTChannel(
            serviceUUID: FarDriverProtocol.ffb0ServiceUUIDString,
            writeCharacteristicUUID: FarDriverProtocol.ff01CharacteristicUUIDString,
            notifyCharacteristicUUID: FarDriverProtocol.ff01CharacteristicUUIDString
        ),
        // FFD0 fallback service
        BLEGATTChannel(
            serviceUUID: FarDriverProtocol.ffd0ServiceUUIDString,
            writeCharacteristicUUID: FarDriverProtocol.ffe2CharacteristicUUIDString,
            notifyCharacteristicUUID: FarDriverProtocol.notifyCharacteristicUUIDString
        ),
        BLEGATTChannel(
            serviceUUID: FarDriverProtocol.ffd0ServiceUUIDString,
            writeCharacteristicUUID: FarDriverProtocol.writeCharacteristicUUIDString,
            notifyCharacteristicUUID: FarDriverProtocol.notifyCharacteristicUUIDString
        ),
        BLEGATTChannel(
            serviceUUID: FarDriverProtocol.ffd0ServiceUUIDString,
            writeCharacteristicUUID: FarDriverProtocol.ffecCharacteristicUUIDString,
            notifyCharacteristicUUID: FarDriverProtocol.ffecCharacteristicUUIDString
        ),
        BLEGATTChannel(
            serviceUUID: FarDriverProtocol.ffd0ServiceUUIDString,
            writeCharacteristicUUID: FarDriverProtocol.ff02CharacteristicUUIDString,
            notifyCharacteristicUUID: FarDriverProtocol.ff01CharacteristicUUIDString
        ),
        BLEGATTChannel(
            serviceUUID: FarDriverProtocol.ffd0ServiceUUIDString,
            writeCharacteristicUUID: FarDriverProtocol.ff01CharacteristicUUIDString,
            notifyCharacteristicUUID: FarDriverProtocol.ff01CharacteristicUUIDString
        )
    ]

    private static let supportedNotifyUUIDs: Set<String> = [
        FarDriverProtocol.notifyCharacteristicUUIDString,
        FarDriverProtocol.ffecCharacteristicUUIDString,
        FarDriverProtocol.ff01CharacteristicUUIDString,
        FarDriverProtocol.fff1CharacteristicUUIDString
    ]

    private static let knownServiceUUIDs: Set<String> = [
        FarDriverProtocol.serviceUUIDString,
        FarDriverProtocol.ff00ServiceUUIDString,
        FarDriverProtocol.fff0ServiceUUIDString,
        FarDriverProtocol.ff01ServiceUUIDString,
        FarDriverProtocol.ffb0ServiceUUIDString,
        FarDriverProtocol.ffd0ServiceUUIDString
    ]

    public let pluginID: String = FarDriverControllerDriver.pluginID
    public let displayName: String = "FarDriver / 远驱控制器"

    private struct SessionState {
        var hasLiveTelemetry: Bool = false
        var detectedFormat: FarDriverFrameFormat?
        var lastBucketAddress: UInt8?
        var lastRawFrameHex: String?
        var sawATVersion: Bool = false
        var lastDiagnosticMessage: String?
        var pendingDiagnosticMessage: String?

        var rawMeasureSpeed: Int?
        var motorRPM: Int?
        var speedKmh: Double?
        var busVoltageVolts: Double?
        var lineCurrentAmps: Double?
        var phaseCurrentAmps: Double?
        var powerWatts: Double?
        var controllerTempC: Double?
        var motorTempC: Double?
        var batteryPercent: Double?
        var controllerFaultFlags: UInt32?
        var controllerGear: Int?
        var brake: Bool?
        var forward: Bool?
        var reverse: Bool?
        var motion: Bool?
        var throttleDepthRaw: Int?

        var discoveredPolePairs: Int?
        var discoveredRatedVoltageVolts: Double?
        var discoveredMaxLineCurrentAmps: Double?
        var discoveredRatedBatteryCapacityAh: Double?
        var discoveredFirmwareVersion: String?
        var modelPrefix: String?
        var modelPrefixHasNul: Bool = false
        var modelSuffix: String?
        var discoveredGeometry: FarDriverD0Geometry?
        var lastEmittedAutoParams: AutoSyncedVehicleParams?
        var forceNextAutoParamEmit: Bool = false

        mutating func reset() {
            self = SessionState()
        }

        var resolvedModelName: String? {
            if let prefix = modelPrefix, !prefix.isEmpty {
                if !modelPrefixHasNul, let suffix = modelSuffix, !suffix.isEmpty {
                    return prefix + suffix
                }
                return prefix
            }
            if let suffix = modelSuffix, !suffix.isEmpty {
                return suffix
            }
            return nil
        }

        func effectivePolePairs(config: FarDriverVehicleConfig, calibration: CalibrationSpec) -> Int {
            if let override = config.polePairsOverride {
                return override
            }
            if calibration.manualOverridePolePairs {
                return calibration.polePairs
            }
            return discoveredPolePairs ?? calibration.polePairs
        }

        func effectiveGearRatio(config: FarDriverVehicleConfig, calibration: CalibrationSpec) -> Double {
            if let override = config.gearRatioOverride {
                return override
            }
            if calibration.manualOverrideGearRatio {
                return calibration.gearRatio
            }
            let polePairs = effectivePolePairs(config: config, calibration: calibration)
            if let geom = discoveredGeometry, let computed = geom.gearRatio(polePairs: polePairs) {
                return computed
            }
            return calibration.gearRatio
        }

        func effectiveCircumferenceMeters(config: FarDriverVehicleConfig, calibration: CalibrationSpec) -> Double {
            if calibration.manualOverrideCircumference {
                return calibration.circumferenceMeters
            }
            if let inches = config.wheelDiameterInchesOverride {
                let meters = inches * 0.0254 * Double.pi
                if meters.isFinite, meters >= 0.20, meters <= 3.50 {
                    return meters
                }
            }
            return calibration.circumferenceMeters
        }

        mutating func recomputeSpeedAndRPM(config: FarDriverVehicleConfig, calibration: CalibrationSpec) {
            guard let rawSpeed = rawMeasureSpeed else {
                motorRPM = nil
                speedKmh = nil
                return
            }
            let polePairs = effectivePolePairs(config: config, calibration: calibration)
            let gearRatio = effectiveGearRatio(config: config, calibration: calibration)
            let circ = effectiveCircumferenceMeters(config: config, calibration: calibration)
            let speedFactor = calibration.speedCalibrationFactor
            motorRPM = FarDriverProtocol.computeMotorRPM(measureSpeedRaw: rawSpeed, polePairs: polePairs)
            speedKmh = FarDriverProtocol.computeSpeedKmh(
                measureSpeedRaw: rawSpeed,
                polePairs: polePairs,
                gearRatio: gearRatio,
                circumferenceMeters: circ,
                speedCalibrationFactor: speedFactor
            )
        }

        func currentAutoParams(
            pluginID: String,
            config: FarDriverVehicleConfig,
            calibration: CalibrationSpec
        ) -> AutoSyncedVehicleParams? {
            let polePairsForGear = effectivePolePairs(config: config, calibration: calibration)
            let computedGearRatio = discoveredGeometry?.gearRatio(polePairs: polePairsForGear)
            let candidate = AutoSyncedVehicleParams(
                pluginID: pluginID,
                polePairs: discoveredPolePairs,
                wheelDiameterInches: discoveredGeometry?.wheelDiameterInches,
                gearRatio: computedGearRatio,
                suggestedCircumferenceMeters: discoveredGeometry?.suggestedCircumferenceMeters,
                controllerModelName: resolvedModelName,
                tireSpecText: discoveredGeometry?.tireSpecText,
                ratedVoltageVolts: discoveredRatedVoltageVolts,
                maxLineCurrentAmps: discoveredMaxLineCurrentAmps,
                ratedBatteryCapacityAh: discoveredRatedBatteryCapacityAh,
                firmwareVersion: discoveredFirmwareVersion
            )
            return candidate.hasAnyValue ? candidate : nil
        }

        mutating func nextAutoParamsIfChanged(
            pluginID: String,
            config: FarDriverVehicleConfig,
            calibration: CalibrationSpec
        ) -> AutoSyncedVehicleParams? {
            guard let candidate = currentAutoParams(
                pluginID: pluginID,
                config: config,
                calibration: calibration
            ) else {
                return nil
            }
            if !forceNextAutoParamEmit, candidate == lastEmittedAutoParams {
                return nil
            }
            forceNextAutoParamEmit = false
            lastEmittedAutoParams = candidate
            return candidate
        }
    }

    private let lock = NSLock()
    private var config: FarDriverVehicleConfig
    private var calibration: CalibrationSpec
    private var accumulator = FarDriverFrameAccumulator()
    private var sessionState = SessionState()
    private var _onAutoParamsDiscovered: (@Sendable (AutoSyncedVehicleParams) -> Void)?

    public init(
        config: FarDriverVehicleConfig = FarDriverVehicleConfig(),
        circumferenceMeters: Double = CalibrationSpec.defaultCircumferenceMeters
    ) {
        self.config = config
        self.calibration = CalibrationSpec(circumferenceMeters: Self.clampCircumference(circumferenceMeters))
    }

    public var onAutoParamsDiscovered: (@Sendable (AutoSyncedVehicleParams) -> Void)? {
        get { lock.withLock { _onAutoParamsDiscovered } }
        set { lock.withLock { _onAutoParamsDiscovered = newValue } }
    }

    public var currentConfig: FarDriverVehicleConfig {
        lock.withLock { config }
    }

    public var frameStats: (validFrames: Int, checksumErrors: Int) {
        lock.withLock { (accumulator.validFrames, accumulator.checksumErrors) }
    }

    public var detectedFormat: FarDriverFrameFormat? {
        lock.withLock { sessionState.detectedFormat }
    }

    public var lastDiagnosticMessage: String? {
        lock.withLock { sessionState.lastDiagnosticMessage }
    }

    public var capabilities: ControllerCapabilityProfile {
        ControllerCapabilityProfile(
            supportsAutoParamSync: true,
            usesPolePairsForSpeed: true,
            usesWheelGeometryForSpeed: true,
            supportsSpeedCalibrationFactor: true,
            passwordPolicy: .none,
            usesRandomAddressPerBoot: true,
            supportsAdaptivePolling: false,
            supportsProtocolModeSelection: false
        )
    }

    /// Always permits strictly read-only `AA 13 EC 07 <v1> <v2> <sum8> <~sum8>` keepalive frames
    /// under `.readOnlyTelemetry` (supporting on-demand keepalive in passive mode) while fail-closed
    /// rejecting all write, config, password, and OTA opcodes.
    public var commandGuard: any CommandGuardPolicy {
        FarDriverCommandGuardPolicy(allowKeepalive: true)
    }

    public var defaultPollIntervalMs: Int {
        lock.withLock { config.pollIntervalMs }
    }

    public var autoConnectEnabled: Bool {
        lock.withLock { config.autoConnect }
    }

    public var linkProfile: BLELinkProfile {
        let cfg = lock.withLock { config }
        return BLELinkProfile(
            slotID: .controller,
            pluginID: pluginID,
            serviceUUIDs: [FarDriverProtocol.serviceUUIDString],
            excludedServiceUUIDs: [
                FarDriverProtocol.excludedNordicNUSServiceUUID,
                FarDriverProtocol.excludedNinebotNUSServiceUUID
            ],
            excludedNameKeywords: Self.excludedNameKeywords,
            notifyCharacteristicUUIDs: [
                FarDriverProtocol.notifyCharacteristicUUIDString,
                FarDriverProtocol.ffecCharacteristicUUIDString
            ],
            writeCharacteristicUUIDs: [
                FarDriverProtocol.writeCharacteristicUUIDString,
                FarDriverProtocol.ffecCharacteristicUUIDString,
                FarDriverProtocol.ffe2CharacteristicUUIDString
            ],
            readCharacteristicUUIDs: [],
            preSubscribeAuthWrite: nil,
            isAlwaysPowered: cfg.isAlwaysPowered,
            gattSettleDelaySeconds: 0.1,
            requiresUnfilteredForegroundScan: false,
            silentWriteFlipTimeoutSeconds: 2.5,
            additionalChannels: Self.fallbackChannels,
            allowGenericEndpointFallback: true,
            usesRandomAddressPerBoot: true
        )
    }

    public func matchConfidence(for peripheral: BLEDiscoveredPeripheral, boundPeripheralID: UUID?) -> Int {
        let normalizedServices = Set(peripheral.advertisedServiceUUIDs.map(Self.normalizeServiceUUID))
        if normalizedServices.contains(where: { $0.uppercased().hasPrefix("6E400001") }) {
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

        let customKeywords = lock.withLock { config.whitelistedNameKeywords }
        let whitelist = Self.defaultWhitelistedNameKeywords + customKeywords
        let matchesWhitelist = candidateNames.contains { upper in
            whitelist.contains { !($0.isEmpty) && upper.contains($0) }
        }
        guard matchesWhitelist else {
            return 0
        }

        let hasKnownService = !normalizedServices.isDisjoint(with: Self.knownServiceUUIDs)
        return hasKnownService ? 90 : 80
    }

    public func configure(profile: VehicleProfile) {
        configure(profile: profile, secret: nil)
    }

    public func configure(profile: VehicleProfile, secret: String?) {
        _ = secret
        let decoded = FarDriverVehicleConfig.decode(from: profile, pluginID: pluginID)
        var sanitizedCalibration = profile.calibration
        sanitizedCalibration.circumferenceMeters = Self.clampCircumference(profile.calibration.circumferenceMeters)
        lock.withLock {
            self.config = decoded
            self.calibration = sanitizedCalibration
            self.sessionState.recomputeSpeedAndRPM(config: decoded, calibration: sanitizedCalibration)
        }
    }

    public func initialHandshakeCommands() -> [Data] {
        let sendKeepalive = lock.withLock { config.sendStatusKeepalive }
        return sendKeepalive ? [FarDriverProtocol.statusKeepaliveFrame] : []
    }

    public func pollCommand(
        speedKmh: Double?,
        powerWatts: Double?,
        nowUptime: TimeInterval
    ) -> (command: Data, suggestedIntervalMs: Int)? {
        _ = speedKmh
        _ = powerWatts
        _ = nowUptime
        let (sendKeepalive, intervalMs) = lock.withLock { (config.sendStatusKeepalive, config.pollIntervalMs) }
        guard sendKeepalive else { return nil }
        return (FarDriverProtocol.statusKeepaliveFrame, intervalMs)
    }

    public func nextPollPlan(
        speedKmh: Double?,
        powerWatts: Double?,
        nowUptime: TimeInterval,
        connectedAtUptime: TimeInterval,
        lastRealtimeUptime: TimeInterval?,
        lastWriteUptime: TimeInterval?
    ) -> ControllerTickPlan {
        _ = speedKmh
        _ = powerWatts
        let (cfg, diagnostic): (FarDriverVehicleConfig, String?) = lock.withLock {
            let pending = sessionState.pendingDiagnosticMessage
            sessionState.pendingDiagnosticMessage = nil
            return (config, pending)
        }

        if cfg.sendStatusKeepalive {
            return ControllerTickPlan(
                frames: [ControllerOutboundFrame(data: FarDriverProtocol.statusKeepaliveFrame)],
                nextPollIntervalMs: cfg.pollIntervalMs,
                diagnosticMessage: diagnostic
            )
        }

        guard nowUptime.isFinite, connectedAtUptime.isFinite else {
            return ControllerTickPlan(
                frames: [],
                nextPollIntervalMs: cfg.pollIntervalMs,
                diagnosticMessage: diagnostic
            )
        }

        if let lastWrite = lastWriteUptime,
           lastWrite.isFinite,
           (nowUptime - lastWrite) + Self.timingEpsilonSeconds < Self.keepaliveMinGapSeconds {
            return ControllerTickPlan(
                frames: [],
                nextPollIntervalMs: cfg.pollIntervalMs,
                diagnosticMessage: diagnostic
            )
        }

        let shouldSendOnDemandKeepalive: Bool
        if let lastRT = lastRealtimeUptime, lastRT.isFinite {
            shouldSendOnDemandKeepalive = (nowUptime - lastRT) + Self.timingEpsilonSeconds >= Self.keepaliveStallSeconds
        } else {
            shouldSendOnDemandKeepalive = (nowUptime - connectedAtUptime) + Self.timingEpsilonSeconds >= Self.keepaliveInitialSilenceSeconds
        }

        let frames: [ControllerOutboundFrame] = shouldSendOnDemandKeepalive
            ? [ControllerOutboundFrame(data: FarDriverProtocol.readOnlyKeepaliveFrame)]
            : []
        return ControllerTickPlan(
            frames: frames,
            nextPollIntervalMs: cfg.pollIntervalMs,
            diagnosticMessage: diagnostic
        )
    }

    public func ingestNotification(
        data: Data,
        characteristicUUID: String,
        timestamp: Date,
        uptime: TimeInterval
    ) -> [TelemetryObservation] {
        let normalizedChar = Self.normalizeServiceUUID(characteristicUUID)
        if !normalizedChar.isEmpty,
           !Self.supportedNotifyUUIDs.contains(normalizedChar) {
            return []
        }

        let frames: [Data]
        let sawATVersion: Bool
        let snapshotCfg: FarDriverVehicleConfig
        let snapshotCal: CalibrationSpec
        let autoParamCallback: (@Sendable (AutoSyncedVehicleParams) -> Void)?

        lock.lock()
        frames = accumulator.feed(data)
        sawATVersion = accumulator.lastChunkWasATVersion
        snapshotCfg = config
        snapshotCal = calibration
        autoParamCallback = _onAutoParamsDiscovered
        lock.unlock()

        let origin = TelemetryOrigin(domain: .controller, pluginID: pluginID, displayLabel: displayName)

        if sawATVersion {
            let atObs: TelemetryObservation = lock.withLock {
                sessionState.sawATVersion = true
                sessionState.lastDiagnosticMessage = Self.atVersionDiagnosticMessage
                sessionState.pendingDiagnosticMessage = Self.atVersionDiagnosticMessage
                let summary = buildControllerSummaryLocked(
                    config: snapshotCfg,
                    calibration: snapshotCal
                )
                return TelemetryObservation(
                    origin: origin,
                    observedUptime: uptime,
                    timestamp: timestamp,
                    powerEvidence: nil,
                    diagnostics: [
                        "fardriver.atVersion": "1",
                        "fardriver.diagnostic": Self.atVersionDiagnosticMessage
                    ],
                    controllerSummary: summary
                )
            }
            return [atObs]
        }

        guard !frames.isEmpty else { return [] }

        var observations: [TelemetryObservation] = []
        var pendingAutoParams: [AutoSyncedVehicleParams] = []

        for frameData in frames {
            guard let parsed = FarDriverProtocol.parseFrame(frameData) else { continue }
            let address = parsed.frame.address
            let frameFormat = parsed.frame.format

            let observationOrNil: TelemetryObservation? = lock.withLock {
                var emittedTelemetryBucket = false
                sessionState.sawATVersion = false
                sessionState.lastBucketAddress = address
                sessionState.lastRawFrameHex = parsed.frame.rawHex

                if sessionState.detectedFormat != frameFormat {
                    sessionState.detectedFormat = frameFormat
                    let protoDiag = "远驱协议自动识别为：\(frameFormat.displayLabel)"
                    sessionState.lastDiagnosticMessage = protoDiag
                    sessionState.pendingDiagnosticMessage = protoDiag
                }

                switch parsed.packet {
                case .e2(let reading):
                    sessionState.hasLiveTelemetry = true
                    sessionState.rawMeasureSpeed = reading.measureSpeedRaw
                    sessionState.recomputeSpeedAndRPM(config: snapshotCfg, calibration: snapshotCal)
                    sessionState.controllerGear = reading.gear
                    sessionState.controllerFaultFlags = reading.faultFlags
                    sessionState.brake = reading.brake
                    sessionState.forward = reading.forward
                    sessionState.reverse = reading.reverse
                    sessionState.motion = reading.motion
                    emittedTelemetryBucket = true

                case .e8(let reading):
                    sessionState.hasLiveTelemetry = true
                    sessionState.busVoltageVolts = reading.busVoltageVolts
                    sessionState.lineCurrentAmps = reading.lineCurrentAmps
                    if reading.throttleDepthRaw != nil || frameFormat == .newCRC16 {
                        sessionState.throttleDepthRaw = reading.throttleDepthRaw
                    }
                    if let v = sessionState.busVoltageVolts, let i = sessionState.lineCurrentAmps {
                        let p = v * i
                        sessionState.powerWatts = p.isFinite ? p : nil
                    } else {
                        sessionState.powerWatts = nil
                    }
                    emittedTelemetryBucket = true

                case .ee(let reading):
                    sessionState.hasLiveTelemetry = true
                    sessionState.phaseCurrentAmps = reading.peakPhaseCurrentAmps
                    emittedTelemetryBucket = true

                case .d6(let reading):
                    sessionState.hasLiveTelemetry = true
                    sessionState.controllerTempC = reading.controllerTempC
                    emittedTelemetryBucket = true

                case .f4(let reading):
                    sessionState.hasLiveTelemetry = true
                    sessionState.motorTempC = reading.motorTempC
                    sessionState.batteryPercent = reading.batteryPercent
                    emittedTelemetryBucket = true

                case .legacySoc(let soc):
                    sessionState.batteryPercent = soc
                    if soc != nil {
                        sessionState.hasLiveTelemetry = true
                        emittedTelemetryBucket = true
                    } else if sessionState.hasLiveTelemetry {
                        emittedTelemetryBucket = true
                    }

                case .legacyMotorTempAndFirmware(let motorTempC, let fw):
                    if let motorTempC {
                        sessionState.hasLiveTelemetry = true
                        sessionState.motorTempC = motorTempC
                        emittedTelemetryBucket = true
                    }
                    if let fw, !fw.isEmpty {
                        sessionState.discoveredFirmwareVersion = fw
                        if let autoParams = sessionState.nextAutoParamsIfChanged(
                            pluginID: pluginID,
                            config: snapshotCfg,
                            calibration: snapshotCal
                        ) {
                            pendingAutoParams.append(autoParams)
                        }
                    }

                case .polePairs(let polePairs):
                    sessionState.discoveredPolePairs = polePairs
                    sessionState.recomputeSpeedAndRPM(config: snapshotCfg, calibration: snapshotCal)
                    if let autoParams = sessionState.nextAutoParamsIfChanged(
                        pluginID: pluginID,
                        config: snapshotCfg,
                        calibration: snapshotCal
                    ) {
                        pendingAutoParams.append(autoParams)
                    }

                case .motorParams(let reading):
                    if let polePairs = reading.polePairs {
                        sessionState.discoveredPolePairs = polePairs
                        sessionState.recomputeSpeedAndRPM(config: snapshotCfg, calibration: snapshotCal)
                    }
                    if let ratedV = reading.ratedVoltageVolts {
                        sessionState.discoveredRatedVoltageVolts = ratedV
                    }
                    if let autoParams = sessionState.nextAutoParamsIfChanged(
                        pluginID: pluginID,
                        config: snapshotCfg,
                        calibration: snapshotCal
                    ) {
                        pendingAutoParams.append(autoParams)
                    }

                case .batteryLimits(let reading):
                    if let maxLine = reading.maxLineCurrentAmps {
                        sessionState.discoveredMaxLineCurrentAmps = maxLine
                    }
                    if let capAh = reading.ratedBatteryCapacityAh {
                        sessionState.discoveredRatedBatteryCapacityAh = capAh
                    }
                    if let autoParams = sessionState.nextAutoParamsIfChanged(
                        pluginID: pluginID,
                        config: snapshotCfg,
                        calibration: snapshotCal
                    ) {
                        pendingAutoParams.append(autoParams)
                    }

                case .firmwareVersion(let fw):
                    sessionState.discoveredFirmwareVersion = fw
                    if let autoParams = sessionState.nextAutoParamsIfChanged(
                        pluginID: pluginID,
                        config: snapshotCfg,
                        calibration: snapshotCal
                    ) {
                        pendingAutoParams.append(autoParams)
                    }

                case .modelPrefix(let text, let hasNul):
                    sessionState.modelPrefix = text.isEmpty ? nil : text
                    sessionState.modelPrefixHasNul = hasNul
                    if hasNul {
                        sessionState.modelSuffix = nil
                    }
                    if let autoParams = sessionState.nextAutoParamsIfChanged(
                        pluginID: pluginID,
                        config: snapshotCfg,
                        calibration: snapshotCal
                    ) {
                        pendingAutoParams.append(autoParams)
                    }

                case .modelSuffix(let text):
                    sessionState.modelSuffix = text.isEmpty ? nil : text
                    if let autoParams = sessionState.nextAutoParamsIfChanged(
                        pluginID: pluginID,
                        config: snapshotCfg,
                        calibration: snapshotCal
                    ) {
                        pendingAutoParams.append(autoParams)
                    }

                case .wheelGeometry(let geometry):
                    sessionState.discoveredGeometry = geometry
                    sessionState.recomputeSpeedAndRPM(config: snapshotCfg, calibration: snapshotCal)
                    if let autoParams = sessionState.nextAutoParamsIfChanged(
                        pluginID: pluginID,
                        config: snapshotCfg,
                        calibration: snapshotCal
                    ) {
                        pendingAutoParams.append(autoParams)
                    }

                case .other:
                    break
                }

                guard emittedTelemetryBucket, sessionState.hasLiveTelemetry else {
                    return nil
                }

                return buildLiveObservationLocked(
                    origin: origin,
                    config: snapshotCfg,
                    calibration: snapshotCal,
                    timestamp: timestamp,
                    uptime: uptime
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
            guard sessionState.hasLiveTelemetry else {
                return nil
            }
            sessionState.recomputeSpeedAndRPM(config: config, calibration: calibration)
            return buildLiveObservationLocked(
                origin: origin,
                config: config,
                calibration: calibration,
                timestamp: timestamp,
                uptime: uptime
            )
        }
    }

    public func requestReSyncAutoParams() {
        let (cached, callback): (AutoSyncedVehicleParams?, (@Sendable (AutoSyncedVehicleParams) -> Void)?) = lock.withLock {
            if let current = sessionState.currentAutoParams(
                pluginID: pluginID,
                config: config,
                calibration: calibration
            ), current.hasAnyValue {
                sessionState.lastEmittedAutoParams = current
                sessionState.forceNextAutoParamEmit = false
                return (current, _onAutoParamsDiscovered)
            }
            sessionState.lastEmittedAutoParams = nil
            sessionState.forceNextAutoParamEmit = true
            return (nil, nil)
        }
        if let cached, let callback {
            callback(cached)
        }
    }

    public func requiresSessionReconnect(
        from oldProfile: VehicleProfile,
        oldSecret: String?,
        to newProfile: VehicleProfile,
        newSecret: String?
    ) -> Bool {
        _ = oldSecret
        _ = newSecret
        if oldProfile.controllerPluginID != newProfile.controllerPluginID {
            return true
        }
        let oldCfg = FarDriverVehicleConfig.decode(from: oldProfile, pluginID: pluginID)
        let newCfg = FarDriverVehicleConfig.decode(from: newProfile, pluginID: pluginID)
        return oldCfg.isAlwaysPowered != newCfg.isAlwaysPowered
    }

    public func resetSession() {
        lock.withLock {
            accumulator.reset()
            sessionState.reset()
        }
    }

    // MARK: - Private Observation Builders (Lock Held)

    private func buildLiveObservationLocked(
        origin: TelemetryOrigin,
        config snapshotCfg: FarDriverVehicleConfig,
        calibration snapshotCal: CalibrationSpec,
        timestamp: Date,
        uptime: TimeInterval
    ) -> TelemetryObservation {
        let powerEvidence: PowerEvidence
        if snapshotCfg.isAlwaysPowered {
            let rpmActive = (sessionState.motorRPM ?? 0) != 0
            let powerActive = sessionState.powerWatts.map { $0.isFinite && abs($0) >= 30.0 } ?? false
            let speedActive = sessionState.speedKmh.map { $0.isFinite && $0 >= 2.0 } ?? false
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
                reason: "fardriver_telemetry_frame"
            )
        }

        var diag: [String: String] = [:]
        if let bucket = sessionState.lastBucketAddress {
            diag["fardriver.bucket"] = String(format: "0x%02X", bucket)
        }
        if let rawHex = sessionState.lastRawFrameHex {
            diag["fardriver.rawHex"] = rawHex
        }
        if let format = sessionState.detectedFormat {
            diag["fardriver.format"] = format.rawValue
        }
        if let brake = sessionState.brake {
            diag["fardriver.brake"] = brake ? "1" : "0"
        }
        if let throttle = sessionState.throttleDepthRaw {
            diag["fardriver.throttleDepth"] = "\(throttle)"
        }
        if let modelName = sessionState.resolvedModelName {
            diag["fardriver.modelName"] = modelName
        }
        if let fw = sessionState.discoveredFirmwareVersion {
            diag["fardriver.firmwareVersion"] = fw
        }

        let summary = buildControllerSummaryLocked(config: snapshotCfg, calibration: snapshotCal)

        return TelemetryObservation(
            origin: origin,
            observedUptime: uptime,
            timestamp: timestamp,
            speedKmh: sessionState.speedKmh,
            motorRPM: sessionState.motorRPM,
            busVoltageVolts: sessionState.busVoltageVolts,
            lineCurrentAmps: sessionState.lineCurrentAmps,
            phaseCurrentAmps: sessionState.phaseCurrentAmps,
            powerWatts: sessionState.powerWatts,
            controllerTempC: sessionState.controllerTempC,
            motorTempC: sessionState.motorTempC,
            controllerFaultFlags: sessionState.controllerFaultFlags,
            controllerGear: sessionState.controllerGear,
            batteryPercent: sessionState.batteryPercent,
            batteryVoltageVolts: sessionState.busVoltageVolts,
            powerEvidence: powerEvidence,
            diagnostics: diag,
            controllerSummary: summary
        )
    }

    private func buildControllerSummaryLocked(
        config snapshotCfg: FarDriverVehicleConfig,
        calibration snapshotCal: CalibrationSpec
    ) -> ControllerTelemetrySummary {
        let throttleText: String? = sessionState.throttleDepthRaw.map { raw in
            (0...100).contains(raw) ? "\(raw)%" : "\(raw)"
        }
        let faultSummary: String?
        if sessionState.sawATVersion {
            faultSummary = Self.atVersionDiagnosticMessage
        } else if let flags = sessionState.controllerFaultFlags, flags != 0 {
            faultSummary = String(format: "故障码 0x%04X", flags)
        } else {
            faultSummary = nil
        }

        let autoSummary = sessionState.currentAutoParams(
            pluginID: pluginID,
            config: snapshotCfg,
            calibration: snapshotCal
        )?.userSummaryText

        return ControllerTelemetrySummary(
            protocolLabel: sessionState.detectedFormat?.displayLabel,
            controllerModel: sessionState.resolvedModelName,
            firmwareVersion: sessionState.discoveredFirmwareVersion,
            brakeActive: sessionState.brake,
            throttleDisplayText: throttleText,
            faultSummary: faultSummary,
            rawFrameHex: sessionState.lastRawFrameHex,
            validFrames: accumulator.validFrames,
            checksumErrors: accumulator.checksumErrors,
            autoSyncedSummary: autoSummary,
            hasFault: faultSummary != nil
        )
    }

    private static func clampCircumference(_ value: Double) -> Double {
        guard value.isFinite, value >= 0.20, value <= 3.50 else {
            return CalibrationSpec.defaultCircumferenceMeters
        }
        return value
    }

    private static func normalizeServiceUUID(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if trimmed.count == 4 {
            return "0000\(trimmed)-0000-1000-8000-00805F9B34FB"
        }
        return trimmed
    }
}
