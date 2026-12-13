// SPDX-License-Identifier: GPL-3.0-or-later
// Suniu (速牛) FOC motor controller Slot 3 MotorControllerDriver implementation.

import ERideDomain
import Foundation

/// Slot 3 (`MotorControllerDriver`) implementation for Suniu (速牛) FOC motor controllers
/// (`0x28 ... 0x29` XOR-framed strictly read-only multi-rate telemetry protocol).
public final class SuniuControllerDriver: MotorControllerDriver, @unchecked Sendable {
    public static let pluginID = "controller.suniu"

    public static let settingsDescriptor = PluginSettingsDescriptor(
        pluginID: pluginID,
        slotKind: .motorController,
        displayName: "速牛控制器",
        summary: "速牛 (28..29) 只读实时遥测与多频轮询（支持多通道回退与随机地址重连）",
        supportsBLEScanning: true,
        supportsDedicatedSettingsSheet: true
    )

    public static let knownNameKeywords: [String] = [
        "SUNIU", "速牛"
    ]

    /// Unambiguous substring exclusions for other controllers, vehicle heads, BMS units, and consumer devices.
    /// Note: `"NIU"` is intentionally matched via whole-token boundary checks (not raw substring) because
    /// `"SUNIU"` contains `"NIU"` as an internal substring (`SU` + `NIU`).
    public static let excludedNameKeywords: [String] = [
        "NINEBOT", "NB-", "NB_", "SEGWAY", "MISCOOTER", "M365",
        "OPENCAN", "SLCAN", "GVRET", "ZEEHO", "YADEA",
        "YUANQU", "YUNQU", "FARDRIVER", "FARD", "CONTROLDM", "FD-", "FD_",
        "LINGBO", "LBMC", "X260", "凌博",
        "APT", "ANPEI", "安沛", "NEOPOLO",
        "AUSI", "奥思", "玉铖", "AIMA",
        "HW_", "HW-", "HOBBYWING", "好盈", "SPD-", "SPD_",
        "YANXIN", "雁鑫", "VITMC", "BLE_VIT", "VIT-", "VIT_",
        "BST-", "BST_", "蓝石", "BLUESTONE",
        "ANT@", "ANT-", "ANT_", "ANTBMS", "ANTBLE", "蚂蚁",
        "JK-", "JK_", "JIKONG", "极空",
        "JBD", "XIAOXIANG", "JIABAIDA", "嘉佰达", "小象",
        "LLT-", "LLT_", "LLTBMS", "LLTPOWER", "OVERKILL",
        "TITAN-", "TITAN_", "TITANBMS", "SBL-", "SBL_",
        "DALY", "DL-", "DL_", "DLBMS", "达锂",
        "TP_", "TP-", "TIANPWR", "TIANPOWER", "天邦达",
        "YY-", "YY_", "YYBMS", "YANYANG", "彦阳",
        "LANBAO", "BLUEBABE", "蓝宝", "LUXING", "陆行", "XIAOHA", "小哈",
        "HBB", "LEDDMX", "APPLE", "AIRPOD", "HUAWEI", "WATCH"
    ]

    /// Whole-token exclusions for short vendor prefixes that could otherwise collide with arbitrary substrings.
    public static let excludedWholeTokens: Set<String> = [
        "NIU", "LB", "FD", "YQ", "ANT", "SPD", "BST", "VIT"
    ]

    public static let knownServiceUUIDSet: Set<String> = Set(
        SuniuProtocol.knownServiceUUIDs.map { $0.uppercased() }
    )

    private static let excludedNotifyInfrastructureUUIDs: Set<String> = [
        "00002A05-0000-1000-8000-00805F9B34FB",
        "00002B29-0000-1000-8000-00805F9B34FB"
    ]

    private struct SessionState: Sendable {
        var lastConnectTxUptime: TimeInterval?
        var lastRunTxUptime: TimeInterval?
        var lastBaseTxUptime: TimeInterval?
        var baseNextIsFuncGear: Bool = true

        var cachedGear: Int?
        var cachedFaultFlags: UInt16 = 0
        var cachedBrakeActive: Bool = false
        var latestRealtime: SuniuRunRealtimeReading?
        var latestSpeedKmh: Double?
        var validFrames: Int = 0

        mutating func reset() {
            self = SessionState()
        }

        mutating func resetForWriteModeFlip(uptime: TimeInterval?) {
            self = SessionState()
            lastConnectTxUptime = uptime
            lastRunTxUptime = uptime
            lastBaseTxUptime = uptime
            baseNextIsFuncGear = true
        }
    }

    public let pluginID: String = SuniuControllerDriver.pluginID
    public let displayName: String = "速牛控制器"
    public let commandGuard: any CommandGuardPolicy = SuniuCommandGuardPolicy()
    public let defaultPollIntervalMs: Int = 50
    public let extraHandshakeGraceSeconds: TimeInterval = 2.5
    public let supportsWriteModeAutoFlip: Bool = true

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

    private let lock = NSLock()
    private var config: SuniuVehicleConfig
    private var circumferenceMeters: Double
    private var gearRatio: Double
    private var speedCalibrationFactor: Double
    private var accumulator = SuniuFrameAccumulator()
    private var session = SessionState()

    public init(
        config: SuniuVehicleConfig = SuniuVehicleConfig(),
        circumferenceMeters: Double = CalibrationSpec.defaultCircumferenceMeters,
        gearRatio: Double = CalibrationSpec.defaultGearRatio,
        speedCalibrationFactor: Double = CalibrationSpec.defaultSpeedCalibrationFactor
    ) {
        self.config = config
        self.circumferenceMeters = Self.clampCircumference(circumferenceMeters)
        self.gearRatio = Self.clampGearRatio(gearRatio)
        self.speedCalibrationFactor = Self.clampSpeedCalibrationFactor(speedCalibrationFactor)
    }

    public var currentConfig: SuniuVehicleConfig {
        lock.withLock { config }
    }

    public var autoConnectEnabled: Bool {
        lock.withLock { config.autoConnect }
    }

    public var lastRealtimeReading: SuniuRunRealtimeReading? {
        lock.withLock { session.latestRealtime }
    }

    public var lastGear: Int? {
        lock.withLock { session.cachedGear }
    }

    public var lastFaultFlags: UInt16 {
        lock.withLock { session.cachedFaultFlags }
    }

    public var lastBrakeActive: Bool {
        lock.withLock { session.cachedBrakeActive }
    }

    public var frameStats: (validFrames: Int, checksumErrors: Int) {
        lock.withLock { (session.validFrames, accumulator.checksumErrors) }
    }

    public var linkProfile: BLELinkProfile {
        let isAlwaysPowered = lock.withLock { config.isAlwaysPowered }
        return BLELinkProfile(
            slotID: .controller,
            pluginID: pluginID,
            serviceUUIDs: [SuniuProtocol.primaryServiceUUIDString],
            excludedServiceUUIDs: [
                SuniuProtocol.excludedNordicNUSServiceUUID,
                SuniuProtocol.excludedNinebotNUSServiceUUID
            ],
            excludedNameKeywords: Self.excludedNameKeywords,
            notifyCharacteristicUUIDs: [SuniuProtocol.ff01CharacteristicUUIDString],
            writeCharacteristicUUIDs: [
                SuniuProtocol.ff02CharacteristicUUIDString,
                SuniuProtocol.ff01CharacteristicUUIDString
            ],
            readCharacteristicUUIDs: [],
            preSubscribeAuthWrite: nil,
            isAlwaysPowered: isAlwaysPowered,
            gattSettleDelaySeconds: 0.1,
            requiresUnfilteredForegroundScan: true,
            silentWriteFlipTimeoutSeconds: 2.5,
            additionalChannels: [
                BLEGATTChannel(
                    serviceUUID: SuniuProtocol.ffe0ServiceUUIDString,
                    writeCharacteristicUUID: SuniuProtocol.ffe2CharacteristicUUIDString,
                    notifyCharacteristicUUID: SuniuProtocol.ffe1CharacteristicUUIDString
                ),
                BLEGATTChannel(
                    serviceUUID: SuniuProtocol.ffe0ServiceUUIDString,
                    writeCharacteristicUUID: SuniuProtocol.ffe1CharacteristicUUIDString,
                    notifyCharacteristicUUID: SuniuProtocol.ffe1CharacteristicUUIDString
                ),
                BLEGATTChannel(
                    serviceUUID: SuniuProtocol.fff0ServiceUUIDString,
                    writeCharacteristicUUID: SuniuProtocol.fff2CharacteristicUUIDString,
                    notifyCharacteristicUUID: SuniuProtocol.fff1CharacteristicUUIDString
                ),
                BLEGATTChannel(
                    serviceUUID: SuniuProtocol.fe40ServiceUUIDString,
                    writeCharacteristicUUID: SuniuProtocol.fe40WriteCharacteristicUUIDString,
                    notifyCharacteristicUUID: SuniuProtocol.fe40NotifyCharacteristicUUIDString
                )
            ],
            allowGenericEndpointFallback: true,
            usesRandomAddressPerBoot: true
        )
    }

    // MARK: - Brand Matching & Anti-Collision

    public static func looksLikeSuniuBrand(deviceName: String) -> Bool {
        let trimmed = deviceName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let upper = trimmed.uppercased()
        if isExcludedDeviceName(upper) {
            return false
        }
        return knownNameKeywords.contains { upper.contains($0) }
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
            if Self.isExcludedDeviceName(upper) {
                return 0
            }
        }

        if let boundPeripheralID, boundPeripheralID == peripheral.id {
            return 100
        }

        let customKeywords = lock.withLock { config.whitelistedNameKeywords }
        let matchesBrand = candidateNames.contains { Self.looksLikeSuniuBrand(deviceName: $0) }
        let matchesCustom = !customKeywords.isEmpty && candidateNames.contains { upper in
            customKeywords.contains { !$0.isEmpty && upper.contains($0) }
        }
        guard matchesBrand || matchesCustom else {
            // Strictly reject generic unnamed FF00/FFE0/FFF0/FE400001 peripherals (avoids JBD BMS collision).
            return 0
        }

        let hasKnownService = normalizedServices.contains { Self.knownServiceUUIDSet.contains($0) }
        return hasKnownService ? 90 : 80
    }

    // MARK: - MotorControllerDriver Lifecycle

    public func configure(profile: VehicleProfile) {
        let decoded = SuniuVehicleConfig.decode(from: profile, pluginID: pluginID)
        let nextCirc = Self.clampCircumference(profile.calibration.circumferenceMeters)
        let nextGearRatio = Self.clampGearRatio(profile.calibration.gearRatio)
        let nextSpeedFactor = Self.clampSpeedCalibrationFactor(profile.calibration.speedCalibrationFactor)
        lock.withLock {
            self.config = decoded
            self.circumferenceMeters = nextCirc
            self.gearRatio = nextGearRatio
            self.speedCalibrationFactor = nextSpeedFactor
            if let latest = self.session.latestRealtime {
                self.session.latestSpeedKmh = SuniuProtocol.computeSpeedKmh(
                    rawRpm: latest.rawRpm,
                    circumferenceMeters: nextCirc,
                    gearRatio: nextGearRatio,
                    speedCalibrationFactor: nextSpeedFactor
                )
            }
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
        if oldProfile.controllerPluginID != newProfile.controllerPluginID {
            return true
        }
        let oldConfig = SuniuVehicleConfig.decode(from: oldProfile, pluginID: pluginID)
        let newConfig = SuniuVehicleConfig.decode(from: newProfile, pluginID: pluginID)
        return oldConfig.isAlwaysPowered != newConfig.isAlwaysPowered
    }

    public func initialHandshakeCommands() -> [Data] {
        [
            SuniuProtocol.cmdConnect,
            SuniuProtocol.cmdRunRealtime,
            SuniuProtocol.cmdFaults
        ]
    }

    public func initialHandshakeFrames() -> [ControllerOutboundFrame] {
        [
            ControllerOutboundFrame(data: SuniuProtocol.cmdConnect, delayAfterMs: SuniuProtocol.handshakeInterFrameDelayMs),
            ControllerOutboundFrame(data: SuniuProtocol.cmdRunRealtime, delayAfterMs: SuniuProtocol.handshakeInterFrameDelayMs),
            ControllerOutboundFrame(data: SuniuProtocol.cmdFaults, delayAfterMs: 0)
        ]
    }

    public func onWriteModeFlipped(uptime: TimeInterval) -> [ControllerOutboundFrame] {
        lock.withLock {
            accumulator.reset(resetCounters: true)
            session.resetForWriteModeFlip(uptime: uptime.isFinite ? uptime : nil)
        }
        return initialHandshakeFrames()
    }

    public func pollCommand(
        speedKmh: Double?,
        powerWatts: Double?,
        nowUptime: TimeInterval
    ) -> (command: Data, suggestedIntervalMs: Int)? {
        _ = speedKmh
        _ = powerWatts
        _ = nowUptime
        return (SuniuProtocol.cmdRunRealtime, defaultPollIntervalMs)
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
        _ = lastWriteUptime
        guard nowUptime.isFinite else { return .none }

        return lock.withLock { () -> ControllerTickPlan in
            let seed: TimeInterval = (connectedAtUptime.isFinite && connectedAtUptime >= 0 && connectedAtUptime <= nowUptime)
                ? connectedAtUptime
                : nowUptime
            if session.lastConnectTxUptime == nil { session.lastConnectTxUptime = seed }
            if session.lastRunTxUptime == nil { session.lastRunTxUptime = seed }
            if session.lastBaseTxUptime == nil { session.lastBaseTxUptime = seed }

            var pending: [Data] = []
            let tolerance = SuniuProtocol.scheduleToleranceSeconds

            if let lastConn = session.lastConnectTxUptime,
               (nowUptime - lastConn) >= (SuniuProtocol.connectIntervalSeconds - tolerance) {
                session.lastConnectTxUptime = nowUptime
                pending.append(SuniuProtocol.cmdConnect)
            }

            let effectiveSpeed = speedKmh.flatMap { $0.isFinite ? $0 : nil } ?? session.latestSpeedKmh
            let isIdleLowSpeed = (lastRealtimeUptime != nil)
                && ((effectiveSpeed ?? 0.0) < SuniuProtocol.idleSpeedThresholdKmh)
            let runInterval = isIdleLowSpeed
                ? SuniuProtocol.runIdleIntervalSeconds
                : SuniuProtocol.runActiveIntervalSeconds
            if let lastRun = session.lastRunTxUptime,
               (nowUptime - lastRun) >= (runInterval - tolerance) {
                session.lastRunTxUptime = nowUptime
                pending.append(SuniuProtocol.cmdRunRealtime)
            }

            if let lastBase = session.lastBaseTxUptime,
               (nowUptime - lastBase) >= (SuniuProtocol.baseAlternateIntervalSeconds - tolerance) {
                session.lastBaseTxUptime = nowUptime
                let basePacket = session.baseNextIsFuncGear
                    ? SuniuProtocol.cmdFuncGear
                    : SuniuProtocol.cmdFaults
                session.baseNextIsFuncGear.toggle()
                pending.append(basePacket)
            }

            guard !pending.isEmpty else {
                return ControllerTickPlan(frames: [], nextPollIntervalMs: defaultPollIntervalMs)
            }

            let frames = pending.enumerated().map { idx, packet in
                ControllerOutboundFrame(
                    data: packet,
                    delayAfterMs: idx < pending.count - 1 ? SuniuProtocol.batchInterFrameDelayMs : 0
                )
            }
            return ControllerTickPlan(frames: frames, nextPollIntervalMs: defaultPollIntervalMs)
        }
    }

    public func ingestNotification(
        data: Data,
        characteristicUUID: String,
        timestamp: Date,
        uptime: TimeInterval
    ) -> [TelemetryObservation] {
        let normalizedChar = Self.normalizeServiceUUID(characteristicUUID)
        if !normalizedChar.isEmpty {
            if normalizedChar.hasPrefix("6E40000") || Self.excludedNotifyInfrastructureUUIDs.contains(normalizedChar) {
                return []
            }
        }

        let incomingBytes = [UInt8](data)
        guard !incomingBytes.isEmpty else { return [] }

        let origin = TelemetryOrigin(domain: .controller, pluginID: pluginID, displayLabel: displayName)

        return lock.withLock { () -> [TelemetryObservation] in
            let (frames, _) = accumulator.feed(incomingBytes)
            guard !frames.isEmpty else { return [] }

            var observations: [TelemetryObservation] = []

            for rawFrame in frames {
                guard let decoded = SuniuProtocol.decodeFrame(rawFrame) else { continue }
                switch decoded {
                case .connectAck:
                    session.validFrames += 1

                case .faults(let faultReading):
                    session.validFrames += 1
                    session.cachedFaultFlags = faultReading.faultFlags
                    session.cachedBrakeActive = faultReading.brakeActive

                case .funcGear(let gearReading):
                    session.validFrames += 1
                    session.cachedGear = gearReading.gear

                case .runRealtime(let realtime):
                    session.validFrames += 1
                    session.latestRealtime = realtime
                    let obs = makeRealtimeObservationLocked(
                        realtime: realtime,
                        origin: origin,
                        timestamp: timestamp,
                        uptime: uptime
                    )
                    observations.append(obs)

                case .unknown:
                    break
                }
            }

            return observations
        }
    }

    public func recomputeDerivedObservationIfPossible(
        timestamp: Date,
        uptime: TimeInterval
    ) -> TelemetryObservation? {
        let origin = TelemetryOrigin(domain: .controller, pluginID: pluginID, displayLabel: displayName)
        return lock.withLock { () -> TelemetryObservation? in
            guard let latest = session.latestRealtime else { return nil }
            return makeRealtimeObservationLocked(
                realtime: latest,
                origin: origin,
                timestamp: timestamp,
                uptime: uptime
            )
        }
    }

    public func resetSession() {
        lock.withLock {
            accumulator.reset(resetCounters: true)
            session.reset()
        }
    }

    // MARK: - Private Locked Helpers

    private func makeRealtimeObservationLocked(
        realtime: SuniuRunRealtimeReading,
        origin: TelemetryOrigin,
        timestamp: Date,
        uptime: TimeInterval
    ) -> TelemetryObservation {
        let speedKmh = SuniuProtocol.computeSpeedKmh(
            rawRpm: realtime.rawRpm,
            circumferenceMeters: circumferenceMeters,
            gearRatio: gearRatio,
            speedCalibrationFactor: speedCalibrationFactor
        )
        session.latestSpeedKmh = speedKmh

        let powerWatts = realtime.powerWatts
        let powerEvidence: PowerEvidence
        if config.isAlwaysPowered {
            let rpmActive = realtime.motorRPM > 0
            let powerActive = powerWatts.map { $0.isFinite && abs($0) >= 30.0 } ?? false
            let speedActive = speedKmh.map { $0.isFinite && $0 >= 2.0 } ?? false
            let isMovingOrPowered = rpmActive || powerActive || speedActive
            powerEvidence = PowerEvidence(
                origin: origin,
                state: isMovingOrPowered ? .on : .off,
                tier: .motionDerived,
                observedUptime: uptime,
                reason: isMovingOrPowered ? "always_powered_motion" : "always_powered_idle"
            )
        } else {
            powerEvidence = PowerEvidence(
                origin: origin,
                state: .on,
                tier: .ignitionSwitched,
                observedUptime: uptime,
                reason: "suniu_realtime_frame"
            )
        }

        let faultSummary = SuniuProtocol.formatFaultSummary(session.cachedFaultFlags)
        let summary = ControllerTelemetrySummary(
            protocolLabel: SuniuProtocol.protocolLabel,
            controllerModel: nil,
            firmwareVersion: nil,
            brakeActive: session.cachedBrakeActive,
            throttleDisplayText: nil,
            faultSummary: faultSummary,
            rawFrameHex: realtime.rawHex,
            validFrames: session.validFrames,
            checksumErrors: accumulator.checksumErrors,
            autoSyncedSummary: nil,
            hasFault: session.cachedFaultFlags != 0
        )

        var diagnostics: [String: String] = [
            "suniu.protocol": SuniuProtocol.protocolLabel,
            "suniu.rawRpm": "\(realtime.rawRpm)",
            "suniu.brake": session.cachedBrakeActive ? "1" : "0",
            "suniu.faultFlags": String(format: "0x%04X", session.cachedFaultFlags),
            "suniu.rawFrameHex": realtime.rawHex
        ]
        if let gear = session.cachedGear {
            diagnostics["suniu.gear"] = "\(gear)"
        }

        return TelemetryObservation(
            origin: origin,
            observedUptime: uptime,
            timestamp: timestamp,
            speedKmh: speedKmh,
            motorRPM: realtime.motorRPM,
            busVoltageVolts: realtime.busVoltageVolts,
            lineCurrentAmps: realtime.busCurrentAmps,
            phaseCurrentAmps: realtime.phaseCurrentAmps,
            powerWatts: powerWatts,
            controllerTempC: realtime.mosTempC,
            motorTempC: realtime.motorTempC,
            controllerFaultFlags: UInt32(session.cachedFaultFlags),
            controllerGear: session.cachedGear,
            batteryVoltageVolts: realtime.busVoltageVolts,
            powerEvidence: powerEvidence,
            diagnostics: diagnostics,
            controllerSummary: summary
        )
    }

    // MARK: - Private Utilities

    private static func isExcludedDeviceName(_ upper: String) -> Bool {
        if excludedNameKeywords.contains(where: { upper.contains($0) }) {
            return true
        }
        let tokens = alphanumericTokens(upper)
        for token in tokens where excludedWholeTokens.contains(token) {
            return true
        }
        return false
    }

    private static func alphanumericTokens(_ upper: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        for scalar in upper.unicodeScalars {
            let isAsciiAlnum = (scalar.value >= 48 && scalar.value <= 57)
                || (scalar.value >= 65 && scalar.value <= 90)
            if isAsciiAlnum {
                current.unicodeScalars.append(scalar)
            } else if !current.isEmpty {
                tokens.append(current)
                current.removeAll(keepingCapacity: true)
            }
        }
        if !current.isEmpty {
            tokens.append(current)
        }
        return tokens
    }

    private static func clampCircumference(_ value: Double) -> Double {
        guard value.isFinite, value >= 0.20, value <= 3.50 else {
            return CalibrationSpec.defaultCircumferenceMeters
        }
        return value
    }

    private static func clampGearRatio(_ value: Double) -> Double {
        guard value.isFinite else { return CalibrationSpec.defaultGearRatio }
        return max(0.2, min(20.0, value))
    }

    private static func clampSpeedCalibrationFactor(_ value: Double) -> Double {
        guard value.isFinite else { return CalibrationSpec.defaultSpeedCalibrationFactor }
        return max(
            CalibrationSpec.minSpeedCalibrationFactor,
            min(CalibrationSpec.maxSpeedCalibrationFactor, value)
        )
    }

    private static func normalizeServiceUUID(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if trimmed.count == 4 {
            return "0000\(trimmed)-0000-1000-8000-00805F9B34FB"
        }
        return trimmed
    }
}
