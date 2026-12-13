// SPDX-License-Identifier: GPL-3.0-or-later
// Clean-room BlueStone (BST) Slot 3 MotorControllerDriver implementation.

import ERideDomain
import Foundation

/// Slot 3 (`MotorControllerDriver`) implementation for BlueStone / 蓝石 FOC motor controllers.
///
/// Key protocol and safety properties:
/// - Dedicated 128-bit GATT service (`00002760-08C2-11E1-9073-0E8AC72E1001`) with strict endpoint matching:
///   `allowGenericEndpointFallback == false` so the radio plane never falls back to Bluetooth config characteristics.
/// - Strictly read-only: only the two captured frames (`handshakePacket`, `readRealtimePacket`) pass `BSTCommandGuardPolicy`.
/// - Direct controller-reported speed (`usesWheelGeometryForSpeed == false`) with non-compounding calibration factor.
/// - Handshake ACK (`70/02`, `A5 19 00`) counts as a diagnostic valid frame without emitting live speed/voltage
///   or resetting the realtime watchdog.
public final class BSTControllerDriver: MotorControllerDriver, @unchecked Sendable {
    public static let pluginID = "controller.bst"

    public static let settingsDescriptor = PluginSettingsDescriptor(
        pluginID: pluginID,
        slotKind: .motorController,
        displayName: "蓝石控制器",
        summary: "独立私有服务只读实时遥测（直报车速 · SUM8/CRC32 双重校验）",
        supportsBLEScanning: true,
        supportsDedicatedSettingsSheet: true
    )

    public static let excludedNameKeywords: [String] = [
        "NINEBOT", "SEGWAY",
        "ANT-", "ANT_", "ANT@", "ANTBMS", "ANTBLE",
        "JK-", "JK_", "JIKONG", "JBD", "DALY", "DL-", "DL_", "DLBMS",
        "FARD", "FARDRIVER", "YUANQU", "YUNQU", "CONTROLDM",
        "LINGBO", "LBMC", "凌博",
        "APT", "ANPEI", "安沛", "NEOPOLO",
        "AUSI", "玉铖",
        "SUNIU", "速牛",
        "SPD", "HW_", "HOBBYWING", "好盈",
        "YANXIN", "雁鑫", "VITMC", "BLE_VIT",
        "ZEEHO", "NIU", "YADEA",
        "XIAOHA", "LANBAO", "蓝宝", "BLUEBABE", "LUXING", "TIANPWR", "TIANPOWER", "YANYANG", "YYBMS",
        "APPLE", "AIRPOD", "HEADPHONE"
    ]

    private struct SessionState: Sendable {
        var accumulator = BSTFrameAccumulator()
        var receivedRealtime: Bool = false
        var handshakeRetried: Bool = false
        var handshakeAckReceived: Bool = false
        var lastRealtimeSample: BSTRealtimeSample?
        var lastControllerSpeedKmh: Double?
        var validFrames: Int = 0
        var checksumErrors: Int = 0
        var droppedBytes: Int = 0

        mutating func reset() {
            accumulator.reset()
            receivedRealtime = false
            handshakeRetried = false
            handshakeAckReceived = false
            lastRealtimeSample = nil
            lastControllerSpeedKmh = nil
            validFrames = 0
            checksumErrors = 0
            droppedBytes = 0
        }
    }

    public let pluginID: String = BSTControllerDriver.pluginID
    public let displayName: String = "蓝石控制器"
    public let commandGuard: any CommandGuardPolicy = BSTCommandGuardPolicy()
    public let defaultPollIntervalMs: Int = BSTProtocol.defaultTickIntervalMs
    public let extraHandshakeGraceSeconds: TimeInterval = BSTProtocol.extraHandshakeGraceSeconds
    public let supportsWriteModeAutoFlip: Bool = false

    public let capabilities = ControllerCapabilityProfile(
        supportsAutoParamSync: false,
        usesPolePairsForSpeed: false,
        usesWheelGeometryForSpeed: false,
        supportsSpeedCalibrationFactor: true,
        passwordPolicy: .none,
        usesRandomAddressPerBoot: false,
        supportsAdaptivePolling: false,
        supportsProtocolModeSelection: false
    )

    private let lock = NSLock()
    private var config: BSTVehicleConfig
    private var speedCalibrationFactor: Double
    private var session = SessionState()

    public init(
        config: BSTVehicleConfig = BSTVehicleConfig(),
        speedCalibrationFactor: Double = CalibrationSpec.defaultSpeedCalibrationFactor
    ) {
        self.config = config
        self.speedCalibrationFactor = Self.clampSpeedCalibrationFactor(speedCalibrationFactor)
    }

    public var currentConfig: BSTVehicleConfig {
        lock.withLock { config }
    }

    public var currentSpeedCalibrationFactor: Double {
        lock.withLock { speedCalibrationFactor }
    }

    public var lastRealtimeSample: BSTRealtimeSample? {
        lock.withLock { session.lastRealtimeSample }
    }

    public var frameStats: (validFrames: Int, checksumErrors: Int) {
        lock.withLock { (session.validFrames, session.checksumErrors) }
    }

    public var totalDroppedBytes: Int {
        lock.withLock { session.droppedBytes }
    }

    public var autoConnectEnabled: Bool {
        lock.withLock { config.autoConnect }
    }

    public var linkProfile: BLELinkProfile {
        let cfg = lock.withLock { config }
        return BLELinkProfile(
            slotID: .controller,
            pluginID: pluginID,
            serviceUUIDs: [BSTProtocol.serviceUUIDString],
            excludedServiceUUIDs: [
                BSTProtocol.excludedNordicNUSServiceUUID,
                BSTProtocol.excludedNinebotNUSServiceUUID
            ],
            excludedNameKeywords: Self.excludedNameKeywords,
            notifyCharacteristicUUIDs: [BSTProtocol.notifyCharacteristicUUIDString],
            writeCharacteristicUUIDs: [BSTProtocol.writeCharacteristicUUIDString],
            readCharacteristicUUIDs: [],
            preSubscribeAuthWrite: nil,
            isAlwaysPowered: cfg.isAlwaysPowered,
            gattSettleDelaySeconds: 0.1,
            requiresUnfilteredForegroundScan: false,
            silentWriteFlipTimeoutSeconds: 2.5,
            additionalChannels: [],
            allowGenericEndpointFallback: false,
            usesRandomAddressPerBoot: false,
            pinnedPeripheralID: nil
        )
    }

    // MARK: - Strict Anti-Collision Discovery Matching

    /// Matches `^BST[-_][A-Z0-9]+$` (case-insensitive) or prefix `蓝石`.
    public static func looksLikeBSTDeviceName(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        if trimmed.hasPrefix("蓝石") {
            return true
        }
        let upper = trimmed.uppercased()
        guard upper.hasPrefix("BST-") || upper.hasPrefix("BST_") else {
            return false
        }
        let suffix = upper.dropFirst(4)
        guard !suffix.isEmpty else { return false }
        return suffix.unicodeScalars.allSatisfy { scalar in
            (scalar.value >= 48 && scalar.value <= 57)
                || (scalar.value >= 65 && scalar.value <= 90)
        }
    }

    /// Returns `true` when `raw` matches an excluded sibling brand keyword or a `^LB\d` model prefix.
    public static func isExcludedDeviceName(_ raw: String) -> Bool {
        let upper = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard !upper.isEmpty else { return false }
        if excludedNameKeywords.contains(where: { upper.contains($0) }) {
            return true
        }
        if upper.hasPrefix("LB"), upper.count >= 3 {
            let third = upper.unicodeScalars.dropFirst(2).first
            if let third, third.value >= 48 && third.value <= 57 {
                return true
            }
        }
        return false
    }

    public func matchConfidence(for peripheral: BLEDiscoveredPeripheral, boundPeripheralID: UUID?) -> Int {
        let normalizedServices = Set(peripheral.advertisedServiceUUIDs.map(Self.normalizeServiceUUID))
        if normalizedServices.contains(where: { $0.hasPrefix("6E400001") }) {
            return 0
        }

        let trimmedNames = [peripheral.name, peripheral.localName ?? ""]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        for name in trimmedNames {
            if Self.isExcludedDeviceName(name) {
                return 0
            }
        }

        if let boundPeripheralID, boundPeripheralID == peripheral.id {
            return 100
        }

        if normalizedServices.contains(BSTProtocol.serviceUUIDString) {
            return 95
        }

        if trimmedNames.contains(where: { Self.looksLikeBSTDeviceName($0) }) {
            return 85
        }

        return 0
    }

    // MARK: - Configuration & Lifecycle

    public func configure(profile: VehicleProfile) {
        let decoded = BSTVehicleConfig.decode(from: profile, pluginID: pluginID)
        let clampedFactor = Self.clampSpeedCalibrationFactor(profile.calibration.speedCalibrationFactor)
        lock.withLock {
            self.config = decoded
            self.speedCalibrationFactor = clampedFactor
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
        let oldCfg = BSTVehicleConfig.decode(from: oldProfile, pluginID: pluginID)
        let newCfg = BSTVehicleConfig.decode(from: newProfile, pluginID: pluginID)
        return oldCfg.isAlwaysPowered != newCfg.isAlwaysPowered
    }

    public func initialHandshakeCommands() -> [Data] {
        [
            BSTProtocol.handshakePacket,
            BSTProtocol.readRealtimePacket
        ]
    }

    public func initialHandshakeFrames() -> [ControllerOutboundFrame] {
        [
            ControllerOutboundFrame(
                data: BSTProtocol.handshakePacket,
                delayAfterMs: BSTProtocol.handshakeDelayAfterMs
            ),
            ControllerOutboundFrame(
                data: BSTProtocol.readRealtimePacket,
                delayAfterMs: 0
            )
        ]
    }

    public func pollCommand(
        speedKmh: Double?,
        powerWatts: Double?,
        nowUptime: TimeInterval
    ) -> (command: Data, suggestedIntervalMs: Int)? {
        _ = speedKmh
        _ = powerWatts
        _ = nowUptime
        return (BSTProtocol.readRealtimePacket, BSTProtocol.pollIntervalMs)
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
        guard nowUptime.isFinite, connectedAtUptime.isFinite else {
            return .none
        }

        let reference: TimeInterval
        if let lastWriteUptime, lastWriteUptime.isFinite {
            reference = lastWriteUptime
        } else {
            reference = connectedAtUptime
        }

        let sinceLastWrite = nowUptime - reference
        if sinceLastWrite < BSTProtocol.pollIntervalSeconds - BSTProtocol.pollJitterAllowanceSeconds {
            return .none
        }

        let shouldRetryHandshake: Bool = lock.withLock {
            let hasRealtime = session.receivedRealtime || (lastRealtimeUptime != nil)
            guard !hasRealtime,
                  !session.handshakeRetried,
                  (nowUptime - connectedAtUptime) >= BSTProtocol.handshakeRetrySeconds else {
                return false
            }
            session.handshakeRetried = true
            return true
        }

        if shouldRetryHandshake {
            return ControllerTickPlan(
                frames: initialHandshakeFrames(),
                diagnosticMessage: "蓝石暂未收到实时数据，重试握手与只读轮询"
            )
        }

        return ControllerTickPlan(
            frames: [ControllerOutboundFrame(data: BSTProtocol.readRealtimePacket)]
        )
    }

    public func ingestNotification(
        data: Data,
        characteristicUUID: String,
        timestamp: Date,
        uptime: TimeInterval
    ) -> [TelemetryObservation] {
        let normalizedChar = Self.normalizeServiceUUID(characteristicUUID)
        if !normalizedChar.isEmpty && normalizedChar != BSTProtocol.notifyCharacteristicUUIDString {
            return []
        }

        let origin = TelemetryOrigin(domain: .controller, pluginID: pluginID, displayLabel: displayName)

        return lock.withLock { () -> [TelemetryObservation] in
            let fed = session.accumulator.feed(data)
            session.droppedBytes += fed.droppedBytes
            session.checksumErrors += fed.outerChecksumErrors

            guard !fed.frames.isEmpty else {
                return []
            }

            let snapshotCfg = config
            let snapshotFactor = speedCalibrationFactor
            var observations: [TelemetryObservation] = []

            for frame in fed.frames {
                switch BSTProtocol.decodeFrame(frame) {
                case .decoded(.handshakeAck(let rawHex)):
                    session.validFrames += 1
                    let isFirstAck = !session.handshakeAckReceived
                    session.handshakeAckReceived = true
                    // Emit a diagnostic-only observation BEFORE realtime starts (all numeric fields nil,
                    // powerEvidence nil) so GenericControllerClient counts validFrames without treating
                    // the ACK as live telemetry or resetting the realtime watchdog. Once realtime is active,
                    // avoid overwriting cached live readings in TelemetryHub on duplicate ACKs.
                    if !session.receivedRealtime {
                        var diag: [String: String] = [
                            "bst.event": "handshake_ack",
                            "bst.rawFrameHex": rawHex
                        ]
                        if isFirstAck {
                            diag["bst.message"] = "蓝石控制器握手已确认，等待实时遥测"
                        }
                        let summary = ControllerTelemetrySummary(
                            protocolLabel: BSTProtocol.protocolLabel,
                            rawFrameHex: rawHex,
                            validFrames: session.validFrames,
                            checksumErrors: session.checksumErrors,
                            hasFault: false
                        )
                        observations.append(TelemetryObservation(
                            origin: origin,
                            observedUptime: uptime,
                            timestamp: timestamp,
                            diagnostics: diag,
                            controllerSummary: summary
                        ))
                    }

                case .decoded(.realtime(let sample)):
                    session.validFrames += 1
                    session.receivedRealtime = true
                    session.lastRealtimeSample = sample
                    session.lastControllerSpeedKmh = sample.rawControllerSpeedKmh
                    observations.append(Self.makeRealtimeObservation(
                        sample: sample,
                        rawControllerSpeedKmh: sample.rawControllerSpeedKmh,
                        origin: origin,
                        config: snapshotCfg,
                        speedCalibrationFactor: snapshotFactor,
                        validFrames: session.validFrames,
                        checksumErrors: session.checksumErrors,
                        timestamp: timestamp,
                        uptime: uptime
                    ))

                case .decoded(.otherValidReply):
                    break

                case .invalidOuterFrame, .invalidInnerCRC, .invalidFieldValues:
                    session.checksumErrors += 1
                    session.droppedBytes += frame.count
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
            guard let sample = session.lastRealtimeSample,
                  let rawSpeed = session.lastControllerSpeedKmh else {
                return nil
            }
            return Self.makeRealtimeObservation(
                sample: sample,
                rawControllerSpeedKmh: rawSpeed,
                origin: origin,
                config: config,
                speedCalibrationFactor: speedCalibrationFactor,
                validFrames: session.validFrames,
                checksumErrors: session.checksumErrors,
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

    // MARK: - Private Helpers

    private static func makeRealtimeObservation(
        sample: BSTRealtimeSample,
        rawControllerSpeedKmh: Double,
        origin: TelemetryOrigin,
        config: BSTVehicleConfig,
        speedCalibrationFactor: Double,
        validFrames: Int,
        checksumErrors: Int,
        timestamp: Date,
        uptime: TimeInterval
    ) -> TelemetryObservation {
        let calibratedSpeedKmh = rawControllerSpeedKmh * speedCalibrationFactor

        let powerEvidence: PowerEvidence
        if config.isAlwaysPowered {
            let rpmActive = sample.roundedRpm != 0
            let powerActive = sample.powerWatts.isFinite && abs(sample.powerWatts) >= 30.0
            let speedActive = calibratedSpeedKmh.isFinite && calibratedSpeedKmh >= 2.0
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
                reason: "bst_realtime_frame"
            )
        }

        let diagnostics: [String: String] = [
            "bst.motorRpm": String(format: "%.3f", sample.motorRpm),
            "bst.rawSpeedKmh": String(format: "%.3f", rawControllerSpeedKmh),
            "bst.rawFrameHex": sample.rawFrameHex
        ]

        let summary = ControllerTelemetrySummary(
            protocolLabel: BSTProtocol.protocolLabel,
            brakeActive: nil,
            faultSummary: nil,
            rawFrameHex: sample.rawFrameHex,
            validFrames: validFrames,
            checksumErrors: checksumErrors,
            hasFault: false
        )

        return TelemetryObservation(
            origin: origin,
            observedUptime: uptime,
            timestamp: timestamp,
            speedKmh: calibratedSpeedKmh,
            motorRPM: sample.roundedRpm,
            busVoltageVolts: sample.busVoltageVolts,
            lineCurrentAmps: sample.lineCurrentAmps,
            phaseCurrentAmps: sample.phaseCurrentAmps,
            powerWatts: sample.powerWatts,
            controllerTempC: sample.mosTempC,
            motorTempC: nil,
            controllerFaultFlags: nil,
            controllerGear: nil,
            batteryPercent: nil,
            batteryVoltageVolts: sample.busVoltageVolts,
            powerEvidence: powerEvidence,
            diagnostics: diagnostics,
            controllerSummary: summary
        )
    }

    private static func clampSpeedCalibrationFactor(_ value: Double) -> Double {
        guard value.isFinite else {
            return CalibrationSpec.defaultSpeedCalibrationFactor
        }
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
