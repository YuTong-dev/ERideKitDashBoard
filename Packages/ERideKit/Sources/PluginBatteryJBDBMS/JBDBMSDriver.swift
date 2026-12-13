// SPDX-License-Identifier: GPL-3.0-or-later
// Clean-room JBD / Jiabaida / Xiaoxiang Smart BMS Slot 4 SmartBMSDriver implementation.

import ERideDomain
import Foundation

/// Slot 4 (`SmartBMSDriver`) implementation for JBD / Jiabaida / Xiaoxiang / LLT / Overkill Solar Smart BMS
/// (`FF00`/`FF01`/`FF02`, `0xDD 0xA5` read-only telemetry).
public final class JBDBMSDriver: SmartBMSDriver, @unchecked Sendable {
    public static let pluginID = "battery.jbd_bms"

    public static let settingsDescriptor = PluginSettingsDescriptor(
        pluginID: pluginID,
        slotKind: .batteryAndRange,
        displayName: "JBD / 嘉佰达·小象智能 BMS",
        summary: "FF00/FF01/FF02 DD A5 只读电芯、大电流与 SOC 遥测",
        supportsBLEScanning: true,
        supportsDedicatedSettingsSheet: false
    )

    public static let excludedNameKeywords: [String] = [
        "JK-", "JK_", "JIKONG",
        "ANT-", "ANT_", "ANTBMS",
        "DL-", "DL_", "DLBMS", "DALY", "DALYBMS",
        "TP_", "TP-", "TIANPOWER",
        "YY-", "YANYANG",
        "LB-", "LB_", "LINGBO", "LBMC", "X260", "凌博",
        "FARD", "FARDRIVER", "FD-", "FD_", "YQ", "YUANQU", "YUNQU", "CONTROLDM",
        "APT-", "APT_",
        "NINEBOT", "NB-", "NB_", "SEGWAY", "MISCOOTER", "M365",
        "OPENCAN", "SLCAN", "GVRET"
    ]

    public static let defaultWhitelistedNameKeywords: [String] = [
        "JBD-", "JBD_", "JBDBMS",
        "XIAOXIANG", "JIABAIDA", "嘉佰达", "小象",
        "LLT-", "LLT_", "LLTBMS", "LLTPOWER",
        "OVERKILL",
        "TITAN-", "TITAN_", "TITANBMS",
        "SBL-", "SBL_"
    ]

    public let pluginID: String = JBDBMSDriver.pluginID
    public let displayName: String = "JBD / 嘉佰达·小象智能 BMS"
    public let commandGuard: any CommandGuardPolicy = JBDBMSCommandGuardPolicy()

    private struct SessionState {
        var pollCycleCount: Int = 0
        var latestFrameTag: String = ""

        var latestBasicInfo: JBDBMSBasicInfoReading?
        var latestCellVoltages: JBDBMSCellVoltagesReading?
        var latestHardwareVersion: JBDBMSHardwareVersionReading?
        var latestErrorReply: JBDBMSErrorReply?

        var packVoltageVolts: Double?
        var rawCurrentAmps: Double?
        var dischargeCurrentAmps: Double?
        var dischargePowerWatts: Double?
        var socPercent: Double?

        var remainingCapacityAh: Double?
        var designCapacityAh: Double?
        var cycleCount: Int?
        var productionDate: String?
        var balanceMask: UInt32 = 0
        var balancingActive: Bool?
        var protectionCode: UInt16 = 0
        var activeFaults: [String] = []
        var faultSummary: String?
        var softwareVersion: String?
        var chargeMosfetOn: Bool?
        var dischargeMosfetOn: Bool?
        var cellCount: Int?
        var temperaturesC: [Double] = []
        var isHighCurrentScale: Bool = false

        var cellVoltagesVolts: [Double] = []
        var minCellVoltageVolts: Double?
        var maxCellVoltageVolts: Double?
        var minCellIndex: Int?
        var maxCellIndex: Int?
        var averageCellVoltageVolts: Double?
        var deltaCellMillivolts: Int?

        var hardwareModel: String?

        mutating func reset() {
            self = SessionState()
        }
    }

    private let lock = NSLock()
    private var config: JBDBMSConfig
    private var accumulator = JBDBMSFrameAccumulator()
    private var sessionState = SessionState()

    public init(config: JBDBMSConfig = JBDBMSConfig()) {
        self.config = config
    }

    public var currentConfig: JBDBMSConfig {
        lock.withLock { config }
    }

    public var lastBasicInfo: JBDBMSBasicInfoReading? {
        lock.withLock { sessionState.latestBasicInfo }
    }

    public var lastCellVoltages: JBDBMSCellVoltagesReading? {
        lock.withLock { sessionState.latestCellVoltages }
    }

    public var lastHardwareVersion: JBDBMSHardwareVersionReading? {
        lock.withLock { sessionState.latestHardwareVersion }
    }

    public var lastErrorReply: JBDBMSErrorReply? {
        lock.withLock { sessionState.latestErrorReply }
    }

    public var frameStats: (validFrames: Int, checksumErrors: Int) {
        lock.withLock { (accumulator.validFrames, accumulator.checksumErrors) }
    }

    public var errorStatusFrames: Int {
        lock.withLock { accumulator.errorStatusFrames }
    }

    public var defaultPollIntervalMs: Int {
        lock.withLock { config.pollIntervalMs }
    }

    public var linkProfile: BLELinkProfile {
        BLELinkProfile(
            slotID: .batteryBMS,
            pluginID: pluginID,
            serviceUUIDs: [JBDBMSProtocol.serviceUUIDString],
            excludedServiceUUIDs: [
                JBDBMSProtocol.excludedNordicNUSServiceUUID,
                JBDBMSProtocol.excludedNinebotNUSServiceUUID
            ],
            excludedNameKeywords: Self.excludedNameKeywords,
            notifyCharacteristicUUIDs: [JBDBMSProtocol.notifyCharacteristicUUIDString],
            writeCharacteristicUUIDs: [JBDBMSProtocol.writeCharacteristicUUIDString],
            readCharacteristicUUIDs: [],
            preSubscribeAuthWrite: nil,
            isAlwaysPowered: false,
            gattSettleDelaySeconds: 0.1,
            requiresUnfilteredForegroundScan: false,
            silentWriteFlipTimeoutSeconds: 2.5
        )
    }

    public func matchConfidence(for peripheral: BLEDiscoveredPeripheral, boundPeripheralID: UUID?) -> Int {
        let normalizedServices = Set(peripheral.advertisedServiceUUIDs.map(Self.normalizeServiceUUID))
        if normalizedServices.contains(where: { $0.hasPrefix("6E400001") }) {
            return 0
        }

        let hasFF00 = normalizedServices.contains(JBDBMSProtocol.serviceUUIDString)
            || normalizedServices.contains("FF00")
        let hasFFE0 = normalizedServices.contains(JBDBMSProtocol.ffe0ServiceUUIDString)
            || normalizedServices.contains("FFE0")
        let hasFFF0 = normalizedServices.contains(JBDBMSProtocol.fff0ServiceUUIDString)
            || normalizedServices.contains("FFF0")
        if (hasFFE0 || hasFFF0) && !hasFF00 {
            return 0
        }

        let candidateNames = [peripheral.name, peripheral.localName ?? ""]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() }
            .filter { !$0.isEmpty }

        for upper in candidateNames {
            if Self.excludedNameKeywords.contains(where: { upper.contains($0) }) {
                return 0
            }
            let tokens = Set(upper.split { !$0.isLetter && !$0.isNumber }.map(String.init))
            if upper == "LB" || upper.hasPrefix("LB") || tokens.contains("LB") { return 0 }
            if upper == "FD" || upper.hasPrefix("FD") || tokens.contains("FD") { return 0 }
            if upper == "ANT" || tokens.contains("ANT") { return 0 }
        }

        if let boundPeripheralID, boundPeripheralID == peripheral.id {
            return 100
        }

        let customKeywords = lock.withLock { config.whitelistedNameKeywords }
        let whitelist = Self.defaultWhitelistedNameKeywords + customKeywords
        let matchesWhitelist = candidateNames.contains { upper in
            if upper == "JBD" || upper.hasPrefix("JBD")
                || upper == "LLT" || upper.hasPrefix("LLT")
                || upper.hasPrefix("TITAN") || upper.hasPrefix("SBL") {
                return true
            }
            return whitelist.contains { !$0.isEmpty && upper.contains($0) }
        }
        guard matchesWhitelist else {
            return 0
        }

        return hasFF00 ? 90 : 80
    }

    public func configure(profile: VehicleProfile) {
        let decoded = JBDBMSConfig.decode(from: profile, pluginID: pluginID)
        lock.withLock {
            self.config = decoded
            if let raw = sessionState.rawCurrentAmps {
                let mapped = JBDBMSProtocol.applyPolarity(raw, invertPolarity: decoded.invertCurrentPolarity)
                sessionState.dischargeCurrentAmps = mapped
                sessionState.dischargePowerWatts = JBDBMSProtocol.computeDischargePower(
                    packVoltageVolts: sessionState.packVoltageVolts,
                    dischargeCurrentAmps: mapped
                )
            }
        }
    }

    public func initialHandshakeCommands() -> [Data] {
        [
            JBDBMSProtocol.queryBasicInfo,
            JBDBMSProtocol.queryHardwareVersion
        ]
    }

    public func pollCommand(nowUptime: TimeInterval) -> Data? {
        _ = nowUptime
        return JBDBMSProtocol.queryBasicInfo
    }

    public func pollCommands(nowUptime: TimeInterval) -> [Data] {
        _ = nowUptime
        return lock.withLock {
            let cycle = sessionState.pollCycleCount
            sessionState.pollCycleCount &+= 1
            let cellEvery = max(1, config.cellPollEveryNCycles)
            if cycle % cellEvery == 0 {
                return [JBDBMSProtocol.queryBasicInfo, JBDBMSProtocol.queryCellVoltages]
            }
            return [JBDBMSProtocol.queryBasicInfo]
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
           normalizedChar != JBDBMSProtocol.notifyCharacteristicUUIDString {
            return []
        }

        let (frames, snapshotCfg) = lock.withLock {
            (accumulator.feed(data), config)
        }
        guard !frames.isEmpty else { return [] }

        let origin = TelemetryOrigin(domain: .batteryBMS, pluginID: pluginID, displayLabel: displayName)
        var observations: [TelemetryObservation] = []

        for frameData in frames {
            let obs: TelemetryObservation? = lock.withLock {
                guard let decoded = JBDBMSProtocol.parseFrame(
                    frameData,
                    invertCurrentPolarity: snapshotCfg.invertCurrentPolarity
                ) else {
                    return nil
                }

                switch decoded {
                case .basicInfo(let reading):
                    applyBasicInfo(reading)
                    return makeMergedObservation(
                        origin: origin,
                        config: snapshotCfg,
                        timestamp: timestamp,
                        uptime: uptime
                    )

                case .cellVoltages(let reading):
                    applyCellVoltages(reading)
                    return makeMergedObservation(
                        origin: origin,
                        config: snapshotCfg,
                        timestamp: timestamp,
                        uptime: uptime
                    )

                case .hardwareVersion(let reading):
                    applyHardwareVersion(reading)
                    return makeMergedObservation(
                        origin: origin,
                        config: snapshotCfg,
                        timestamp: timestamp,
                        uptime: uptime
                    )

                case .commandError(let errReply):
                    sessionState.latestErrorReply = errReply
                    return nil
                }
            }

            if let obs {
                observations.append(obs)
            }
        }

        return observations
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

    private func applyBasicInfo(_ reading: JBDBMSBasicInfoReading) {
        sessionState.latestBasicInfo = reading
        sessionState.latestFrameTag = "0x03"
        if let v = reading.packVoltageVolts { sessionState.packVoltageVolts = v }
        sessionState.rawCurrentAmps = reading.rawCurrentAmps
        sessionState.dischargeCurrentAmps = reading.dischargeCurrentAmps
        sessionState.dischargePowerWatts = reading.dischargePowerWatts
        if let soc = reading.socPercent { sessionState.socPercent = soc }
        if let rem = reading.remainingCapacityAh { sessionState.remainingCapacityAh = rem }
        if let des = reading.designCapacityAh { sessionState.designCapacityAh = des }
        if let cycles = reading.cycleCount { sessionState.cycleCount = cycles }
        if let date = reading.productionDate { sessionState.productionDate = date }
        sessionState.balanceMask = reading.balanceMask
        sessionState.balancingActive = reading.balancingActive
        sessionState.protectionCode = reading.protectionCode
        sessionState.activeFaults = reading.activeFaults
        sessionState.faultSummary = reading.faultSummary
        sessionState.softwareVersion = reading.softwareVersion
        sessionState.chargeMosfetOn = reading.chargeMosfetOn
        sessionState.dischargeMosfetOn = reading.dischargeMosfetOn
        if let n = reading.cellCount { sessionState.cellCount = n }
        sessionState.temperaturesC = reading.temperaturesC
        sessionState.isHighCurrentScale = reading.isHighCurrentScale
    }

    private func applyCellVoltages(_ reading: JBDBMSCellVoltagesReading) {
        sessionState.latestCellVoltages = reading
        sessionState.latestFrameTag = "0x04"
        sessionState.cellVoltagesVolts = reading.cellVoltagesVolts
        sessionState.minCellVoltageVolts = reading.minCellVoltageVolts
        sessionState.maxCellVoltageVolts = reading.maxCellVoltageVolts
        sessionState.minCellIndex = reading.minCellIndex
        sessionState.maxCellIndex = reading.maxCellIndex
        sessionState.averageCellVoltageVolts = reading.averageCellVoltageVolts
        sessionState.deltaCellMillivolts = reading.deltaCellMillivolts
        if sessionState.cellCount == nil, !reading.cellVoltagesVolts.isEmpty {
            sessionState.cellCount = reading.cellVoltagesVolts.count
        }
    }

    private func applyHardwareVersion(_ reading: JBDBMSHardwareVersionReading) {
        sessionState.latestHardwareVersion = reading
        sessionState.latestFrameTag = "0x05"
        if !reading.hardwareModel.isEmpty {
            sessionState.hardwareModel = reading.hardwareModel
        }
    }

    private func makeMergedObservation(
        origin: TelemetryOrigin,
        config: JBDBMSConfig,
        timestamp: Date,
        uptime: TimeInterval
    ) -> TelemetryObservation {
        let protocolLabel: String
        if let sw = sessionState.softwareVersion, !sw.isEmpty {
            protocolLabel = sessionState.isHighCurrentScale
                ? "嘉佰达 JBD (大电流 v\(sw))"
                : "嘉佰达 / 小象 JBD (v\(sw))"
        } else {
            protocolLabel = "嘉佰达 / 小象 JBD"
        }

        let summary = BMSTelemetrySummary(
            cellCount: sessionState.cellCount ?? (sessionState.cellVoltagesVolts.isEmpty ? nil : sessionState.cellVoltagesVolts.count),
            cellVoltagesVolts: sessionState.cellVoltagesVolts,
            minCellVolts: sessionState.minCellVoltageVolts,
            maxCellVolts: sessionState.maxCellVoltageVolts,
            deltaCellMillivolts: sessionState.deltaCellMillivolts,
            remainingCapacityAh: sessionState.remainingCapacityAh,
            designCapacityAh: sessionState.designCapacityAh,
            cycleCount: sessionState.cycleCount,
            sohPercent: nil,
            cellTemperaturesC: sessionState.temperaturesC,
            mosfetTempC: nil,
            chargeMosfetOn: sessionState.chargeMosfetOn,
            dischargeMosfetOn: sessionState.dischargeMosfetOn,
            balancingActive: sessionState.balancingActive,
            faultCode: UInt64(sessionState.protectionCode),
            faultSummary: sessionState.faultSummary,
            protocolLabel: protocolLabel,
            deviceModel: sessionState.hardwareModel,
            firmwareVersion: sessionState.softwareVersion
        )

        var diag: [String: String] = [
            "jbd.frameType": sessionState.latestFrameTag,
            "jbd.scale": sessionState.isHighCurrentScale ? "0.1A" : "0.01A",
            "jbd.highCurrentScale": sessionState.isHighCurrentScale ? "1" : "0",
            "jbd.errors": String(format: "0x%04X", sessionState.protectionCode),
            "jbd.polarityConvention": config.invertCurrentPolarity
                ? "lineCurrentAmps:+charge/-discharge(inverted);jbd.rawCurrentAmps:+charge/-discharge"
                : "lineCurrentAmps:+discharge/-charge;jbd.rawCurrentAmps:+charge/-discharge"
        ]

        if let rawI = sessionState.rawCurrentAmps {
            diag["jbd.rawCurrentAmps"] = String(format: "%.2f", rawI)
        }
        if let rem = sessionState.remainingCapacityAh {
            diag["jbd.remainingAh"] = String(format: "%.2f", rem)
        }
        if let des = sessionState.designCapacityAh {
            diag["jbd.designAh"] = String(format: "%.2f", des)
        }
        if let cycles = sessionState.cycleCount {
            diag["jbd.cycles"] = "\(cycles)"
        }
        if let date = sessionState.productionDate {
            diag["jbd.productionDate"] = date
        }
        if let sw = sessionState.softwareVersion, !sw.isEmpty {
            diag["jbd.swVersion"] = sw
        }
        if let hw = sessionState.hardwareModel, !hw.isEmpty {
            diag["jbd.hardwareModel"] = hw
        }
        if let n = summary.resolvedCellCount {
            diag["jbd.activeCells"] = "\(n)"
        }
        if let minV = sessionState.minCellVoltageVolts {
            diag["jbd.minCellV"] = String(format: "%.3f", minV)
        }
        if let maxV = sessionState.maxCellVoltageVolts {
            diag["jbd.maxCellV"] = String(format: "%.3f", maxV)
        }
        if let avgV = sessionState.averageCellVoltageVolts {
            diag["jbd.avgCellV"] = String(format: "%.3f", avgV)
        }
        if let deltaMv = sessionState.deltaCellMillivolts {
            diag["jbd.deltaCellMv"] = "\(deltaMv)"
        }
        if let minIdx = sessionState.minCellIndex {
            diag["jbd.minCellIndex"] = "\(minIdx)"
        }
        if let maxIdx = sessionState.maxCellIndex {
            diag["jbd.maxCellIndex"] = "\(maxIdx)"
        }
        for (idx, tempC) in sessionState.temperaturesC.enumerated() {
            diag["jbd.temp\(idx + 1)C"] = String(format: "%.1f", tempC)
        }
        if let maxT = sessionState.temperaturesC.max() {
            diag["jbd.maxTempC"] = String(format: "%.1f", maxT)
        }
        if let minT = sessionState.temperaturesC.min() {
            diag["jbd.minTempC"] = String(format: "%.1f", minT)
        }
        if let chg = sessionState.chargeMosfetOn {
            diag["jbd.chargingMOSFET"] = chg ? "1" : "0"
        }
        if let dsg = sessionState.dischargeMosfetOn {
            diag["jbd.dischargingMOSFET"] = dsg ? "1" : "0"
        }
        if let bal = sessionState.balancingActive {
            diag["jbd.balancingActive"] = bal ? "1" : "0"
            diag["jbd.balancingMask"] = String(format: "0x%08X", sessionState.balanceMask)
        }
        if let faultSummary = sessionState.faultSummary {
            diag["jbd.errorSummary"] = faultSummary
        }

        return TelemetryObservation(
            origin: origin,
            observedUptime: uptime,
            timestamp: timestamp,
            lineCurrentAmps: sessionState.dischargeCurrentAmps,
            powerWatts: sessionState.dischargePowerWatts,
            controllerTempC: sessionState.temperaturesC.max(),
            batteryPercent: sessionState.socPercent,
            batteryVoltageVolts: sessionState.packVoltageVolts,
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
