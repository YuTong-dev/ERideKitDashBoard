import ERideDomain
import Foundation

/// Per-vehicle configuration persisted under `VehicleProfile.pluginConfigs[LingboControllerDriver.pluginID]`.
public struct LingboVehicleConfig: Codable, Equatable, Sendable {
    public var autoConnect: Bool
    public var adaptivePollingEnabled: Bool
    public var manualPollIntervalMs: Int
    public var isAlwaysPowered: Bool
    public var ffc0Password: String?
    public var boundPeripheralName: String?

    public enum CodingKeys: String, CodingKey {
        case autoConnect
        case adaptivePollingEnabled
        case manualPollIntervalMs
        case isAlwaysPowered
        case ffc0Password
        case boundPeripheralName
    }

    public init(
        autoConnect: Bool = true,
        adaptivePollingEnabled: Bool = true,
        manualPollIntervalMs: Int = 200,
        isAlwaysPowered: Bool = false,
        ffc0Password: String? = nil,
        boundPeripheralName: String? = nil
    ) {
        self.autoConnect = autoConnect
        self.adaptivePollingEnabled = adaptivePollingEnabled
        self.manualPollIntervalMs = Self.clampPollInterval(manualPollIntervalMs)
        self.isAlwaysPowered = isAlwaysPowered
        self.ffc0Password = Self.sanitizePassword(ffc0Password)
        self.boundPeripheralName = boundPeripheralName
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.autoConnect = (try? container.decodeIfPresent(Bool.self, forKey: .autoConnect)) ?? true
        self.adaptivePollingEnabled = (try? container.decodeIfPresent(Bool.self, forKey: .adaptivePollingEnabled)) ?? true
        let rawPoll = (try? container.decodeIfPresent(Int.self, forKey: .manualPollIntervalMs)) ?? 200
        self.manualPollIntervalMs = Self.clampPollInterval(rawPoll)
        self.isAlwaysPowered = (try? container.decodeIfPresent(Bool.self, forKey: .isAlwaysPowered)) ?? false
        let rawPwd = try? container.decodeIfPresent(String.self, forKey: .ffc0Password)
        self.ffc0Password = Self.sanitizePassword(rawPwd)
        self.boundPeripheralName = try? container.decodeIfPresent(String.self, forKey: .boundPeripheralName)
    }

    public static func decode(from profile: VehicleProfile, pluginID: String = LingboControllerDriver.pluginID) -> LingboVehicleConfig {
        guard let data = profile.pluginConfigs[pluginID],
              let decoded = try? JSONDecoder().decode(LingboVehicleConfig.self, from: data) else {
            return LingboVehicleConfig()
        }
        return decoded
    }

    public func encodedData() -> Data? {
        try? JSONEncoder().encode(self)
    }

    private static func clampPollInterval(_ value: Int) -> Int {
        max(100, min(1000, value))
    }

    private static func sanitizePassword(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        return String(trimmed.prefix(16))
    }
}

/// Slot 3 (`MotorControllerDriver`) implementation for Lingbo FOC controllers (`AA 55` read-only protocol).
public final class LingboControllerDriver: MotorControllerDriver, @unchecked Sendable {
    public static let pluginID = "controller.lingbo"

    public static let settingsDescriptor = PluginSettingsDescriptor(
        pluginID: pluginID,
        slotKind: .motorController,
        displayName: "凌博控制器",
        summary: "AA 55 只读 FOC 实时遥测（支持 FFC0 认证与常电模式）",
        supportsBLEScanning: true,
        supportsDedicatedSettingsSheet: true
    )

    public static let excludedNameKeywords: [String] = [
        "NINEBOT", "SEGWAY", "ANT", "JK-", "JK_", "JIKONG", "JBD", "XIAOXIANG",
        "DALY", "DLBMS", "DL-", "DL_", "FARD", "FD-", "FD_", "YUANQU", "YUNQU", "CONTROLDM",
        "APT", "ANPEI", "SUNIU", "速牛", "SPD", "HW_", "HOBBYWING", "好盈",
        "VITMC", "BLE_VIT", "YANXIN", "雁鑫", "BST", "AUSI",
        "ZEEHO", "NIU", "YADEA", "XIAOHA", "LANBAO", "BLUEBABE", "蓝宝",
        "TIANPOWER", "TIANPWR", "YANYANG", "YY-", "YY_", "YYBMS", "LUXING",
        "HBB", "LEDDMX"
    ]

    public static let whitelistedNameKeywords: [String] = [
        "LB", "LINGBO", "LBMC", "X260", "凌博", "GOLDENMOTOR"
    ]

    private static let excludedNotifyUUIDPrefixes: [String] = [
        "6E400001", "6E400002", "6E400003"
    ]

    private static let excludedInfrastructureUUIDSet: Set<String> = [
        "00002A05-0000-1000-8000-00805F9B34FB",
        "00002B29-0000-1000-8000-00805F9B34FB"
    ]

    public let pluginID: String = LingboControllerDriver.pluginID
    public let displayName: String = "凌博控制器"
    public let commandGuard: any CommandGuardPolicy = LingboCommandGuardPolicy()

    public var capabilities: ControllerCapabilityProfile {
        ControllerCapabilityProfile(
            supportsAutoParamSync: false,
            usesPolePairsForSpeed: false,
            usesWheelGeometryForSpeed: true,
            supportsSpeedCalibrationFactor: true,
            passwordPolicy: .numeric6Digits,
            usesRandomAddressPerBoot: true,
            supportsAdaptivePolling: true,
            supportsProtocolModeSelection: false
        )
    }

    public var extraHandshakeGraceSeconds: TimeInterval { 2.0 }
    public var supportsWriteModeAutoFlip: Bool { true }

    private let lock = NSLock()
    private var config: LingboVehicleConfig
    private var configuredSecret: String?
    private var circumferenceMeters: Double
    private var gearRatio: Double
    private var speedCalibrationFactor: Double
    private var accumulator = LingboFrameAccumulator()
    private var motorIBase: Int = LingboProtocol.defaultMotorIBase
    private var hasMotorCoeffs: Bool = false
    private var coeffRetriesSent: Int = 0
    private var lastCoeffRequestUptime: TimeInterval = 0
    private var cadence = LingboAdaptivePollCadence()
    private var latestBasicInfo: LingboBasicInfo?
    private var latestMotorCoeff: LingboMotorCoeff?
    private var latestTelemetry: LingboTelemetry?

    public init(
        config: LingboVehicleConfig = LingboVehicleConfig(),
        circumferenceMeters: Double = CalibrationSpec.defaultCircumferenceMeters,
        gearRatio: Double = 1.0,
        speedCalibrationFactor: Double = 1.0
    ) {
        self.config = config
        self.circumferenceMeters = Self.clampCircumference(circumferenceMeters)
        self.gearRatio = Self.clampGearRatio(gearRatio)
        self.speedCalibrationFactor = Self.clampSpeedCalibrationFactor(speedCalibrationFactor)
    }

    public var currentConfig: LingboVehicleConfig {
        lock.withLock { config }
    }

    public var lastBasicInfo: LingboBasicInfo? {
        lock.withLock { latestBasicInfo }
    }

    public var lastMotorCoeff: LingboMotorCoeff? {
        lock.withLock { latestMotorCoeff }
    }

    public var lastTelemetry: LingboTelemetry? {
        lock.withLock { latestTelemetry }
    }

    public var frameStats: (validFrames: Int, checksumErrors: Int) {
        lock.withLock { (accumulator.validFrames, accumulator.checksumErrors) }
    }

    public var defaultPollIntervalMs: Int {
        lock.withLock {
            config.adaptivePollingEnabled ? LingboAdaptivePollCadence.activeIntervalMs : config.manualPollIntervalMs
        }
    }

    public var autoConnectEnabled: Bool {
        lock.withLock { config.autoConnect }
    }

    public var linkProfile: BLELinkProfile {
        let (cfg, secret) = lock.withLock { (config, configuredSecret) }
        return buildLinkProfile(config: cfg, secret: secret)
    }

    public func linkProfile(forDeviceNameHint nameHint: String, secret: String?) -> BLELinkProfile {
        _ = nameHint
        let cfg = lock.withLock { config }
        return buildLinkProfile(config: cfg, secret: secret)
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

        let hasControllerService = normalizedServices.contains(LingboProtocol.serviceUUIDString)
            || normalizedServices.contains(LingboProtocol.ffe0ServiceUUIDString)
            || normalizedServices.contains(LingboProtocol.fe40ServiceUUIDString)
            || normalizedServices.contains("FFF0")
            || normalizedServices.contains("FFE0")

        let matchesName = candidateNames.contains { upper in
            Self.whitelistedNameKeywords.contains { upper.contains($0) }
        }

        if matchesName {
            return hasControllerService ? 90 : 80
        }

        // Unbound generic FFF0 / FFE0 peripherals without a Lingbo whitelist name are strictly rejected.
        return 0
    }

    public func configure(profile: VehicleProfile) {
        let existingSecret = lock.withLock { configuredSecret }
        configure(profile: profile, secret: existingSecret)
    }

    public func configure(profile: VehicleProfile, secret: String?) {
        let decoded = LingboVehicleConfig.decode(from: profile, pluginID: pluginID)
        let clampedCircumference = Self.clampCircumference(profile.calibration.circumferenceMeters)
        let clampedGearRatio = Self.clampGearRatio(profile.calibration.gearRatio)
        let clampedFactor = Self.clampSpeedCalibrationFactor(profile.calibration.speedCalibrationFactor)
        let sanitizedSecret = Self.sanitizeOptionalSecret(secret)
        lock.withLock {
            self.config = decoded
            self.configuredSecret = sanitizedSecret
            self.circumferenceMeters = clampedCircumference
            self.gearRatio = clampedGearRatio
            self.speedCalibrationFactor = clampedFactor
        }
    }

    public func requiresSessionReconnect(
        from oldProfile: VehicleProfile,
        oldSecret: String?,
        to newProfile: VehicleProfile,
        newSecret: String?
    ) -> Bool {
        if oldProfile.controllerPluginID != newProfile.controllerPluginID {
            return true
        }
        if Self.sanitizeOptionalSecret(oldSecret) != Self.sanitizeOptionalSecret(newSecret) {
            return true
        }
        let oldCfg = LingboVehicleConfig.decode(from: oldProfile, pluginID: pluginID)
        let newCfg = LingboVehicleConfig.decode(from: newProfile, pluginID: pluginID)
        if oldCfg.ffc0Password != newCfg.ffc0Password {
            return true
        }
        return false
    }

    public func initialHandshakeCommands() -> [Data] {
        [
            LingboProtocol.queryControllerBasic,
            LingboProtocol.queryMotorCoeff
        ]
    }

    public func initialHandshakeFrames() -> [ControllerOutboundFrame] {
        [
            ControllerOutboundFrame(data: LingboProtocol.readParamSlot, delayAfterMs: 80),
            ControllerOutboundFrame(data: LingboProtocol.queryControllerBasic, delayAfterMs: 80),
            ControllerOutboundFrame(data: LingboProtocol.queryMotorCoeff, delayAfterMs: 80),
            ControllerOutboundFrame(data: LingboProtocol.queryFOCMonitor, delayAfterMs: 0)
        ]
    }

    public func onWriteModeFlipped(uptime: TimeInterval) -> [ControllerOutboundFrame] {
        _ = uptime
        return initialHandshakeFrames()
    }

    public func pollCommand(
        speedKmh: Double?,
        powerWatts: Double?,
        nowUptime: TimeInterval
    ) -> (command: Data, suggestedIntervalMs: Int)? {
        let intervalMs = lock.withLock { () -> Int in
            let result = cadence.update(
                speedKmh: speedKmh ?? 0,
                powerWatts: powerWatts ?? 0,
                nowUptime: nowUptime,
                adaptiveEnabled: config.adaptivePollingEnabled,
                manualIntervalMs: config.manualPollIntervalMs
            )
            return result.intervalMs
        }
        return (LingboProtocol.queryFOCMonitor, intervalMs)
    }

    public func nextPollPlan(
        speedKmh: Double?,
        powerWatts: Double?,
        nowUptime: TimeInterval,
        connectedAtUptime: TimeInterval,
        lastRealtimeUptime: TimeInterval?,
        lastWriteUptime: TimeInterval?
    ) -> ControllerTickPlan {
        _ = lastRealtimeUptime
        _ = lastWriteUptime
        let (intervalMs, shouldRetryCoeff): (Int, Bool) = lock.withLock {
            let result = cadence.update(
                speedKmh: speedKmh ?? 0,
                powerWatts: powerWatts ?? 0,
                nowUptime: nowUptime,
                adaptiveEnabled: config.adaptivePollingEnabled,
                manualIntervalMs: config.manualPollIntervalMs
            )
            var retryCoeff = false
            if !hasMotorCoeffs && coeffRetriesSent < 2 && connectedAtUptime > 0 {
                let ref = max(connectedAtUptime, lastCoeffRequestUptime)
                if (nowUptime - ref) >= 1.2 {
                    coeffRetriesSent += 1
                    lastCoeffRequestUptime = nowUptime
                    retryCoeff = true
                }
            }
            return (result.intervalMs, retryCoeff)
        }

        if shouldRetryCoeff {
            return ControllerTickPlan(
                frames: [
                    ControllerOutboundFrame(data: LingboProtocol.queryMotorCoeff, delayAfterMs: 60),
                    ControllerOutboundFrame(data: LingboProtocol.queryFOCMonitor, delayAfterMs: 0)
                ],
                nextPollIntervalMs: intervalMs
            )
        }

        return ControllerTickPlan(
            frames: [ControllerOutboundFrame(data: LingboProtocol.queryFOCMonitor, delayAfterMs: 0)],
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
        if !normalizedChar.isEmpty {
            if Self.excludedInfrastructureUUIDSet.contains(normalizedChar)
                || Self.excludedNotifyUUIDPrefixes.contains(where: { normalizedChar.hasPrefix($0) }) {
                return []
            }
        }

        let frames: [Data]
        let snapshotCfg: LingboVehicleConfig
        let snapshotCirc: Double
        let snapshotGear: Double
        let snapshotFactor: Double
        var currentIBase: Int
        var currentBasicModel: String?
        let statsSnapshot: (valid: Int, errors: Int)

        lock.lock()
        frames = accumulator.feed(data)
        snapshotCfg = config
        snapshotCirc = circumferenceMeters
        snapshotGear = gearRatio
        snapshotFactor = speedCalibrationFactor
        currentIBase = motorIBase
        currentBasicModel = latestBasicInfo?.rawText
        statsSnapshot = (accumulator.validFrames, accumulator.checksumErrors)
        lock.unlock()

        guard !frames.isEmpty else { return [] }

        let origin = TelemetryOrigin(domain: .controller, pluginID: pluginID, displayLabel: displayName)
        var observations: [TelemetryObservation] = []

        for frame in frames {
            if LingboProtocol.isValidReadParamSlotReply(frame) {
                continue
            } else if let coeff = LingboProtocol.parseMotorCoeff(frame) {
                currentIBase = coeff.iBase
                lock.withLock {
                    self.motorIBase = coeff.iBase
                    self.hasMotorCoeffs = true
                    self.latestMotorCoeff = coeff
                }
                var diag: [String: String] = [
                    "lingbo.iBase": "\(coeff.iBase)",
                    "lingbo.coeffHex": coeff.rawHex
                ]
                if let vBase = coeff.vBaseVolts {
                    diag["lingbo.vBaseVolts"] = String(format: "%.2f", vBase)
                }
                let summary = ControllerTelemetrySummary(
                    protocolLabel: "凌博(AA55)",
                    controllerModel: currentBasicModel,
                    rawFrameHex: coeff.rawHex,
                    validFrames: statsSnapshot.valid,
                    checksumErrors: statsSnapshot.errors
                )
                observations.append(TelemetryObservation(
                    origin: origin,
                    observedUptime: uptime,
                    timestamp: timestamp,
                    diagnostics: diag,
                    controllerSummary: summary
                ))
            } else if let basic = LingboProtocol.parseControllerBasic(frame) {
                currentBasicModel = basic.rawText
                lock.withLock {
                    self.latestBasicInfo = basic
                }
                let summary = ControllerTelemetrySummary(
                    protocolLabel: "凌博(AA55)",
                    controllerModel: basic.rawText,
                    rawFrameHex: basic.rawHex,
                    validFrames: statsSnapshot.valid,
                    checksumErrors: statsSnapshot.errors
                )
                observations.append(TelemetryObservation(
                    origin: origin,
                    observedUptime: uptime,
                    timestamp: timestamp,
                    diagnostics: [
                        "lingbo.controllerBasic": basic.rawText,
                        "lingbo.basicHex": basic.rawHex
                    ],
                    controllerSummary: summary
                ))
            } else if let telemetry = LingboProtocol.parseFOCMonitor(
                frame,
                circumferenceMeters: snapshotCirc,
                motorIBase: currentIBase,
                timestamp: timestamp.timeIntervalSince1970,
                uptime: uptime,
                gearRatio: snapshotGear,
                speedCalibrationFactor: snapshotFactor
            ) {
                lock.withLock {
                    self.latestTelemetry = telemetry
                    _ = self.cadence.update(
                        speedKmh: telemetry.speedKmh ?? 0,
                        powerWatts: telemetry.powerW ?? 0,
                        nowUptime: uptime,
                        adaptiveEnabled: self.config.adaptivePollingEnabled,
                        manualIntervalMs: self.config.manualPollIntervalMs
                    )
                }

                observations.append(buildRealtimeObservation(
                    telemetry: telemetry,
                    config: snapshotCfg,
                    modelName: currentBasicModel,
                    validFrames: statsSnapshot.valid,
                    checksumErrors: statsSnapshot.errors,
                    origin: origin,
                    timestamp: timestamp,
                    uptime: uptime
                ))
            }
        }

        return observations
    }

    public func recomputeDerivedObservationIfPossible(
        timestamp: Date,
        uptime: TimeInterval
    ) -> TelemetryObservation? {
        let snapshot: (
            telemetry: LingboTelemetry,
            cfg: LingboVehicleConfig,
            modelName: String?,
            validFrames: Int,
            checksumErrors: Int
        )? = lock.withLock {
            guard var tel = latestTelemetry else { return nil }
            tel.speedKmh = tel.rpm.flatMap {
                LingboTelemetry.computeSpeedKmh(
                    rpm: $0,
                    circumferenceMeters: circumferenceMeters,
                    gearRatio: gearRatio,
                    speedCalibrationFactor: speedCalibrationFactor
                )
            }
            tel.updatedAt = timestamp.timeIntervalSince1970
            tel.uptime = uptime
            latestTelemetry = tel
            return (tel, config, latestBasicInfo?.rawText, accumulator.validFrames, accumulator.checksumErrors)
        }

        guard let snapshot else { return nil }
        let origin = TelemetryOrigin(domain: .controller, pluginID: pluginID, displayLabel: displayName)
        return buildRealtimeObservation(
            telemetry: snapshot.telemetry,
            config: snapshot.cfg,
            modelName: snapshot.modelName,
            validFrames: snapshot.validFrames,
            checksumErrors: snapshot.checksumErrors,
            origin: origin,
            timestamp: timestamp,
            uptime: uptime
        )
    }

    public func resetSession() {
        lock.withLock {
            accumulator.reset()
            motorIBase = LingboProtocol.defaultMotorIBase
            hasMotorCoeffs = false
            coeffRetriesSent = 0
            lastCoeffRequestUptime = 0
            cadence.reset()
            latestBasicInfo = nil
            latestMotorCoeff = nil
            latestTelemetry = nil
        }
    }

    // MARK: - Private Helpers

    private func buildLinkProfile(config cfg: LingboVehicleConfig, secret: String?) -> BLELinkProfile {
        let preAuth = Self.buildPreSubscribeWrite(secret: secret, legacyPassword: cfg.ffc0Password)
        return BLELinkProfile(
            slotID: .controller,
            pluginID: pluginID,
            serviceUUIDs: [LingboProtocol.serviceUUIDString],
            excludedServiceUUIDs: [
                LingboProtocol.excludedNordicNUSServiceUUID,
                LingboProtocol.excludedNinebotNUSServiceUUID
            ],
            excludedNameKeywords: Self.excludedNameKeywords,
            notifyCharacteristicUUIDs: [LingboProtocol.notifyUUIDString],
            writeCharacteristicUUIDs: [LingboProtocol.writeUUIDString],
            readCharacteristicUUIDs: [],
            preSubscribeAuthWrite: preAuth,
            isAlwaysPowered: cfg.isAlwaysPowered,
            gattSettleDelaySeconds: 0.1,
            requiresUnfilteredForegroundScan: false,
            silentWriteFlipTimeoutSeconds: 2.5,
            additionalChannels: [
                BLEGATTChannel(
                    serviceUUID: LingboProtocol.ffe0ServiceUUIDString,
                    writeCharacteristicUUID: LingboProtocol.ffe2CharacteristicUUIDString,
                    notifyCharacteristicUUID: LingboProtocol.ffe1CharacteristicUUIDString
                ),
                BLEGATTChannel(
                    serviceUUID: LingboProtocol.ffe0ServiceUUIDString,
                    writeCharacteristicUUID: LingboProtocol.ffe1CharacteristicUUIDString,
                    notifyCharacteristicUUID: LingboProtocol.ffe1CharacteristicUUIDString
                ),
                BLEGATTChannel(
                    serviceUUID: LingboProtocol.fe40ServiceUUIDString,
                    writeCharacteristicUUID: LingboProtocol.fe40WriteCharacteristicUUIDString,
                    notifyCharacteristicUUID: LingboProtocol.fe40NotifyCharacteristicUUIDString
                )
            ],
            allowGenericEndpointFallback: true,
            usesRandomAddressPerBoot: true
        )
    }

    private static func buildPreSubscribeWrite(secret: String?, legacyPassword: String?) -> BLEPreSubscribeWrite? {
        if let cleanSecret = sanitizeOptionalSecret(secret) {
            guard let bondPayload = LingboProtocol.makeBondPayload(password: cleanSecret) else {
                return nil
            }
            return BLEPreSubscribeWrite(
                serviceUUID: LingboProtocol.atBondServiceUUIDString,
                characteristicUUID: "",
                payload: bondPayload,
                writeWithResponse: true,
                postWriteDelaySeconds: 0.12,
                requirePinnedPeripheralID: true
            )
        }
        if let cleanLegacy = sanitizeOptionalSecret(legacyPassword) {
            if let bondPayload = LingboProtocol.makeBondPayload(password: cleanLegacy) {
                return BLEPreSubscribeWrite(
                    serviceUUID: LingboProtocol.atBondServiceUUIDString,
                    characteristicUUID: "",
                    payload: bondPayload,
                    writeWithResponse: true,
                    postWriteDelaySeconds: 0.12,
                    requirePinnedPeripheralID: true
                )
            }
            // Legacy non-6-digit fallback kept strictly for pre-migration test fixtures (e.g. E2E_T1_A8_01).
            return BLEPreSubscribeWrite(
                serviceUUID: LingboProtocol.serviceUUIDString,
                characteristicUUID: LingboProtocol.authCharacteristicUUIDString,
                payload: Data("AT+BOND=\(cleanLegacy)\r\n".utf8),
                writeWithResponse: true,
                postWriteDelaySeconds: 0.12,
                requirePinnedPeripheralID: true
            )
        }
        return nil
    }

    private func buildRealtimeObservation(
        telemetry: LingboTelemetry,
        config snapshotCfg: LingboVehicleConfig,
        modelName: String?,
        validFrames: Int,
        checksumErrors: Int,
        origin: TelemetryOrigin,
        timestamp: Date,
        uptime: TimeInterval
    ) -> TelemetryObservation {
        let powerEvidence: PowerEvidence
        if snapshotCfg.isAlwaysPowered {
            let rpmActive = abs(Int(telemetry.rpm ?? 0)) > 0
            let powerActive = abs(telemetry.powerW ?? 0) >= 30.0
            let isMovingOrPowered = rpmActive || powerActive
            powerEvidence = PowerEvidence(
                origin: origin,
                state: isMovingOrPowered ? .on : .off,
                tier: .motionDerived,
                observedUptime: uptime,
                reason: isMovingOrPowered ? "常电凌博控制器检测到转速或功率输出" : "常电凌博控制器静止且无负载"
            )
        } else {
            powerEvidence = PowerEvidence(
                origin: origin,
                state: .on,
                tier: .ignitionSwitched,
                observedUptime: uptime,
                reason: "凌博控制器 FOC 遥测帧活跃"
            )
        }

        var diag: [String: String] = [
            "lingbo.iBase": "\(telemetry.motorIBase)",
            "lingbo.rawFrameHex": telemetry.rawFrameHex
        ]
        if let b26 = telemetry.rawByte26 {
            diag["lingbo.rawByte26"] = String(format: "0x%02X", b26)
        }
        if let b27 = telemetry.rawByte27 {
            diag["lingbo.rawByte27"] = String(format: "0x%02X", b27)
        }

        let faultSummary: String? = telemetry.faultFlags.flatMap { flags in
            flags == 0 ? nil : String(format: "故障码 0x%08X", flags)
        }
        let summary = ControllerTelemetrySummary(
            protocolLabel: telemetry.isLongFrame ? "凌博(AA55 长帧)" : "凌博(AA55 短帧)",
            controllerModel: modelName,
            faultSummary: faultSummary,
            rawFrameHex: telemetry.rawFrameHex,
            validFrames: validFrames,
            checksumErrors: checksumErrors,
            hasFault: (telemetry.faultFlags ?? 0) != 0
        )

        return TelemetryObservation(
            origin: origin,
            observedUptime: uptime,
            timestamp: timestamp,
            speedKmh: telemetry.speedKmh,
            motorRPM: telemetry.rpm.map { Int($0) },
            busVoltageVolts: telemetry.vdc,
            lineCurrentAmps: telemetry.idc,
            phaseCurrentAmps: telemetry.phaseCurrentA,
            powerWatts: telemetry.powerW,
            controllerTempC: telemetry.ecuTemp.map { Double($0) },
            motorTempC: telemetry.motorTemp.map { Double($0) },
            controllerFaultFlags: telemetry.faultFlags,
            controllerGear: telemetry.gear,
            batteryVoltageVolts: telemetry.vdc,
            powerEvidence: powerEvidence,
            diagnostics: diag,
            controllerSummary: summary
        )
    }

    private static func clampCircumference(_ value: Double) -> Double {
        guard value.isFinite, value >= 0.20, value <= 3.50 else {
            return CalibrationSpec.defaultCircumferenceMeters
        }
        return value
    }

    private static func clampGearRatio(_ value: Double) -> Double {
        guard value.isFinite, value >= 0.2, value <= 20.0 else {
            return 1.0
        }
        return value
    }

    private static func clampSpeedCalibrationFactor(_ value: Double) -> Double {
        guard value.isFinite, value >= 0.70, value <= 1.30 else {
            return 1.0
        }
        return value
    }

    private static func sanitizeOptionalSecret(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    private static func normalizeServiceUUID(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if trimmed.count == 4 {
            return "0000\(trimmed)-0000-1000-8000-00805F9B34FB"
        }
        return trimmed
    }
}
