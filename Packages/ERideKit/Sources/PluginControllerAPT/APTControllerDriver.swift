// SPDX-License-Identifier: GPL-3.0-or-later
// APT / Anpei (APT-F / A8 / Legacy / AUSI) Slot 3 MotorControllerDriver implementation.

import ERideDomain
import Foundation

/// Slot 3 (`MotorControllerDriver`) implementation for APT / Anpei FOC motor controllers:
/// - New APT A8 binary (`0xA8` + `SUM_R`/`SUM_T`) with CSV fallback
/// - Legacy APT V6.0- (`FD 48 55`) and V6.0+ (`FD 48 60`) 32-byte `0xDF` binary
/// - APT AUSI custom (`FD 48 56`) 32-byte `0xDF` binary
/// - Automatic protocol detection (`.auto`) that probes within `GenericControllerClient`'s watchdog window.
public final class APTControllerDriver: MotorControllerDriver, @unchecked Sendable {
    public static let pluginID = "controller.apt"

    public static let settingsDescriptor = PluginSettingsDescriptor(
        pluginID: pluginID,
        slotKind: .motorController,
        displayName: "APT / 安沛控制器",
        summary: "APT-F / A8 / 旧版 / AUSI 只读实时遥测（自动协议识别与多 UUID 兼容）",
        supportsBLEScanning: true,
        supportsDedicatedSettingsSheet: false
    )

    public static let excludedNameKeywords: [String] = [
        "NINEBOT", "SEGWAY", "YUANQU", "FARDRIVER", "FARD", "CONTROLDM",
        "LINGBO", "LBMC", "SUNIU", "速牛", "HW_", "HOBBYWING", "好盈",
        "ANT@", "ANT-", "ANT_", "ANTBMS", "ANTBLE", "JK-", "JK_", "JIKONG",
        "JBD", "DALY", "DL-", "DL_", "DLBMS",
        "HBB", "LEDDMX", "APPLE", "AIRPOD"
    ]

    public static let knownServiceUUIDSet: Set<String> = Set(
        (APTProtocol.preferredServiceUUIDs + APTProtocol.fallbackServiceUUIDs).map { $0.uppercased() }
    )

    public static let acceptedNotifyUUIDSet: Set<String> = Set(
        APTProtocol.preferredNotifyUUIDs.map { $0.uppercased() }
    )

    public static let maxTrackedNotifyStreams: Int = 8

    /// Timing windows calibrated alongside `silentWriteFlipTimeoutSeconds = 0.65` so `.auto` tests
    /// BOTH BLE write modes (`.withoutResponse` and `.withResponse`) inside each probe tier and
    /// reaches all 4 variants well inside `GenericControllerClient`'s default 6.0s watchdog
    /// (`1.45s` A8 with `0.75s` init retry -> `1.30s` V5 -> `1.30s` V6 -> `1.30s` AUSI -> wrap at `5.35s`).
    public static let autoA8WindowSeconds: TimeInterval = 1.45
    public static let a8InitRetrySeconds: TimeInterval = 0.75
    public static let binaryTierWindowSeconds: TimeInterval = 1.30

    private struct BinaryPollTier: Sendable {
        let variant: APTProtocolVariant
        let command: Data
        let intervalMs: Int
    }

    private struct NotifyStreamBuffer: Sendable {
        var legacyAccumulator = APTLegacyFrameAccumulator()
        var a8Accumulator = APTA8FrameAccumulator()
        var warmupFramesRemaining: Int = APTProtocol.legacyWarmupFrameCount
        var consecutiveAmbiguousA8Frames: Int = 0
    }

    private struct SessionState: Sendable {
        var notifyStreams: [String: NotifyStreamBuffer] = [:]
        var lockedNotifyCharacteristicUUID: String?
        var retiredValidFrames: Int = 0
        var retiredDroppedBytes: Int = 0
        var binaryTiers: [BinaryPollTier] = []
        var autoTryingA8: Bool = true
        var activeTierIndex: Int = 0
        var tierStartedUptime: TimeInterval?
        var tierLocked: Bool = false
        var confirmedA8Layout: APTA8Layout?
        var confirmedA8FrameCount: Int = 0
        var consecutiveA8LayoutMisses: Int = 0
        var a8InitRetried: Bool = false
        var detectedVariant: APTProtocolVariant?
        var latestTelemetry: APTTelemetry?

        mutating func configureTiers(for mode: APTProtocolMode) {
            let legacyV5 = BinaryPollTier(
                variant: .legacyV5,
                command: APTProtocol.cmdRealtimeV5,
                intervalMs: APTProtocol.legacyV5PollIntervalMs
            )
            let legacyV6 = BinaryPollTier(
                variant: .legacyV6,
                command: APTProtocol.cmdRealtimeV6,
                intervalMs: APTProtocol.legacyV6PollIntervalMs
            )
            let ausi = BinaryPollTier(
                variant: .ausi,
                command: APTProtocol.cmdRealtimeAusi,
                intervalMs: APTProtocol.ausiPollIntervalMs
            )
            switch mode {
            case .auto:
                binaryTiers = [legacyV5, legacyV6, ausi]
            case .ausi:
                binaryTiers = [ausi, legacyV5, legacyV6]
            case .legacy, .a8:
                binaryTiers = [legacyV5, legacyV6]
            }
        }

        mutating func ensureStream(for normalizedChar: String) -> Bool {
            if notifyStreams[normalizedChar] != nil {
                return true
            }
            guard notifyStreams.count < APTControllerDriver.maxTrackedNotifyStreams else {
                return false
            }
            notifyStreams[normalizedChar] = NotifyStreamBuffer()
            return true
        }

        mutating func lockNotifyCharacteristicIfNeeded(_ normalizedChar: String) {
            guard !normalizedChar.isEmpty, lockedNotifyCharacteristicUUID == nil else {
                return
            }
            lockedNotifyCharacteristicUUID = normalizedChar
            for (key, stream) in notifyStreams where key != normalizedChar {
                retiredValidFrames += stream.a8Accumulator.validFrames + stream.legacyAccumulator.validFrames
                retiredDroppedBytes += stream.a8Accumulator.droppedBytes + stream.legacyAccumulator.droppedBytes
            }
            if let kept = notifyStreams[normalizedChar] {
                notifyStreams = [normalizedChar: kept]
            } else {
                notifyStreams.removeAll(keepingCapacity: true)
            }
        }

        mutating func resetLegacyStreams() {
            for key in Array(notifyStreams.keys) {
                notifyStreams[key]?.legacyAccumulator.reset()
                notifyStreams[key]?.warmupFramesRemaining = APTProtocol.legacyWarmupFrameCount
            }
        }

        mutating func resetA8Streams() {
            for key in Array(notifyStreams.keys) {
                notifyStreams[key]?.a8Accumulator.reset()
                notifyStreams[key]?.consecutiveAmbiguousA8Frames = 0
            }
        }

        func totalFrameStats() -> (validFrames: Int, droppedBytes: Int) {
            var valid = retiredValidFrames
            var dropped = retiredDroppedBytes
            for stream in notifyStreams.values {
                valid += stream.a8Accumulator.validFrames + stream.legacyAccumulator.validFrames
                dropped += stream.a8Accumulator.droppedBytes + stream.legacyAccumulator.droppedBytes
            }
            return (valid, dropped)
        }

        mutating func resetNotifyStreamsAndLock() {
            for stream in notifyStreams.values {
                retiredValidFrames += stream.a8Accumulator.validFrames + stream.legacyAccumulator.validFrames
                retiredDroppedBytes += stream.a8Accumulator.droppedBytes + stream.legacyAccumulator.droppedBytes
            }
            notifyStreams.removeAll(keepingCapacity: true)
            lockedNotifyCharacteristicUUID = nil
        }

        mutating func resetForSession(mode: APTProtocolMode) {
            resetNotifyStreamsAndLock()
            configureTiers(for: mode)
            autoTryingA8 = true
            activeTierIndex = 0
            tierStartedUptime = nil
            tierLocked = false
            confirmedA8Layout = nil
            confirmedA8FrameCount = 0
            consecutiveA8LayoutMisses = 0
            a8InitRetried = false
            detectedVariant = nil
            latestTelemetry = nil
        }

        func usesA8(mode: APTProtocolMode) -> Bool {
            mode == .a8 || (mode == .auto && autoTryingA8)
        }
    }

    public let pluginID: String = APTControllerDriver.pluginID
    public let displayName: String = "APT / 安沛控制器"
    public let commandGuard: any CommandGuardPolicy = APTCommandGuardPolicy()

    private let lock = NSLock()
    private var config: APTVehicleConfig
    private var circumferenceMeters: Double
    private var session = SessionState()

    public init(
        config: APTVehicleConfig = APTVehicleConfig(),
        circumferenceMeters: Double = CalibrationSpec.defaultCircumferenceMeters
    ) {
        self.config = config
        self.circumferenceMeters = Self.clampCircumference(circumferenceMeters)
        self.session.resetForSession(mode: config.protocolMode)
    }

    public var currentConfig: APTVehicleConfig {
        lock.withLock { config }
    }

    public var detectedProtocolVariant: APTProtocolVariant? {
        lock.withLock { session.detectedVariant }
    }

    public var lockedNotifyCharacteristicUUID: String? {
        lock.withLock { session.lockedNotifyCharacteristicUUID }
    }

    public var lastTelemetry: APTTelemetry? {
        lock.withLock { session.latestTelemetry }
    }

    public var frameStats: (validFrames: Int, droppedBytes: Int) {
        lock.withLock { session.totalFrameStats() }
    }

    public var defaultPollIntervalMs: Int {
        lock.withLock { () -> Int in
            switch config.protocolMode {
            case .auto, .a8:
                return APTProtocol.a8InitDelayMs
            case .legacy:
                return APTProtocol.legacyV5PollIntervalMs
            case .ausi:
                return APTProtocol.ausiPollIntervalMs
            }
        }
    }

    public var autoConnectEnabled: Bool {
        lock.withLock { config.autoConnect }
    }

    public var linkProfile: BLELinkProfile {
        let cfg = lock.withLock { config }
        let preset = cfg.characteristicPreset
        return BLELinkProfile(
            slotID: .controller,
            pluginID: pluginID,
            serviceUUIDs: preset.serviceUUIDs,
            excludedServiceUUIDs: [
                APTProtocol.excludedNordicNUSServiceUUID,
                APTProtocol.excludedNinebotNUSServiceUUID
            ],
            excludedNameKeywords: Self.excludedNameKeywords,
            notifyCharacteristicUUIDs: preset.notifyCharacteristicUUIDs,
            writeCharacteristicUUIDs: preset.writeCharacteristicUUIDs,
            readCharacteristicUUIDs: [],
            preSubscribeAuthWrite: nil,
            isAlwaysPowered: cfg.isAlwaysPowered,
            gattSettleDelaySeconds: 0.1,
            requiresUnfilteredForegroundScan: true,
            silentWriteFlipTimeoutSeconds: 0.65
        )
    }

    // MARK: - Word-Boundary Brand & Variant Detection

    /// Returns `true` when the BLE device name clearly belongs to an APT / Anpei controller,
    /// enforcing strict word boundaries so generic names like `"USB Adapter A8"` are never matched.
    public static func looksLikeAPTBrand(deviceName: String) -> Bool {
        let upper = deviceName.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard !upper.isEmpty else { return false }
        if excludedNameKeywords.contains(where: { upper.contains($0) }) {
            return false
        }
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

    /// Infers an explicit protocol mode hint from known APT naming conventions (if unambiguous).
    /// Generic retail names like `"APT-F400"` or `"APT-F750"` return `nil` so `.auto` probes all variants.
    public static func explicitProtocolMode(forDeviceName deviceName: String) -> APTProtocolMode? {
        guard looksLikeAPTBrand(deviceName: deviceName) else { return nil }
        let upper = deviceName.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if upper.contains("NEOPOLO") {
            return .a8
        }
        let tokens = alphanumericTokens(upper)
        if tokens.contains("AUSI") || tokens.contains("APTAUSI") {
            return .ausi
        }
        if tokens.contains("A8") || tokens.contains("APTA8") || tokens.contains("NEW") || upper.contains("新版") {
            return .a8
        }
        return nil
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
        let matchesBrand = candidateNames.contains { Self.looksLikeAPTBrand(deviceName: $0) }
        let matchesCustom = !customKeywords.isEmpty && candidateNames.contains { upper in
            customKeywords.contains { !$0.isEmpty && upper.contains($0) }
        }
        guard matchesBrand || matchesCustom else {
            return 0
        }

        let hasKnownAPTService = normalizedServices.contains { Self.knownServiceUUIDSet.contains($0) }
        return hasKnownAPTService ? 90 : 80
    }

    // MARK: - MotorControllerDriver Lifecycle

    public func configure(profile: VehicleProfile) {
        let decoded = APTVehicleConfig.decode(from: profile, pluginID: pluginID)
        let clampedCirc = Self.clampCircumference(profile.calibration.circumferenceMeters)
        lock.withLock {
            let modeChanged = self.config.protocolMode != decoded.protocolMode
            let presetChanged = self.config.characteristicPreset != decoded.characteristicPreset
            self.config = decoded
            self.circumferenceMeters = clampedCirc
            if modeChanged {
                self.session.resetForSession(mode: decoded.protocolMode)
            } else {
                if presetChanged {
                    self.session.resetNotifyStreamsAndLock()
                }
                if var latest = self.session.latestTelemetry {
                    latest.speedKmh = APTProtocol.computeSpeedKmh(
                        rawRpm: latest.rawRpm,
                        circumferenceMeters: clampedCirc,
                        gearRatio: decoded.gearRatio,
                        speedCalibrationFactor: decoded.speedCalibrationFactor
                    )
                    self.session.latestTelemetry = latest
                }
            }
        }
    }

    public func initialHandshakeCommands() -> [Data] {
        lock.withLock { () -> [Data] in
            if session.usesA8(mode: config.protocolMode) {
                return [APTProtocol.a8InitPacket]
            }
            guard !session.binaryTiers.isEmpty else {
                return [APTProtocol.cmdRealtimeV5]
            }
            let tierIdx = min(session.activeTierIndex, session.binaryTiers.count - 1)
            return [session.binaryTiers[tierIdx].command]
        }
    }

    public func pollCommand(
        speedKmh: Double?,
        powerWatts: Double?,
        nowUptime: TimeInterval
    ) -> (command: Data, suggestedIntervalMs: Int)? {
        _ = speedKmh
        _ = powerWatts
        return lock.withLock { () -> (command: Data, suggestedIntervalMs: Int)? in
            let mode = config.protocolMode
            if session.tierStartedUptime == nil {
                session.tierStartedUptime = nowUptime
            }
            let started = session.tierStartedUptime ?? nowUptime
            let elapsed = max(0, nowUptime - started)

            if session.usesA8(mode: mode) {
                if mode == .auto && !session.tierLocked && elapsed >= Self.autoA8WindowSeconds {
                    session.autoTryingA8 = false
                    session.activeTierIndex = 0
                    session.tierStartedUptime = nowUptime
                    session.resetLegacyStreams()
                    guard let tier = session.binaryTiers.first else {
                        return (command: APTProtocol.cmdRealtimeV5, suggestedIntervalMs: APTProtocol.legacyV5PollIntervalMs)
                    }
                    return (command: tier.command, suggestedIntervalMs: tier.intervalMs)
                }

                if !session.tierLocked && !session.a8InitRetried && elapsed >= Self.a8InitRetrySeconds {
                    session.a8InitRetried = true
                    return (command: APTProtocol.a8InitPacket, suggestedIntervalMs: APTProtocol.a8InitDelayMs)
                }

                return (command: APTProtocol.a8RealtimePacket, suggestedIntervalMs: APTProtocol.a8PollIntervalMs)
            }

            if !session.tierLocked && session.binaryTiers.count > 1 && elapsed >= Self.binaryTierWindowSeconds {
                if mode == .auto && session.activeTierIndex + 1 >= session.binaryTiers.count {
                    session.autoTryingA8 = true
                    session.activeTierIndex = 0
                    session.tierStartedUptime = nowUptime
                    session.a8InitRetried = false
                    session.confirmedA8Layout = nil
                    session.confirmedA8FrameCount = 0
                    session.consecutiveA8LayoutMisses = 0
                    session.resetA8Streams()
                    return (command: APTProtocol.a8InitPacket, suggestedIntervalMs: APTProtocol.a8InitDelayMs)
                }
                session.activeTierIndex = (session.activeTierIndex + 1) % session.binaryTiers.count
                session.tierStartedUptime = nowUptime
                session.resetLegacyStreams()
            }

            guard !session.binaryTiers.isEmpty else {
                return (command: APTProtocol.cmdRealtimeV5, suggestedIntervalMs: APTProtocol.legacyV5PollIntervalMs)
            }
            let tierIdx = min(session.activeTierIndex, session.binaryTiers.count - 1)
            let tier = session.binaryTiers[tierIdx]
            return (command: tier.command, suggestedIntervalMs: tier.intervalMs)
        }
    }

    public func ingestNotification(
        data: Data,
        characteristicUUID: String,
        timestamp: Date,
        uptime: TimeInterval
    ) -> [TelemetryObservation] {
        let normalizedChar = Self.normalizeServiceUUID(characteristicUUID)
        if !normalizedChar.isEmpty && !Self.acceptedNotifyUUIDSet.contains(normalizedChar) {
            return []
        }

        let origin = TelemetryOrigin(domain: .controller, pluginID: pluginID, displayLabel: displayName)

        return lock.withLock { () -> [TelemetryObservation] in
            guard Self.acceptsNotifyCharacteristic(normalizedChar, for: config.characteristicPreset) else {
                return []
            }
            if let lockedUUID = session.lockedNotifyCharacteristicUUID, normalizedChar != lockedUUID {
                return []
            }
            guard session.ensureStream(for: normalizedChar) else {
                return []
            }

            let mode = config.protocolMode
            let snapshotCfg = config
            let snapshotCirc = circumferenceMeters
            let currentlyA8 = session.usesA8(mode: mode)

            if currentlyA8 || (mode == .auto && !session.tierLocked) {
                let a8Obs = ingestA8Locked(
                    data: data,
                    streamKey: normalizedChar,
                    origin: origin,
                    config: snapshotCfg,
                    circumferenceMeters: snapshotCirc,
                    timestamp: timestamp,
                    uptime: uptime
                )
                if !a8Obs.isEmpty {
                    session.autoTryingA8 = true
                    session.tierLocked = true
                    session.lockNotifyCharacteristicIfNeeded(normalizedChar)
                    return a8Obs
                }
                if currentlyA8 {
                    return []
                }
            }

            let legacyObs = ingestLegacyLocked(
                data: data,
                streamKey: normalizedChar,
                origin: origin,
                config: snapshotCfg,
                circumferenceMeters: snapshotCirc,
                timestamp: timestamp,
                uptime: uptime
            )
            if !legacyObs.isEmpty {
                session.lockNotifyCharacteristicIfNeeded(normalizedChar)
            }
            return legacyObs
        }
    }

    public func resetSession() {
        lock.withLock {
            session.resetForSession(mode: config.protocolMode)
        }
    }

    // MARK: - Locked Decode Paths

    private func ingestA8Locked(
        data: Data,
        streamKey: String,
        origin: TelemetryOrigin,
        config: APTVehicleConfig,
        circumferenceMeters: Double,
        timestamp: Date,
        uptime: TimeInterval
    ) -> [TelemetryObservation] {
        guard var stream = session.notifyStreams[streamKey] else { return [] }
        defer { session.notifyStreams[streamKey] = stream }

        let (frames, _) = stream.a8Accumulator.feed(data)
        guard !frames.isEmpty else { return [] }

        var observations: [TelemetryObservation] = []

        for frame in frames {
            guard frame.isRealtime else { continue }

            let resolvedSample: APTA8RealtimeSample?
            if let locked = session.confirmedA8Layout {
                if let direct = APTA8Codec.parseRealtimePayload(frame.payload, confirmedLayout: locked) {
                    session.consecutiveA8LayoutMisses = 0
                    session.confirmedA8FrameCount += 1
                    resolvedSample = direct
                } else if case .resolved(let recovered) = APTA8Codec.resolveRealtimePayload(frame.payload, confirmedLayout: nil) {
                    session.consecutiveA8LayoutMisses += 1
                    if session.consecutiveA8LayoutMisses >= 2 || session.confirmedA8FrameCount <= 1 {
                        session.confirmedA8Layout = APTA8Layout(
                            offset: recovered.offset,
                            isLittleEndian: recovered.isLittleEndian
                        )
                        session.confirmedA8FrameCount = 1
                        session.consecutiveA8LayoutMisses = 0
                        resolvedSample = recovered
                    } else {
                        resolvedSample = nil
                    }
                } else {
                    session.consecutiveA8LayoutMisses += 1
                    if session.consecutiveA8LayoutMisses >= 3 {
                        session.confirmedA8Layout = nil
                        session.confirmedA8FrameCount = 0
                        session.consecutiveA8LayoutMisses = 0
                    }
                    resolvedSample = nil
                }
            } else {
                switch APTA8Codec.resolveRealtimePayload(frame.payload, confirmedLayout: nil) {
                case .resolved(let discovered):
                    session.confirmedA8Layout = APTA8Layout(
                        offset: discovered.offset,
                        isLittleEndian: discovered.isLittleEndian
                    )
                    session.confirmedA8FrameCount = 1
                    session.consecutiveA8LayoutMisses = 0
                    stream.consecutiveAmbiguousA8Frames = 0
                    resolvedSample = discovered
                case .ambiguousSameOffsetTie(let fallbackBE):
                    // Genuine parked A8 realtime traffic (symmetric BE/LE tie): extend the probe
                    // window so `.auto` does not rotate away before the 3-frame tie-break completes.
                    if !session.tierLocked {
                        session.tierStartedUptime = uptime
                    }
                    stream.consecutiveAmbiguousA8Frames += 1
                    if stream.consecutiveAmbiguousA8Frames >= 3 {
                        session.confirmedA8Layout = APTA8Layout(
                            offset: fallbackBE.offset,
                            isLittleEndian: fallbackBE.isLittleEndian
                        )
                        session.confirmedA8FrameCount = 1
                        session.consecutiveA8LayoutMisses = 0
                        stream.consecutiveAmbiguousA8Frames = 0
                        resolvedSample = fallbackBE
                    } else {
                        resolvedSample = nil
                    }
                case .unparseable:
                    // Short echoes (e.g. CSV TX echo of 24 01 1B) or sentinel/corrupt frames must NOT
                    // refresh `tierStartedUptime` or advance the parked tie-break counter.
                    stream.consecutiveAmbiguousA8Frames = 0
                    resolvedSample = nil
                }
            }

            guard let sample = resolvedSample else { continue }

            let variant: APTProtocolVariant = frame.isBinary ? .a8Binary : .a8CSV
            let speedKmh = APTProtocol.computeSpeedKmh(
                rawRpm: sample.rawRpm,
                circumferenceMeters: circumferenceMeters,
                gearRatio: config.gearRatio,
                speedCalibrationFactor: config.speedCalibrationFactor
            )

            let telemetry = APTTelemetry(
                variant: variant,
                rawRpm: sample.rawRpm,
                motorRPM: abs(sample.rawRpm),
                speedKmh: speedKmh,
                busVoltageVolts: sample.voltageVolts,
                lineCurrentAmps: sample.busCurrentAmps,
                phaseCurrentAmps: sample.phaseCurrentAmps,
                controllerTempC: Double(sample.mosfetTempC),
                motorTempC: Double(sample.motorTempC),
                gear: sample.gear,
                brakeActive: sample.brakeActive,
                faultFlags: UInt32(sample.faultBits & 0x07FF),
                throttleVoltageVolts: sample.throttleVoltageVolts,
                statusBits: sample.statusBits,
                portBits: sample.portBits,
                iqRefRaw: sample.iqRefRaw,
                iqActRaw: sample.iqActRaw,
                idRefRaw: sample.idRefRaw,
                idActRaw: sample.idActRaw,
                updatedAt: timestamp.timeIntervalSince1970,
                uptime: uptime,
                rawFrameHex: frame.rawHex
            )

            session.detectedVariant = variant
            session.latestTelemetry = telemetry
            observations.append(makeObservation(
                telemetry: telemetry,
                origin: origin,
                config: config,
                timestamp: timestamp,
                uptime: uptime
            ))
        }

        return observations
    }

    private func ingestLegacyLocked(
        data: Data,
        streamKey: String,
        origin: TelemetryOrigin,
        config: APTVehicleConfig,
        circumferenceMeters: Double,
        timestamp: Date,
        uptime: TimeInterval
    ) -> [TelemetryObservation] {
        guard var stream = session.notifyStreams[streamKey] else { return [] }
        defer { session.notifyStreams[streamKey] = stream }

        let (frames, _) = stream.legacyAccumulator.feed(data)
        guard !frames.isEmpty else { return [] }

        let tierIdx = min(session.activeTierIndex, max(0, session.binaryTiers.count - 1))
        let variant: APTProtocolVariant = session.binaryTiers.isEmpty
            ? .legacyV5
            : session.binaryTiers[tierIdx].variant

        var observations: [TelemetryObservation] = []

        for rawFrame in frames {
            if stream.warmupFramesRemaining > 0 {
                stream.warmupFramesRemaining -= 1
                // Valid 0xDF frame arrived during warmup: keep the current binary tier alive so
                // slower BLE links do not rotate away before the 3 warmup frames complete.
                if !session.tierLocked {
                    session.tierStartedUptime = uptime
                }
                continue
            }

            guard let telemetry = APTLegacyCodec.parseRealtimeFrame(
                rawFrame,
                variant: variant,
                circumferenceMeters: circumferenceMeters,
                gearRatio: config.gearRatio,
                speedCalibrationFactor: config.speedCalibrationFactor,
                timestamp: timestamp.timeIntervalSince1970,
                uptime: uptime
            ) else {
                continue
            }

            session.tierLocked = true
            session.detectedVariant = variant
            session.latestTelemetry = telemetry
            observations.append(makeObservation(
                telemetry: telemetry,
                origin: origin,
                config: config,
                timestamp: timestamp,
                uptime: uptime
            ))
        }

        return observations
    }

    private func makeObservation(
        telemetry: APTTelemetry,
        origin: TelemetryOrigin,
        config: APTVehicleConfig,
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
                reason: isMovingOrPowered ? "常电 APT 控制器检测到转速或功率输出" : "常电 APT 控制器静止且无负载"
            )
        } else {
            powerEvidence = PowerEvidence(
                origin: origin,
                state: .on,
                tier: .ignitionSwitched,
                observedUptime: uptime,
                reason: "APT 控制器实时遥测帧活跃"
            )
        }

        var diag: [String: String] = [
            "apt.variant": telemetry.variant.rawValue,
            "apt.brake": telemetry.brakeActive ? "1" : "0",
            "apt.rawRpm": "\(telemetry.rawRpm)",
            "apt.rawFrameHex": telemetry.rawFrameHex
        ]
        if let thrV = telemetry.throttleVoltageVolts {
            diag["apt.throttleVolts"] = String(format: "%.2f", thrV)
        }
        if let status = telemetry.statusBits {
            diag["apt.statusBits"] = String(format: "0x%04X", status)
        }
        if let port = telemetry.portBits {
            diag["apt.portBits"] = String(format: "0x%04X", port)
        }
        if let iqAct = telemetry.iqActRaw {
            diag["apt.iqActRaw"] = "\(iqAct)"
        }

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
            controllerFaultFlags: telemetry.faultFlags,
            controllerGear: telemetry.gear,
            batteryVoltageVolts: telemetry.busVoltageVolts,
            powerEvidence: powerEvidence,
            diagnostics: diag
        )
    }

    // MARK: - Helpers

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

    private static func acceptsNotifyCharacteristic(
        _ normalizedChar: String,
        for preset: APTCharacteristicPreset
    ) -> Bool {
        if normalizedChar.isEmpty {
            return true
        }
        switch preset {
        case .auto:
            return acceptedNotifyUUIDSet.contains(normalizedChar)
        case .ffe0SplitFFE2, .ffe0SharedFFE1:
            return normalizedChar == APTProtocol.ffe1CharacteristicUUIDString
        case .ff00SplitFF02, .ff00SharedFF01:
            return normalizedChar == APTProtocol.ff01CharacteristicUUIDString
        case .fff0SplitFFF2, .fff0SharedFFF1:
            return normalizedChar == APTProtocol.fff1CharacteristicUUIDString
        case .fe400001:
            return normalizedChar == APTProtocol.fe40NotifyCharacteristicUUIDString
        }
    }

    private static func normalizeServiceUUID(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if trimmed.count == 4 {
            return "0000\(trimmed)-0000-1000-8000-00805F9B34FB"
        }
        if trimmed.count == 8,
           trimmed.unicodeScalars.allSatisfy({
               ($0.value >= 48 && $0.value <= 57) || ($0.value >= 65 && $0.value <= 70)
           }) {
            return "\(trimmed)-0000-1000-8000-00805F9B34FB"
        }
        return trimmed
    }
}
