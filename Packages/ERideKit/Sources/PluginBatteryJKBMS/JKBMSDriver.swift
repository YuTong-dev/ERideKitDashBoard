// SPDX-License-Identifier: GPL-3.0-or-later
// Clean-room JK / Jikong Smart BMS Slot 4 SmartBMSDriver implementation.

import ERideDomain
import Foundation

/// Slot 4 (`SmartBMSDriver`) implementation for JK / Jikong Smart BMS (`FFE0`/`FFE1`, `55 AA EB 90`).
public final class JKBMSDriver: SmartBMSDriver, @unchecked Sendable {
    public static let pluginID = "battery.jk_bms"

    public static let settingsDescriptor = PluginSettingsDescriptor(
        pluginID: pluginID,
        slotKind: .batteryAndRange,
        displayName: "JK / 极空智能 BMS",
        summary: "FFE0/FFE1 55 AA EB 90 只读电芯与 SOC 遥测",
        supportsBLEScanning: true,
        supportsDedicatedSettingsSheet: false
    )

    public static let excludedNameKeywords: [String] = [
        "FARD", "FD", "YQ", "YUANQU", "YUNQU", "CONTROLDM",
        "ANT-", "ANT", "DALY", "DL-", "JBD",
        "LINGBO", "LBMC", "NINEBOT", "SEGWAY", "MISCOOTER", "M365"
    ]

    public static let defaultWhitelistedNameKeywords: [String] = [
        "JK-", "JIKONG", "JK_", "JKBMS"
    ]

    public let pluginID: String = JKBMSDriver.pluginID
    public let displayName: String = "JK / 极空智能 BMS"
    public let commandGuard: any CommandGuardPolicy = JKBMSCommandGuardPolicy()

    private struct SessionState {
        var hintedVariant: JKBMSProtocolVariant?
        var softwareMajorVersion: Int?
        var latestCellInfo: JKBMSCellInfoReading?
        var latestSettings: JKBMSSettingsReading?
        var latestDeviceInfo: JKBMSDeviceInfoReading?
        var hasReceivedDeviceInfo: Bool = false
        var lastCellInfoUptime: TimeInterval?
        var lastPollEmitUptime: TimeInterval?
        var lastDeviceInfoPollUptime: TimeInterval?
        var deviceInfoRetryCount: Int = 0
        var nextPreStreamPollRequestsDeviceInfo: Bool = false

        mutating func reset() {
            self = SessionState()
        }
    }

    private let lock = NSLock()
    private var config: JKBMSConfig
    private var accumulator = JKBMSFrameAccumulator()
    private var sessionState = SessionState()

    public init(config: JKBMSConfig = JKBMSConfig()) {
        self.config = config
    }

    public var currentConfig: JKBMSConfig {
        lock.withLock { config }
    }

    public var lastCellInfo: JKBMSCellInfoReading? {
        lock.withLock { sessionState.latestCellInfo }
    }

    public var lastSettings: JKBMSSettingsReading? {
        lock.withLock { sessionState.latestSettings }
    }

    public var lastDeviceInfo: JKBMSDeviceInfoReading? {
        lock.withLock { sessionState.latestDeviceInfo }
    }

    public var softwareMajorVersion: Int? {
        lock.withLock { sessionState.softwareMajorVersion }
    }

    public var frameStats: (validFrames: Int, checksumErrors: Int) {
        lock.withLock { (accumulator.validFrames, accumulator.checksumErrors) }
    }

    public var filteredNoiseCount: Int {
        lock.withLock { accumulator.filteredNoiseCount }
    }

    public var defaultPollIntervalMs: Int {
        lock.withLock { config.pollIntervalMs }
    }

    public var linkProfile: BLELinkProfile {
        BLELinkProfile(
            slotID: .batteryBMS,
            pluginID: pluginID,
            serviceUUIDs: [JKBMSProtocol.serviceUUIDString],
            excludedServiceUUIDs: [
                JKBMSProtocol.excludedNordicNUSServiceUUID,
                JKBMSProtocol.excludedNinebotNUSServiceUUID
            ],
            excludedNameKeywords: Self.excludedNameKeywords,
            notifyCharacteristicUUIDs: [JKBMSProtocol.notifyCharacteristicUUIDString],
            writeCharacteristicUUIDs: [
                JKBMSProtocol.writeCharacteristicUUIDString,
                JKBMSProtocol.fallbackWriteCharacteristicUUIDString
            ],
            readCharacteristicUUIDs: [],
            preSubscribeAuthWrite: nil,
            isAlwaysPowered: false,
            gattSettleDelaySeconds: 0.1,
            requiresUnfilteredForegroundScan: false,
            silentWriteFlipTimeoutSeconds: 2.5,
            additionalChannels: [
                BLEGATTChannel(
                    serviceUUID: JKBMSProtocol.serviceUUIDString,
                    writeCharacteristicUUID: JKBMSProtocol.fallbackWriteCharacteristicUUIDString,
                    notifyCharacteristicUUID: JKBMSProtocol.notifyCharacteristicUUIDString
                )
            ]
        )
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
        let whitelist = Self.defaultWhitelistedNameKeywords + customKeywords
        let matchesWhitelist = candidateNames.contains { upper in
            whitelist.contains { !$0.isEmpty && upper.contains($0) }
        }
        let matchesManufacturerID: Bool
        if let companyID = JKBMSProtocol.manufacturerCompanyID(from: peripheral.manufacturerData) {
            matchesManufacturerID = JKBMSProtocol.knownManufacturerIDs.contains(companyID)
        } else {
            matchesManufacturerID = false
        }

        guard matchesWhitelist || matchesManufacturerID else {
            return 0
        }

        let hasFFE0 = normalizedServices.contains(JKBMSProtocol.serviceUUIDString)
            || normalizedServices.contains("FFE0")

        if matchesWhitelist && matchesManufacturerID {
            return hasFFE0 ? 95 : 90
        }
        if matchesWhitelist {
            return hasFFE0 ? 90 : 80
        }
        return hasFFE0 ? 90 : 85
    }

    public func configure(profile: VehicleProfile) {
        let decoded = JKBMSConfig.decode(from: profile, pluginID: pluginID)
        lock.withLock {
            self.config = decoded
            if var latest = sessionState.latestCellInfo, let rawCurrent = latest.rawCurrentAmps {
                let mappedCurrent = JKBMSProtocol.applyPolarity(
                    rawCurrent,
                    invertPolarity: decoded.invertCurrentPolarity
                )
                latest.dischargeCurrentAmps = mappedCurrent
                latest.dischargePowerWatts = JKBMSProtocol.computeDischargePower(
                    packVoltageVolts: latest.packVoltageVolts,
                    dischargeCurrentAmps: mappedCurrent
                )
                sessionState.latestCellInfo = latest
            }
        }
    }

    public func initialHandshakeCommands() -> [Data] {
        [
            JKBMSProtocol.queryDeviceInfo,
            JKBMSProtocol.queryCellInfo
        ]
    }

    public func pollCommand(nowUptime: TimeInterval) -> Data? {
        lock.withLock {
            guard config.pollCellInfoOnTimer else { return nil }
            let pollIntervalSec = Double(config.pollIntervalMs) / 1000.0
            let maxDeviceInfoRetries = 3

            if let lastCellUptime = sessionState.lastCellInfoUptime {
                let quietThreshold = max(pollIntervalSec, 3.0)
                let minRepollGap = max(pollIntervalSec, 2.0)
                let isStreamQuiet = (nowUptime - lastCellUptime) >= quietThreshold

                // If 0x03 device info has not arrived yet, request 0x97 (bounded retries) so
                // softwareMajorVersion and model metadata lock in; prioritize 0x96 if the stream went quiet
                // after an initial 0x97 attempt.
                let shouldPrioritizeQuietCellPoll = isStreamQuiet && sessionState.deviceInfoRetryCount > 0
                if !sessionState.hasReceivedDeviceInfo,
                   sessionState.deviceInfoRetryCount < maxDeviceInfoRetries,
                   !shouldPrioritizeQuietCellPoll {
                    let retryGap = max(pollIntervalSec, 2.0)
                    let canRetryDeviceInfo: Bool
                    if let lastDevPoll = sessionState.lastDeviceInfoPollUptime {
                        canRetryDeviceInfo = (nowUptime - lastDevPoll) >= retryGap
                    } else {
                        canRetryDeviceInfo = true
                    }
                    if canRetryDeviceInfo {
                        sessionState.deviceInfoRetryCount += 1
                        sessionState.lastDeviceInfoPollUptime = nowUptime
                        sessionState.lastPollEmitUptime = nowUptime
                        return JKBMSProtocol.queryDeviceInfo
                    }
                }

                // Once JK 0x02 frames are streaming (~1 Hz), avoid redundant BLE writes until quiet.
                guard isStreamQuiet else {
                    return nil
                }
                if let lastPoll = sessionState.lastPollEmitUptime, (nowUptime - lastPoll) < minRepollGap {
                    return nil
                }
                sessionState.lastPollEmitUptime = nowUptime
                return JKBMSProtocol.queryCellInfo
            }

            // Before any 0x02 frame arrives: emit 0x96 first (preserving handshake/poll contract),
            // then alternate 0x97 / 0x96 while 0x03 device info is still missing.
            if let lastPoll = sessionState.lastPollEmitUptime {
                let preStreamGap = max(pollIntervalSec * 0.9, 0.25)
                guard (nowUptime - lastPoll) >= preStreamGap else {
                    return nil
                }
            }

            sessionState.lastPollEmitUptime = nowUptime
            if !sessionState.hasReceivedDeviceInfo {
                if sessionState.nextPreStreamPollRequestsDeviceInfo {
                    sessionState.nextPreStreamPollRequestsDeviceInfo = false
                    sessionState.lastDeviceInfoPollUptime = nowUptime
                    return JKBMSProtocol.queryDeviceInfo
                } else {
                    sessionState.nextPreStreamPollRequestsDeviceInfo = true
                    return JKBMSProtocol.queryCellInfo
                }
            }
            return JKBMSProtocol.queryCellInfo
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
           normalizedChar != JKBMSProtocol.notifyCharacteristicUUIDString {
            return []
        }

        let frames: [Data]
        let snapshotCfg: JKBMSConfig

        lock.lock()
        frames = accumulator.feed(data)
        snapshotCfg = config
        lock.unlock()

        guard !frames.isEmpty else { return [] }

        let origin = TelemetryOrigin(domain: .batteryBMS, pluginID: pluginID, displayLabel: displayName)
        var observations: [TelemetryObservation] = []

        for frameData in frames {
            let observation: TelemetryObservation? = lock.withLock {
                guard let decoded = JKBMSProtocol.parseFrame(
                    frameData,
                    variant: snapshotCfg.protocolVariant,
                    hintedVariant: sessionState.hintedVariant,
                    softwareMajorVersion: sessionState.softwareMajorVersion,
                    invertCurrentPolarity: snapshotCfg.invertCurrentPolarity
                ) else {
                    return nil
                }

                switch decoded {
                case .cellInfo(let reading):
                    sessionState.latestCellInfo = reading
                    sessionState.lastCellInfoUptime = uptime
                    if snapshotCfg.protocolVariant == .auto {
                        sessionState.hintedVariant = reading.variant
                    }
                    return makeCellInfoObservation(
                        reading: reading,
                        config: snapshotCfg,
                        origin: origin,
                        timestamp: timestamp,
                        uptime: uptime
                    )

                case .settings(let settings):
                    sessionState.latestSettings = settings
                    if let count = settings.cellCount, count > 24, snapshotCfg.protocolVariant == .auto {
                        sessionState.hintedVariant = .jk02_32s
                    }
                    return makeSettingsObservation(
                        settings: settings,
                        latestCellInfo: sessionState.latestCellInfo,
                        origin: origin,
                        timestamp: timestamp,
                        uptime: uptime
                    )

                case .deviceInfo(let info):
                    sessionState.latestDeviceInfo = info
                    sessionState.hasReceivedDeviceInfo = true
                    if let swMajor = info.softwareMajorVersion {
                        sessionState.softwareMajorVersion = swMajor
                    }
                    if let inferred = info.inferredVariant, snapshotCfg.protocolVariant == .auto {
                        sessionState.hintedVariant = inferred
                    }
                    return makeDeviceInfoObservation(
                        info: info,
                        latestCellInfo: sessionState.latestCellInfo,
                        origin: origin,
                        timestamp: timestamp,
                        uptime: uptime
                    )

                case .unknown:
                    return nil
                }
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

    private func makeCellInfoObservation(
        reading: JKBMSCellInfoReading,
        config: JKBMSConfig,
        origin: TelemetryOrigin,
        timestamp: Date,
        uptime: TimeInterval
    ) -> TelemetryObservation {
        var diag: [String: String] = [
            "jk.frameType": "0x02",
            "jk.variant": reading.variant.rawValue,
            "jk.activeCells": "\(reading.activeCellCount)",
            "jk.errors": String(format: "0x%08X", reading.errorsBitmask),
            "jk.polarityConvention": config.invertCurrentPolarity
                ? "lineCurrentAmps:+charge/-discharge(inverted);jk.rawCurrentAmps:+charge/-discharge"
                : "lineCurrentAmps:+discharge/-charge;jk.rawCurrentAmps:+charge/-discharge"
        ]
        if let rawCurrent = reading.rawCurrentAmps {
            diag["jk.rawCurrentAmps"] = String(format: "%.3f", rawCurrent)
        }
        if let minV = reading.minCellVoltageVolts {
            diag["jk.minCellV"] = String(format: "%.3f", minV)
        }
        if let maxV = reading.maxCellVoltageVolts {
            diag["jk.maxCellV"] = String(format: "%.3f", maxV)
        }
        if let deltaV = reading.deltaCellVoltageVolts {
            diag["jk.deltaCellMv"] = String(format: "%.0f", deltaV * 1000.0)
        }
        if let minIdx = reading.minCellIndex {
            diag["jk.minCellIndex"] = "\(minIdx)"
        }
        if let maxIdx = reading.maxCellIndex {
            diag["jk.maxCellIndex"] = "\(maxIdx)"
        }
        if reading.tempSensorBitmask != 0 {
            diag["jk.tempMask"] = String(format: "0x%02X", reading.tempSensorBitmask)
        }
        if let t1 = reading.temp1C {
            diag["jk.temp1C"] = String(format: "%.1f", t1)
        }
        if let t2 = reading.temp2C {
            diag["jk.temp2C"] = String(format: "%.1f", t2)
        }
        if let t3 = reading.temp3C {
            diag["jk.temp3C"] = String(format: "%.1f", t3)
        }
        if let t4 = reading.temp4C {
            diag["jk.temp4C"] = String(format: "%.1f", t4)
        }
        if let mos = reading.mosTempC {
            diag["jk.mosTempC"] = String(format: "%.1f", mos)
        }
        if let mos2 = reading.mos2TempC {
            diag["jk.mos2TempC"] = String(format: "%.1f", mos2)
        }
        if let rem = reading.remainingCapacityAh {
            diag["jk.remainingAh"] = String(format: "%.3f", rem)
        }
        if let nom = reading.nominalCapacityAh {
            diag["jk.nominalAh"] = String(format: "%.3f", nom)
        }
        if let cycles = reading.cycleCount {
            diag["jk.cycles"] = "\(cycles)"
        }
        if let soh = reading.sohPercent {
            diag["jk.sohPercent"] = String(format: "%.0f", soh)
        }
        if let action = reading.balancingAction {
            diag["jk.balancingAction"] = action.label
        }
        if let balCurrent = reading.balancingCurrentAmps {
            diag["jk.balancingCurrentAmps"] = String(format: "%.3f", balCurrent)
        }
        if let chg = reading.chargingMOSFETEnabled {
            diag["jk.chargingMOSFET"] = chg ? "1" : "0"
        }
        if let dsg = reading.dischargingMOSFETEnabled {
            diag["jk.dischargingMOSFET"] = dsg ? "1" : "0"
        }
        if !reading.activeErrors.isEmpty {
            diag["jk.errorSummary"] = reading.activeErrors.joined(separator: ", ")
        }
        if let faultSummary = reading.faultSummary {
            diag["jk.faultSummary"] = faultSummary
        }

        let summary = makeBMSSummary(
            cellInfo: reading,
            settings: sessionState.latestSettings,
            deviceInfo: sessionState.latestDeviceInfo,
            hintedVariant: sessionState.hintedVariant
        )

        return TelemetryObservation(
            origin: origin,
            observedUptime: uptime,
            timestamp: timestamp,
            lineCurrentAmps: reading.dischargeCurrentAmps,
            powerWatts: reading.dischargePowerWatts,
            controllerTempC: reading.mosTempC,
            batteryPercent: reading.socPercent,
            batteryVoltageVolts: reading.packVoltageVolts,
            powerEvidence: nil,
            diagnostics: diag,
            bmsSummary: summary
        )
    }

    private func makeSettingsObservation(
        settings: JKBMSSettingsReading,
        latestCellInfo: JKBMSCellInfoReading?,
        origin: TelemetryOrigin,
        timestamp: Date,
        uptime: TimeInterval
    ) -> TelemetryObservation {
        var diag: [String: String] = [
            "jk.frameType": "0x01"
        ]
        if let count = settings.cellCount {
            diag["jk.cellCount"] = "\(count)"
        }
        if let chg = settings.chargeSwitchEnabled {
            diag["jk.chargeSwitch"] = chg ? "1" : "0"
        }
        if let dsg = settings.dischargeSwitchEnabled {
            diag["jk.dischargeSwitch"] = dsg ? "1" : "0"
        }
        if let bal = settings.balancerSwitchEnabled {
            diag["jk.balancerSwitch"] = bal ? "1" : "0"
        }

        let summary = makeBMSSummary(
            cellInfo: latestCellInfo,
            settings: settings,
            deviceInfo: sessionState.latestDeviceInfo,
            hintedVariant: sessionState.hintedVariant
        )

        return TelemetryObservation(
            origin: origin,
            observedUptime: uptime,
            timestamp: timestamp,
            lineCurrentAmps: latestCellInfo?.dischargeCurrentAmps,
            powerWatts: latestCellInfo?.dischargePowerWatts,
            controllerTempC: latestCellInfo?.mosTempC,
            batteryPercent: latestCellInfo?.socPercent,
            batteryVoltageVolts: latestCellInfo?.packVoltageVolts,
            powerEvidence: nil,
            diagnostics: diag,
            bmsSummary: summary
        )
    }

    private func makeDeviceInfoObservation(
        info: JKBMSDeviceInfoReading,
        latestCellInfo: JKBMSCellInfoReading?,
        origin: TelemetryOrigin,
        timestamp: Date,
        uptime: TimeInterval
    ) -> TelemetryObservation {
        var diag: [String: String] = [
            "jk.frameType": "0x03",
            "jk.uptimeSeconds": "\(info.uptimeSeconds)",
            "jk.powerOnCount": "\(info.powerOnCount)"
        ]
        if !info.vendorID.isEmpty { diag["jk.vendorID"] = info.vendorID }
        if !info.hardwareVersion.isEmpty { diag["jk.hwVersion"] = info.hardwareVersion }
        if !info.softwareVersion.isEmpty { diag["jk.swVersion"] = info.softwareVersion }
        if !info.deviceName.isEmpty { diag["jk.deviceName"] = info.deviceName }
        if !info.manufacturingDate.isEmpty { diag["jk.mfgDate"] = info.manufacturingDate }
        if !info.serialNumber.isEmpty { diag["jk.serialNumber"] = info.serialNumber }

        let summary = makeBMSSummary(
            cellInfo: latestCellInfo,
            settings: sessionState.latestSettings,
            deviceInfo: info,
            hintedVariant: sessionState.hintedVariant
        )

        return TelemetryObservation(
            origin: origin,
            observedUptime: uptime,
            timestamp: timestamp,
            lineCurrentAmps: latestCellInfo?.dischargeCurrentAmps,
            powerWatts: latestCellInfo?.dischargePowerWatts,
            controllerTempC: latestCellInfo?.mosTempC,
            batteryPercent: latestCellInfo?.socPercent,
            batteryVoltageVolts: latestCellInfo?.packVoltageVolts,
            powerEvidence: nil,
            diagnostics: diag,
            bmsSummary: summary
        )
    }

    private func makeBMSSummary(
        cellInfo: JKBMSCellInfoReading?,
        settings: JKBMSSettingsReading?,
        deviceInfo: JKBMSDeviceInfoReading?,
        hintedVariant: JKBMSProtocolVariant?
    ) -> BMSTelemetrySummary {
        let resolvedVariant = cellInfo?.variant ?? deviceInfo?.inferredVariant ?? hintedVariant
        let swVersion = deviceInfo.flatMap { $0.softwareVersion.isEmpty ? nil : $0.softwareVersion }
        let protocolLabel: String
        switch resolvedVariant {
        case .jk02_24s:
            protocolLabel = swVersion.map { "极空 JK02 (24S · v\($0))" } ?? "极空 JK02 (24S)"
        case .jk02_32s:
            protocolLabel = swVersion.map { "极空 JK02 (32S · v\($0))" } ?? "极空 JK02 (32S)"
        case .auto, nil:
            protocolLabel = swVersion.map { "极空 JK02 (v\($0))" } ?? "极空 JK02"
        }

        let deviceModel: String?
        if let info = deviceInfo {
            if !info.vendorID.isEmpty {
                deviceModel = info.vendorID
            } else if !info.deviceName.isEmpty {
                deviceModel = info.deviceName
            } else {
                deviceModel = nil
            }
        } else {
            deviceModel = nil
        }

        let cellCount: Int?
        if let active = cellInfo?.activeCellCount, active > 0 {
            cellCount = active
        } else if let settingsCells = settings?.cellCount, settingsCells > 0 {
            cellCount = settingsCells
        } else {
            cellCount = nil
        }

        let deltaCellMillivolts: Int? = cellInfo?.deltaCellVoltageVolts.flatMap { volts in
            let mv = volts * 1000.0
            guard mv.isFinite else { return nil }
            return Int(mv.rounded())
        }

        let cycleCount: Int? = cellInfo?.cycleCount.flatMap { Int(exactly: $0) }
        let balancingActive: Bool? = cellInfo?.balancingAction.map { $0 != .off }
        let criticalFaultCode = UInt64(cellInfo?.criticalErrorsBitmask ?? 0)

        return BMSTelemetrySummary(
            cellCount: cellCount,
            cellVoltagesVolts: cellInfo?.cellVoltagesVolts ?? [],
            minCellVolts: cellInfo?.minCellVoltageVolts,
            maxCellVolts: cellInfo?.maxCellVoltageVolts,
            deltaCellMillivolts: deltaCellMillivolts,
            remainingCapacityAh: cellInfo?.remainingCapacityAh,
            designCapacityAh: cellInfo?.nominalCapacityAh,
            cycleCount: cycleCount,
            sohPercent: cellInfo?.sohPercent,
            cellTemperaturesC: cellInfo?.cellTemperaturesC ?? [],
            mosfetTempC: cellInfo?.mosTempC,
            chargeMosfetOn: cellInfo?.chargingMOSFETEnabled ?? settings?.chargeSwitchEnabled,
            dischargeMosfetOn: cellInfo?.dischargingMOSFETEnabled ?? settings?.dischargeSwitchEnabled,
            balancingActive: balancingActive,
            faultCode: criticalFaultCode,
            faultSummary: cellInfo?.faultSummary,
            protocolLabel: protocolLabel,
            deviceModel: deviceModel,
            firmwareVersion: swVersion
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
