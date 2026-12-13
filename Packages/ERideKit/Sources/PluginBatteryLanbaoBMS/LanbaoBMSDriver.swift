// SPDX-License-Identifier: GPL-3.0-or-later
// Clean-room Lanbao FA50 dual-table metering module Slot 4 SmartBMSDriver implementation.

import ERideDomain
import Foundation

/// Slot 4 (`SmartBMSDriver`) implementation for Lanbao (蓝宝 / BLUEBABE) FA50 metering modules (`FFE0`/`FFE1`/`FFE2`).
/// Strictly read-only: only emits 19-byte FA50 main (`0x01`) and auxiliary (`0x02`) read commands.
public final class LanbaoBMSDriver: SmartBMSDriver, @unchecked Sendable {
    public static let pluginID = "battery.lanbao_bms"

    public static let settingsDescriptor = PluginSettingsDescriptor(
        pluginID: pluginID,
        slotKind: .batteryAndRange,
        displayName: "Lanbao / 蓝宝 FA50 计量模块",
        summary: "FFE0/FFE1/FFE2 FA50 只读库仑计与中继 BMS 遥测",
        supportsBLEScanning: true,
        supportsDedicatedSettingsSheet: false
    )

    public static let excludedNameKeywords: [String] = [
        "LINGBO", "LBMC", "X260", "凌博",
        "JK-", "JK_", "JIKONG",
        "ANT-", "ANT_", "ANTBMS",
        "DL-", "DL_", "DALY", "DALYBMS",
        "JBD", "XIAOXIANG",
        "FARD", "FARDRIVER", "FD-", "FD_", "YQ", "YUANQU", "YUNQU", "CONTROLDM",
        "NINEBOT", "NB-", "NB_", "SEGWAY", "MISCOOTER", "M365",
        "EM2APP", "EM02",
        "OPENCAN", "SLCAN", "GVRET"
    ]

    public let pluginID: String = LanbaoBMSDriver.pluginID
    public let displayName: String = "Lanbao / 蓝宝 FA50 计量模块"
    public let commandGuard: any CommandGuardPolicy = LanbaoBMSCommandGuardPolicy()

    private static let requestTimeoutSeconds: TimeInterval = 1.5
    private static let auxFollowUpMinSpacingSeconds: TimeInterval = 0.25
    private static let minAuxRefreshIntervalSeconds: TimeInterval = 15.0

    private struct SessionState {
        var latestFrameTag: String = ""
        var latestMain: LanbaoMainReading?
        var latestAux: LanbaoAuxReading?

        var cachedSerialNumber: String?
        var cachedHardwareVersion: String?
        var cachedSoftwareVersion: String?
        var cachedRelayBrand: String?
        var cachedRelayName: String?
        var cachedCellCount: Int?
        var cachedDesignCapacityAh: Double?
        var cachedCycleCount: Int?

        var pendingCommand: LanbaoReadOnlyCommand?
        var pendingSentUptime: TimeInterval?
        var lastCommandSentUptime: TimeInterval?
        var lastMainPollUptime: TimeInterval?
        var lastMainReceivedUptime: TimeInterval?
        var lastAuxReceivedUptime: TimeInterval?
        var cycleCounter: Int = 0
        var needsAuxFollowUp: Bool = false
        var hasReceivedMainFrame: Bool = false

        mutating func reset() {
            self = SessionState()
        }
    }

    private let lock = NSLock()
    private var config: LanbaoBMSConfig
    private var mainCommand: Data
    private var auxCommand: Data
    private var accumulator = LanbaoBMSFrameAccumulator()
    private var sessionState = SessionState()

    public init(config: LanbaoBMSConfig = LanbaoBMSConfig()) {
        self.config = config
        let codeBytes = config.resolvedMatchCodeBytes
        self.mainCommand = LanbaoBMSProtocol.buildReadCommand(command: .mainRealtime, matchCodeBytes: codeBytes)
        self.auxCommand = LanbaoBMSProtocol.buildReadCommand(command: .auxInfo, matchCodeBytes: codeBytes)
    }

    public var currentConfig: LanbaoBMSConfig {
        lock.withLock { config }
    }

    public var lastMainReading: LanbaoMainReading? {
        lock.withLock { sessionState.latestMain }
    }

    public var lastAuxReading: LanbaoAuxReading? {
        lock.withLock { sessionState.latestAux }
    }

    public var frameStats: (validFrames: Int, checksumErrors: Int, droppedBytes: Int) {
        lock.withLock { (accumulator.validFrames, accumulator.checksumErrors, accumulator.droppedBytes) }
    }

    public var defaultPollIntervalMs: Int {
        lock.withLock { config.pollIntervalMs }
    }

    public var linkProfile: BLELinkProfile {
        BLELinkProfile(
            slotID: .batteryBMS,
            pluginID: pluginID,
            serviceUUIDs: [LanbaoBMSProtocol.serviceUUIDString],
            excludedServiceUUIDs: [
                LanbaoBMSProtocol.excludedNordicNUSServiceUUID,
                LanbaoBMSProtocol.excludedNinebotNUSServiceUUID
            ],
            excludedNameKeywords: Self.excludedNameKeywords,
            notifyCharacteristicUUIDs: [LanbaoBMSProtocol.notifyUUIDString],
            writeCharacteristicUUIDs: [LanbaoBMSProtocol.writeUUIDString],
            readCharacteristicUUIDs: [],
            preSubscribeAuthWrite: nil,
            isAlwaysPowered: false,
            gattSettleDelaySeconds: 0.1,
            requiresUnfilteredForegroundScan: false,
            silentWriteFlipTimeoutSeconds: 2.5,
            additionalChannels: [
                BLEGATTChannel(
                    serviceUUID: LanbaoBMSProtocol.serviceUUIDString,
                    writeCharacteristicUUID: LanbaoBMSProtocol.notifyUUIDString,
                    notifyCharacteristicUUID: LanbaoBMSProtocol.notifyUUIDString
                )
            ]
        )
    }

    public func matchConfidence(for peripheral: BLEDiscoveredPeripheral, boundPeripheralID: UUID?) -> Int {
        let normalizedServices = Set(peripheral.advertisedServiceUUIDs.map(Self.normalizeServiceUUID))
        if normalizedServices.contains(where: { $0.hasPrefix("6E400001") }) {
            return 0
        }

        let hasFFE0 = normalizedServices.contains(LanbaoBMSProtocol.serviceUUIDString)
            || normalizedServices.contains("FFE0")
        let hasFFF0 = normalizedServices.contains(LanbaoBMSProtocol.fff0ServiceUUIDString)
            || normalizedServices.contains("FFF0")
        let hasFF00 = normalizedServices.contains(LanbaoBMSProtocol.ff00ServiceUUIDString)
            || normalizedServices.contains("FF00")

        if (hasFFF0 || hasFF00) && !hasFFE0 {
            return 0
        }

        let rawNames = [peripheral.name, peripheral.localName ?? ""]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let upperNames = rawNames.map { $0.uppercased() }

        for upper in upperNames {
            if Self.excludedNameKeywords.contains(where: { upper.contains($0) }) {
                return 0
            }
        }

        if let boundPeripheralID, boundPeripheralID == peripheral.id {
            return 100
        }

        let customKeywords = lock.withLock { config.whitelistedNameKeywords }
        if !customKeywords.isEmpty,
           upperNames.contains(where: { upper in customKeywords.contains { !$0.isEmpty && upper.contains($0) } }) {
            return hasFFE0 ? 90 : 80
        }

        for (raw, upper) in zip(rawNames, upperNames) {
            if upper.hasPrefix("BLUEBABE") || raw.contains("蓝宝") {
                return hasFFE0 ? 95 : 90
            }
        }

        for upper in upperNames {
            if upper.hasPrefix("BLUE") && !upper.hasPrefix("BLUETOOTH") {
                return hasFFE0 ? 85 : 65
            }
        }

        // LB- / LB_ / LB<hex> names overlap with Lingbo controller prefixes; allow ONLY on pure FFE0 (never FFF0).
        if hasFFE0 && !hasFFF0 {
            for upper in upperNames {
                if upper.hasPrefix("LB-") || upper.hasPrefix("LB_") || Self.matchesCompactLBHexName(upper) {
                    return 85
                }
            }
        }

        return 0
    }

    public func configure(profile: VehicleProfile) {
        let decoded = LanbaoBMSConfig.decode(from: profile, pluginID: pluginID)
        let codeBytes = decoded.resolvedMatchCodeBytes
        let nextMain = LanbaoBMSProtocol.buildReadCommand(command: .mainRealtime, matchCodeBytes: codeBytes)
        let nextAux = LanbaoBMSProtocol.buildReadCommand(command: .auxInfo, matchCodeBytes: codeBytes)

        lock.withLock {
            self.config = decoded
            self.mainCommand = nextMain
            self.auxCommand = nextAux
            if var latest = sessionState.latestMain {
                let mapped = LanbaoBMSProtocol.applyPolarity(
                    latest.rawCurrentAmps,
                    invertPolarity: decoded.invertCurrentPolarity
                )
                latest.dischargeCurrentAmps = mapped
                latest.dischargePowerWatts = LanbaoBMSProtocol.computeDischargePower(
                    packVoltageVolts: latest.packVoltageVolts,
                    dischargeCurrentAmps: mapped
                )
                sessionState.latestMain = latest
            }
        }
    }

    public func initialHandshakeCommands() -> [Data] {
        lock.withLock {
            accumulator.reset()
            sessionState.cycleCounter = 0
            sessionState.lastMainPollUptime = nil
            sessionState.needsAuxFollowUp = true
            sessionState.hasReceivedMainFrame = false
            sessionState.pendingCommand = .mainRealtime
            sessionState.pendingSentUptime = nil
            sessionState.lastCommandSentUptime = nil
            guard LanbaoBMSProtocol.verifyReadOnlyCommand(mainCommand) else { return [] }
            return [mainCommand]
        }
    }

    public func pollCommand(nowUptime: TimeInterval) -> Data? {
        lock.withLock {
            let pollIntervalSec = Double(config.pollIntervalMs) / 1000.0
            let effectivePollThreshold = max(0.25, pollIntervalSec - 0.05)

            // 1. Keep single request in flight so 9600-bps BLE UART bridges never collide.
            if let active = sessionState.pendingCommand {
                if let sentAt = sessionState.pendingSentUptime {
                    let elapsed = nowUptime - sentAt
                    if elapsed >= 0 && elapsed < Self.requestTimeoutSeconds {
                        return nil
                    }
                    if !sessionState.hasReceivedMainFrame {
                        sessionState.pendingCommand = .mainRealtime
                        sessionState.pendingSentUptime = nowUptime
                        sessionState.lastCommandSentUptime = nowUptime
                        guard LanbaoBMSProtocol.verifyReadOnlyCommand(mainCommand) else { return nil }
                        return mainCommand
                    }
                    sessionState.pendingCommand = nil
                    sessionState.pendingSentUptime = nil
                    if active == .auxInfo {
                        sessionState.needsAuxFollowUp = false
                    }
                } else {
                    // Initial handshake was sent without an uptime timestamp; first poll tick acts as retry if silent.
                    if !sessionState.hasReceivedMainFrame {
                        sessionState.pendingCommand = .mainRealtime
                        sessionState.pendingSentUptime = nowUptime
                        sessionState.lastCommandSentUptime = nowUptime
                        guard LanbaoBMSProtocol.verifyReadOnlyCommand(mainCommand) else { return nil }
                        return mainCommand
                    }
                    sessionState.pendingCommand = nil
                    sessionState.pendingSentUptime = nil
                }
            }

            // 2. Send auxiliary info/capacity follow-up shortly after a main realtime reply completes.
            if sessionState.needsAuxFollowUp && sessionState.hasReceivedMainFrame {
                let lastBusActivity = [sessionState.lastCommandSentUptime, sessionState.lastMainReceivedUptime]
                    .compactMap { $0 }
                    .max()
                if let lastRef = lastBusActivity {
                    let spacing = nowUptime - lastRef
                    if spacing >= 0 && spacing < Self.auxFollowUpMinSpacingSeconds {
                        return nil
                    }
                }
                sessionState.needsAuxFollowUp = false
                sessionState.pendingCommand = .auxInfo
                sessionState.pendingSentUptime = nowUptime
                sessionState.lastCommandSentUptime = nowUptime
                guard LanbaoBMSProtocol.verifyReadOnlyCommand(auxCommand) else { return nil }
                return auxCommand
            }

            // 3. Periodic main realtime poll.
            if let cycleRef = sessionState.lastMainPollUptime ?? sessionState.lastMainReceivedUptime {
                let sinceMain = nowUptime - cycleRef
                if sinceMain >= 0 && sinceMain < effectivePollThreshold {
                    return nil
                }
            }

            sessionState.cycleCounter += 1
            sessionState.lastMainPollUptime = nowUptime
            let auxRefreshInterval = max(Self.minAuxRefreshIntervalSeconds, pollIntervalSec * 4.0)
            if let lastAux = sessionState.lastAuxReceivedUptime {
                let sinceAux = nowUptime - lastAux
                if sinceAux < 0 || sinceAux >= auxRefreshInterval || (sessionState.cycleCounter % 5 == 0) {
                    sessionState.needsAuxFollowUp = true
                }
            } else if sessionState.cycleCounter <= 2 || (sessionState.cycleCounter % 5 == 0) {
                sessionState.needsAuxFollowUp = true
            }

            sessionState.pendingCommand = .mainRealtime
            sessionState.pendingSentUptime = nowUptime
            sessionState.lastCommandSentUptime = nowUptime
            guard LanbaoBMSProtocol.verifyReadOnlyCommand(mainCommand) else { return nil }
            return mainCommand
        }
    }

    public func ingestNotification(
        data: Data,
        characteristicUUID: String,
        timestamp: Date,
        uptime: TimeInterval
    ) -> [TelemetryObservation] {
        guard notifyCharacteristicMatches(characteristicUUID) else {
            return []
        }

        let (frames, snapshotCfg) = lock.withLock {
            (accumulator.feed(data), config)
        }
        guard !frames.isEmpty else { return [] }

        let origin = TelemetryOrigin(domain: .batteryBMS, pluginID: pluginID, displayLabel: displayName)
        var observations: [TelemetryObservation] = []

        for frameData in frames {
            let observation: TelemetryObservation? = lock.withLock {
                guard let decoded = LanbaoBMSProtocol.parseFrame(
                    frameData,
                    invertCurrentPolarity: snapshotCfg.invertCurrentPolarity
                ) else {
                    return nil
                }
                applyDecodedFrame(decoded, uptime: uptime)
                return makeMergedObservation(
                    origin: origin,
                    config: snapshotCfg,
                    timestamp: timestamp,
                    uptime: uptime
                )
            }
            if let observation {
                observations.append(observation)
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

    // MARK: - Internal Helpers

    private func applyDecodedFrame(_ decoded: LanbaoBMSDecodedFrame, uptime: TimeInterval) {
        switch decoded {
        case .main(let reading):
            sessionState.latestFrameTag = "0x01_main"
            sessionState.latestMain = reading
            sessionState.cachedRelayBrand = reading.relayBrandName
            sessionState.cachedRelayName = reading.relayName
            sessionState.hasReceivedMainFrame = true
            sessionState.lastMainReceivedUptime = uptime
            if sessionState.lastMainPollUptime == nil {
                sessionState.lastMainPollUptime = uptime
            }
            sessionState.pendingCommand = nil
            sessionState.pendingSentUptime = nil

        case .aux(let reading):
            sessionState.latestFrameTag = "0x02_aux"
            sessionState.latestAux = reading
            if let sn = reading.serialNumber, !sn.isEmpty {
                sessionState.cachedSerialNumber = sn
            }
            if let hw = reading.hardwareVersion, !hw.isEmpty {
                sessionState.cachedHardwareVersion = hw
            }
            if let sw = reading.softwareVersion, !sw.isEmpty {
                sessionState.cachedSoftwareVersion = sw
            }
            if let cells = reading.cellCount {
                sessionState.cachedCellCount = cells
            }
            if let designAh = reading.designCapacityAh {
                sessionState.cachedDesignCapacityAh = designAh
            }
            if let cycles = reading.cycleCount {
                sessionState.cachedCycleCount = cycles
            }
            sessionState.lastAuxReceivedUptime = uptime
            sessionState.pendingCommand = nil
            sessionState.pendingSentUptime = nil
        }
    }

    private func makeMergedObservation(
        origin: TelemetryOrigin,
        config: LanbaoBMSConfig,
        timestamp: Date,
        uptime: TimeInterval
    ) -> TelemetryObservation {
        let main = sessionState.latestMain
        let protocolLabel: String
        if let brand = sessionState.cachedRelayBrand {
            protocolLabel = "蓝宝 FA50（中继：\(brand)）"
        } else {
            protocolLabel = "蓝宝 FA50"
        }

        let deviceModel: String?
        if let relayName = sessionState.cachedRelayName, !relayName.isEmpty {
            deviceModel = relayName
        } else if let sn = sessionState.cachedSerialNumber, !sn.isEmpty {
            deviceModel = sn
        } else {
            deviceModel = nil
        }

        let firmwareVersion: String?
        if let sw = sessionState.cachedSoftwareVersion, let hw = sessionState.cachedHardwareVersion {
            firmwareVersion = "\(sw) / HW \(hw)"
        } else if let sw = sessionState.cachedSoftwareVersion {
            firmwareVersion = sw
        } else if let hw = sessionState.cachedHardwareVersion {
            firmwareVersion = "HW \(hw)"
        } else {
            firmwareVersion = nil
        }

        let cellTemps: [Double] = main?.temperatureC.map { [$0] } ?? []
        let summary = BMSTelemetrySummary(
            cellCount: sessionState.cachedCellCount,
            cellVoltagesVolts: [],
            minCellVolts: main?.minCellVolts,
            maxCellVolts: main?.maxCellVolts,
            deltaCellMillivolts: main?.deltaCellMillivolts,
            remainingCapacityAh: main?.remainingCapacityAh,
            designCapacityAh: sessionState.cachedDesignCapacityAh,
            cycleCount: sessionState.cachedCycleCount,
            sohPercent: nil,
            cellTemperaturesC: cellTemps,
            mosfetTempC: nil,
            chargeMosfetOn: nil,
            dischargeMosfetOn: nil,
            balancingActive: nil,
            faultCode: 0,
            faultSummary: nil,
            protocolLabel: protocolLabel,
            deviceModel: deviceModel,
            firmwareVersion: firmwareVersion
        )

        // Security invariant: NEVER emit `config.matchCode`, parsed match code bytes, or raw frame hex.
        var diag: [String: String] = [
            "lanbao.protocol": protocolLabel,
            "lanbao.frameType": sessionState.latestFrameTag,
            "lanbao.polarityConvention": config.invertCurrentPolarity
                ? "lineCurrentAmps:+charge/-discharge(inverted);lanbao.rawCurrentAmps:+charge/-discharge"
                : "lineCurrentAmps:+discharge/-charge;lanbao.rawCurrentAmps:+charge/-discharge"
        ]
        if let rawI = main?.rawCurrentAmps {
            diag["lanbao.rawCurrentAmps"] = String(format: "%.2f", rawI)
        }
        if let tempC = main?.temperatureC {
            diag["lanbao.tempC"] = String(format: "%.0f", tempC)
        }
        if let remAh = main?.remainingCapacityAh {
            diag["lanbao.remainingAh"] = String(format: "%.2f", remAh)
        }
        if let designAh = sessionState.cachedDesignCapacityAh {
            diag["lanbao.designAh"] = String(format: "%.2f", designAh)
        }
        if let cells = sessionState.cachedCellCount {
            diag["lanbao.cellCount"] = "\(cells)"
        }
        if let cycles = sessionState.cachedCycleCount {
            diag["lanbao.cycles"] = "\(cycles)"
        }
        if let maxV = main?.maxCellVolts {
            diag["lanbao.maxCellV"] = String(format: "%.3f", maxV)
        }
        if let minV = main?.minCellVolts {
            diag["lanbao.minCellV"] = String(format: "%.3f", minV)
        }
        if let deltaMv = main?.deltaCellMillivolts {
            diag["lanbao.deltaCellMv"] = "\(deltaMv)"
        }
        if let brand = sessionState.cachedRelayBrand {
            diag["lanbao.relayBrand"] = brand
        }
        if let relayName = sessionState.cachedRelayName {
            diag["lanbao.relayName"] = relayName
        }
        if let sn = sessionState.cachedSerialNumber {
            diag["lanbao.serialNumber"] = sn
        }
        if let hw = sessionState.cachedHardwareVersion {
            diag["lanbao.hwVersion"] = hw
        }
        if let sw = sessionState.cachedSoftwareVersion {
            diag["lanbao.swVersion"] = sw
        }

        return TelemetryObservation(
            origin: origin,
            observedUptime: uptime,
            timestamp: timestamp,
            lineCurrentAmps: main?.dischargeCurrentAmps,
            powerWatts: main?.dischargePowerWatts,
            controllerTempC: main?.temperatureC,
            batteryPercent: main?.socPercent,
            batteryVoltageVolts: main?.packVoltageVolts,
            powerEvidence: nil,
            diagnostics: diag,
            bmsSummary: summary
        )
    }

    private static func matchesCompactLBHexName(_ upper: String) -> Bool {
        guard upper.hasPrefix("LB"), upper.count >= 6 else { return false }
        let suffix = upper.dropFirst(2)
        return suffix.allSatisfy { ch in
            ch.isASCII && (ch.isNumber || ("A"..."F").contains(ch))
        }
    }

    private static func normalizeServiceUUID(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if trimmed.count == 4 {
            return "0000\(trimmed)-0000-1000-8000-00805F9B34FB"
        }
        return trimmed
    }
}
