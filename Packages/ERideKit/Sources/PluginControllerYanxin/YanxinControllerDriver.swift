// SPDX-License-Identifier: GPL-3.0-or-later
// Clean-room Yanxin (VIT MCU) Slot 3 MotorControllerDriver + AutoParamSyncCapability implementation.

import ERideDomain
import Foundation

/// Slot 3 (`MotorControllerDriver` + `AutoParamSyncCapability`) implementation for Yanxin (VIT MCU) FOC controllers.
public final class YanxinControllerDriver: MotorControllerDriver, AutoParamSyncCapability, @unchecked Sendable {
    public static let pluginID = "controller.yanxin"

    public static let settingsDescriptor = PluginSettingsDescriptor(
        pluginID: pluginID, slotKind: .motorController, displayName: "雁鑫控制器",
        summary: "VIT MCU FOC 只读实时遥测，支持 4 位连接密码与参数自动同步",
        supportsBLEScanning: true, supportsDedicatedSettingsSheet: true
    )

    private enum HandshakeProbe: Equatable {
        case handshake(cmdByte: UInt8, customerId: UInt16)
        case legacyHeartbeat
    }

    private enum MetaReadPhase: Equatable {
        case multiRead, singleFallback(index: Int), readModel, readFirmware, done
    }

    private struct IngestResult {
        var observations: [TelemetryObservation]
        var autoParams: [AutoSyncedVehicleParams]
        var callback: (@Sendable (AutoSyncedVehicleParams) -> Void)?
    }

    private struct SessionState {
        var handshakeCompleted = false
        var usesLegacyNoHandshake = false
        var lockedHandshakeCmd: UInt8 = YanxinProtocol.cmdHandshakeModern
        var lockedCustomerId: UInt16 = 2
        var hasLockedHandshakeProfile = false
        var probeIndex = 0
        var probeAdvanceRequested = false
        var passwordRejected = false
        var sessionExpiredNeedsRehandshake = false
        var needsImmediateHeartbeat = false
        var heartbeatSeq: UInt8 = 0
        var hasReceivedHeartbeat = false

        var metaPhase: MetaReadPhase = .multiRead
        var metaInFlight = false
        var metaSentAtUptime: TimeInterval = 0
        var metaRetryCount = 0
        var lastMetaDoneUptime: TimeInterval?

        var protocolLabel: String?
        var lastDetectedLabel: String?
        var pendingDiagnosticMessage: String?
        var lastDiagnosticMessage: String?

        var lastHeartbeat: YanxinHeartbeatReading?
        var lastSpeedKmh: Double?
        var lastRawHeartbeatHex: String?

        var discoveredAutoParams = AutoSyncedVehicleParams(pluginID: YanxinControllerDriver.pluginID)
        var lastEmittedAutoParams: AutoSyncedVehicleParams?

        mutating func reset() {
            self = SessionState()
        }

        mutating func nextHeartbeatPacket() -> Data {
            let prev = heartbeatSeq
            heartbeatSeq &+= 1
            return YanxinProtocol.buildHeartbeatFrame(seq: heartbeatSeq, prevSeq: prev)
        }

        mutating func advanceMetaPhase(succeeded: Bool, uptime: TimeInterval?) {
            metaInFlight = false
            metaRetryCount = 0
            if succeeded, let uptime { lastMetaDoneUptime = uptime }
            switch metaPhase {
            case .multiRead: metaPhase = succeeded ? .readModel : .singleFallback(index: 0)
            case .singleFallback(let idx):
                metaPhase = (idx + 1 < YanxinProtocol.singleFallbackOrder.count) ? .singleFallback(index: idx + 1) : .readModel
            case .readModel: metaPhase = .readFirmware
            case .readFirmware, .done: metaPhase = .done
            }
        }

        func makeCurrentMetaPacket() -> Data? {
            switch metaPhase {
            case .multiRead: return YanxinProtocol.buildMultiReadFrame(addresses: YanxinProtocol.autoReadParamAddresses)
            case .singleFallback(let idx):
                guard idx >= 0 && idx < YanxinProtocol.singleFallbackOrder.count else { return nil }
                return YanxinProtocol.buildReadFrame(address: YanxinProtocol.singleFallbackOrder[idx])
            case .readModel: return YanxinProtocol.buildReadFrame(address: YanxinProtocol.regControllerModel)
            case .readFirmware: return YanxinProtocol.buildReadFrame(address: YanxinProtocol.regFirmwareVersion)
            case .done: return nil
            }
        }

        mutating func nextAutoParamsIfChanged() -> AutoSyncedVehicleParams? {
            guard discoveredAutoParams.hasAnyValue, discoveredAutoParams != lastEmittedAutoParams else { return nil }
            lastEmittedAutoParams = discoveredAutoParams
            return discoveredAutoParams
        }
    }

    public let pluginID: String = YanxinControllerDriver.pluginID
    public let displayName: String = "雁鑫控制器"
    public let commandGuard: any CommandGuardPolicy = YanxinCommandGuardPolicy()
    public let defaultPollIntervalMs: Int = 100
    public let extraHandshakeGraceSeconds: TimeInterval = 10.0
    public let minimumWriteModeProbeSeconds: TimeInterval = 6.5
    public let supportsWriteModeAutoFlip: Bool = true

    public let capabilities = ControllerCapabilityProfile(
        supportsAutoParamSync: true, usesPolePairsForSpeed: false,
        usesWheelGeometryForSpeed: true, supportsSpeedCalibrationFactor: true,
        passwordPolicy: .printableASCII4, usesRandomAddressPerBoot: true,
        supportsAdaptivePolling: false, supportsProtocolModeSelection: false
    )

    private let lock = NSLock()
    private var config: YanxinVehicleConfig
    private var circumferenceMeters: Double
    private var gearRatio: Double
    private var speedCalibrationFactor: Double
    private var password: String
    private var accumulator = YanxinFrameAccumulator()
    private var sessionState = SessionState()
    private var _onAutoParamsDiscovered: (@Sendable (AutoSyncedVehicleParams) -> Void)?

    public init(
        config: YanxinVehicleConfig = YanxinVehicleConfig(),
        circumferenceMeters: Double = CalibrationSpec.defaultCircumferenceMeters,
        gearRatio: Double = CalibrationSpec.defaultGearRatio,
        speedCalibrationFactor: Double = CalibrationSpec.defaultSpeedCalibrationFactor,
        password: String? = nil
    ) {
        self.config = config
        self.circumferenceMeters = Self.clampCircumference(circumferenceMeters)
        self.gearRatio = Self.clampGearRatio(gearRatio)
        self.speedCalibrationFactor = Self.clampSpeedFactor(speedCalibrationFactor)
        self.password = YanxinProtocol.sanitizePassword(password)
    }

    public var onAutoParamsDiscovered: (@Sendable (AutoSyncedVehicleParams) -> Void)? {
        get { lock.withLock { _onAutoParamsDiscovered } }
        set { lock.withLock { _onAutoParamsDiscovered = newValue } }
    }

    public var currentConfig: YanxinVehicleConfig { lock.withLock { config } }
    public var autoConnectEnabled: Bool { lock.withLock { config.autoConnect } }
    public var frameStats: (validFrames: Int, checksumErrors: Int) {
        lock.withLock { (accumulator.validFrames, accumulator.checksumErrors) }
    }
    public var isHandshakeCompleted: Bool { lock.withLock { sessionState.handshakeCompleted } }
    public var isPasswordRejected: Bool { lock.withLock { sessionState.passwordRejected } }
    public var lastDiagnosticMessage: String? { lock.withLock { sessionState.lastDiagnosticMessage } }

    public var linkProfile: BLELinkProfile {
        let cfg = lock.withLock { config }
        return BLELinkProfile(
            slotID: .controller, pluginID: pluginID,
            serviceUUIDs: [YanxinProtocol.primaryServiceUUID],
            excludedServiceUUIDs: [YanxinProtocol.excludedNordicNUSServiceUUID, YanxinProtocol.excludedNinebotNUSServiceUUID],
            excludedNameKeywords: YanxinProtocol.excludedNameKeywords,
            notifyCharacteristicUUIDs: [YanxinProtocol.notifyFFE1UUID],
            writeCharacteristicUUIDs: [YanxinProtocol.notifyFFE1UUID, YanxinProtocol.writeFFE2UUID],
            readCharacteristicUUIDs: [], preSubscribeAuthWrite: nil,
            isAlwaysPowered: cfg.isAlwaysPowered, gattSettleDelaySeconds: 0.1,
            requiresUnfilteredForegroundScan: false, silentWriteFlipTimeoutSeconds: minimumWriteModeProbeSeconds,
            additionalChannels: [
                BLEGATTChannel(serviceUUID: YanxinProtocol.primaryServiceUUID, writeCharacteristicUUID: YanxinProtocol.writeFFE2UUID, notifyCharacteristicUUID: YanxinProtocol.notifyFFE1UUID),
                BLEGATTChannel(serviceUUID: YanxinProtocol.fallbackFFF0ServiceUUID, writeCharacteristicUUID: YanxinProtocol.writeFFF2UUID, notifyCharacteristicUUID: YanxinProtocol.notifyFFF1UUID),
                BLEGATTChannel(serviceUUID: YanxinProtocol.fallbackFF00ServiceUUID, writeCharacteristicUUID: YanxinProtocol.writeFF02UUID, notifyCharacteristicUUID: YanxinProtocol.notifyFF01UUID)
            ],
            allowGenericEndpointFallback: true, usesRandomAddressPerBoot: true
        )
    }

    public func matchConfidence(for peripheral: BLEDiscoveredPeripheral, boundPeripheralID: UUID?) -> Int {
        let normalizedServices = peripheral.advertisedServiceUUIDs.map(Self.normalizeServiceUUID)
        if normalizedServices.contains(where: { $0.hasPrefix("6E400001") }) { return 0 }

        let candidateNames = [peripheral.name, peripheral.localName ?? ""]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if candidateNames.contains(where: { YanxinProtocol.isExcludedDeviceName($0) }) { return 0 }
        if let boundPeripheralID, boundPeripheralID == peripheral.id { return 100 }
        if YanxinProtocol.hasManufacturerSignature(peripheral.manufacturerData) { return 95 }
        if candidateNames.contains(where: { YanxinProtocol.looksLikeYanxinDeviceName($0) }) { return 85 }

        let customKeywords = lock.withLock { config.whitelistedNameKeywords }
        if !customKeywords.isEmpty {
            let matched = candidateNames.contains { raw in
                let upper = raw.uppercased()
                return customKeywords.contains { !$0.isEmpty && upper.contains($0) }
            }
            if matched { return 80 }
        }
        return 0
    }

    public func configure(profile: VehicleProfile) { applyConfiguration(profile: profile, updateSecret: false, secret: nil) }
    public func configure(profile: VehicleProfile, secret: String?) { applyConfiguration(profile: profile, updateSecret: true, secret: secret) }

    public func requiresSessionReconnect(
        from oldProfile: VehicleProfile, oldSecret: String?, to newProfile: VehicleProfile, newSecret: String?
    ) -> Bool {
        if YanxinProtocol.sanitizePassword(oldSecret) != YanxinProtocol.sanitizePassword(newSecret) { return true }
        return oldProfile.controllerPluginID != newProfile.controllerPluginID
    }

    public func initialHandshakeCommands() -> [Data] { initialHandshakeFrames().map(\.data) }
    public func initialHandshakeFrames() -> [ControllerOutboundFrame] { lock.withLock { restartHandshakeProbesLocked() } }

    public func onWriteModeFlipped(uptime: TimeInterval) -> [ControllerOutboundFrame] {
        _ = uptime
        return lock.withLock {
            accumulator.reset(clearStats: false)
            sessionState.handshakeCompleted = false
            sessionState.usesLegacyNoHandshake = false
            sessionState.needsImmediateHeartbeat = false
            sessionState.metaInFlight = false
            return restartHandshakeProbesLocked()
        }
    }

    public func pollCommand(
        speedKmh: Double?,
        powerWatts: Double?,
        nowUptime: TimeInterval
    ) -> (command: Data, suggestedIntervalMs: Int)? {
        let plan = nextPollPlan(
            speedKmh: speedKmh, powerWatts: powerWatts, nowUptime: nowUptime,
            connectedAtUptime: 0, lastRealtimeUptime: nil, lastWriteUptime: nil
        )
        guard let first = plan.frames.first else { return nil }
        return (first.data, plan.nextPollIntervalMs ?? defaultPollIntervalMs)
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
        return lock.withLock {
            let diag = sessionState.pendingDiagnosticMessage
            sessionState.pendingDiagnosticMessage = nil

            // 1. Automatic re-handshake on post-handshake session expiry (errCode == 6).
            if sessionState.sessionExpiredNeedsRehandshake && sessionState.hasLockedHandshakeProfile {
                if let lastTx = lastWriteUptime, (nowUptime - lastTx) < 0.20 {
                    return ControllerTickPlan(frames: [], diagnosticMessage: diag)
                }
                sessionState.sessionExpiredNeedsRehandshake = false
                let frame = YanxinProtocol.buildHandshakeFrame(
                    password: password, customerId: sessionState.lockedCustomerId, commandByte: sessionState.lockedHandshakeCmd
                )
                return ControllerTickPlan(frames: [ControllerOutboundFrame(data: frame)], diagnosticMessage: diag)
            }

            // 2. Handshake probe loop until controller accepts handshake or replies to legacy heartbeat.
            if !sessionState.handshakeCompleted {
                if sessionState.passwordRejected {
                    if let lastTx = lastWriteUptime,
                       (nowUptime - lastTx) < YanxinProtocol.passwordRejectedRetryIntervalSec {
                        return ControllerTickPlan(frames: [], diagnosticMessage: diag)
                    }
                    let frame = YanxinProtocol.buildHandshakeFrame(
                        password: password, customerId: sessionState.lockedCustomerId, commandByte: sessionState.lockedHandshakeCmd
                    )
                    return ControllerTickPlan(frames: [ControllerOutboundFrame(data: frame)], diagnosticMessage: diag)
                }

                let probes = Self.probePlan(password: password)
                guard !probes.isEmpty else { return ControllerTickPlan(frames: [], diagnosticMessage: diag) }
                let elapsed = nowUptime - (lastWriteUptime ?? connectedAtUptime)
                let shouldAdvance = sessionState.probeAdvanceRequested
                    || (elapsed.isFinite && elapsed >= YanxinProtocol.handshakeProbeTimeoutSec)
                guard shouldAdvance else { return ControllerTickPlan(frames: [], diagnosticMessage: diag) }

                sessionState.probeAdvanceRequested = false
                sessionState.probeIndex = (sessionState.probeIndex + 1) % probes.count
                let frame = makePacket(for: probes[sessionState.probeIndex])
                return ControllerTickPlan(frames: [ControllerOutboundFrame(data: frame)], diagnosticMessage: diag)
            }

            // 3. Immediate first heartbeat right after handshake completes.
            if sessionState.needsImmediateHeartbeat {
                sessionState.needsImmediateHeartbeat = false
                return ControllerTickPlan(
                    frames: [ControllerOutboundFrame(data: sessionState.nextHeartbeatPacket())],
                    diagnosticMessage: diag
                )
            }

            // 4. Advance timed-out metadata query after 0.90s (1 retry before fallback/advance).
            if sessionState.metaInFlight && (nowUptime - sessionState.metaSentAtUptime) >= YanxinProtocol.metaQueryTimeoutSec {
                sessionState.metaInFlight = false
                if sessionState.metaRetryCount < 1 {
                    sessionState.metaRetryCount += 1
                } else {
                    sessionState.advanceMetaPhase(succeeded: false, uptime: nil)
                }
            }

            // 5. Adaptive heartbeat polling (200 ms active / 400 ms idle < 3 km/h).
            let effectiveSpeed = speedKmh ?? sessionState.lastSpeedKmh ?? 0.0
            let hasRealtime = (lastRealtimeUptime != nil) || sessionState.hasReceivedHeartbeat
            let lowSpeed = hasRealtime && effectiveSpeed.isFinite && effectiveSpeed < 3.0
            let pollInterval = lowSpeed ? YanxinProtocol.idlePollIntervalSec : YanxinProtocol.activePollIntervalSec
            let sinceLastWrite = lastWriteUptime.map { nowUptime - $0 } ?? pollInterval
            let heartbeatDue = sinceLastWrite >= (pollInterval - 0.015)

            // 6. Interleave one-shot read-only parameter/info reads after first heartbeat arrives.
            let canSendMeta = sessionState.hasReceivedHeartbeat && !sessionState.metaInFlight && sessionState.metaPhase != .done
            let sinceLastMetaDone = sessionState.lastMetaDoneUptime.map { nowUptime - $0 } ?? TimeInterval.infinity

            if canSendMeta && !heartbeatDue && sinceLastWrite >= 0.09 && sinceLastMetaDone >= 0.12,
               let metaPacket = sessionState.makeCurrentMetaPacket() {
                sessionState.metaInFlight = true
                sessionState.metaSentAtUptime = nowUptime
                return ControllerTickPlan(frames: [ControllerOutboundFrame(data: metaPacket)], diagnosticMessage: diag)
            }

            guard heartbeatDue else { return ControllerTickPlan(frames: [], diagnosticMessage: diag) }
            let hb = sessionState.nextHeartbeatPacket()
            if canSendMeta && sinceLastMetaDone >= 0.35, let metaPacket = sessionState.makeCurrentMetaPacket() {
                sessionState.metaInFlight = true
                sessionState.metaSentAtUptime = nowUptime
                return ControllerTickPlan(
                    frames: [
                        ControllerOutboundFrame(data: hb, delayAfterMs: 80),
                        ControllerOutboundFrame(data: metaPacket, delayAfterMs: 0)
                    ],
                    diagnosticMessage: diag
                )
            }
            return ControllerTickPlan(frames: [ControllerOutboundFrame(data: hb)], diagnosticMessage: diag)
        }
    }

    public func ingestNotification(
        data: Data,
        characteristicUUID: String,
        timestamp: Date,
        uptime: TimeInterval
    ) -> [TelemetryObservation] {
        _ = characteristicUUID
        let result: IngestResult = lock.withLock {
            let (messages, _) = accumulator.feed(data)
            guard !messages.isEmpty else {
                return IngestResult(observations: [], autoParams: [], callback: nil)
            }

            let origin = TelemetryOrigin(domain: .controller, pluginID: pluginID, displayLabel: displayName)
            var observations: [TelemetryObservation] = []
            var pendingAutoParams: [AutoSyncedVehicleParams] = []

            for msg in messages {
                guard let decoded = YanxinProtocol.parseMessage(msg) else { continue }
                switch decoded {
                case .error(let err):
                    if let diagObs = handleErrorReply(err, origin: origin, timestamp: timestamp, uptime: uptime) {
                        observations.append(diagObs)
                    }
                case .handshakeAck(let cmdByte):
                    handleHandshakeAck(commandByte: cmdByte)
                case .heartbeat(let reading):
                    observations.append(handleHeartbeat(reading, rawMsg: msg, origin: origin, timestamp: timestamp, uptime: uptime))
                case .multiRead(let words):
                    if sessionState.metaPhase == .multiRead && words.count == YanxinProtocol.autoReadParamAddresses.count {
                        for (idx, addr) in YanxinProtocol.autoReadParamAddresses.enumerated() {
                            YanxinProtocol.applyRegisterWord(address: addr, rawWord: words[idx], into: &sessionState.discoveredAutoParams)
                        }
                        if let updated = sessionState.nextAutoParamsIfChanged() { pendingAutoParams.append(updated) }
                        sessionState.advanceMetaPhase(succeeded: true, uptime: uptime)
                    }
                case .readReply(let addr, let payload):
                    if let updated = handleReadReply(address: addr, payload: payload, uptime: uptime) {
                        pendingAutoParams.append(updated)
                    }
                case .unknown:
                    break
                }
            }
            return IngestResult(observations: observations, autoParams: pendingAutoParams, callback: _onAutoParamsDiscovered)
        }

        if let callback = result.callback, !result.autoParams.isEmpty {
            for params in result.autoParams { callback(params) }
        }
        return result.observations
    }

    public func recomputeDerivedObservationIfPossible(timestamp: Date, uptime: TimeInterval) -> TelemetryObservation? {
        lock.withLock {
            guard let reading = sessionState.lastHeartbeat else { return nil }
            let origin = TelemetryOrigin(domain: .controller, pluginID: pluginID, displayLabel: displayName)
            let obs = makeHeartbeatObservation(reading: reading, origin: origin, timestamp: timestamp, uptime: uptime)
            sessionState.lastSpeedKmh = obs.speedKmh
            return obs
        }
    }

    public func requestReSyncAutoParams() {
        lock.withLock {
            sessionState.metaPhase = .multiRead
            sessionState.metaInFlight = false
            sessionState.metaRetryCount = 0
            sessionState.lastMetaDoneUptime = nil
            sessionState.lastEmittedAutoParams = nil
        }
    }

    public func resetSession() {
        lock.withLock {
            accumulator.reset(clearStats: true)
            sessionState.reset()
        }
    }

    // MARK: - Private State Handlers (Lock Held by Caller)

    private func restartHandshakeProbesLocked() -> [ControllerOutboundFrame] {
        sessionState.probeIndex = 0
        sessionState.probeAdvanceRequested = false
        sessionState.passwordRejected = false
        sessionState.sessionExpiredNeedsRehandshake = false
        sessionState.pendingDiagnosticMessage = nil
        let probes = Self.probePlan(password: password)
        guard let first = probes.first else { return [] }
        return [ControllerOutboundFrame(data: makePacket(for: first), delayAfterMs: 0)]
    }

    private func applyConfiguration(profile: VehicleProfile, updateSecret: Bool, secret: String?) {
        let decoded = YanxinVehicleConfig.decode(from: profile, pluginID: pluginID)
        let clampedCirc = Self.clampCircumference(profile.calibration.circumferenceMeters)
        let clampedGear = Self.clampGearRatio(profile.calibration.gearRatio)
        let clampedFactor = Self.clampSpeedFactor(profile.calibration.speedCalibrationFactor)
        let sanitizedPw = updateSecret ? YanxinProtocol.sanitizePassword(secret) : nil
        lock.withLock {
            self.config = decoded
            self.circumferenceMeters = clampedCirc
            self.gearRatio = clampedGear
            self.speedCalibrationFactor = clampedFactor
            if let sanitizedPw { self.password = sanitizedPw }
        }
    }

    private func handleErrorReply(
        _ err: YanxinErrorReply,
        origin: TelemetryOrigin,
        timestamp: Date,
        uptime: TimeInterval
    ) -> TelemetryObservation? {
        let errCmdLow = err.errCmd & 0x0F
        if errCmdLow == YanxinProtocol.cmdHandshakeLegacy {
            let probes = Self.probePlan(password: password)
            let currentProbe = (sessionState.probeIndex < probes.count) ? probes[sessionState.probeIndex] : nil
            if err.errCode == YanxinProtocol.errCodeAuthOrSessionRequired {
                if case .handshake(let hCmd, let cid) = currentProbe {
                    sessionState.lockedHandshakeCmd = hCmd
                    sessionState.lockedCustomerId = cid
                    sessionState.hasLockedHandshakeProfile = true
                }
                if !sessionState.passwordRejected {
                    sessionState.passwordRejected = true
                    let hasPw = !YanxinProtocol.sanitizePassword(password).isEmpty
                    let diag = hasPw
                        ? "雁鑫控制器 4 位连接密码错误，请核对后重试"
                        : "雁鑫控制器已启用连接密码，请在控制器设置中填写 4 位密码"
                    sessionState.pendingDiagnosticMessage = diag
                    sessionState.lastDiagnosticMessage = diag
                    return makeDiagnosticObservation(origin: origin, timestamp: timestamp, uptime: uptime, faultSummary: diag, errorTag: "password_rejected")
                }
            } else if err.errCode == YanxinProtocol.errCodeIncompatibleHandshake {
                sessionState.probeAdvanceRequested = true
            }
            return nil
        }

        if err.errCode == YanxinProtocol.errCodeAuthOrSessionRequired {
            if sessionState.handshakeCompleted && !sessionState.usesLegacyNoHandshake {
                sessionState.handshakeCompleted = false
                sessionState.sessionExpiredNeedsRehandshake = true
                sessionState.metaInFlight = false
                let diag = "雁鑫控制器会话已过期，正在自动重新握手…"
                sessionState.pendingDiagnosticMessage = diag
                sessionState.lastDiagnosticMessage = diag
            }
            return nil
        }

        if sessionState.metaInFlight && (errCmdLow == YanxinProtocol.cmdMultiRead || errCmdLow == YanxinProtocol.cmdRead) {
            sessionState.advanceMetaPhase(succeeded: false, uptime: nil)
        }
        return nil
    }

    private func handleHandshakeAck(commandByte: UInt8) {
        guard !sessionState.handshakeCompleted else { return }
        let probes = Self.probePlan(password: password)
        if !sessionState.hasLockedHandshakeProfile,
           sessionState.probeIndex < probes.count,
           case .handshake(let hCmd, let cid) = probes[sessionState.probeIndex] {
            sessionState.lockedHandshakeCmd = hCmd
            sessionState.lockedCustomerId = cid
            sessionState.hasLockedHandshakeProfile = true
        } else if !sessionState.hasLockedHandshakeProfile {
            sessionState.lockedHandshakeCmd = commandByte
            sessionState.hasLockedHandshakeProfile = true
        }
        sessionState.handshakeCompleted = true
        sessionState.usesLegacyNoHandshake = false
        sessionState.passwordRejected = false
        sessionState.sessionExpiredNeedsRehandshake = false
        sessionState.needsImmediateHeartbeat = true

        let label = (sessionState.lockedHandshakeCmd == YanxinProtocol.cmdHandshakeLegacy) ? "雁鑫 (VIT 旧握手)" : "雁鑫 (VIT 协议)"
        sessionState.protocolLabel = label
        if sessionState.lastDetectedLabel != label {
            sessionState.lastDetectedLabel = label
            let diag = "雁鑫控制器握手成功（\(label)），正在读取实时数据…"
            sessionState.pendingDiagnosticMessage = diag
            sessionState.lastDiagnosticMessage = diag
        }
    }

    private func handleHeartbeat(
        _ reading: YanxinHeartbeatReading,
        rawMsg: [UInt8],
        origin: TelemetryOrigin,
        timestamp: Date,
        uptime: TimeInterval
    ) -> TelemetryObservation {
        if !sessionState.handshakeCompleted {
            sessionState.handshakeCompleted = true
            sessionState.usesLegacyNoHandshake = true
            sessionState.passwordRejected = false
            sessionState.sessionExpiredNeedsRehandshake = false
        }
        sessionState.needsImmediateHeartbeat = false
        sessionState.hasReceivedHeartbeat = true

        let label: String
        if sessionState.usesLegacyNoHandshake {
            label = "雁鑫 (VIT 免握手)"
        } else if sessionState.lockedHandshakeCmd == YanxinProtocol.cmdHandshakeLegacy {
            label = "雁鑫 (VIT 旧握手)"
        } else {
            label = "雁鑫 (VIT 协议)"
        }
        sessionState.protocolLabel = label
        if sessionState.lastDetectedLabel != label {
            sessionState.lastDetectedLabel = label
            let diag = "雁鑫协议已锁定：\(label)"
            if sessionState.pendingDiagnosticMessage == nil { sessionState.pendingDiagnosticMessage = diag }
            sessionState.lastDiagnosticMessage = diag
        }

        sessionState.lastHeartbeat = reading
        sessionState.lastRawHeartbeatHex = YanxinProtocol.hexString(of: Array(rawMsg.prefix(40)))
        let obs = makeHeartbeatObservation(reading: reading, origin: origin, timestamp: timestamp, uptime: uptime)
        sessionState.lastSpeedKmh = obs.speedKmh
        return obs
    }

    private func handleReadReply(address: UInt16, payload: [UInt8], uptime: TimeInterval) -> AutoSyncedVehicleParams? {
        if address == YanxinProtocol.regControllerModel {
            if let text = YanxinProtocol.sanitizeASCIIString(payload, maxLength: 32) {
                sessionState.discoveredAutoParams.controllerModelName = text
            }
            if sessionState.metaPhase == .readModel { sessionState.advanceMetaPhase(succeeded: true, uptime: uptime) }
        } else if address == YanxinProtocol.regFirmwareVersion {
            if let text = YanxinProtocol.sanitizeASCIIString(payload, maxLength: 32) {
                sessionState.discoveredAutoParams.firmwareVersion = text
            }
            if sessionState.metaPhase == .readFirmware { sessionState.advanceMetaPhase(succeeded: true, uptime: uptime) }
        } else if payload.count >= 2 {
            let word = YanxinProtocol.u16LE(payload, offset: 0)
            YanxinProtocol.applyRegisterWord(address: address, rawWord: word, into: &sessionState.discoveredAutoParams)
            if case .singleFallback(let idx) = sessionState.metaPhase,
               idx < YanxinProtocol.singleFallbackOrder.count,
               YanxinProtocol.singleFallbackOrder[idx] == address {
                sessionState.advanceMetaPhase(succeeded: true, uptime: uptime)
            }
        }
        return sessionState.nextAutoParamsIfChanged()
    }

    private static func probePlan(password: String) -> [HandshakeProbe] {
        let hasPassword = !YanxinProtocol.sanitizePassword(password).isEmpty
        var list: [HandshakeProbe] = [
            .handshake(cmdByte: YanxinProtocol.cmdHandshakeModern, customerId: 2),
            .handshake(cmdByte: YanxinProtocol.cmdHandshakeLegacy, customerId: 2)
        ]
        if !hasPassword { list.append(.legacyHeartbeat) }
        for cid: UInt16 in [0, 1, 3, 4] {
            list.append(.handshake(cmdByte: YanxinProtocol.cmdHandshakeModern, customerId: cid))
            list.append(.handshake(cmdByte: YanxinProtocol.cmdHandshakeLegacy, customerId: cid))
        }
        return list
    }

    private func makePacket(for probe: HandshakeProbe) -> Data {
        switch probe {
        case .handshake(let cmdByte, let customerId):
            return YanxinProtocol.buildHandshakeFrame(password: password, customerId: customerId, commandByte: cmdByte)
        case .legacyHeartbeat:
            return sessionState.nextHeartbeatPacket()
        }
    }

    private func makeHeartbeatObservation(
        reading: YanxinHeartbeatReading, origin: TelemetryOrigin, timestamp: Date, uptime: TimeInterval
    ) -> TelemetryObservation {
        let (motorRPM, speedKmh) = YanxinProtocol.computeSpeed(
            rawRpm: reading.rawRpm, gearRatio: gearRatio,
            circumferenceMeters: circumferenceMeters, speedCalibrationFactor: speedCalibrationFactor
        )
        let powerWatts = reading.powerWatts

        let powerEvidence: PowerEvidence
        if config.isAlwaysPowered {
            let isActive = (motorRPM != 0) || (powerWatts.isFinite && abs(powerWatts) >= 30.0) || (speedKmh.isFinite && speedKmh >= 2.0)
            powerEvidence = PowerEvidence(
                origin: origin, state: isActive ? .on : .off, tier: .motionDerived,
                observedUptime: uptime, reason: isActive ? "always_powered_motion" : "always_powered_idle"
            )
        } else {
            powerEvidence = PowerEvidence(
                origin: origin, state: .on, tier: .ignitionSwitched,
                observedUptime: uptime, reason: "yanxin_heartbeat"
            )
        }

        let faultSummary: String? = reading.faultState32 != 0 ? String(format: "故障码 0x%08X", reading.faultState32) : nil
        let throttleText = reading.throttleVolts.map { String(format: "%.2f V", $0) }
        let autoSummary = sessionState.discoveredAutoParams.hasAnyValue ? sessionState.discoveredAutoParams.userSummaryText : nil

        let summary = ControllerTelemetrySummary(
            protocolLabel: sessionState.protocolLabel,
            controllerModel: sessionState.discoveredAutoParams.controllerModelName,
            firmwareVersion: sessionState.discoveredAutoParams.firmwareVersion,
            brakeActive: reading.brakeActive, throttleDisplayText: throttleText,
            faultSummary: faultSummary, rawFrameHex: sessionState.lastRawHeartbeatHex,
            validFrames: accumulator.validFrames, checksumErrors: accumulator.checksumErrors,
            autoSyncedSummary: autoSummary, hasFault: reading.faultState32 != 0
        )

        var diagnostics: [String: String] = [
            "yanxin.powerStage": reading.powerStageEnabled ? "1" : "0",
            "yanxin.brake": reading.brakeActive ? "1" : "0"
        ]
        if let label = sessionState.protocolLabel { diagnostics["yanxin.protocol"] = label }
        if let model = sessionState.discoveredAutoParams.controllerModelName { diagnostics["yanxin.model"] = model }
        if let fw = sessionState.discoveredAutoParams.firmwareVersion { diagnostics["yanxin.firmware"] = fw }

        return TelemetryObservation(
            origin: origin, observedUptime: uptime, timestamp: timestamp,
            speedKmh: speedKmh, motorRPM: motorRPM,
            busVoltageVolts: reading.busVoltageVolts, lineCurrentAmps: reading.busCurrentAmps,
            phaseCurrentAmps: reading.phaseCurrentAmps, powerWatts: powerWatts,
            controllerTempC: reading.mosTempC, motorTempC: reading.motorTempC,
            controllerFaultFlags: reading.faultState32, controllerGear: reading.gear,
            batteryVoltageVolts: reading.busVoltageVolts, powerEvidence: powerEvidence,
            diagnostics: diagnostics, controllerSummary: summary
        )
    }

    private func makeDiagnosticObservation(
        origin: TelemetryOrigin,
        timestamp: Date,
        uptime: TimeInterval,
        faultSummary: String,
        errorTag: String
    ) -> TelemetryObservation {
        let autoSummary = sessionState.discoveredAutoParams.hasAnyValue ? sessionState.discoveredAutoParams.userSummaryText : nil
        let summary = ControllerTelemetrySummary(
            protocolLabel: sessionState.protocolLabel ?? "雁鑫 (VIT 协议)",
            controllerModel: sessionState.discoveredAutoParams.controllerModelName,
            firmwareVersion: sessionState.discoveredAutoParams.firmwareVersion,
            faultSummary: faultSummary, validFrames: accumulator.validFrames,
            checksumErrors: accumulator.checksumErrors, autoSyncedSummary: autoSummary, hasFault: true
        )
        return TelemetryObservation(
            origin: origin, observedUptime: uptime, timestamp: timestamp,
            diagnostics: ["yanxin.error": errorTag, "yanxin.diagnostic": faultSummary],
            controllerSummary: summary
        )
    }

    private static func clampCircumference(_ value: Double) -> Double {
        (value.isFinite && value >= 0.20 && value <= 3.50) ? value : CalibrationSpec.defaultCircumferenceMeters
    }

    private static func clampGearRatio(_ value: Double) -> Double {
        value.isFinite ? max(0.2, min(20.0, value)) : CalibrationSpec.defaultGearRatio
    }

    private static func clampSpeedFactor(_ value: Double) -> Double {
        value.isFinite
            ? max(CalibrationSpec.minSpeedCalibrationFactor, min(CalibrationSpec.maxSpeedCalibrationFactor, value))
            : CalibrationSpec.defaultSpeedCalibrationFactor
    }

    private static func normalizeServiceUUID(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        return trimmed.count == 4 ? "0000\(trimmed)-0000-1000-8000-00805F9B34FB" : trimmed
    }
}
