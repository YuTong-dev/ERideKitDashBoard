// SPDX-License-Identifier: GPL-3.0-or-later
// Clean-room TianPower Smart BMS Slot 4 SmartBMSDriver implementation.

import ERideDomain
import Foundation

/// Slot 4 (`SmartBMSDriver`) implementation for TianPower Smart BMS (`FF00`/`FF01`/`FF02`, `0x83`/`0x84`).
public final class TianPowerBMSDriver: SmartBMSDriver, @unchecked Sendable {
    public static let pluginID = "battery.tianpower_bms"

    public static let settingsDescriptor = PluginSettingsDescriptor(
        pluginID: pluginID,
        slotKind: .batteryAndRange,
        displayName: "TianPower / 天邦达智能 BMS",
        summary: "FF00/FF01/FF02 0x83/0x84 只读 SOC、容量与告警遥测",
        supportsBLEScanning: true,
        supportsDedicatedSettingsSheet: false
    )

    public static let excludedNameKeywords: [String] = [
        "JBD", "XIAOXIANG",
        "JK-", "JK_", "JIKONG",
        "ANT-", "ANT_", "ANTBMS",
        "DL-", "DL_", "DLBMS", "DALY", "DALYBMS",
        "LB-", "LB_", "LINGBO", "LBMC", "X260", "凌博",
        "FARD", "FARDRIVER", "FD-", "FD_", "YQ", "YUANQU", "YUNQU", "CONTROLDM",
        "APT-", "APT_", "APTF",
        "NINEBOT", "NB-", "NB_", "SEGWAY", "MISCOOTER", "M365",
        "OPENCAN", "SLCAN", "GVRET"
    ]

    public static let defaultWhitelistedNamePrefixes: [String] = ["TP_"]
    public static let defaultWhitelistedNameKeywords: [String] = ["TIANPWR"]

    public let pluginID: String = TianPowerBMSDriver.pluginID
    public let displayName: String = "TianPower / 天邦达智能 BMS"
    public let commandGuard: any CommandGuardPolicy = TianPowerBMSCommandGuardPolicy()

    private struct SessionState {
        var pollCycleCounter: Int = 0
        var latestFrameTag: String = ""
        var connectedDeviceName: String?

        var latestStatus: TianPowerBMSStatusReading?
        var latestCapacity: TianPowerBMSCapacityReading?

        var socPercent: Double?
        var packVoltageVolts: Double?
        var ambientTempC: Double?
        var mosfetTempC: Double?
        var rawCurrentAmps: Double?
        var dischargeCurrentAmps: Double?
        var dischargePowerWatts: Double?

        var cellCount: Int?
        var designCapacityAh: Double?
        var remainingCapacityAh: Double?
        var cycleCount: Int?
        var faultCode: UInt64 = 0
        var faultSummary: String?
        var hasFaultFrame: Bool = false

        mutating func reset() {
            self = SessionState()
        }
    }

    private let lock = NSLock()
    private var config: TianPowerBMSConfig
    private var accumulator = TianPowerBMSFrameAccumulator()
    private var sessionState = SessionState()

    public init(config: TianPowerBMSConfig = TianPowerBMSConfig()) {
        self.config = config
    }

    public var currentConfig: TianPowerBMSConfig {
        lock.withLock { config }
    }

    public var lastStatusReading: TianPowerBMSStatusReading? {
        lock.withLock { sessionState.latestStatus }
    }

    public var lastCapacityReading: TianPowerBMSCapacityReading? {
        lock.withLock { sessionState.latestCapacity }
    }

    public var frameStats: (validFrames: Int, frameErrors: Int, droppedBytes: Int) {
        lock.withLock { (accumulator.validFrames, accumulator.frameErrors, accumulator.droppedBytes) }
    }

    public var defaultPollIntervalMs: Int {
        lock.withLock { config.pollIntervalMs }
    }

    public var linkProfile: BLELinkProfile {
        BLELinkProfile(
            slotID: .batteryBMS,
            pluginID: pluginID,
            serviceUUIDs: [TianPowerBMSProtocol.serviceUUIDString],
            excludedServiceUUIDs: [
                TianPowerBMSProtocol.excludedNordicNUSServiceUUID,
                TianPowerBMSProtocol.excludedNinebotNUSServiceUUID
            ],
            excludedNameKeywords: Self.excludedNameKeywords,
            notifyCharacteristicUUIDs: [TianPowerBMSProtocol.notifyCharacteristicUUIDString],
            writeCharacteristicUUIDs: [TianPowerBMSProtocol.writeCharacteristicUUIDString],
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

        let hasFF00 = normalizedServices.contains(TianPowerBMSProtocol.serviceUUIDString)
            || normalizedServices.contains("FF00")
        let hasFFE0 = normalizedServices.contains(TianPowerBMSProtocol.ffe0ServiceUUIDString)
            || normalizedServices.contains("FFE0")
        let hasFFF0 = normalizedServices.contains(TianPowerBMSProtocol.fff0ServiceUUIDString)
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
        let matchesName = candidateNames.contains { upper in
            if Self.defaultWhitelistedNamePrefixes.contains(where: { upper.hasPrefix($0) }) {
                return true
            }
            if Self.defaultWhitelistedNameKeywords.contains(where: { upper.contains($0) }) {
                return true
            }
            return customKeywords.contains { !$0.isEmpty && upper.contains($0) }
        }
        guard matchesName else {
            return 0
        }

        return hasFF00 ? 90 : 80
    }

    public func configure(profile: VehicleProfile) {
        let decoded = TianPowerBMSConfig.decode(from: profile, pluginID: pluginID)
        lock.withLock {
            self.config = decoded
            if let raw = sessionState.rawCurrentAmps {
                let mapped = TianPowerBMSProtocol.applyPolarity(raw, invertPolarity: decoded.invertCurrentPolarity)
                sessionState.dischargeCurrentAmps = mapped
                sessionState.dischargePowerWatts = TianPowerBMSProtocol.computeDischargePower(
                    packVoltageVolts: sessionState.packVoltageVolts,
                    dischargeCurrentAmps: mapped
                )
            }
            if var latest = sessionState.latestStatus, let raw = latest.rawCurrentAmps {
                let mapped = TianPowerBMSProtocol.applyPolarity(raw, invertPolarity: decoded.invertCurrentPolarity)
                latest.dischargeCurrentAmps = mapped
                latest.dischargePowerWatts = TianPowerBMSProtocol.computeDischargePower(
                    packVoltageVolts: latest.packVoltageVolts,
                    dischargeCurrentAmps: mapped
                )
                sessionState.latestStatus = latest
            }
        }
    }

    public func onSessionConnected(deviceName: String, activeServiceUUID: String?) {
        _ = activeServiceUUID
        let trimmed = deviceName.trimmingCharacters(in: .whitespacesAndNewlines)
        lock.withLock {
            sessionState.connectedDeviceName = (!trimmed.isEmpty && trimmed != displayName) ? trimmed : nil
        }
    }

    public func initialHandshakeCommands() -> [Data] {
        [
            TianPowerBMSProtocol.statusCommand,
            TianPowerBMSProtocol.capacityCommand
        ]
    }

    public func pollCommand(nowUptime: TimeInterval) -> Data? {
        _ = nowUptime
        return TianPowerBMSProtocol.statusCommand
    }

    public func pollCommands(nowUptime: TimeInterval) -> [Data] {
        _ = nowUptime
        return lock.withLock {
            let cadence = max(1, config.capacityPollEveryNCycles)
            sessionState.pollCycleCounter += 1
            if sessionState.pollCycleCounter >= cadence {
                sessionState.pollCycleCounter = 0
                return [
                    TianPowerBMSProtocol.statusCommand,
                    TianPowerBMSProtocol.capacityCommand
                ]
            }
            return [TianPowerBMSProtocol.statusCommand]
        }
    }

    public func ingestNotification(
        data: Data,
        characteristicUUID: String,
        timestamp: Date,
        uptime: TimeInterval
    ) -> [TelemetryObservation] {
        let normalizedChar = Self.normalizeServiceUUID(characteristicUUID)
        if !normalizedChar.isEmpty, normalizedChar != TianPowerBMSProtocol.notifyCharacteristicUUIDString {
            return []
        }

        let origin = TelemetryOrigin(domain: .batteryBMS, pluginID: pluginID, displayLabel: displayName)
        return lock.withLock {
            let frames = accumulator.feed(data)
            guard !frames.isEmpty else { return [] }

            let activeConfig = config
            var observations: [TelemetryObservation] = []
            observations.reserveCapacity(frames.count)
            for frameData in frames {
                guard let decoded = TianPowerBMSProtocol.parseFrame(
                    frameData,
                    invertCurrentPolarity: activeConfig.invertCurrentPolarity
                ) else {
                    continue
                }
                applyDecodedFrame(decoded)
                observations.append(
                    makeMergedObservation(
                        origin: origin,
                        config: activeConfig,
                        timestamp: timestamp,
                        uptime: uptime
                    )
                )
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

    private func applyDecodedFrame(_ decoded: TianPowerBMSDecodedFrame) {
        switch decoded {
        case .status(let status):
            sessionState.latestStatus = status
            sessionState.latestFrameTag = "0x83"
            if let soc = status.socPercent { sessionState.socPercent = soc }
            if let volts = status.packVoltageVolts { sessionState.packVoltageVolts = volts }
            if let ambient = status.ambientTempC { sessionState.ambientTempC = ambient }
            if let mosfet = status.mosfetTempC { sessionState.mosfetTempC = mosfet }
            if let rawI = status.rawCurrentAmps {
                sessionState.rawCurrentAmps = rawI
                sessionState.dischargeCurrentAmps = status.dischargeCurrentAmps
            }
            sessionState.dischargePowerWatts = TianPowerBMSProtocol.computeDischargePower(
                packVoltageVolts: sessionState.packVoltageVolts,
                dischargeCurrentAmps: sessionState.dischargeCurrentAmps
            )

        case .capacity(let cap):
            sessionState.latestCapacity = cap
            sessionState.latestFrameTag = "0x84"
            if let cells = cap.cellCount { sessionState.cellCount = cells }
            if let designAh = cap.designCapacityAh { sessionState.designCapacityAh = designAh }
            if let remAh = cap.remainingCapacityAh { sessionState.remainingCapacityAh = remAh }
            if let cycles = cap.cycleCount { sessionState.cycleCount = cycles }
            sessionState.faultCode = cap.faultCode
            sessionState.faultSummary = cap.faultSummary
            sessionState.hasFaultFrame = true
        }
    }

    private func makeMergedObservation(
        origin: TelemetryOrigin,
        config: TianPowerBMSConfig,
        timestamp: Date,
        uptime: TimeInterval
    ) -> TelemetryObservation {
        var diag: [String: String] = [
            "tianpower.protocol": "tianpower_20b",
            "tianpower.frameType": sessionState.latestFrameTag,
            "tianpower.polarityConvention": config.invertCurrentPolarity
                ? "lineCurrentAmps:+charge/-discharge(inverted);tianpower.rawCurrentAmps:+charge/-discharge"
                : "lineCurrentAmps:+discharge/-charge;tianpower.rawCurrentAmps:+charge/-discharge"
        ]

        if let rawI = sessionState.rawCurrentAmps {
            diag["tianpower.rawCurrentAmps"] = String(format: "%.2f", rawI)
        }
        if let ambient = sessionState.ambientTempC {
            diag["tianpower.ambientTempC"] = String(format: "%.1f", ambient)
        }
        if let mosfet = sessionState.mosfetTempC {
            diag["tianpower.mosfetTempC"] = String(format: "%.1f", mosfet)
        }
        if let cells = sessionState.cellCount {
            diag["tianpower.cellCount"] = "\(cells)"
        }
        if let designAh = sessionState.designCapacityAh {
            diag["tianpower.designAh"] = String(format: "%.2f", designAh)
        }
        if let remAh = sessionState.remainingCapacityAh {
            diag["tianpower.remainingAh"] = String(format: "%.2f", remAh)
        }
        if let cycles = sessionState.cycleCount {
            diag["tianpower.cycles"] = "\(cycles)"
        }
        if sessionState.hasFaultFrame {
            diag["tianpower.faultCode"] = String(format: "0x%016llX", sessionState.faultCode)
            if let summary = sessionState.faultSummary {
                diag["tianpower.faultSummary"] = summary
            }
        }

        let summary = BMSTelemetrySummary(
            cellCount: sessionState.cellCount,
            cellVoltagesVolts: [],
            minCellVolts: nil,
            maxCellVolts: nil,
            deltaCellMillivolts: nil,
            remainingCapacityAh: sessionState.remainingCapacityAh,
            designCapacityAh: sessionState.designCapacityAh,
            cycleCount: sessionState.cycleCount,
            sohPercent: nil,
            cellTemperaturesC: sessionState.ambientTempC.map { [$0] } ?? [],
            mosfetTempC: sessionState.mosfetTempC,
            chargeMosfetOn: nil,
            dischargeMosfetOn: nil,
            balancingActive: nil,
            faultCode: sessionState.faultCode,
            faultSummary: sessionState.faultSummary,
            protocolLabel: "天邦达 TianPower",
            deviceModel: sessionState.connectedDeviceName,
            firmwareVersion: nil
        )

        return TelemetryObservation(
            origin: origin,
            observedUptime: uptime,
            timestamp: timestamp,
            lineCurrentAmps: sessionState.dischargeCurrentAmps,
            powerWatts: sessionState.dischargePowerWatts,
            controllerTempC: sessionState.mosfetTempC ?? sessionState.ambientTempC,
            batteryPercent: sessionState.socPercent,
            batteryVoltageVolts: sessionState.packVoltageVolts,
            powerEvidence: nil,
            diagnostics: diag,
            bmsSummary: summary
        )
    }

    private static func normalizeServiceUUID(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        return trimmed.count == 4 ? "0000\(trimmed)-0000-1000-8000-00805F9B34FB" : trimmed
    }
}
