// SPDX-License-Identifier: GPL-3.0-or-later
// Clean-room LuXing (陆行) EM02 / EM2APP Slot 4 SmartBMSDriver implementation.

import ERideDomain
import Foundation

/// Slot 4 (`SmartBMSDriver`) implementation for LuXing (陆行) EM02 / EM2APP metering modules
/// (`FFE0`, Notify `FFE1`, Write `FFE2` with `FFE1` fallback, strictly read-only Modbus RTU FC `0x03`).
public final class LuxingBMSDriver: SmartBMSDriver, @unchecked Sendable {
    public static let pluginID = "battery.luxing_bms"

    public static let settingsDescriptor = PluginSettingsDescriptor(
        pluginID: pluginID,
        slotKind: .batteryAndRange,
        displayName: "LuXing / 陆行 EM02 电量计",
        summary: "FFE0/FFE1/FFE2 Modbus FC03 只读电芯、SOC 与中继 BMS 遥测",
        supportsBLEScanning: true,
        supportsDedicatedSettingsSheet: false
    )

    public static let minRequestIntervalSeconds: TimeInterval = 0.3
    public static let requestTimeoutSeconds: TimeInterval = 1.5

    /// Cross-vendor exclusion keywords (explicitly includes `CJ01` which shares `FFE0`
    /// with an incompatible register map).
    public static let excludedNameKeywords: [String] = [
        "CJ01",
        "JK-", "JIKONG", "JK_",
        "ANT-", "ANT_", "ANTBMS",
        "DALY", "DL-", "DL_", "DLBMS",
        "JBD", "XIAOXIANG",
        "LB-", "LB_", "LINGBO", "LBMC", "X260",
        "FARD", "FARDRIVER", "FD-", "FD_", "YQ", "YUANQU", "YUNQU", "CONTROLDM",
        "NINEBOT", "NB-", "NB_", "SEGWAY", "MISCOOTER", "M365",
        "OPENCAN", "SLCAN", "GVRET"
    ]

    public let pluginID: String = LuxingBMSDriver.pluginID
    public let displayName: String = "LuXing / 陆行 EM02 电量计"
    public let commandGuard: any CommandGuardPolicy = LuxingBMSCommandGuardPolicy()

    private enum PollStep: Int, Equatable, Sendable {
        case realtime = 0
        case relay = 1
        case cycles = 2

        var command: Data {
            switch self {
            case .realtime: return LuxingBMSProtocol.realtimeCommand
            case .relay: return LuxingBMSProtocol.relayCommand
            case .cycles: return LuxingBMSProtocol.cyclesCommand
            }
        }

        var expectedByteCount: Int {
            switch self {
            case .realtime: return LuxingBMSProtocol.realtimeByteCount
            case .relay: return LuxingBMSProtocol.relayByteCount
            case .cycles: return LuxingBMSProtocol.cyclesByteCount
            }
        }
    }

    private struct SessionState {
        var stepIndex: PollStep = .realtime
        var pendingStep: PollStep?
        var pendingSentUptime: TimeInterval?
        var lastCommandSentUptime: TimeInterval?
        var lastCompletedUptime: TimeInterval?
        var lastRealtimeCompleteUptime: TimeInterval?
        var lastRelayUptime: TimeInterval?
        var lastCyclesUptime: TimeInterval?
        var cycleCounter: Int = 0
        var hasReceivedValidDataFrame: Bool = false

        var latestRealtime: LuxingBMSRealtimeReading?
        var latestRelay: LuxingBMSRelayReading?
        var latestCycles: LuxingBMSCyclesReading?
        var cachedRelayBrand: String?
        var cachedRelayName: String?
        var cachedCycleCount: Int?
        var lastExceptionCode: UInt8?
        var lastDiagnosticMessage: String?

        mutating func reset() {
            self = SessionState()
        }
    }

    private let lock = NSLock()
    private var config: LuxingBMSConfig
    private var accumulator = LuxingBMSFrameAccumulator()
    private var sessionState = SessionState()

    public init(config: LuxingBMSConfig = LuxingBMSConfig()) { self.config = config }

    public var currentConfig: LuxingBMSConfig { lock.withLock { config } }
    public var lastRealtime: LuxingBMSRealtimeReading? { lock.withLock { sessionState.latestRealtime } }
    public var lastRelay: LuxingBMSRelayReading? { lock.withLock { sessionState.latestRelay } }
    public var lastCycles: LuxingBMSCyclesReading? { lock.withLock { sessionState.latestCycles } }
    public var hasReceivedLiveFrame: Bool { lock.withLock { sessionState.hasReceivedValidDataFrame } }
    public var lastExceptionCode: UInt8? { lock.withLock { sessionState.lastExceptionCode } }
    public var lastDiagnosticMessage: String? { lock.withLock { sessionState.lastDiagnosticMessage } }
    public var bufferedByteCount: Int { lock.withLock { accumulator.bufferedByteCount } }
    public var defaultPollIntervalMs: Int { lock.withLock { config.pollIntervalMs } }

    public var frameStats: (validFrames: Int, exceptionFrames: Int, checksumErrors: Int, droppedBytes: Int) {
        lock.withLock { (accumulator.validFrames, accumulator.exceptionFrames, accumulator.checksumErrors, accumulator.droppedBytes) }
    }

    public var currentBMSTelemetrySummary: BMSTelemetrySummary? {
        lock.withLock {
            guard sessionState.hasReceivedValidDataFrame, let reading = sessionState.latestRealtime else { return nil }
            return makeBMSTelemetrySummaryLocked(reading: reading)
        }
    }

    public var linkProfile: BLELinkProfile {
        BLELinkProfile(
            slotID: .batteryBMS,
            pluginID: pluginID,
            serviceUUIDs: [LuxingBMSProtocol.serviceUUIDString],
            excludedServiceUUIDs: [
                LuxingBMSProtocol.excludedNordicNUSServiceUUID,
                LuxingBMSProtocol.excludedNinebotNUSServiceUUID
            ],
            excludedNameKeywords: Self.excludedNameKeywords,
            notifyCharacteristicUUIDs: [LuxingBMSProtocol.notifyCharacteristicUUIDString],
            writeCharacteristicUUIDs: [LuxingBMSProtocol.writeCharacteristicUUIDString],
            readCharacteristicUUIDs: [],
            preSubscribeAuthWrite: nil,
            isAlwaysPowered: false,
            gattSettleDelaySeconds: 0.1,
            requiresUnfilteredForegroundScan: false,
            silentWriteFlipTimeoutSeconds: 2.5,
            additionalChannels: [
                BLEGATTChannel(
                    serviceUUID: LuxingBMSProtocol.serviceUUIDString,
                    writeCharacteristicUUID: LuxingBMSProtocol.fallbackWriteCharacteristicUUIDString,
                    notifyCharacteristicUUID: LuxingBMSProtocol.notifyCharacteristicUUIDString
                )
            ]
        )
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
            if LuxingBMSProtocol.isExcludedDeviceName(upper) {
                return 0
            }
            if Self.excludedNameKeywords.contains(where: { upper.contains($0) }) {
                return 0
            }
        }

        if let boundPeripheralID, boundPeripheralID == peripheral.id {
            return 100
        }

        let hasFFE0 = normalizedServices.contains(LuxingBMSProtocol.serviceUUIDString)
            || normalizedServices.contains("FFE0")

        if candidateNames.contains(where: { LuxingBMSProtocol.looksLikeLuxingDeviceName($0) }) {
            return hasFFE0 ? 95 : 85
        }

        let customKeywords = lock.withLock { config.whitelistedNameKeywords }
        let matchesCustom = candidateNames.contains { upper in
            customKeywords.contains { !$0.isEmpty && upper.contains($0) }
        }
        guard matchesCustom else {
            return 0
        }
        return hasFFE0 ? 90 : 80
    }

    public func configure(profile: VehicleProfile) {
        let decoded = LuxingBMSConfig.decode(from: profile, pluginID: pluginID)
        lock.withLock {
            self.config = decoded
            if var latest = sessionState.latestRealtime {
                let mappedCurrent = LuxingBMSProtocol.applyPolarity(
                    latest.rawCurrentAmps,
                    invertPolarity: decoded.invertCurrentPolarity
                )
                latest.dischargeCurrentAmps = mappedCurrent
                latest.dischargePowerWatts = LuxingBMSProtocol.computeDischargePower(
                    packVoltageVolts: latest.packVoltageVolts,
                    dischargeCurrentAmps: mappedCurrent
                )
                sessionState.latestRealtime = latest
            }
        }
    }

    public func initialHandshakeCommands() -> [Data] {
        lock.withLock {
            accumulator.reset()
            sessionState.stepIndex = .realtime
            sessionState.pendingStep = .realtime
            sessionState.pendingSentUptime = nil
            sessionState.lastCommandSentUptime = nil
            sessionState.lastCompletedUptime = nil
            sessionState.lastRealtimeCompleteUptime = nil
            sessionState.lastRelayUptime = nil
            sessionState.lastCyclesUptime = nil
            sessionState.cycleCounter = 0
            let cmd = LuxingBMSProtocol.realtimeCommand
            guard LuxingBMSProtocol.isPermittedReadOnlyCommand(cmd) else { return [] }
            return [cmd]
        }
    }

    public func pollCommand(nowUptime: TimeInterval) -> Data? {
        guard nowUptime.isFinite else { return nil }
        return lock.withLock {
            if sessionState.pendingStep != nil {
                guard let sentAt = sessionState.pendingSentUptime else {
                    // Anchor timeout clock when the pending command originated from `initialHandshakeCommands()`.
                    sessionState.pendingSentUptime = nowUptime
                    sessionState.lastCommandSentUptime = nowUptime
                    return nil
                }
                if nowUptime < sentAt {
                    sessionState.pendingSentUptime = nowUptime
                    return nil
                }
                guard (nowUptime - sentAt) >= Self.requestTimeoutSeconds else {
                    return nil
                }

                // Clear incomplete / corrupt bytes from the timed-out exchange before issuing the next read.
                accumulator.reset()
                if !sessionState.hasReceivedValidDataFrame {
                    sessionState.pendingStep = .realtime
                    sessionState.pendingSentUptime = nowUptime
                    sessionState.lastCommandSentUptime = nowUptime
                    let cmd = LuxingBMSProtocol.realtimeCommand
                    guard LuxingBMSProtocol.isPermittedReadOnlyCommand(cmd) else { return nil }
                    return cmd
                }

                // Data is already flowing: skip the timed-out block and advance rotation.
                completePendingAdvanceLocked(uptime: nowUptime)
            }

            if let pacingRef = sessionState.lastCommandSentUptime ?? sessionState.lastCompletedUptime,
               nowUptime >= pacingRef,
               (nowUptime - pacingRef) < Self.minRequestIntervalSeconds {
                return nil
            }

            let current = sessionState.stepIndex
            sessionState.pendingStep = current
            sessionState.pendingSentUptime = nowUptime
            sessionState.lastCommandSentUptime = nowUptime
            let cmd = current.command
            guard LuxingBMSProtocol.isPermittedReadOnlyCommand(cmd) else { return nil }
            return cmd
        }
    }

    public func ingestNotification(
        data: Data,
        characteristicUUID: String,
        timestamp: Date,
        uptime: TimeInterval
    ) -> [TelemetryObservation] {
        let normalizedChar = Self.normalizeServiceUUID(characteristicUUID)
        if !normalizedChar.isEmpty,
           normalizedChar != LuxingBMSProtocol.notifyCharacteristicUUIDString {
            return []
        }

        let origin = TelemetryOrigin(domain: .batteryBMS, pluginID: pluginID, displayLabel: displayName)
        return lock.withLock {
            let expectedByteCount = sessionState.pendingStep?.expectedByteCount
            let frames = accumulator.feed(data, expectedByteCount: expectedByteCount)

            if frames.isEmpty {
                if sessionState.pendingStep != nil,
                   sessionState.pendingSentUptime == nil,
                   uptime.isFinite {
                    sessionState.pendingSentUptime = uptime
                }
                return []
            }

            var observations: [TelemetryObservation] = []
            for frameData in frames {
                guard let decoded = LuxingBMSProtocol.parseFrame(
                    frameData,
                    invertCurrentPolarity: config.invertCurrentPolarity
                ) else {
                    continue
                }

                switch decoded {
                case .realtime(let reading):
                    if !sessionState.hasReceivedValidDataFrame {
                        guard reading.hasPlausibleVoltage else { continue }
                    }

                    if reading.hasLiveElectricalReading {
                        sessionState.hasReceivedValidDataFrame = true
                        sessionState.latestRealtime = reading
                        sessionState.lastDiagnosticMessage = nil
                        if sessionState.pendingStep?.expectedByteCount == LuxingBMSProtocol.realtimeByteCount {
                            completePendingAdvanceLocked(uptime: uptime)
                        }
                        observations.append(
                            makeObservationLocked(
                                reading: reading,
                                origin: origin,
                                timestamp: timestamp,
                                uptime: uptime
                            )
                        )
                    } else {
                        // Sentinel-only / static-capacity-only realtime frame after lock:
                        // overwrite cached live fields cleanly and advance rotation, but MUST NOT emit
                        // a live TelemetryObservation so `GenericBatteryClient`'s watchdog stays honest.
                        sessionState.latestRealtime = reading
                        if sessionState.pendingStep?.expectedByteCount == LuxingBMSProtocol.realtimeByteCount {
                            completePendingAdvanceLocked(uptime: uptime)
                        }
                    }

                case .relay(let relay):
                    sessionState.latestRelay = relay
                    sessionState.cachedRelayBrand = relay.brandName
                    sessionState.cachedRelayName = relay.relayName
                    sessionState.lastRelayUptime = uptime
                    if sessionState.pendingStep?.expectedByteCount == LuxingBMSProtocol.relayByteCount {
                        completePendingAdvanceLocked(uptime: uptime)
                    }
                    // Metadata-only block never emits a standalone observation; if coalesced with a live
                    // realtime frame in this same chunk, enrich that live observation with the fresh metadata.
                    if let lastIdx = observations.indices.last,
                       let latest = sessionState.latestRealtime,
                       latest.hasLiveElectricalReading {
                        observations[lastIdx] = makeObservationLocked(
                            reading: latest,
                            origin: origin,
                            timestamp: timestamp,
                            uptime: uptime
                        )
                    }

                case .cycles(let cycles):
                    sessionState.latestCycles = cycles
                    if sessionState.hasReceivedValidDataFrame {
                        sessionState.cachedCycleCount = cycles.cycleCount
                    }
                    sessionState.lastCyclesUptime = uptime
                    if sessionState.pendingStep?.expectedByteCount == LuxingBMSProtocol.cyclesByteCount {
                        completePendingAdvanceLocked(uptime: uptime)
                    }
                    if let lastIdx = observations.indices.last,
                       let latest = sessionState.latestRealtime,
                       latest.hasLiveElectricalReading {
                        observations[lastIdx] = makeObservationLocked(
                            reading: latest,
                            origin: origin,
                            timestamp: timestamp,
                            uptime: uptime
                        )
                    }

                case .info:
                    // Pacing-only block: consumed cleanly without altering telemetry or watchdog liveness.
                    break

                case .modbusException(let code):
                    handleModbusExceptionLocked(code: code, uptime: uptime)
                }
            }

            return observations
        }
    }

    public func ingestAdvertisement(
        _ peripheral: BLEDiscoveredPeripheral,
        uptime: TimeInterval
    ) -> TelemetryObservation? {
        _ = peripheral
        _ = uptime
        return nil
    }

    public func resetSession() {
        lock.withLock {
            accumulator.reset()
            sessionState.reset()
        }
    }

    // MARK: - Rotation, Metadata & Observation Builders (Lock Held)

    private func handleModbusExceptionLocked(code: UInt8, uptime: TimeInterval) {
        sessionState.lastExceptionCode = code
        guard let active = sessionState.pendingStep else { return }
        if active == .realtime && !sessionState.hasReceivedValidDataFrame {
            sessionState.lastDiagnosticMessage = String(
                format: "陆行电量计实时数据块返回 Modbus 异常 0x%02X",
                code
            )
            sessionState.pendingStep = nil
            sessionState.pendingSentUptime = nil
        } else {
            completePendingAdvanceLocked(uptime: uptime)
        }
    }

    private func completePendingAdvanceLocked(uptime: TimeInterval) {
        guard let finished = sessionState.pendingStep else { return }
        sessionState.pendingStep = nil
        sessionState.pendingSentUptime = nil
        sessionState.lastCompletedUptime = uptime

        if finished == .realtime {
            sessionState.cycleCounter += 1
            sessionState.lastRealtimeCompleteUptime = uptime
            sessionState.stepIndex = nextStepAfterRealtimeLocked()
        } else {
            sessionState.stepIndex = .realtime
        }
    }

    private func nextStepAfterRealtimeLocked() -> PollStep {
        let cycle = sessionState.cycleCounter
        if cycle <= 2 && (sessionState.lastRelayUptime == nil || sessionState.lastCyclesUptime == nil) {
            if sessionState.lastRelayUptime == nil && sessionState.lastCyclesUptime == nil {
                return (cycle % 2 == 1) ? .relay : .cycles
            }
            return (sessionState.lastRelayUptime == nil) ? .relay : .cycles
        }
        if cycle % 5 == 0 {
            let relayRef = sessionState.lastRelayUptime
            let cyclesRef = sessionState.lastCyclesUptime
            if relayRef == nil && cyclesRef == nil {
                return (cycle % 10 == 0) ? .cycles : .relay
            }
            guard let relayTime = relayRef else { return .relay }
            guard let cyclesTime = cyclesRef else { return .cycles }
            return (relayTime <= cyclesTime) ? .relay : .cycles
        }
        return .realtime
    }

    private func resolvedProtocolLabelAndModelLocked() -> (protocolLabel: String, deviceModel: String?) {
        let nonSelfBrand = (sessionState.cachedRelayBrand != "陆行电量计") ? sessionState.cachedRelayBrand : nil
        let relayLabel = nonSelfBrand ?? sessionState.cachedRelayName
        let protocolLabel: String
        if let label = relayLabel, !label.isEmpty {
            protocolLabel = "陆行电量计（中继：\(label)）"
        } else {
            protocolLabel = "陆行电量计"
        }
        let deviceModel = sessionState.cachedRelayName ?? nonSelfBrand
        return (protocolLabel, deviceModel)
    }

    private func makeBMSTelemetrySummaryLocked(reading: LuxingBMSRealtimeReading) -> BMSTelemetrySummary {
        let meta = resolvedProtocolLabelAndModelLocked()
        return BMSTelemetrySummary(
            cellCount: reading.cellCount,
            cellVoltagesVolts: reading.cellVoltagesVolts,
            minCellVolts: reading.minCellVoltageVolts,
            maxCellVolts: reading.maxCellVoltageVolts,
            deltaCellMillivolts: reading.deltaCellMillivolts,
            remainingCapacityAh: reading.remainingCapacityAh,
            designCapacityAh: reading.designCapacityAh,
            cycleCount: sessionState.cachedCycleCount,
            sohPercent: nil,
            cellTemperaturesC: reading.cellTemperaturesC,
            mosfetTempC: reading.mosfetTempC,
            chargeMosfetOn: nil,
            dischargeMosfetOn: nil,
            balancingActive: nil,
            faultCode: 0,
            faultSummary: nil,
            protocolLabel: meta.protocolLabel,
            deviceModel: meta.deviceModel,
            firmwareVersion: nil
        )
    }

    private func makeObservationLocked(
        reading: LuxingBMSRealtimeReading,
        origin: TelemetryOrigin,
        timestamp: Date,
        uptime: TimeInterval
    ) -> TelemetryObservation {
        let summary = makeBMSTelemetrySummaryLocked(reading: reading)
        var diag: [String: String] = [
            "luxing.block": "realtime",
            "luxing.protocolLabel": summary.protocolLabel ?? "陆行电量计",
            "luxing.activeCells": "\(reading.cellVoltagesVolts.count)",
            "luxing.polarityConvention": config.invertCurrentPolarity
                ? "lineCurrentAmps:+charge/-discharge(inverted);luxing.rawCurrentAmps:+discharge/-charge"
                : "lineCurrentAmps:+discharge/-charge;luxing.rawCurrentAmps:+discharge/-charge"
        ]
        if let cellCount = reading.cellCount { diag["luxing.cellCount"] = "\(cellCount)" }
        if let rawCurrent = reading.rawCurrentAmps { diag["luxing.rawCurrentAmps"] = String(format: "%.2f", rawCurrent) }
        if let minV = reading.minCellVoltageVolts { diag["luxing.minCellV"] = String(format: "%.3f", minV) }
        if let maxV = reading.maxCellVoltageVolts { diag["luxing.maxCellV"] = String(format: "%.3f", maxV) }
        if let deltaMv = reading.deltaCellMillivolts { diag["luxing.deltaCellMv"] = "\(deltaMv)" }
        if let mosTemp = reading.mosfetTempC { diag["luxing.mosfetTempC"] = String(format: "%.1f", mosTemp) }
        if let maxCellTemp = reading.cellTemperaturesC.max() { diag["luxing.maxCellTempC"] = String(format: "%.1f", maxCellTemp) }
        if let designAh = reading.designCapacityAh { diag["luxing.designAh"] = String(format: "%.1f", designAh) }
        if let remAh = reading.remainingCapacityAh { diag["luxing.remainingAh"] = String(format: "%.2f", remAh) }
        if let cycles = sessionState.cachedCycleCount { diag["luxing.cycles"] = "\(cycles)" }
        if let relayBrand = sessionState.cachedRelayBrand { diag["luxing.relayBrand"] = relayBrand }
        if let relayName = sessionState.cachedRelayName { diag["luxing.relayName"] = relayName }

        return TelemetryObservation(
            origin: origin,
            observedUptime: uptime,
            timestamp: timestamp,
            lineCurrentAmps: reading.dischargeCurrentAmps,
            powerWatts: reading.dischargePowerWatts,
            controllerTempC: reading.mosfetTempC ?? reading.cellTemperaturesC.max(),
            batteryPercent: reading.socPercent,
            batteryVoltageVolts: reading.packVoltageVolts,
            powerEvidence: nil,
            diagnostics: diag,
            bmsSummary: summary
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
