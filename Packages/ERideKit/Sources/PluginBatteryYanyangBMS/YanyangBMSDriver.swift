// SPDX-License-Identifier: GPL-3.0-or-later
// Clean-room Yanyang / Heltec Modbus Smart BMS Slot 4 SmartBMSDriver implementation.

import ERideDomain
import Foundation

/// Slot 4 (`SmartBMSDriver`) implementation for Yanyang / Heltec Modbus-RTU Smart BMS
/// (`FFE0`/`FFE1`/`FFE2` with multi-channel fallbacks `FFE0:FFE1`, `FFF0`, `FF00`).
public final class YanyangBMSDriver: SmartBMSDriver, @unchecked Sendable {
    public static let pluginID = "battery.yanyang_bms"

    public static let settingsDescriptor = PluginSettingsDescriptor(
        pluginID: pluginID,
        slotKind: .batteryAndRange,
        displayName: "YYBMS / 彦阳智能 BMS",
        summary: "FFE0/FFE1/FFE2 (兼容 FFF0/FF00) Modbus RTU 0x03 只读遥测与自动分段回退",
        supportsBLEScanning: true,
        supportsDedicatedSettingsSheet: false
    )

    public static let excludedNameKeywords: [String] = [
        "JK-", "JK_", "JIKONG",
        "ANT-", "ANT_", "ANTBMS",
        "DL-", "DL_", "DLBMS", "DALY", "DALYBMS",
        "JBD", "XIAOXIANG",
        "LB-", "LB_", "LINGBO", "LBMC", "X260", "凌博",
        "FARD", "FARDRIVER", "FD-", "FD_", "YQ", "YUANQU", "YUNQU", "CONTROLDM",
        "NINEBOT", "NB-", "NB_", "SEGWAY", "MISCOOTER", "M365",
        "OPENCAN", "SLCAN", "GVRET",
        "EM2APP", "EM02", "CJ01",
        "BLUEBABE", "LANBAO", "TIANPOWER", "TPBMS"
    ]

    public let pluginID: String = YanyangBMSDriver.pluginID
    public let displayName: String = "YYBMS / 彦阳智能 BMS"
    public let commandGuard: any CommandGuardPolicy = YanyangBMSCommandGuardPolicy()

    private struct SessionState {
        var pendingQuery: YanyangQueryKind?
        var pendingQuerySentUptime: TimeInterval?
        var lastStepActivityUptime: TimeInterval?
        var stepQueue: [YanyangQueryKind] = []
        var cycleCounter: Int = 0
        var lastCycleStartUptime: TimeInterval?
        var knownCellCount: Int?
        var hasReceivedValidDataFrame: Bool = false
        var hwTypeReceived: Bool = false
        var splitSocTempCap: Bool = false
        var splitStatusFault: Bool = false
        var lastModbusExceptionCode: UInt8?
        var lastDiagnosticMessage: String?

        var latestFrameTag: String = ""
        var latestPack: YanyangPackReading?
        var latestSocTempCap: YanyangSocTempCapReading?
        var latestCells: YanyangCellsReading?
        var latestStatusFault: YanyangStatusFaultReading?
        var latestBalancing: YanyangBalancingReading?

        var cellCount: Int?
        var batteryType: UInt8?
        var packVoltageVolts: Double?
        var rawCurrentAmps: Double?
        var dischargeCurrentAmps: Double?
        var dischargePowerWatts: Double?
        var reportedPowerWatts: Double?

        var socPercent: Double?
        var sohPercent: Double?
        var designCapacityAh: Double?
        var remainingCapacityAh: Double?
        var balancerTempC: Double?
        var mosRawTempC: Double?
        var mosfetTempC: Double?
        var cellTemperaturesC: [Double] = []

        var cellVoltagesVolts: [Double] = []
        var minCellVolts: Double?
        var maxCellVolts: Double?
        var deltaCellMillivolts: Int?

        var runState1: UInt32?
        var chargeMosfetOn: Bool?
        var dischargeMosfetOn: Bool?
        var warningsRaw: UInt32?
        var effectiveFaultCode: UInt64 = 0
        var faultSummary: String?

        var balancingMask: UInt32?
        var balancingActive: Bool?
        var deviceModel: String?

        var resolvedProtocolLabel: String {
            if let model = deviceModel, !model.isEmpty { return "彦阳 YYBMS (\(model))" }
            return "彦阳 YYBMS (Modbus)"
        }

        mutating func reset() { self = SessionState() }
    }

    private let lock = NSLock()
    private var config: YanyangBMSConfig
    private var accumulator = YanyangBMSFrameAccumulator()
    private var sessionState = SessionState()

    public init(config: YanyangBMSConfig = YanyangBMSConfig()) { self.config = config }

    public var currentConfig: YanyangBMSConfig { lock.withLock { config } }
    public var pollCycleIntervalMs: Int { lock.withLock { config.pollIntervalMs } }
    /// Tick cadence (500ms) for `GenericBatteryClient` to advance single-in-flight sequential steps;
    /// full poll cycles remain paced by `config.pollIntervalMs` (`500...10_000` ms).
    public var defaultPollIntervalMs: Int { lock.withLock { min(config.pollIntervalMs, YanyangBMSProtocol.pollTickIntervalMs) } }
    public var pendingQuery: YanyangQueryKind? { lock.withLock { sessionState.pendingQuery } }
    public var isSplitSocTempCapActive: Bool { lock.withLock { sessionState.splitSocTempCap } }
    public var isSplitStatusFaultActive: Bool { lock.withLock { sessionState.splitStatusFault } }
    public var lastModbusExceptionCode: UInt8? { lock.withLock { sessionState.lastModbusExceptionCode } }
    public var lastDiagnosticMessage: String? { lock.withLock { sessionState.lastDiagnosticMessage } }
    public var lastPackReading: YanyangPackReading? { lock.withLock { sessionState.latestPack } }
    public var lastSocTempCapReading: YanyangSocTempCapReading? { lock.withLock { sessionState.latestSocTempCap } }
    public var lastCellsReading: YanyangCellsReading? { lock.withLock { sessionState.latestCells } }
    public var lastStatusFaultReading: YanyangStatusFaultReading? { lock.withLock { sessionState.latestStatusFault } }
    public var lastBalancingReading: YanyangBalancingReading? { lock.withLock { sessionState.latestBalancing } }
    public var lastDeviceModel: String? { lock.withLock { sessionState.deviceModel } }
    public var frameStats: (validFrames: Int, validExceptionFrames: Int, checksumErrors: Int, droppedBytes: Int) {
        lock.withLock { (accumulator.validFrames, accumulator.validExceptionFrames, accumulator.checksumErrors, accumulator.droppedBytes) }
    }

    public var linkProfile: BLELinkProfile {
        BLELinkProfile(
            slotID: .batteryBMS,
            pluginID: pluginID,
            serviceUUIDs: [YanyangBMSProtocol.serviceUUIDString],
            excludedServiceUUIDs: [YanyangBMSProtocol.excludedNordicNUSServiceUUID, YanyangBMSProtocol.excludedNinebotNUSServiceUUID],
            excludedNameKeywords: Self.excludedNameKeywords,
            notifyCharacteristicUUIDs: [YanyangBMSProtocol.notifyUUIDString],
            writeCharacteristicUUIDs: [YanyangBMSProtocol.writeUUIDString],
            readCharacteristicUUIDs: [],
            preSubscribeAuthWrite: nil,
            isAlwaysPowered: false,
            gattSettleDelaySeconds: 0.1,
            requiresUnfilteredForegroundScan: false,
            silentWriteFlipTimeoutSeconds: 2.5,
            additionalChannels: [
                BLEGATTChannel(serviceUUID: YanyangBMSProtocol.serviceUUIDString, writeCharacteristicUUID: YanyangBMSProtocol.notifyUUIDString, notifyCharacteristicUUID: YanyangBMSProtocol.notifyUUIDString),
                BLEGATTChannel(serviceUUID: YanyangBMSProtocol.fff0ServiceUUIDString, writeCharacteristicUUID: YanyangBMSProtocol.fff2WriteUUIDString, notifyCharacteristicUUID: YanyangBMSProtocol.fff1NotifyUUIDString),
                BLEGATTChannel(serviceUUID: YanyangBMSProtocol.ff00ServiceUUIDString, writeCharacteristicUUID: YanyangBMSProtocol.ff02WriteUUIDString, notifyCharacteristicUUID: YanyangBMSProtocol.ff01NotifyUUIDString)
            ]
        )
    }

    public func matchConfidence(for peripheral: BLEDiscoveredPeripheral, boundPeripheralID: UUID?) -> Int {
        let normalizedServices = Set(peripheral.advertisedServiceUUIDs.map(Self.normalizeServiceUUID))
        if normalizedServices.contains(where: { $0.hasPrefix("6E400001") }) { return 0 }

        let rawCandidateNames = [peripheral.name, peripheral.localName ?? ""]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        for raw in rawCandidateNames {
            let upper = raw.uppercased()
            if Self.excludedNameKeywords.contains(where: { upper.contains($0) }) { return 0 }
            let tokens = Set(upper.split { !$0.isLetter && !$0.isNumber }.map(String.init))
            if upper == "LB" || upper.hasPrefix("LB") || tokens.contains("LB") { return 0 }
            if upper == "FD" || upper.hasPrefix("FD") || tokens.contains("FD") { return 0 }
            if upper == "ANT" || tokens.contains("ANT") || upper.hasPrefix("HBB") { return 0 }
        }

        if let boundPeripheralID, boundPeripheralID == peripheral.id { return 100 }

        let hasFFE0 = normalizedServices.contains(YanyangBMSProtocol.serviceUUIDString) || normalizedServices.contains("FFE0")
        let hasCandidateService = hasFFE0
            || normalizedServices.contains(YanyangBMSProtocol.fff0ServiceUUIDString) || normalizedServices.contains("FFF0")
            || normalizedServices.contains(YanyangBMSProtocol.ff00ServiceUUIDString) || normalizedServices.contains("FF00")

        var bestScore = 0
        let customKeywords = lock.withLock { config.whitelistedNameKeywords }
        for raw in rawCandidateNames {
            let upper = raw.uppercased()
            if upper.hasPrefix("YY-") || upper.hasPrefix("YY_") || upper.contains("YYBMS")
                || upper.contains("YANYANG") || upper.contains("YYBCU") || raw.contains("彦阳") {
                bestScore = max(bestScore, hasFFE0 ? 95 : (hasCandidateService ? 90 : 85))
            } else if upper.contains("HELTEC") || upper.hasPrefix("HT-S") {
                bestScore = max(bestScore, hasFFE0 ? 85 : 75)
            } else if upper.hasPrefix("NIU_") && hasFFE0 {
                bestScore = max(bestScore, 65)
            } else if customKeywords.contains(where: { !$0.isEmpty && upper.contains($0) }) {
                bestScore = max(bestScore, hasCandidateService ? 90 : 80)
            }
        }
        return bestScore
    }

    public func configure(profile: VehicleProfile) {
        let decoded = YanyangBMSConfig.decode(from: profile, pluginID: pluginID)
        lock.withLock {
            self.config = decoded
            if let raw = sessionState.rawCurrentAmps {
                let mapped = YanyangBMSProtocol.applyPolarity(raw, invertPolarity: decoded.invertCurrentPolarity)
                sessionState.dischargeCurrentAmps = mapped
                sessionState.dischargePowerWatts = YanyangBMSProtocol.computeDischargePower(packVoltageVolts: sessionState.packVoltageVolts, dischargeCurrentAmps: mapped)
            }
        }
    }

    public func initialHandshakeCommands() -> [Data] {
        lock.withLock {
            accumulator.reset()
            sessionState.stepQueue.removeAll(keepingCapacity: true)
            enqueueSocTempCapSteps()
            enqueueStatusFaultSteps()
            sessionState.stepQueue.append(.balancing)
            if !sessionState.hwTypeReceived { sessionState.stepQueue.append(.hwType) }
            sessionState.pendingQuery = .pack
            sessionState.pendingQuerySentUptime = nil
            sessionState.lastStepActivityUptime = nil
            sessionState.cycleCounter = 0
            sessionState.lastCycleStartUptime = nil
            return [YanyangBMSProtocol.packCommand]
        }
    }

    public func pollCommand(nowUptime: TimeInterval) -> Data? {
        guard nowUptime.isFinite else { return nil }
        return lock.withLock {
            // 1. Single-in-flight guard: wait up to 1.5s before retrying/advancing so 9600-bps UART never collides.
            if let active = sessionState.pendingQuery {
                guard let sentAt = sessionState.pendingQuerySentUptime else {
                    sessionState.pendingQuerySentUptime = nowUptime
                    sessionState.lastStepActivityUptime = sessionState.lastStepActivityUptime ?? nowUptime
                    sessionState.lastCycleStartUptime = sessionState.lastCycleStartUptime ?? nowUptime
                    return nil
                }
                guard max(0.0, nowUptime - sentAt) + 1e-9 >= YanyangBMSProtocol.inFlightTimeoutSeconds else { return nil }
                if !sessionState.hasReceivedValidDataFrame {
                    sessionState.pendingQuery = .pack
                    sessionState.pendingQuerySentUptime = nowUptime
                    sessionState.lastStepActivityUptime = nowUptime
                    return YanyangBMSProtocol.packCommand
                }
                sessionState.pendingQuery = nil
                sessionState.pendingQuerySentUptime = nil
                if active == .hwType { sessionState.hwTypeReceived = true }
            }

            // 2. Continue remaining queued steps in the current poll cycle (spaced by >= 0.15s).
            if !sessionState.stepQueue.isEmpty {
                if let lastActivity = sessionState.lastStepActivityUptime {
                    guard max(0.0, nowUptime - lastActivity) + 1e-9 >= YanyangBMSProtocol.minInterStepSpacingSeconds else { return nil }
                }
                sessionState.lastCycleStartUptime = sessionState.lastCycleStartUptime ?? nowUptime
                let next = sessionState.stepQueue.removeFirst()
                sessionState.pendingQuery = next
                sessionState.pendingQuerySentUptime = nowUptime
                sessionState.lastStepActivityUptime = nowUptime
                return next.commandData
            }

            // 3. Start a fresh cycle once `config.pollIntervalMs` has elapsed since the previous cycle began.
            let cycleIntervalSec = TimeInterval(config.pollIntervalMs) / 1000.0
            if let cycleRef = sessionState.lastCycleStartUptime {
                guard max(0.0, nowUptime - cycleRef) + 1e-9 >= cycleIntervalSec else { return nil }
                sessionState.cycleCounter += 1
            } else {
                sessionState.cycleCounter = 0
            }

            sessionState.lastCycleStartUptime = nowUptime
            enqueueSocTempCapSteps()
            if sessionState.cycleCounter == 0 || sessionState.cycleCounter % 2 == 0 {
                if let count = sessionState.knownCellCount, (3...32).contains(count) {
                    sessionState.stepQueue.append(.cells(count))
                }
                enqueueStatusFaultSteps()
                sessionState.stepQueue.append(.balancing)
            }
            if !sessionState.hwTypeReceived && sessionState.cycleCounter <= 2 {
                sessionState.stepQueue.append(.hwType)
            }

            sessionState.pendingQuery = .pack
            sessionState.pendingQuerySentUptime = nowUptime
            sessionState.lastStepActivityUptime = nowUptime
            return YanyangBMSProtocol.packCommand
        }
    }

    public func ingestNotification(data: Data, characteristicUUID: String, timestamp: Date, uptime: TimeInterval) -> [TelemetryObservation] {
        guard notifyCharacteristicMatches(characteristicUUID) else { return [] }
        let (frames, snapshotCfg) = lock.withLock { (accumulator.feed(data), config) }
        guard !frames.isEmpty else { return [] }

        let origin = TelemetryOrigin(domain: .batteryBMS, pluginID: pluginID, displayLabel: displayName)
        var observations: [TelemetryObservation] = []
        for frame in frames {
            let obs: TelemetryObservation? = lock.withLock {
                switch frame {
                case .modbusException(let code, _):
                    handleModbusException(code: code, uptime: uptime)
                    return nil
                case .holdingRegisters(let payload, _):
                    guard dispatchValidPayload(payload, config: snapshotCfg, uptime: uptime) else { return nil }
                    return makeMergedObservation(origin: origin, config: snapshotCfg, timestamp: timestamp, uptime: uptime)
                }
            }
            if let obs { observations.append(obs) }
        }
        return observations
    }

    public func ingestAdvertisement(_ peripheral: BLEDiscoveredPeripheral, uptime: TimeInterval) -> TelemetryObservation? {
        _ = peripheral; _ = uptime; return nil
    }

    public func resetSession() {
        lock.withLock { accumulator.reset(); sessionState.reset() }
    }

    // MARK: - Internal Polling & Payload Dispatch (Locked)

    private func enqueueSocTempCapSteps() {
        if sessionState.splitSocTempCap {
            sessionState.stepQueue.append(.tempsOnly); sessionState.stepQueue.append(.capSocOnly)
        } else {
            sessionState.stepQueue.append(.socTempCap)
        }
    }

    private func enqueueStatusFaultSteps() {
        if sessionState.splitStatusFault {
            sessionState.stepQueue.append(.runStateOnly); sessionState.stepQueue.append(.warningsOnly)
        } else {
            sessionState.stepQueue.append(.statusFault)
        }
    }

    private func handleModbusException(code: UInt8, uptime: TimeInterval) {
        sessionState.lastModbusExceptionCode = code
        if uptime.isFinite { sessionState.lastStepActivityUptime = uptime }
        guard let active = sessionState.pendingQuery else { return }
        sessionState.pendingQuery = nil
        sessionState.pendingQuerySentUptime = nil

        switch active {
        case .socTempCap:
            if !sessionState.splitSocTempCap {
                sessionState.splitSocTempCap = true
                sessionState.stepQueue.removeAll { $0 == .socTempCap }
                sessionState.stepQueue.insert(contentsOf: [.tempsOnly, .capSocOnly], at: 0)
                sessionState.lastDiagnosticMessage = String(format: "彦阳 BMS 寄存器 112..120 返回异常 0x%02X，已自动切换为分段读取", code)
            }
        case .statusFault:
            if !sessionState.splitStatusFault {
                sessionState.splitStatusFault = true
                sessionState.stepQueue.removeAll { $0 == .statusFault }
                sessionState.stepQueue.insert(contentsOf: [.runStateOnly, .warningsOnly], at: 0)
                sessionState.lastDiagnosticMessage = String(format: "彦阳 BMS 寄存器 152..157 返回异常 0x%02X，已自动切换为分段读取", code)
            }
        case .hwType:
            sessionState.hwTypeReceived = true
        default:
            break
        }
    }

    private func dispatchValidPayload(_ payload: [UInt8], config: YanyangBMSConfig, uptime: TimeInterval) -> Bool {
        if let expected = sessionState.pendingQuery, expected.expectedByteCount == payload.count {
            if applyPayload(payload, as: expected, config: config, uptime: uptime, isFallback: false) {
                sessionState.pendingQuery = nil
                sessionState.pendingQuerySentUptime = nil
                if uptime.isFinite {
                    sessionState.lastStepActivityUptime = uptime
                    sessionState.lastCycleStartUptime = sessionState.lastCycleStartUptime ?? uptime
                }
                return true
            }
        }

        // Fallback matching by payload byteCount + plausibility (for delayed or direct offline frames).
        var fallbackApplied = false
        switch payload.count {
        case 12:
            if applyPayload(payload, as: .pack, config: config, uptime: uptime, isFallback: true) {
                if sessionState.pendingQuery == .pack { sessionState.pendingQuery = nil; sessionState.pendingQuerySentUptime = nil }
                fallbackApplied = true
            }
        case 18:
            if applyPayload(payload, as: .socTempCap, config: config, uptime: uptime, isFallback: true) {
                if sessionState.pendingQuery == .socTempCap { sessionState.pendingQuery = nil; sessionState.pendingQuerySentUptime = nil }
                fallbackApplied = true
            }
        case 6:
            if applyPayload(payload, as: .capSocOnly, config: config, uptime: uptime, isFallback: true) {
                if sessionState.pendingQuery == .capSocOnly { sessionState.pendingQuery = nil; sessionState.pendingQuerySentUptime = nil }
                fallbackApplied = true
            } else if let cells = sessionState.knownCellCount, cells == 3, YanyangBMSProtocol.looksLikeCellVoltages(payload) {
                fallbackApplied = applyPayload(payload, as: .cells(3), config: config, uptime: uptime, isFallback: true)
            }
        case 26:
            if let cells = sessionState.knownCellCount, cells == 13, YanyangBMSProtocol.looksLikeCellVoltages(payload) {
                fallbackApplied = applyPayload(payload, as: .cells(13), config: config, uptime: uptime, isFallback: true)
            } else {
                fallbackApplied = applyPayload(payload, as: .hwType, config: config, uptime: uptime, isFallback: true)
            }
        default:
            if let cells = sessionState.knownCellCount, payload.count == cells * 2, YanyangBMSProtocol.looksLikeCellVoltages(payload) {
                fallbackApplied = applyPayload(payload, as: .cells(cells), config: config, uptime: uptime, isFallback: true)
            }
        }
        if fallbackApplied, uptime.isFinite {
            sessionState.lastStepActivityUptime = uptime
            sessionState.lastCycleStartUptime = sessionState.lastCycleStartUptime ?? uptime
        }
        return fallbackApplied
    }

    private func applyPayload(_ payload: [UInt8], as query: YanyangQueryKind, config: YanyangBMSConfig, uptime: TimeInterval, isFallback: Bool) -> Bool {
        switch query {
        case .pack:
            guard let pack = YanyangBMSProtocol.decodePack(payload, invertCurrentPolarity: config.invertCurrentPolarity) else { return false }
            sessionState.latestPack = pack; sessionState.latestFrameTag = query.frameTag
            sessionState.knownCellCount = pack.cellCount; sessionState.cellCount = pack.cellCount
            sessionState.batteryType = pack.batteryType; sessionState.packVoltageVolts = pack.packVoltageVolts
            sessionState.rawCurrentAmps = pack.rawCurrentAmps; sessionState.dischargeCurrentAmps = pack.dischargeCurrentAmps
            sessionState.dischargePowerWatts = pack.dischargePowerWatts; sessionState.reportedPowerWatts = pack.reportedPowerWatts
            sessionState.hasReceivedValidDataFrame = true
            if sessionState.cycleCounter == 0 && !sessionState.stepQueue.contains(where: { if case .cells = $0 { return true }; return false }) {
                let insertAt = sessionState.stepQueue.firstIndex(where: { $0 == .socTempCap || $0 == .capSocOnly }).map { $0 + 1 } ?? 0
                sessionState.stepQueue.insert(.cells(pack.cellCount), at: min(insertAt, sessionState.stepQueue.count))
            }
            if uptime.isFinite, sessionState.lastCycleStartUptime == nil { sessionState.lastCycleStartUptime = uptime }
            return true
        case .socTempCap:
            guard let r = YanyangBMSProtocol.decodeSocTempCap(payload) else { return false }
            sessionState.latestSocTempCap = r; sessionState.latestFrameTag = query.frameTag
            applyTemperatureReading(r.temperatures); applyCapSocReading(r.capacityAndSoc)
            sessionState.hasReceivedValidDataFrame = true
            return true
        case .tempsOnly:
            guard let temps = YanyangBMSProtocol.decodeTempsOnly(payload) else { return false }
            sessionState.latestFrameTag = query.frameTag; applyTemperatureReading(temps)
            sessionState.hasReceivedValidDataFrame = true
            return true
        case .capSocOnly:
            guard let capSoc = YanyangBMSProtocol.decodeCapSocOnly(payload) else { return false }
            sessionState.latestFrameTag = query.frameTag; applyCapSocReading(capSoc)
            sessionState.hasReceivedValidDataFrame = true
            return true
        case .cells(let count):
            guard let cells = YanyangBMSProtocol.decodeCells(payload, expectedCount: count) else { return false }
            sessionState.latestCells = cells; sessionState.latestFrameTag = query.frameTag
            sessionState.cellCount = sessionState.cellCount ?? cells.cellVoltagesVolts.count
            sessionState.cellVoltagesVolts = cells.cellVoltagesVolts
            sessionState.minCellVolts = cells.minCellVolts; sessionState.maxCellVolts = cells.maxCellVolts
            sessionState.deltaCellMillivolts = cells.deltaCellMillivolts; sessionState.hasReceivedValidDataFrame = true
            return true
        case .statusFault:
            guard let sf = YanyangBMSProtocol.decodeStatusFault(payload) else { return false }
            sessionState.latestStatusFault = sf; sessionState.latestFrameTag = query.frameTag
            applyRunStateReading(sf.runState); applyWarningsReading(sf.warnings)
            sessionState.hasReceivedValidDataFrame = true
            return true
        case .runStateOnly:
            guard let rs = YanyangBMSProtocol.decodeRunStateOnly(payload) else { return false }
            sessionState.latestFrameTag = query.frameTag; applyRunStateReading(rs)
            sessionState.hasReceivedValidDataFrame = true
            return true
        case .warningsOnly:
            guard let warn = YanyangBMSProtocol.decodeWarningsOnly(payload) else { return false }
            sessionState.latestFrameTag = query.frameTag; applyWarningsReading(warn)
            sessionState.hasReceivedValidDataFrame = true
            return true
        case .balancing:
            guard let bal = YanyangBMSProtocol.decodeBalancing(payload) else { return false }
            sessionState.latestBalancing = bal; sessionState.latestFrameTag = query.frameTag
            sessionState.balancingMask = bal.mask; sessionState.balancingActive = bal.balancingActive
            sessionState.hasReceivedValidDataFrame = true
            return true
        case .hwType:
            guard let hw = YanyangBMSProtocol.decodeHwType(payload) else { return false }
            if isFallback && hw.deviceModel.isEmpty { return false }
            sessionState.hwTypeReceived = true; sessionState.hasReceivedValidDataFrame = true
            if !hw.deviceModel.isEmpty {
                sessionState.deviceModel = hw.deviceModel; sessionState.latestFrameTag = query.frameTag; return true
            }
            sessionState.pendingQuery = nil; sessionState.pendingQuerySentUptime = nil
            if uptime.isFinite { sessionState.lastStepActivityUptime = uptime }
            return false
        }
    }

    private func applyTemperatureReading(_ temps: YanyangTempReading) {
        if let bal = temps.balancerTempC { sessionState.balancerTempC = bal }
        if let mosRaw = temps.mosRawTempC { sessionState.mosRawTempC = mosRaw }
        if let mos = temps.mosfetTempC { sessionState.mosfetTempC = mos }
        if !temps.cellTemperaturesC.isEmpty { sessionState.cellTemperaturesC = temps.cellTemperaturesC }
    }

    private func applyCapSocReading(_ capSoc: YanyangCapSocReading) {
        sessionState.socPercent = capSoc.socPercent; sessionState.sohPercent = capSoc.sohPercent
        if let design = capSoc.designCapacityAh { sessionState.designCapacityAh = design }
        if let rem = capSoc.remainingCapacityAh { sessionState.remainingCapacityAh = rem }
    }

    private func applyRunStateReading(_ rs: YanyangRunStateReading) {
        sessionState.runState1 = rs.runState1
        sessionState.chargeMosfetOn = rs.chargeMosfetOn
        sessionState.dischargeMosfetOn = rs.dischargeMosfetOn
    }

    private func applyWarningsReading(_ warn: YanyangWarningsReading) {
        sessionState.warningsRaw = warn.warningsRaw
        sessionState.effectiveFaultCode = warn.effectiveFaultCode
        sessionState.faultSummary = warn.faultSummary
    }

    private func makeMergedObservation(origin: TelemetryOrigin, config: YanyangBMSConfig, timestamp: Date, uptime: TimeInterval) -> TelemetryObservation {
        var diag: [String: String] = [
            "yanyang.protocol": "modbus_rtu_fc03",
            "yanyang.protocolLabel": sessionState.resolvedProtocolLabel,
            "yanyang.frameType": sessionState.latestFrameTag,
            "yanyang.splitSocTempCap": sessionState.splitSocTempCap ? "1" : "0",
            "yanyang.splitStatusFault": sessionState.splitStatusFault ? "1" : "0",
            "yanyang.polarityConvention": config.invertCurrentPolarity
                ? "lineCurrentAmps:+charge/-discharge(inverted);yanyang.rawCurrentAmps:+discharge/-charge"
                : "lineCurrentAmps:+discharge/-charge;yanyang.rawCurrentAmps:+discharge/-charge"
        ]
        if let cells = sessionState.cellCount { diag["yanyang.cellCount"] = "\(cells)" }
        if let batType = sessionState.batteryType { diag["yanyang.batteryType"] = "\(batType)" }
        if let rawI = sessionState.rawCurrentAmps { diag["yanyang.rawCurrentAmps"] = String(format: "%.2f", rawI) }
        if let repW = sessionState.reportedPowerWatts { diag["yanyang.reportedPowerW"] = String(format: "%.0f", repW) }
        if let soh = sessionState.sohPercent { diag["yanyang.sohPercent"] = String(format: "%.0f", soh) }
        if let design = sessionState.designCapacityAh { diag["yanyang.designAh"] = String(format: "%.1f", design) }
        if let rem = sessionState.remainingCapacityAh { diag["yanyang.remainingAh"] = String(format: "%.1f", rem) }
        if let mos = sessionState.mosfetTempC { diag["yanyang.mosTempC"] = String(format: "%.1f", mos) }
        if let bal = sessionState.balancerTempC { diag["yanyang.balancerTempC"] = String(format: "%.1f", bal) }
        for (idx, tempC) in sessionState.cellTemperaturesC.enumerated() { diag["yanyang.temp\(idx + 1)C"] = String(format: "%.1f", tempC) }
        if let minV = sessionState.minCellVolts { diag["yanyang.minCellV"] = String(format: "%.3f", minV) }
        if let maxV = sessionState.maxCellVolts { diag["yanyang.maxCellV"] = String(format: "%.3f", maxV) }
        if let delta = sessionState.deltaCellMillivolts { diag["yanyang.deltaCellMv"] = "\(delta)" }
        if let rs = sessionState.runState1 { diag["yanyang.runState1"] = String(format: "0x%08X", rs) }
        if let chg = sessionState.chargeMosfetOn { diag["yanyang.chargingMOSFET"] = chg ? "1" : "0" }
        if let dsg = sessionState.dischargeMosfetOn { diag["yanyang.dischargingMOSFET"] = dsg ? "1" : "0" }
        if let warnRaw = sessionState.warningsRaw { diag["yanyang.warningsRaw"] = String(format: "0x%08X", warnRaw) }
        if let summary = sessionState.faultSummary { diag["yanyang.faultSummary"] = summary }
        if let balMask = sessionState.balancingMask { diag["yanyang.balancingMask"] = String(format: "0x%08X", balMask) }
        if let balActive = sessionState.balancingActive { diag["yanyang.balancingActive"] = balActive ? "1" : "0" }
        if let model = sessionState.deviceModel, !model.isEmpty { diag["yanyang.deviceModel"] = model }
        if let exCode = sessionState.lastModbusExceptionCode { diag["yanyang.lastException"] = String(format: "0x%02X", exCode) }
        if let msg = sessionState.lastDiagnosticMessage, !msg.isEmpty { diag["yanyang.lastDiagnostic"] = msg }

        let bmsSummary = BMSTelemetrySummary(
            cellCount: sessionState.cellCount, cellVoltagesVolts: sessionState.cellVoltagesVolts,
            minCellVolts: sessionState.minCellVolts, maxCellVolts: sessionState.maxCellVolts,
            deltaCellMillivolts: sessionState.deltaCellMillivolts, remainingCapacityAh: sessionState.remainingCapacityAh,
            designCapacityAh: sessionState.designCapacityAh, cycleCount: nil, sohPercent: sessionState.sohPercent,
            cellTemperaturesC: sessionState.cellTemperaturesC, mosfetTempC: sessionState.mosfetTempC,
            chargeMosfetOn: sessionState.chargeMosfetOn, dischargeMosfetOn: sessionState.dischargeMosfetOn,
            balancingActive: sessionState.balancingActive, faultCode: sessionState.effectiveFaultCode,
            faultSummary: sessionState.faultSummary, protocolLabel: sessionState.resolvedProtocolLabel,
            deviceModel: sessionState.deviceModel, firmwareVersion: nil
        )

        return TelemetryObservation(
            origin: origin, observedUptime: uptime, timestamp: timestamp,
            lineCurrentAmps: sessionState.dischargeCurrentAmps, powerWatts: sessionState.dischargePowerWatts,
            controllerTempC: sessionState.mosfetTempC ?? sessionState.cellTemperaturesC.max(),
            batteryPercent: sessionState.socPercent, batteryVoltageVolts: sessionState.packVoltageVolts,
            powerEvidence: nil, diagnostics: diag, bmsSummary: bmsSummary
        )
    }

    private static func normalizeServiceUUID(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        return trimmed.count == 4 ? "0000\(trimmed)-0000-1000-8000-00805F9B34FB" : trimmed
    }
}
