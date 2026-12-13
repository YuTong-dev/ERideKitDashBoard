// SPDX-License-Identifier: GPL-3.0-or-later
// Standalone AUSI (Yucheng Tech / 玉铖科技) Slot 3 MotorControllerDriver implementation.

import ERideDomain
import Foundation

/// Slot 3 (`MotorControllerDriver`) implementation for standalone AUSI (玉铖科技) FOC motor controllers.
/// Uses `0xAA | LEN | SEQ | TYPE(0x31/0x33) | payload | CRC16_MODBUS_LE` strictly read-only telemetry
/// and explicitly excludes APT-branded peripherals (such as `APT-AUSI`) so they remain owned by `PluginControllerAPT`.
public final class AUSIControllerDriver: MotorControllerDriver, @unchecked Sendable {
    public static let pluginID = "controller.ausi"

    public static let settingsDescriptor = PluginSettingsDescriptor(
        pluginID: pluginID,
        slotKind: .motorController,
        displayName: "AUSI / 玉铖控制器",
        summary: "玉铖科技独立只读实时遥测（0xAA + CRC16/MODBUS 多分片重组，自动区分 APT-AUSI）",
        supportsBLEScanning: true,
        supportsDedicatedSettingsSheet: false
    )

    public static let excludedNameKeywords: [String] = [
        "NINEBOT", "SEGWAY", "YUANQU", "FARDRIVER", "FARD", "CONTROLDM",
        "LINGBO", "LBMC", "SUNIU", "速牛", "HW_", "HOBBYWING", "好盈",
        "APT", "ANPEI", "安沛", "NEOPOLO", "BST-", "BST_", "蓝石",
        "ANT@", "ANT-", "ANT_", "ANTBMS", "ANTBLE", "JK-", "JK_", "JIKONG",
        "JBD", "DALY", "DL-", "DL_", "DLBMS",
        "HBB", "LEDDMX", "LEDLIKE", "AIMA", "YADEA", "AIRPOD", "AIRTAG", "APPLE"
    ]

    public static let knownServiceUUIDSet: Set<String> = Set(
        AUSIProtocol.candidateServiceUUIDs.map { $0.uppercased() }
    )

    public let pluginID: String = AUSIControllerDriver.pluginID
    public let displayName: String = "AUSI / 玉铖控制器"
    public let commandGuard: any CommandGuardPolicy = AUSICommandGuardPolicy()
    public let defaultPollIntervalMs: Int = 50
    public let extraHandshakeGraceSeconds: TimeInterval = 3.0
    public let supportsWriteModeAutoFlip: Bool = true

    private struct SessionState: Sendable {
        var accumulator = AUSIFrameAccumulator()
        var heartbeatSeq: UInt8 = 0
        var handshakeSentUptime: TimeInterval = 0
        var sessionEpochUptime: TimeInterval = 0
        var lastHeartbeatUptime: TimeInterval = 0
        var handshakeRetried: Bool = false
        var handshakeAcknowledged: Bool = false
        var lastErrorResponse: AUSIErrorResponse?
        var lastDiagnosticMessage: String?
        var latestTelemetry: AUSITelemetry?

        mutating func reset() {
            accumulator.reset()
            heartbeatSeq = 0
            handshakeSentUptime = 0
            sessionEpochUptime = 0
            lastHeartbeatUptime = 0
            handshakeRetried = false
            handshakeAcknowledged = false
            lastErrorResponse = nil
            lastDiagnosticMessage = nil
            latestTelemetry = nil
        }
    }

    private let lock = NSLock()
    private var config: AUSIVehicleConfig
    private var circumferenceMeters: Double
    private var gearRatio: Double
    private var speedCalibrationFactor: Double
    private var session = SessionState()

    public init(
        config: AUSIVehicleConfig = AUSIVehicleConfig(),
        circumferenceMeters: Double = CalibrationSpec.defaultCircumferenceMeters,
        gearRatio: Double = CalibrationSpec.defaultGearRatio,
        speedCalibrationFactor: Double = CalibrationSpec.defaultSpeedCalibrationFactor
    ) {
        self.config = config
        self.circumferenceMeters = Self.clampCircumference(circumferenceMeters)
        self.gearRatio = Self.clampGearRatio(gearRatio)
        self.speedCalibrationFactor = Self.clampSpeedCalibrationFactor(speedCalibrationFactor)
    }

    public var currentConfig: AUSIVehicleConfig {
        lock.withLock { config }
    }

    public var lastTelemetry: AUSITelemetry? {
        lock.withLock { session.latestTelemetry }
    }

    public var frameStats: (validFrames: Int, checksumErrors: Int, droppedBytes: Int) {
        lock.withLock {
            (
                session.accumulator.validFrames,
                session.accumulator.checksumErrors,
                session.accumulator.droppedBytes
            )
        }
    }

    public var handshakeAcknowledged: Bool {
        lock.withLock { session.handshakeAcknowledged }
    }

    public var lastErrorResponse: AUSIErrorResponse? {
        lock.withLock { session.lastErrorResponse }
    }

    public var lastDiagnosticMessage: String? {
        lock.withLock { session.lastDiagnosticMessage }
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

    public var linkProfile: BLELinkProfile {
        let cfg = lock.withLock { config }
        return BLELinkProfile(
            slotID: .controller,
            pluginID: pluginID,
            serviceUUIDs: [AUSIProtocol.ffe0ServiceUUIDString],
            excludedServiceUUIDs: [
                AUSIProtocol.excludedNordicNUSServiceUUID,
                AUSIProtocol.excludedNinebotNUSServiceUUID
            ],
            excludedNameKeywords: Self.excludedNameKeywords,
            notifyCharacteristicUUIDs: [AUSIProtocol.ffe1CharacteristicUUIDString],
            writeCharacteristicUUIDs: [AUSIProtocol.ffe2CharacteristicUUIDString],
            readCharacteristicUUIDs: [],
            preSubscribeAuthWrite: nil,
            isAlwaysPowered: cfg.isAlwaysPowered,
            gattSettleDelaySeconds: 0.1,
            requiresUnfilteredForegroundScan: true,
            silentWriteFlipTimeoutSeconds: 2.5,
            additionalChannels: [
                BLEGATTChannel(serviceUUID: AUSIProtocol.ffe0ServiceUUIDString, writeCharacteristicUUID: AUSIProtocol.ffe2CharacteristicUUIDString, notifyCharacteristicUUID: AUSIProtocol.ffe1CharacteristicUUIDString),
                BLEGATTChannel(serviceUUID: AUSIProtocol.ffe0ServiceUUIDString, writeCharacteristicUUID: AUSIProtocol.ffe1CharacteristicUUIDString, notifyCharacteristicUUID: AUSIProtocol.ffe1CharacteristicUUIDString),
                BLEGATTChannel(serviceUUID: AUSIProtocol.ffe0ServiceUUIDString, writeCharacteristicUUID: AUSIProtocol.ffe1CharacteristicUUIDString, notifyCharacteristicUUID: AUSIProtocol.ffe2CharacteristicUUIDString),
                BLEGATTChannel(serviceUUID: AUSIProtocol.fff0ServiceUUIDString, writeCharacteristicUUID: AUSIProtocol.fff2CharacteristicUUIDString, notifyCharacteristicUUID: AUSIProtocol.fff1CharacteristicUUIDString),
                BLEGATTChannel(serviceUUID: AUSIProtocol.fe40ServiceUUIDString, writeCharacteristicUUID: AUSIProtocol.fe40WriteCharacteristicUUIDString, notifyCharacteristicUUID: AUSIProtocol.fe40NotifyCharacteristicUUIDString),
                BLEGATTChannel(serviceUUID: AUSIProtocol.ff00ServiceUUIDString, writeCharacteristicUUID: AUSIProtocol.ff02CharacteristicUUIDString, notifyCharacteristicUUID: AUSIProtocol.ff01CharacteristicUUIDString)
            ],
            allowGenericEndpointFallback: true,
            usesRandomAddressPerBoot: true
        )
    }

    // MARK: - Brand Disambiguation (Standalone AUSI vs APT-AUSI)

    /// Returns `true` when the BLE peripheral name identifies an APT / Anpei controller (including `APT-AUSI`).
    /// Implemented locally to avoid any cross-plugin dependency on `PluginControllerAPT`.
    public static func looksLikeAPTBrand(deviceName: String) -> Bool {
        let upper = deviceName.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard !upper.isEmpty else { return false }
        if upper.contains("ANPEI") || upper.contains("安沛") || upper.contains("NEOPOLO") {
            return true
        }
        let tokens = alphanumericTokens(upper)
        if let first = tokens.first, first == "AP" || first == "APL" || first == "AS" {
            return true
        }
        for tok in tokens {
            if tok == "APT" { return true }
            if tok.hasPrefix("APT")
                && !tok.hasPrefix("APTER")
                && !tok.hasPrefix("APTOR")
                && !tok.hasPrefix("APTX") {
                return true
            }
        }
        return false
    }

    /// Returns `true` when the BLE peripheral name identifies a standalone AUSI (玉铖科技) controller
    /// rather than an APT-branded unit (`APT-AUSI`) or unrelated `AI*` devices (`AirPods`, `AIMA`).
    public static func looksLikeAUSIBrand(deviceName: String) -> Bool {
        let trimmed = deviceName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        if looksLikeAPTBrand(deviceName: trimmed) {
            return false
        }
        let upper = trimmed.uppercased()
        if excludedNameKeywords.contains(where: { upper.contains($0) }) {
            return false
        }
        if upper.contains("AUSI") {
            return true
        }
        let tokens = alphanumericTokens(upper)
        if let first = tokens.first {
            if first == "AI" {
                return true
            }
            if first.hasPrefix("AI"), first.count >= 3 {
                let scalars = Array(first.unicodeScalars)
                let third = scalars[2].value
                if third >= 48 && third <= 57 {
                    return true
                }
            }
        }
        return false
    }

    public func matchConfidence(for peripheral: BLEDiscoveredPeripheral, boundPeripheralID: UUID?) -> Int {
        let normalizedServices = Set(peripheral.advertisedServiceUUIDs.map(Self.normalizeServiceUUID))
        if normalizedServices.contains(where: { $0.uppercased().hasPrefix("6E400001") }) {
            return 0
        }

        let candidateNames = [peripheral.name, peripheral.localName ?? ""]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        for rawName in candidateNames {
            let upper = rawName.uppercased()
            if Self.excludedNameKeywords.contains(where: { upper.contains($0) }) {
                return 0
            }
            if Self.looksLikeAPTBrand(deviceName: rawName) {
                return 0
            }
        }

        if let boundPeripheralID, boundPeripheralID == peripheral.id {
            return 100
        }

        let customKeywords = lock.withLock { config.whitelistedNameKeywords }
        let matchesBrand = candidateNames.contains { Self.looksLikeAUSIBrand(deviceName: $0) }
        let matchesCustom = !customKeywords.isEmpty && candidateNames.contains { rawName in
            let upper = rawName.uppercased()
            return customKeywords.contains { !$0.isEmpty && upper.contains($0) }
        }
        guard matchesBrand || matchesCustom else {
            return 0
        }

        let hasKnownService = normalizedServices.contains { Self.knownServiceUUIDSet.contains($0) }
        return hasKnownService ? 90 : 80
    }

    // MARK: - MotorControllerDriver Lifecycle

    public func configure(profile: VehicleProfile) {
        let decoded = AUSIVehicleConfig.decode(from: profile, pluginID: pluginID)
        let clampedCirc = Self.clampCircumference(profile.calibration.circumferenceMeters)
        let clampedGear = Self.clampGearRatio(profile.calibration.gearRatio)
        let clampedFactor = Self.clampSpeedCalibrationFactor(profile.calibration.speedCalibrationFactor)

        lock.withLock {
            self.config = decoded
            self.circumferenceMeters = clampedCirc
            self.gearRatio = clampedGear
            self.speedCalibrationFactor = clampedFactor
            if var latest = self.session.latestTelemetry {
                latest.speedKmh = AUSIProtocol.computeSpeedKmh(
                    rawRpm: latest.rawRpm,
                    circumferenceMeters: clampedCirc,
                    gearRatio: clampedGear,
                    speedCalibrationFactor: clampedFactor
                )
                self.session.latestTelemetry = latest
            }
        }
    }

    public func initialHandshakeCommands() -> [Data] {
        [AUSIProtocol.handshakePacket]
    }

    public func initialHandshakeFrames() -> [ControllerOutboundFrame] {
        [ControllerOutboundFrame(data: AUSIProtocol.handshakePacket, delayAfterMs: AUSIProtocol.handshakeQuietWindowMs)]
    }

    public func onWriteModeFlipped(uptime: TimeInterval) -> [ControllerOutboundFrame] {
        lock.withLock {
            session.reset()
            if uptime.isFinite && uptime > 0 {
                session.handshakeSentUptime = uptime
                session.sessionEpochUptime = uptime
            }
        }
        return initialHandshakeFrames()
    }

    public func pollCommand(
        speedKmh: Double?,
        powerWatts: Double?,
        nowUptime: TimeInterval
    ) -> (command: Data, suggestedIntervalMs: Int)? {
        let plan = nextPollPlan(
            speedKmh: speedKmh,
            powerWatts: powerWatts,
            nowUptime: nowUptime,
            connectedAtUptime: 0,
            lastRealtimeUptime: nil,
            lastWriteUptime: nil
        )
        guard let first = plan.frames.first else { return nil }
        return (command: first.data, suggestedIntervalMs: plan.nextPollIntervalMs ?? defaultPollIntervalMs)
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
        _ = lastWriteUptime
        guard nowUptime.isFinite else { return .none }

        return lock.withLock { () -> ControllerTickPlan in
            if session.handshakeSentUptime <= 0 {
                let initialRef = (connectedAtUptime.isFinite && connectedAtUptime > 0)
                    ? connectedAtUptime
                    : nowUptime
                session.handshakeSentUptime = initialRef
                if session.sessionEpochUptime <= 0 && connectedAtUptime.isFinite && connectedAtUptime > 0 {
                    session.sessionEpochUptime = connectedAtUptime
                }
            }

            // Respect 200 ms quiet window after handshake before sending 120 ms heartbeats.
            if (nowUptime - session.handshakeSentUptime) < (AUSIProtocol.handshakeQuietWindowSeconds - 0.005) {
                return .none
            }

            // One-shot handshake retry at 2.0 s if no realtime telemetry has arrived yet.
            let validConnectedAt = (connectedAtUptime.isFinite && connectedAtUptime > 0) ? connectedAtUptime : 0
            let retryAnchor = max(session.sessionEpochUptime, validConnectedAt)
            if lastRealtimeUptime == nil,
               !session.handshakeRetried,
               retryAnchor > 0,
               (nowUptime - retryAnchor) >= AUSIProtocol.handshakeRetryDelaySeconds {
                session.handshakeRetried = true
                session.handshakeSentUptime = nowUptime
                session.heartbeatSeq = 0
                session.lastHeartbeatUptime = 0
                return ControllerTickPlan(
                    frames: [
                        ControllerOutboundFrame(
                            data: AUSIProtocol.handshakePacket,
                            delayAfterMs: AUSIProtocol.handshakeQuietWindowMs
                        )
                    ],
                    diagnosticMessage: "AUSI 暂未收到实时帧，重发只读握手指令…"
                )
            }

            if session.lastHeartbeatUptime > 0,
               (nowUptime - session.lastHeartbeatUptime) < (AUSIProtocol.heartbeatIntervalSeconds - 0.005) {
                return .none
            }

            let prev = session.heartbeatSeq
            let next = prev &+ 1
            session.heartbeatSeq = next
            session.lastHeartbeatUptime = nowUptime
            let pkt = AUSIProtocol.makeHeartbeatPacket(seq: next, ack: prev)
            return ControllerTickPlan(
                frames: [ControllerOutboundFrame(data: pkt, delayAfterMs: 0)]
            )
        }
    }

    public func ingestNotification(
        data: Data,
        characteristicUUID: String,
        timestamp: Date,
        uptime: TimeInterval
    ) -> [TelemetryObservation] {
        let normalizedChar = Self.normalizeServiceUUID(characteristicUUID)
        if !normalizedChar.isEmpty && AUSIProtocol.infrastructureCharacteristicUUIDs.contains(normalizedChar) {
            return []
        }

        let origin = TelemetryOrigin(domain: .controller, pluginID: pluginID, displayLabel: displayName)

        return lock.withLock { () -> [TelemetryObservation] in
            let feedResult = session.accumulator.feed(data)
            guard !feedResult.packets.isEmpty else {
                return []
            }

            let snapshotCfg = config
            let snapshotCirc = circumferenceMeters
            let snapshotGear = gearRatio
            let snapshotFactor = speedCalibrationFactor
            let validCount = session.accumulator.validFrames
            let checksumErrCount = session.accumulator.checksumErrors

            var observations: [TelemetryObservation] = []

            for (idx, packetBytes) in feedResult.packets.enumerated() {
                let rawHex = idx < feedResult.rawWireHexes.count
                    ? feedResult.rawWireHexes[idx]
                    : AUSIProtocol.hexString(of: packetBytes)
                guard let packet = AUSIProtocol.decodePacket(packetBytes) else {
                    continue
                }

                switch packet {
                case .error(let errResp):
                    session.lastErrorResponse = errResp
                    session.lastDiagnosticMessage = errResp.message
                    if session.latestTelemetry == nil {
                        let summary = ControllerTelemetrySummary(
                            protocolLabel: AUSIProtocol.protocolLabel,
                            faultSummary: errResp.message,
                            rawFrameHex: rawHex,
                            validFrames: validCount,
                            checksumErrors: checksumErrCount,
                            hasFault: true
                        )
                        observations.append(TelemetryObservation(
                            origin: origin,
                            observedUptime: uptime,
                            timestamp: timestamp,
                            diagnostics: [
                                "ausi.event": "error",
                                "ausi.errorCmd": String(format: "0x%02X", errResp.command),
                                "ausi.errorCode": "\(errResp.code)",
                                "ausi.diagnostic": errResp.message,
                                "ausi.rawFrameHex": rawHex
                            ],
                            controllerSummary: summary
                        ))
                    }

                case .handshakeAck(let ackCmd):
                    let firstAck = !session.handshakeAcknowledged
                    session.handshakeAcknowledged = true
                    let ackMsg = "AUSI 控制器握手已确认，开始同步实时遥测"
                    if firstAck {
                        session.lastDiagnosticMessage = ackMsg
                    }
                    if session.latestTelemetry == nil {
                        let summary = ControllerTelemetrySummary(
                            protocolLabel: AUSIProtocol.protocolLabel,
                            rawFrameHex: rawHex,
                            validFrames: validCount,
                            checksumErrors: checksumErrCount,
                            hasFault: false
                        )
                        observations.append(TelemetryObservation(
                            origin: origin,
                            observedUptime: uptime,
                            timestamp: timestamp,
                            diagnostics: [
                                "ausi.event": "handshake_ack",
                                "ausi.ackCmd": String(format: "0x%02X", ackCmd),
                                "ausi.diagnostic": ackMsg,
                                "ausi.rawFrameHex": rawHex
                            ],
                            controllerSummary: summary
                        ))
                    }

                case .realtime(let sample):
                    let speedKmh = AUSIProtocol.computeSpeedKmh(
                        rawRpm: sample.rawRpm,
                        circumferenceMeters: snapshotCirc,
                        gearRatio: snapshotGear,
                        speedCalibrationFactor: snapshotFactor
                    )
                    let telemetry = AUSITelemetry(
                        rawRpm: sample.rawRpm,
                        motorRPM: abs(sample.rawRpm),
                        speedKmh: speedKmh,
                        busVoltageVolts: sample.voltageVolts,
                        lineCurrentAmps: sample.busCurrentAmps,
                        phaseCurrentAmps: sample.phaseCurrentAmps,
                        controllerTempC: sample.mosfetTempC,
                        motorTempC: sample.motorTempC,
                        gear: sample.gear,
                        brakeActive: sample.brakeActive,
                        faultState: sample.faultState,
                        faultSummary: sample.faultSummary,
                        runState: sample.runState,
                        updatedAt: timestamp.timeIntervalSince1970,
                        uptime: uptime,
                        rawFrameHex: rawHex
                    )
                    if session.latestTelemetry == nil {
                        session.lastDiagnosticMessage = "AUSI 协议已锁定：\(AUSIProtocol.protocolLabel)"
                    }
                    session.latestTelemetry = telemetry
                    observations.append(makeRealtimeObservationLocked(
                        telemetry: telemetry,
                        origin: origin,
                        config: snapshotCfg,
                        validFrames: validCount,
                        checksumErrors: checksumErrCount,
                        timestamp: timestamp,
                        uptime: uptime
                    ))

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
            guard var latest = session.latestTelemetry else {
                return nil
            }
            latest.speedKmh = AUSIProtocol.computeSpeedKmh(
                rawRpm: latest.rawRpm,
                circumferenceMeters: circumferenceMeters,
                gearRatio: gearRatio,
                speedCalibrationFactor: speedCalibrationFactor
            )
            latest.updatedAt = timestamp.timeIntervalSince1970
            latest.uptime = uptime
            session.latestTelemetry = latest

            return makeRealtimeObservationLocked(
                telemetry: latest,
                origin: origin,
                config: config,
                validFrames: session.accumulator.validFrames,
                checksumErrors: session.accumulator.checksumErrors,
                timestamp: timestamp,
                uptime: uptime
            )
        }
    }

    public func resetSession() {
        lock.withLock {
            session.reset()
        }
    }

    // MARK: - Private Observation Builder & Helpers

    private func makeRealtimeObservationLocked(
        telemetry: AUSITelemetry,
        origin: TelemetryOrigin,
        config: AUSIVehicleConfig,
        validFrames: Int,
        checksumErrors: Int,
        timestamp: Date,
        uptime: TimeInterval
    ) -> TelemetryObservation {
        let powerWatts = telemetry.powerWatts
        let powerEvidence: PowerEvidence
        if config.isAlwaysPowered {
            let rpmActive = telemetry.motorRPM > 0
            let powerActive = powerWatts.map { $0.isFinite && abs($0) >= 30.0 } ?? false
            let speedActive = telemetry.speedKmh.map { $0.isFinite && $0 >= 2.0 } ?? false
            let isMovingOrPowered = rpmActive || powerActive || speedActive
            powerEvidence = PowerEvidence(
                origin: origin,
                state: isMovingOrPowered ? .on : .off,
                tier: .motionDerived,
                observedUptime: uptime,
                reason: isMovingOrPowered ? "常电 AUSI 控制器检测到转速或功率输出" : "常电 AUSI 控制器静止且无负载"
            )
        } else {
            powerEvidence = PowerEvidence(
                origin: origin,
                state: .on,
                tier: .ignitionSwitched,
                observedUptime: uptime,
                reason: "AUSI 控制器实时遥测帧活跃"
            )
        }

        var diag: [String: String] = [
            "ausi.protocol": "ausi",
            "ausi.brake": telemetry.brakeActive ? "1" : "0",
            "ausi.rawRpm": "\(telemetry.rawRpm)",
            "ausi.runState": String(format: "0x%08X", telemetry.runState),
            "ausi.faultState": String(format: "0x%08X", telemetry.faultState),
            "ausi.rawFrameHex": telemetry.rawFrameHex
        ]
        if let err = session.lastErrorResponse {
            diag["ausi.lastError"] = err.message
        }

        let summary = ControllerTelemetrySummary(
            protocolLabel: AUSIProtocol.protocolLabel,
            brakeActive: telemetry.brakeActive,
            faultSummary: telemetry.faultSummary,
            rawFrameHex: telemetry.rawFrameHex,
            validFrames: validFrames,
            checksumErrors: checksumErrors,
            hasFault: telemetry.faultState != 0
        )

        return TelemetryObservation(
            origin: origin,
            observedUptime: uptime,
            timestamp: timestamp,
            speedKmh: telemetry.speedKmh,
            motorRPM: telemetry.motorRPM,
            busVoltageVolts: telemetry.busVoltageVolts,
            lineCurrentAmps: telemetry.lineCurrentAmps,
            phaseCurrentAmps: telemetry.phaseCurrentAmps,
            powerWatts: powerWatts,
            controllerTempC: telemetry.controllerTempC,
            motorTempC: telemetry.motorTempC,
            controllerFaultFlags: telemetry.faultState,
            controllerGear: telemetry.gear,
            batteryVoltageVolts: telemetry.busVoltageVolts,
            powerEvidence: powerEvidence,
            diagnostics: diag,
            controllerSummary: summary
        )
    }

    private static func alphanumericTokens(_ upper: String) -> [String] {
        var tokens: [String] = []
        var cur = ""
        for scalar in upper.unicodeScalars {
            let isAlnum = (scalar.value >= 48 && scalar.value <= 57) || (scalar.value >= 65 && scalar.value <= 90)
            if isAlnum {
                cur.unicodeScalars.append(scalar)
            } else if !cur.isEmpty {
                tokens.append(cur)
                cur.removeAll(keepingCapacity: true)
            }
        }
        if !cur.isEmpty {
            tokens.append(cur)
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
