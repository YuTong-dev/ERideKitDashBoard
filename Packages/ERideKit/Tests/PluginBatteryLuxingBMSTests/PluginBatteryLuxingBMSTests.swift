// SPDX-License-Identifier: GPL-3.0-or-later

import ERideDomain
import Foundation
import PluginBatteryLuxingBMS
import XCTest

private struct SeededPRNG {
    private var state: UInt64

    init(seed: UInt64) {
        self.state = seed == 0 ? 0x9E37_79B9_7F4A_7C15 : seed
    }

    mutating func nextUInt64() -> UInt64 {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return state
    }

    mutating func nextInt(_ upperBound: Int) -> Int {
        guard upperBound > 0 else { return 0 }
        return Int(nextUInt64() % UInt64(upperBound))
    }

    mutating func nextBytes(count: Int) -> [UInt8] {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(count)
        for _ in 0..<count {
            bytes.append(UInt8(truncatingIfNeeded: nextUInt64() >> 24))
        }
        return bytes
    }
}

final class PluginBatteryLuxingBMSTests: XCTestCase {
    // Authentic EM2APP-A581 hardware capture (113B = 108B realtime payload):
    // 20S, 79.670V, raw +0.10A discharge, 83% SOC, 113.0Ah rated -> 93.79Ah rem, 4x 24°C NTC, cells 3.981V..3.988V (delta 7mV)
    private let realCaptureEM2APPHex =
        "01 03 6C 14 00 00 00 00 00 00 04 40 40 40 40 00 00 00 00 00 00 40 40 07 00 36 37 01 00 0A 00 00 00 8D 0F 93 0F " +
        "8E 0F 8E 0F 8E 0F 8F 0F 93 0F 94 0F 8F 0F 8E 0F 8E 0F 90 0F 92 0F 8F 0F 90 0F 8E 0F 8F 0F 8E 0F 8E 0F 93 0F 00 " +
        "00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 07 94 0F 8D 0F 00 00 00 00 00 00 6A 04 6A 04 53 64 96 0F"

    private let modbusException02Hex = "01 83 02 C0 F1"

    // MARK: - Frame Builders

    private static func putUInt16LE(_ buf: inout [UInt8], at offset: Int, _ value: UInt16) {
        buf[offset] = UInt8(value & 0xFF)
        buf[offset + 1] = UInt8((value >> 8) & 0xFF)
    }

    private static func putUInt32LE(_ buf: inout [UInt8], at offset: Int, _ value: UInt32) {
        buf[offset] = UInt8(value & 0xFF)
        buf[offset + 1] = UInt8((value >> 8) & 0xFF)
        buf[offset + 2] = UInt8((value >> 16) & 0xFF)
        buf[offset + 3] = UInt8((value >> 24) & 0xFF)
    }

    private static func putInt32LE(_ buf: inout [UInt8], at offset: Int, _ value: Int32) {
        putUInt32LE(&buf, at: offset, UInt32(bitPattern: value))
    }

    private static func makeModbusReply(payload: [UInt8]) -> Data {
        var frame: [UInt8] = [
            LuxingBMSProtocol.defaultSlaveID,
            LuxingBMSProtocol.functionReadHoldingRegisters,
            UInt8(payload.count)
        ]
        frame.append(contentsOf: payload)
        let crc = LuxingBMSProtocol.crc16Modbus(frame)
        frame.append(UInt8(crc & 0xFF))
        frame.append(UInt8((crc >> 8) & 0xFF))
        return Data(frame)
    }

    private static func makeRelayFrame(
        relayVoltageMv: UInt32,
        brandCode: UInt8,
        relayName: String
    ) -> Data {
        var d = [UInt8](repeating: 0, count: LuxingBMSProtocol.relayByteCount)
        d[0] = 1
        d[1] = 1
        putUInt32LE(&d, at: 18, relayVoltageMv)
        d[50] = brandCode
        for (idx, byte) in relayName.utf8.enumerated() where idx < 33 {
            d[51 + idx] = byte
        }
        return makeModbusReply(payload: d)
    }

    private static func makeCyclesFrame(cycles: UInt16) -> Data {
        var d = [UInt8](repeating: 0, count: LuxingBMSProtocol.cyclesByteCount)
        putUInt16LE(&d, at: 0, cycles)
        return makeModbusReply(payload: d)
    }

    private static func makeInfoFrame(fill: UInt8 = 0x22) -> Data {
        makeModbusReply(payload: [UInt8](repeating: fill, count: LuxingBMSProtocol.infoByteCount))
    }

    // MARK: - Profile, Descriptor & Exact Read-Only Commands

    func testDescriptorLinkProfileAndExactModbusFC03Commands() throws {
        XCTAssertEqual(LuxingBMSDriver.pluginID, "battery.luxing_bms")
        XCTAssertEqual(LuxingBMSDriver.settingsDescriptor.pluginID, "battery.luxing_bms")
        XCTAssertEqual(LuxingBMSDriver.settingsDescriptor.displayName, "LuXing / 陆行 EM02 电量计")
        XCTAssertEqual(LuxingBMSDriver.settingsDescriptor.slotKind, .batteryAndRange)
        XCTAssertTrue(LuxingBMSDriver.settingsDescriptor.supportsBLEScanning)
        XCTAssertFalse(LuxingBMSDriver.settingsDescriptor.supportsDedicatedSettingsSheet)

        let driver = LuxingBMSDriver()
        XCTAssertFalse(driver.passiveAdvertisementOnly)
        XCTAssertEqual(driver.defaultPollIntervalMs, 2000)

        let profile = driver.linkProfile
        XCTAssertEqual(profile.slotID, .batteryBMS)
        XCTAssertEqual(profile.pluginID, "battery.luxing_bms")
        XCTAssertEqual(profile.serviceUUIDs, [LuxingBMSProtocol.serviceUUIDString])
        XCTAssertEqual(profile.notifyCharacteristicUUIDs, [LuxingBMSProtocol.notifyCharacteristicUUIDString])
        XCTAssertEqual(profile.writeCharacteristicUUIDs, [LuxingBMSProtocol.writeCharacteristicUUIDString])
        XCTAssertEqual(
            profile.additionalChannels,
            [
                BLEGATTChannel(
                    serviceUUID: LuxingBMSProtocol.serviceUUIDString,
                    writeCharacteristicUUID: LuxingBMSProtocol.fallbackWriteCharacteristicUUIDString,
                    notifyCharacteristicUUID: LuxingBMSProtocol.notifyCharacteristicUUIDString
                )
            ]
        )
        XCTAssertTrue(profile.excludedServiceUUIDs.contains(LuxingBMSProtocol.excludedNordicNUSServiceUUID))
        XCTAssertTrue(profile.excludedServiceUUIDs.contains(LuxingBMSProtocol.excludedNinebotNUSServiceUUID))
        XCTAssertTrue(profile.excludedNameKeywords.contains("CJ01"))

        XCTAssertEqual(LuxingBMSProtocol.infoCommand, try XCTUnwrap(LuxingBMSProtocol.data(fromHex: "01 03 0F A0 00 59 86 C6")))
        XCTAssertEqual(LuxingBMSProtocol.realtimeCommand, try XCTUnwrap(LuxingBMSProtocol.data(fromHex: "01 03 0F FC 00 36 06 F8")))
        XCTAssertEqual(LuxingBMSProtocol.relayCommand, try XCTUnwrap(LuxingBMSProtocol.data(fromHex: "01 03 10 68 00 2D 00 CB")))
        XCTAssertEqual(LuxingBMSProtocol.cyclesCommand, try XCTUnwrap(LuxingBMSProtocol.data(fromHex: "01 03 10 38 00 30 C0 D3")))
        XCTAssertEqual(LuxingBMSProtocol.allPermittedCommands.count, 4)

        for cmd in LuxingBMSReadOnlyCommand.allCases {
            XCTAssertTrue(LuxingBMSProtocol.isPermittedReadOnlyCommand(cmd.commandData))
        }

        XCTAssertNil(driver.ingestAdvertisement(BLEDiscoveredPeripheral(id: UUID(), name: "EM2APP-E005", rssi: -55), uptime: 1.0))
    }

    // MARK: - Realtime 108B + Relay 90B + Cycles 96B + Info 178B + Liveness Gate

    func testAuthenticCaptureMTU20SplitsMetadataBlocksAndLivenessGate() throws {
        let realFrame = try XCTUnwrap(LuxingBMSProtocol.data(fromHex: realCaptureEM2APPHex))
        XCTAssertEqual(realFrame.count, 113)

        let driver = LuxingBMSDriver()
        XCTAssertEqual(driver.initialHandshakeCommands(), [LuxingBMSProtocol.realtimeCommand])

        // Leading garbage + false header overlap + 20B BLE MTU chunking
        var noisyBytes: [UInt8] = [0xAA, 0x55, 0x01, 0x03, 0x6C, 0xFF, 0xFF]
        noisyBytes.append(contentsOf: [UInt8](realFrame))

        var emitted: [TelemetryObservation] = []
        var offset = 0
        while offset < noisyBytes.count {
            let end = min(offset + 20, noisyBytes.count)
            let chunk = Data(noisyBytes[offset..<end])
            let obs = driver.ingestNotification(
                data: chunk,
                characteristicUUID: "FFE1",
                timestamp: Date(timeIntervalSince1970: 1000),
                uptime: 1.0
            )
            emitted.append(contentsOf: obs)
            offset = end
        }

        XCTAssertEqual(emitted.count, 1)
        XCTAssertTrue(driver.hasReceivedLiveFrame)
        let obs = emitted[0]
        XCTAssertEqual(obs.origin.domain, .batteryBMS)
        XCTAssertEqual(obs.origin.pluginID, "battery.luxing_bms")
        XCTAssertNil(obs.powerEvidence)
        XCTAssertEqual(obs.batteryVoltageVolts ?? 0, 79.670, accuracy: 0.005)
        // EM02 wire current (+0.10A discharge) matches ERideKit +discharge / -charge natively!
        XCTAssertEqual(obs.lineCurrentAmps ?? 0, 0.10, accuracy: 0.005)
        XCTAssertEqual(obs.powerWatts ?? 0, 7.967, accuracy: 0.05)
        XCTAssertEqual(obs.batteryPercent ?? 0, 83.0, accuracy: 0.01)
        XCTAssertEqual(obs.controllerTempC ?? 0, 24.0, accuracy: 0.1)

        let summary = try XCTUnwrap(obs.bmsSummary)
        XCTAssertEqual(summary.protocolLabel, "陆行电量计")
        XCTAssertNil(summary.deviceModel)
        XCTAssertEqual(summary.cellCount, 20)
        XCTAssertEqual(summary.cellVoltagesVolts.count, 20)
        XCTAssertEqual(summary.minCellVolts ?? 0, 3.981, accuracy: 0.001)
        XCTAssertEqual(summary.maxCellVolts ?? 0, 3.988, accuracy: 0.001)
        XCTAssertEqual(summary.deltaCellMillivolts, 7)
        XCTAssertEqual(summary.designCapacityAh ?? 0, 113.0, accuracy: 0.05)
        XCTAssertEqual(summary.remainingCapacityAh ?? 0, 93.79, accuracy: 0.05)
        XCTAssertEqual(summary.cellTemperaturesC, [24.0, 24.0, 24.0, 24.0])
        XCTAssertNil(summary.mosfetTempC)
        XCTAssertNil(summary.cycleCount)

        // Relay (90B): MUST return [] (watchdog liveness gate), MUST NOT merge relay voltage 79.177V into pack voltage!
        let relayFrame = Self.makeRelayFrame(relayVoltageMv: 79_177, brandCode: 4, relayName: "JK-BD6A24S10P")
        XCTAssertEqual(relayFrame.count, 95)
        let relayObs = driver.ingestNotification(data: relayFrame, characteristicUUID: "0000ffe1-0000-1000-8000-00805f9b34fb", timestamp: Date(), uptime: 1.5)
        XCTAssertTrue(relayObs.isEmpty, "Metadata-only relay frame MUST NOT emit observation or reset watchdog")
        XCTAssertEqual(driver.lastRealtime?.packVoltageVolts ?? 0, 79.670, accuracy: 0.005, "Relay board voltage must NEVER overwrite pack voltage")
        XCTAssertEqual(driver.currentBMSTelemetrySummary?.protocolLabel, "陆行电量计（中继：极空）")
        XCTAssertEqual(driver.currentBMSTelemetrySummary?.deviceModel, "JK-BD6A24S10P")

        // Brand table spot-checks (including unmapped code 27 and self-brand 8)
        XCTAssertEqual(LuxingBMSProtocol.relayBrandName(for: 1), "彦阳")
        XCTAssertEqual(LuxingBMSProtocol.relayBrandName(for: 4), "极空")
        XCTAssertEqual(LuxingBMSProtocol.relayBrandName(for: 6), "达锂")
        XCTAssertEqual(LuxingBMSProtocol.relayBrandName(for: 8), "陆行电量计")
        XCTAssertEqual(LuxingBMSProtocol.relayBrandName(for: 10), "蓝宝（带天线）")
        XCTAssertEqual(LuxingBMSProtocol.relayBrandName(for: 26), "新途")
        XCTAssertNil(LuxingBMSProtocol.relayBrandName(for: 27))
        XCTAssertEqual(LuxingBMSProtocol.relayBrandName(for: 28), "优旦")
        XCTAssertEqual(LuxingBMSProtocol.relayBrandName(for: 34), "美顺")
        XCTAssertNil(LuxingBMSProtocol.relayBrandName(for: 0))
        XCTAssertNil(LuxingBMSProtocol.relayBrandName(for: 35))

        // Cycles (96B): MUST return [] (watchdog liveness gate); 128 -> 0 -> 0xFFFF -> 128 transitions cleanly
        let cycles128 = Self.makeCyclesFrame(cycles: 128)
        XCTAssertEqual(cycles128.count, 101)
        XCTAssertTrue(driver.ingestNotification(data: cycles128, characteristicUUID: "FFE1", timestamp: Date(), uptime: 2.0).isEmpty)
        XCTAssertEqual(driver.currentBMSTelemetrySummary?.cycleCount, 128)

        XCTAssertTrue(driver.ingestNotification(data: Self.makeCyclesFrame(cycles: 0), characteristicUUID: "FFE1", timestamp: Date(), uptime: 2.1).isEmpty)
        XCTAssertEqual(driver.currentBMSTelemetrySummary?.cycleCount, 0)

        XCTAssertTrue(driver.ingestNotification(data: Self.makeCyclesFrame(cycles: 0xFFFF), characteristicUUID: "FFE1", timestamp: Date(), uptime: 2.2).isEmpty)
        XCTAssertNil(driver.currentBMSTelemetrySummary?.cycleCount)

        XCTAssertTrue(driver.ingestNotification(data: cycles128, characteristicUUID: "FFE1", timestamp: Date(), uptime: 2.3).isEmpty)
        XCTAssertEqual(driver.currentBMSTelemetrySummary?.cycleCount, 128)

        // Info (178B): accepted & consumed cleanly without emitting observation or altering summary
        let infoFrame = Self.makeInfoFrame()
        XCTAssertEqual(infoFrame.count, 183)
        let summaryBeforeInfo = driver.currentBMSTelemetrySummary
        XCTAssertTrue(driver.ingestNotification(data: infoFrame, characteristicUUID: "FFE1", timestamp: Date(), uptime: 2.4).isEmpty)
        XCTAssertEqual(driver.currentBMSTelemetrySummary, summaryBeforeInfo)

        // Next live realtime frame carries the relayed brand, model, and cycleCount in bmsSummary + diagnostics!
        let nextLive = driver.ingestNotification(data: realFrame, characteristicUUID: "FFE1", timestamp: Date(), uptime: 3.0)
        XCTAssertEqual(nextLive.count, 1)
        XCTAssertEqual(nextLive[0].bmsSummary?.protocolLabel, "陆行电量计（中继：极空）")
        XCTAssertEqual(nextLive[0].bmsSummary?.deviceModel, "JK-BD6A24S10P")
        XCTAssertEqual(nextLive[0].bmsSummary?.cycleCount, 128)
        XCTAssertEqual(nextLive[0].diagnostics["luxing.relayBrand"], "极空")
        XCTAssertEqual(nextLive[0].diagnostics["luxing.relayName"], "JK-BD6A24S10P")
        XCTAssertEqual(nextLive[0].diagnostics["luxing.cycles"], "128")

        // Self-brand code 8 ("陆行电量计") with empty name must NOT double up as "陆行电量计（中继：陆行电量计）"
        XCTAssertTrue(driver.ingestNotification(data: Self.makeRelayFrame(relayVoltageMv: 0, brandCode: 8, relayName: ""), characteristicUUID: "FFE1", timestamp: Date(), uptime: 3.1).isEmpty)
        XCTAssertEqual(driver.currentBMSTelemetrySummary?.protocolLabel, "陆行电量计")
        XCTAssertNil(driver.currentBMSTelemetrySummary?.deviceModel)

        // Unrelated characteristic UUID is ignored
        XCTAssertTrue(driver.ingestNotification(data: realFrame, characteristicUUID: "FFE2", timestamp: Date(), uptime: 3.2).isEmpty)
    }

    // MARK: - Polarity, Signed Int8-40 Temps, Explicit Cell Extremes & Stale-Clearing

    func testPolarityTempsExplicitCellExtremesStaleClearingAndSentinelGate() throws {
        let driver = LuxingBMSDriver()
        let realFrame = try XCTUnwrap(LuxingBMSProtocol.data(fromHex: realCaptureEM2APPHex))
        let initObs = driver.ingestNotification(data: realFrame, characteristicUUID: "FFE1", timestamp: Date(), uptime: 1.0)
        XCTAssertEqual(initObs.count, 1)

        // Charging frame (-12.50A raw), MOS 42°C, balancer 0x80 invalid, NTC [26°C, 0x80 invalid, 0xFF invalid],
        // partial cells (500mV & 5500mV excluded) + explicit min/max extremes (3.050V / 4.200V -> 1150mV)
        var synth = [UInt8](repeating: 0, count: LuxingBMSProtocol.realtimeByteCount)
        synth[0] = 4
        synth[2] = 2
        synth[3] = 82   // 82 - 40 = 42°C
        synth[4] = 1
        synth[5] = 0x80 // signed Int8(-128) - 40 = -168 -> invalid (must NOT decode as +88°C)
        synth[7] = 3
        synth[8] = 66   // 26°C
        synth[9] = 0x80 // invalid
        synth[10] = 0xFF // invalid
        Self.putUInt32LE(&synth, at: 22, 78_890)
        Self.putInt32LE(&synth, at: 26, -1250) // -12.50A charging on wire -> -12.50A ERideKit
        Self.putUInt16LE(&synth, at: 30, 4200)
        Self.putUInt16LE(&synth, at: 32, 500)   // boundary excluded
        Self.putUInt16LE(&synth, at: 34, 5500)  // boundary excluded
        Self.putUInt16LE(&synth, at: 36, 0xFFFF)
        Self.putUInt16LE(&synth, at: 92, 4200)  // explicit max
        Self.putUInt16LE(&synth, at: 94, 3050)  // explicit min
        Self.putUInt16LE(&synth, at: 102, 780)  // 78.0Ah
        synth[106] = 63

        let chargeFrame = Self.makeModbusReply(payload: synth)
        let obsCharge = driver.ingestNotification(data: chargeFrame, characteristicUUID: "FFE1", timestamp: Date(), uptime: 2.0)
        XCTAssertEqual(obsCharge.count, 1)
        XCTAssertEqual(obsCharge[0].lineCurrentAmps ?? 0, -12.50, accuracy: 0.01)
        XCTAssertEqual(obsCharge[0].powerWatts ?? 0, -(78.89 * 12.50), accuracy: 0.5)
        XCTAssertEqual(obsCharge[0].controllerTempC ?? 0, 42.0, accuracy: 0.1)
        XCTAssertEqual(obsCharge[0].bmsSummary?.mosfetTempC ?? 0, 42.0, accuracy: 0.1)
        XCTAssertEqual(obsCharge[0].bmsSummary?.cellTemperaturesC, [26.0])
        XCTAssertEqual(obsCharge[0].bmsSummary?.cellVoltagesVolts, [4.2])
        XCTAssertEqual(obsCharge[0].bmsSummary?.minCellVolts ?? 0, 3.050, accuracy: 0.001)
        XCTAssertEqual(obsCharge[0].bmsSummary?.maxCellVolts ?? 0, 4.200, accuracy: 0.001)
        XCTAssertEqual(obsCharge[0].bmsSummary?.deltaCellMillivolts, 1150)

        // Temperature bounds check: 0x01 = -39°C, 0x7F = +87°C, 0x00 & 0xFF & 0x80 rejected
        XCTAssertEqual(LuxingBMSProtocol.decodeOffsetTemp(0x01), -39.0)
        XCTAssertEqual(LuxingBMSProtocol.decodeOffsetTemp(0x7F), 87.0)
        XCTAssertNil(LuxingBMSProtocol.decodeOffsetTemp(0x00))
        XCTAssertNil(LuxingBMSProtocol.decodeOffsetTemp(0x80))
        XCTAssertNil(LuxingBMSProtocol.decodeOffsetTemp(0xFF))

        // invertCurrentPolarity flips current & power cleanly while preserving partial-cell explicit extremes
        var invertedProfile = VehicleProfile(name: "LuXing Inverted", batteryPluginID: LuxingBMSDriver.pluginID)
        invertedProfile.pluginConfigs[LuxingBMSDriver.pluginID] = LuxingBMSConfig(invertCurrentPolarity: true).encodedData()
        driver.configure(profile: invertedProfile)
        XCTAssertEqual(driver.lastRealtime?.dischargeCurrentAmps ?? 0, 12.50, accuracy: 0.01)
        let obsInverted = driver.ingestNotification(data: chargeFrame, characteristicUUID: "FFE1", timestamp: Date(), uptime: 2.5)
        XCTAssertEqual(obsInverted.count, 1)
        XCTAssertEqual(obsInverted[0].lineCurrentAmps ?? 0, 12.50, accuracy: 0.01)
        XCTAssertEqual(obsInverted[0].powerWatts ?? 0, 78.89 * 12.50, accuracy: 0.5)
        XCTAssertEqual(obsInverted[0].bmsSummary?.minCellVolts ?? 0, 3.050, accuracy: 0.001)
        XCTAssertEqual(obsInverted[0].bmsSummary?.maxCellVolts ?? 0, 4.200, accuracy: 0.001)
        XCTAssertEqual(obsInverted[0].bmsSummary?.deltaCellMillivolts, 1150)

        // Single-sided valid explicit cell extreme (max valid, min 0xFFFF)
        var oneSide = [UInt8](repeating: 0, count: LuxingBMSProtocol.realtimeByteCount)
        Self.putUInt32LE(&oneSide, at: 22, 74_000)
        Self.putInt32LE(&oneSide, at: 26, 0)
        Self.putUInt16LE(&oneSide, at: 92, 4180)
        Self.putUInt16LE(&oneSide, at: 94, 0xFFFF)
        oneSide[106] = 70
        let obsOneSide = driver.ingestNotification(data: Self.makeModbusReply(payload: oneSide), characteristicUUID: "FFE1", timestamp: Date(), uptime: 3.0)
        XCTAssertEqual(obsOneSide.count, 1)
        XCTAssertEqual(obsOneSide[0].bmsSummary?.maxCellVolts ?? 0, 4.180, accuracy: 0.001)
        XCTAssertNil(obsOneSide[0].bmsSummary?.minCellVolts)
        XCTAssertNil(obsOneSide[0].bmsSummary?.deltaCellMillivolts)

        // Degraded live frame MUST overwrite & clear stale cells, temps, MOS, current, power, capacity & remainingAh
        var degraded = [UInt8](repeating: 0, count: LuxingBMSProtocol.realtimeByteCount)
        degraded[0] = 0
        Self.putUInt32LE(&degraded, at: 22, 76_000)
        Self.putInt32LE(&degraded, at: 26, Int32.max)
        Self.putUInt16LE(&degraded, at: 92, 0xFFFF)
        Self.putUInt16LE(&degraded, at: 94, 0xFFFF)
        Self.putUInt16LE(&degraded, at: 102, 20_001) // 2000.1Ah out of range -> nil
        degraded[106] = 60
        let obsDegraded = driver.ingestNotification(data: Self.makeModbusReply(payload: degraded), characteristicUUID: "FFE1", timestamp: Date(), uptime: 4.0)
        XCTAssertEqual(obsDegraded.count, 1)
        XCTAssertEqual(obsDegraded[0].batteryVoltageVolts ?? 0, 76.0, accuracy: 0.01)
        XCTAssertEqual(obsDegraded[0].batteryPercent ?? 0, 60.0, accuracy: 0.01)
        XCTAssertNil(obsDegraded[0].lineCurrentAmps)
        XCTAssertNil(obsDegraded[0].powerWatts)
        XCTAssertNil(obsDegraded[0].controllerTempC)
        XCTAssertNil(obsDegraded[0].bmsSummary?.cellCount)
        XCTAssertEqual(obsDegraded[0].bmsSummary?.cellVoltagesVolts, [])
        XCTAssertNil(obsDegraded[0].bmsSummary?.minCellVolts)
        XCTAssertNil(obsDegraded[0].bmsSummary?.maxCellVolts)
        XCTAssertNil(obsDegraded[0].bmsSummary?.deltaCellMillivolts)
        XCTAssertEqual(obsDegraded[0].bmsSummary?.cellTemperaturesC, [])
        XCTAssertNil(obsDegraded[0].bmsSummary?.mosfetTempC)
        XCTAssertNil(obsDegraded[0].bmsSummary?.designCapacityAh)
        XCTAssertNil(obsDegraded[0].bmsSummary?.remainingCapacityAh)

        // Sentinel-only / static-capacity-only 108B frame AFTER lock: clears stale electrical fields AND returns []!
        var capOnly = [UInt8](repeating: 0, count: LuxingBMSProtocol.realtimeByteCount)
        Self.putUInt32LE(&capOnly, at: 22, 0xFFFF_FFFF)
        Self.putInt32LE(&capOnly, at: 26, Int32.max)
        Self.putUInt16LE(&capOnly, at: 102, 1130) // static 113.0Ah only
        capOnly[106] = 0xFF
        let obsCapOnly = driver.ingestNotification(data: Self.makeModbusReply(payload: capOnly), characteristicUUID: "FFE1", timestamp: Date(), uptime: 5.0)
        XCTAssertTrue(obsCapOnly.isEmpty, "Static-capacity-only realtime frame MUST NOT refresh watchdog liveness")
        XCTAssertNil(driver.lastRealtime?.packVoltageVolts)
        XCTAssertNil(driver.lastRealtime?.dischargeCurrentAmps)
        XCTAssertNil(driver.lastRealtime?.socPercent)
        XCTAssertEqual(driver.lastRealtime?.designCapacityAh ?? 0, 113.0, accuracy: 0.05)

        // Coalesced [current-only live realtime, empty relay] emits 1 observation with updated relay label
        var curOnly = [UInt8](repeating: 0, count: LuxingBMSProtocol.realtimeByteCount)
        Self.putUInt32LE(&curOnly, at: 22, 0xFFFF_FFFF)
        Self.putInt32LE(&curOnly, at: 26, 500)
        Self.putUInt16LE(&curOnly, at: 102, 0xFFFF)
        curOnly[106] = 0xFF
        _ = driver.ingestNotification(data: Self.makeRelayFrame(relayVoltageMv: 0, brandCode: 4, relayName: "JK-Test"), characteristicUUID: "FFE1", timestamp: Date(), uptime: 5.5)
        XCTAssertEqual(driver.currentBMSTelemetrySummary?.protocolLabel, "陆行电量计（中继：极空）")
        var coalesced = Self.makeModbusReply(payload: curOnly)
        coalesced.append(Self.makeRelayFrame(relayVoltageMv: 0, brandCode: 0, relayName: ""))
        let obsCoal = driver.ingestNotification(data: coalesced, characteristicUUID: "FFE1", timestamp: Date(), uptime: 6.0)
        XCTAssertEqual(obsCoal.count, 1)
        XCTAssertEqual(obsCoal[0].bmsSummary?.protocolLabel, "陆行电量计")
        XCTAssertNil(obsCoal[0].bmsSummary?.deviceModel)
    }

    // MARK: - Pre-Lock Rejection, Modbus 0x83 Exceptions & Adaptive 3-Block Rotation

    func testPreLockRejectionsExceptionsAdaptiveRotationAndTimeoutRecovery() throws {
        let exFrame = try XCTUnwrap(LuxingBMSProtocol.data(fromHex: modbusException02Hex))
        let realFrame = try XCTUnwrap(LuxingBMSProtocol.data(fromHex: realCaptureEM2APPHex))
        let relayFrame = Self.makeRelayFrame(relayVoltageMv: 79_000, brandCode: 6, relayName: "Daly-16S")
        let cyclesFrame = Self.makeCyclesFrame(cycles: 42)

        // 1. All-sentinel, all-zero 108B, pre-realtime 90B/96B, and 0x83 exception MUST NOT lock or emit observations
        var sentinelPayload = [UInt8](repeating: 0, count: LuxingBMSProtocol.realtimeByteCount)
        Self.putUInt32LE(&sentinelPayload, at: 22, 0xFFFF_FFFF)
        Self.putInt32LE(&sentinelPayload, at: 26, Int32.max)
        Self.putUInt16LE(&sentinelPayload, at: 102, 0xFFFF)
        sentinelPayload[106] = 0xFF
        let bogusFrames = [
            Self.makeModbusReply(payload: sentinelPayload),
            Self.makeModbusReply(payload: [UInt8](repeating: 0, count: LuxingBMSProtocol.realtimeByteCount)),
            Self.makeModbusReply(payload: [UInt8](repeating: 0, count: LuxingBMSProtocol.relayByteCount)),
            Self.makeModbusReply(payload: [UInt8](repeating: 0, count: LuxingBMSProtocol.cyclesByteCount)),
            exFrame
        ]
        for bogus in bogusFrames {
            let fresh = LuxingBMSDriver()
            _ = fresh.initialHandshakeCommands()
            let obs = fresh.ingestNotification(data: bogus, characteristicUUID: "FFE1", timestamp: Date(), uptime: 1.0)
            XCTAssertTrue(obs.isEmpty)
            XCTAssertFalse(fresh.hasReceivedLiveFrame)
            XCTAssertNil(fresh.currentBMSTelemetrySummary)
        }

        // Pre-lock Modbus 0x83 sets diagnostic message and clears pending step
        let exDriver = LuxingBMSDriver()
        _ = exDriver.initialHandshakeCommands()
        XCTAssertTrue(exDriver.ingestNotification(data: exFrame, characteristicUUID: "FFE1", timestamp: Date(), uptime: 1.0).isEmpty)
        XCTAssertEqual(exDriver.lastExceptionCode, 0x02)
        XCTAssertNotNil(exDriver.lastDiagnosticMessage)
        XCTAssertFalse(exDriver.hasReceivedLiveFrame)

        // 2. Single-in-flight + 1.5s timeout clears partial buffer & retries realtime before first live frame
        let timeoutDriver = LuxingBMSDriver()
        XCTAssertEqual(timeoutDriver.pollCommand(nowUptime: 10.0), LuxingBMSProtocol.realtimeCommand)
        // Feed partial garbage fragment into buffer
        XCTAssertTrue(timeoutDriver.ingestNotification(data: Data([0x01, 0x03, 0x6C, 0x11, 0x22]), characteristicUUID: "FFE1", timestamp: Date(), uptime: 10.2).isEmpty)
        XCTAssertGreaterThan(timeoutDriver.bufferedByteCount, 0)
        // Within 1.5s timeout -> single-in-flight returns nil
        XCTAssertNil(timeoutDriver.pollCommand(nowUptime: 11.0))
        // At 1.5s timeout -> clears partial buffer & retries realtime
        XCTAssertEqual(timeoutDriver.pollCommand(nowUptime: 11.5), LuxingBMSProtocol.realtimeCommand)
        XCTAssertEqual(timeoutDriver.bufferedByteCount, 0, "1.5s timeout MUST clear partial buffer")

        // 3. Adaptive 3-block rotation:
        //    Cycle 1 -> relay, Cycle 2 -> cycles, Cycles 3 & 4 -> realtime only, Cycle 5 -> oldest (relay), Cycle 10 -> cycles
        let rot = LuxingBMSDriver()
        XCTAssertEqual(rot.initialHandshakeCommands(), [LuxingBMSProtocol.realtimeCommand])

        // Cycle 1 realtime reply at t=1.0
        XCTAssertEqual(rot.ingestNotification(data: realFrame, characteristicUUID: "FFE1", timestamp: Date(), uptime: 1.0).count, 1)
        // Min 0.3s pacing check
        XCTAssertNil(rot.pollCommand(nowUptime: 1.2))
        // Cycle 1 follows with relay
        XCTAssertEqual(rot.pollCommand(nowUptime: 1.5), LuxingBMSProtocol.relayCommand)
        // Single-in-flight blocks while relay pending
        XCTAssertNil(rot.pollCommand(nowUptime: 2.0))
        XCTAssertTrue(rot.ingestNotification(data: relayFrame, characteristicUUID: "FFE1", timestamp: Date(), uptime: 2.1).isEmpty)

        // Cycle 2: realtime -> cycles
        XCTAssertEqual(rot.pollCommand(nowUptime: 3.0), LuxingBMSProtocol.realtimeCommand)
        XCTAssertEqual(rot.ingestNotification(data: realFrame, characteristicUUID: "FFE1", timestamp: Date(), uptime: 3.2).count, 1)
        XCTAssertEqual(rot.pollCommand(nowUptime: 3.6), LuxingBMSProtocol.cyclesCommand)
        XCTAssertTrue(rot.ingestNotification(data: cyclesFrame, characteristicUUID: "FFE1", timestamp: Date(), uptime: 3.8).isEmpty)

        // Cycle 3 & 4: realtime only
        XCTAssertEqual(rot.pollCommand(nowUptime: 5.0), LuxingBMSProtocol.realtimeCommand)
        XCTAssertEqual(rot.ingestNotification(data: realFrame, characteristicUUID: "FFE1", timestamp: Date(), uptime: 5.2).count, 1)
        XCTAssertEqual(rot.pollCommand(nowUptime: 6.0), LuxingBMSProtocol.realtimeCommand)
        XCTAssertEqual(rot.ingestNotification(data: realFrame, characteristicUUID: "FFE1", timestamp: Date(), uptime: 6.2).count, 1)

        // Cycle 5 (5 % 5 == 0): relay was last updated at 2.1 <= cycles at 3.8 -> picks relay!
        XCTAssertEqual(rot.pollCommand(nowUptime: 7.0), LuxingBMSProtocol.realtimeCommand)
        XCTAssertEqual(rot.ingestNotification(data: realFrame, characteristicUUID: "FFE1", timestamp: Date(), uptime: 7.2).count, 1)
        XCTAssertEqual(rot.pollCommand(nowUptime: 7.6), LuxingBMSProtocol.relayCommand)
        // Post-lock Modbus 0x83 exception advances pending relay back to realtime without emitting observation!
        XCTAssertTrue(rot.ingestNotification(data: exFrame, characteristicUUID: "FFE1", timestamp: Date(), uptime: 7.8).isEmpty)
        XCTAssertEqual(rot.pollCommand(nowUptime: 8.5), LuxingBMSProtocol.realtimeCommand)

        // Timeout after live flow skips timed-out block and advances
        XCTAssertEqual(rot.ingestNotification(data: realFrame, characteristicUUID: "FFE1", timestamp: Date(), uptime: 8.7).count, 1)
        // Now at cycle 6..9 -> realtime, then cycle 10 -> relay (since 7.8 errored, lastRelayUptime still 2.1 <= 3.8)
        var t = 10.0
        for _ in 7...10 {
            XCTAssertEqual(rot.pollCommand(nowUptime: t), LuxingBMSProtocol.realtimeCommand)
            XCTAssertEqual(rot.ingestNotification(data: realFrame, characteristicUUID: "FFE1", timestamp: Date(), uptime: t + 0.1).count, 1)
            t += 1.0
        }
        // Cycle 10 picks relay (oldest); simulate 1.5s timeout on relay -> advances cleanly to realtime!
        XCTAssertEqual(rot.pollCommand(nowUptime: t), LuxingBMSProtocol.relayCommand)
        XCTAssertNil(rot.pollCommand(nowUptime: t + 1.0))
        XCTAssertEqual(rot.pollCommand(nowUptime: t + 1.6), LuxingBMSProtocol.realtimeCommand)
    }

    // MARK: - Pending-Aware Embedded Frame Resync & Echo Skipping

    func testPendingAwareEmbeddedResyncFragmentProtectionAndEchoSkipping() throws {
        let realFrame = try XCTUnwrap(LuxingBMSProtocol.data(fromHex: realCaptureEM2APPHex))

        // 1. Corrupt long-frame header `01 03 B2` (183B) ahead of authentic 113B realtime frame resyncs immediately
        var blocked = try XCTUnwrap(LuxingBMSProtocol.data(fromHex: "01 03 B2"))
        blocked.append(realFrame)
        let resyncDriver = LuxingBMSDriver()
        let resyncObs = resyncDriver.ingestNotification(data: blocked, characteristicUUID: "FFE1", timestamp: Date(), uptime: 1.0)
        XCTAssertEqual(resyncObs.count, 1)
        XCTAssertEqual(resyncObs[0].batteryVoltageVolts ?? 0, 79.670, accuracy: 0.005)

        // 2. Legitimate fragmented 108B realtime frame matching pending realtime request MUST NOT be truncated
        //    even when its payload embeds a CRC-valid 95B relay frame sequence!
        let fragDriver = LuxingBMSDriver()
        _ = fragDriver.initialHandshakeCommands()
        var craftedRelayPayload = [UInt8](repeating: 0, count: LuxingBMSProtocol.relayByteCount)
        Self.putUInt32LE(&craftedRelayPayload, at: 11, 72_000) // aligns to outer payload[8 + 3 + 11 = 22] -> 72.0V
        Self.putInt32LE(&craftedRelayPayload, at: 15, 0)       // aligns to outer payload[8 + 3 + 15 = 26] -> 0.0A
        let craftedRelayFrame = [UInt8](Self.makeModbusReply(payload: craftedRelayPayload))
        var decoyPayload = [UInt8](repeating: 0, count: LuxingBMSProtocol.realtimeByteCount)
        for idx in 0..<craftedRelayFrame.count {
            decoyPayload[8 + idx] = craftedRelayFrame[idx]
        }
        decoyPayload[106] = 75
        let fullDecoyBytes = [UInt8](Self.makeModbusReply(payload: decoyPayload))
        XCTAssertEqual(fullDecoyBytes.count, 113)

        let part1 = Data(fullDecoyBytes[0..<106])
        let part2 = Data(fullDecoyBytes[106..<113])
        XCTAssertTrue(fragDriver.ingestNotification(data: part1, characteristicUUID: "FFE1", timestamp: Date(), uptime: 1.0).isEmpty)
        let fragObs = fragDriver.ingestNotification(data: part2, characteristicUUID: "FFE1", timestamp: Date(), uptime: 1.1)
        XCTAssertEqual(fragObs.count, 1)
        XCTAssertEqual(fragObs[0].batteryVoltageVolts ?? 0, 72.0, accuracy: 0.005)
        XCTAssertEqual(fragObs[0].batteryPercent ?? 0, 75.0, accuracy: 0.01)

        // 3. Echoed 8B FC03 requests on duplex FFE1 are skipped with zero checksum errors
        var acc = LuxingBMSFrameAccumulator()
        var echoStream: [UInt8] = []
        for cmd in LuxingBMSProtocol.allPermittedCommands {
            echoStream.append(contentsOf: [UInt8](cmd))
        }
        echoStream.append(contentsOf: [UInt8](realFrame))
        let extracted = acc.feed(Data(echoStream))
        XCTAssertEqual(extracted, [realFrame])
        XCTAssertEqual(acc.checksumErrors, 0)
        XCTAssertEqual(acc.validFrames, 1)
    }

    // MARK: - Non-Zero startIndex Data.dropFirst(...) Slice Safety

    func testNonZeroStartIndexDataSlicesSafeAcrossAllAPIs() throws {
        let realFrame = try XCTUnwrap(LuxingBMSProtocol.data(fromHex: realCaptureEM2APPHex))
        let relayFrame = Self.makeRelayFrame(relayVoltageMv: 75_000, brandCode: 4, relayName: "JK-Slice")
        let cyclesFrame = Self.makeCyclesFrame(cycles: 99)
        let exFrame = try XCTUnwrap(LuxingBMSProtocol.data(fromHex: modbusException02Hex))

        let slicedCmd = (Data([0xDE, 0xAD]) + LuxingBMSProtocol.realtimeCommand).dropFirst(2)
        XCTAssertNotEqual(slicedCmd.startIndex, 0)
        XCTAssertTrue(LuxingBMSProtocol.isPermittedReadOnlyCommand(slicedCmd))

        let policy = LuxingBMSCommandGuardPolicy()
        XCTAssertEqual(policy.validateOutbound(slicedCmd, permission: .readOnlyTelemetry), .allowed)

        let slicedReal = (Data([0xAA, 0xBB, 0xCC]) + realFrame).dropFirst(3)
        let slicedRelay = (Data([0x11, 0x22]) + relayFrame).dropFirst(2)
        let slicedCycles = (Data([0x33]) + cyclesFrame).dropFirst(1)
        let slicedEx = (Data([0x44, 0x55]) + exFrame).dropFirst(2)
        XCTAssertNotEqual(slicedReal.startIndex, 0)
        XCTAssertNotEqual(slicedRelay.startIndex, 0)
        XCTAssertNotEqual(slicedCycles.startIndex, 0)
        XCTAssertNotEqual(slicedEx.startIndex, 0)

        XCTAssertTrue(LuxingBMSProtocol.verifyModbusResponse(slicedReal))
        XCTAssertTrue(LuxingBMSProtocol.verifyModbusResponse(slicedRelay))
        XCTAssertTrue(LuxingBMSProtocol.verifyModbusResponse(slicedCycles))
        XCTAssertTrue(LuxingBMSProtocol.verifyModbusResponse(slicedEx))

        XCTAssertNotNil(LuxingBMSProtocol.parseFrame(slicedReal))
        XCTAssertNotNil(LuxingBMSProtocol.parseFrame(slicedRelay))
        XCTAssertNotNil(LuxingBMSProtocol.parseFrame(slicedCycles))
        XCTAssertEqual(LuxingBMSProtocol.parseFrame(slicedEx), .modbusException(code: 0x02))

        var acc = LuxingBMSFrameAccumulator()
        XCTAssertEqual(acc.feed(slicedReal), [realFrame])
        XCTAssertEqual(acc.feed(slicedRelay), [relayFrame])
        XCTAssertEqual(acc.feed(slicedCycles), [cyclesFrame])
        XCTAssertEqual(acc.feed(slicedEx), [exFrame])

        let driver = LuxingBMSDriver()
        let obs = driver.ingestNotification(data: slicedReal, characteristicUUID: "FFE1", timestamp: Date(), uptime: 1.0)
        XCTAssertEqual(obs.count, 1)
        XCTAssertEqual(obs[0].batteryPercent ?? 0, 83.0, accuracy: 0.01)

        let cfgData = try XCTUnwrap(LuxingBMSConfig(
            autoConnect: false,
            pollIntervalMs: 1500,
            invertCurrentPolarity: true,
            whitelistedNameKeywords: ["MYEM02"],
            boundPeripheralName: "EM2APP-A581"
        ).encodedData())
        let slicedCfg = (Data([0x99, 0x88]) + cfgData).dropFirst(2)
        XCTAssertNotEqual(slicedCfg.startIndex, 0)
        let decodedCfg = try XCTUnwrap(LuxingBMSConfig.decode(from: slicedCfg))
        XCTAssertFalse(decodedCfg.autoConnect)
        XCTAssertEqual(decodedCfg.pollIntervalMs, 1500)
        XCTAssertTrue(decodedCfg.invertCurrentPolarity)
        XCTAssertEqual(decodedCfg.whitelistedNameKeywords, ["MYEM02"])
        XCTAssertEqual(decodedCfg.boundPeripheralName, "EM2APP-A581")
    }

    // MARK: - CommandGuardPolicy Fail-Closed Matrix

    func testCommandGuardPolicyFailClosedMatrix() {
        let policy = LuxingBMSCommandGuardPolicy()
        XCTAssertEqual(policy.policyID, "guard.battery.luxing_bms")

        for cmd in LuxingBMSProtocol.allPermittedCommands {
            XCTAssertEqual(policy.validateOutbound(cmd, permission: .readOnlyTelemetry), .allowed)
            XCTAssertFalse(policy.validateOutbound(cmd, permission: .whitelistedDisplayControl).isAllowed)
            XCTAssertFalse(policy.validateOutbound(cmd, permission: .explicitUserPairing).isAllowed)
        }

        // Construct valid-CRC forbidden frames
        func withCRC(_ body: [UInt8]) -> Data {
            let crc = LuxingBMSProtocol.crc16Modbus(body)
            return Data(body + [UInt8(crc & 0xFF), UInt8((crc >> 8) & 0xFF)])
        }

        var badCrcRealtime = [UInt8](LuxingBMSProtocol.realtimeCommand)
        badCrcRealtime[7] ^= 0xFF

        let forbidden: [Data] = [
            Data(),
            Data([0x01, 0x03, 0x0F, 0xFC]),                              // truncated
            Data([UInt8](LuxingBMSProtocol.realtimeCommand) + [0x00]),   // oversized
            Data(badCrcRealtime),                                        // bad CRC
            withCRC([0x01, 0x06, 0x0F, 0xFC, 0x00, 0x01]),               // FC06 write single register
            withCRC([0x01, 0x10, 0x0F, 0xFC, 0x00, 0x01, 0x02, 0x00, 0x01]), // FC10 write multiple
            withCRC([0x01, 0x03, 0x00, 0x00, 0x00, 0x10]),               // non-whitelisted FC03 address
            withCRC([0x01, 0x03, 0x0F, 0xFC, 0x00, 0x35]),               // wrong register count
            withCRC([0x02, 0x03, 0x0F, 0xFC, 0x00, 0x36]),               // non-0x01 slave address
            withCRC([0xD2, 0x03, 0x00, 0x00, 0x00, 0x3E])                // Daly Modbus command
        ]

        for perm in [BLELinkPermission.readOnlyTelemetry, .whitelistedDisplayControl, .explicitUserPairing] {
            for frame in forbidden {
                XCTAssertFalse(policy.validateOutbound(frame, permission: perm).isAllowed)
            }
        }
    }

    // MARK: - matchConfidence Collision Rejection & CJ01 Exclusion

    func testMatchConfidenceCollisionRejectionAndCJ01Exclusion() {
        let driver = LuxingBMSDriver(config: LuxingBMSConfig(whitelistedNameKeywords: ["CUSTOMEM"]))
        let boundID = UUID()

        // Valid LuXing names (EM2APP* / EM02* including hex MAC suffix FD01)
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: UUID(), name: "EM2APP-E005", rssi: -55, advertisedServiceUUIDs: ["FFE0"]), boundPeripheralID: nil), 95)
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: UUID(), name: "em2app-a581", rssi: -60, advertisedServiceUUIDs: []), boundPeripheralID: nil), 85)
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: UUID(), name: "EM2APP-FD01", rssi: -55, advertisedServiceUUIDs: [LuxingBMSProtocol.serviceUUIDString]), boundPeripheralID: nil), 95)
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: UUID(), name: "EM02-1234", rssi: -58, advertisedServiceUUIDs: ["FFE0"]), boundPeripheralID: nil), 95)
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: UUID(), name: "", rssi: -58, advertisedServiceUUIDs: ["FFE0"], localName: "EM02-9999"), boundPeripheralID: nil), 95)
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: UUID(), name: "MyCustomEMPack", rssi: -55, advertisedServiceUUIDs: ["FFE0"]), boundPeripheralID: nil), 90)
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: UUID(), name: "MyCustomEMPack", rssi: -55, advertisedServiceUUIDs: []), boundPeripheralID: nil), 80)

        // Unbound generic FFE0 MUST return 0
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: UUID(), name: "GenericUART", rssi: -50, advertisedServiceUUIDs: ["FFE0"]), boundPeripheralID: nil), 0)
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: UUID(), name: "SmartBMS", rssi: -50, advertisedServiceUUIDs: ["FFE0"]), boundPeripheralID: nil), 0)
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: UUID(), name: "", rssi: -50, advertisedServiceUUIDs: [LuxingBMSProtocol.serviceUUIDString]), boundPeripheralID: nil), 0)

        // CJ01 strictly rejected even when bound or advertising FFE0!
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: UUID(), name: "CJ01-8899", rssi: -55, advertisedServiceUUIDs: ["FFE0"]), boundPeripheralID: nil), 0)
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: boundID, name: "cj01-test", rssi: -50, advertisedServiceUUIDs: ["FFE0"]), boundPeripheralID: boundID), 0)
        XCTAssertTrue(LuxingBMSProtocol.isExcludedDeviceName("CJ01-8899"))
        XCTAssertFalse(LuxingBMSProtocol.looksLikeLuxingDeviceName("CJ01-8899"))

        // Nordic NUS & Ninebot NUS (6E400001*) strictly rejected even when bound and named EM2APP!
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: boundID, name: "EM2APP-E005", rssi: -45, advertisedServiceUUIDs: [LuxingBMSProtocol.excludedNordicNUSServiceUUID]), boundPeripheralID: boundID), 0)
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: boundID, name: "EM2APP-E005", rssi: -45, advertisedServiceUUIDs: [LuxingBMSProtocol.excludedNinebotNUSServiceUUID]), boundPeripheralID: boundID), 0)

        // Cross-vendor excluded names return 0 even when bound
        let crossVendor = [
            "JK-B2A20S20P", "JIKONG", "JK_BMS",
            "ANT-BLE24P", "ANTBMS",
            "DALY-BMS", "DL-40D63C3223A2", "DLBMS",
            "JBD-SP17S", "XIAOXIANG",
            "LB-72182", "LINGBO", "LBMC-072",
            "FARD-72680", "FD-84530", "YQ-FOC",
            "NINEBOT-GT2", "SEGWAY-P100", "M365-PRO", "OPENCAN-01"
        ]
        for name in crossVendor {
            let p = BLEDiscoveredPeripheral(id: boundID, name: name, rssi: -50, advertisedServiceUUIDs: ["FFE0"])
            XCTAssertEqual(driver.matchConfidence(for: p, boundPeripheralID: boundID), 0, "Expected 0 for \(name)")
        }

        // Bound custom non-excluded peripheral returns 100
        let boundCustom = BLEDiscoveredPeripheral(id: boundID, name: "MyRenamedMeter", rssi: -55, advertisedServiceUUIDs: ["FFE0"])
        XCTAssertEqual(driver.matchConfidence(for: boundCustom, boundPeripheralID: boundID), 100)
    }

    // MARK: - Config Lossy Decoding & Clamping

    func testConfigLossyDecodingClampingAndProfileRoundtrip() throws {
        let messyJSON = #"{"autoConnect":false,"pollIntervalMs":999999,"invertCurrentPolarity":true,"whitelistedNameKeywords":["  em_custom ","","EM_CUSTOM"],"boundPeripheralName":"  EM2APP-A581  "}"#
        let decoded = try JSONDecoder().decode(LuxingBMSConfig.self, from: Data(messyJSON.utf8))
        XCTAssertFalse(decoded.autoConnect)
        XCTAssertEqual(decoded.pollIntervalMs, 10_000)
        XCTAssertTrue(decoded.invertCurrentPolarity)
        XCTAssertEqual(decoded.whitelistedNameKeywords, ["EM_CUSTOM"])
        XCTAssertEqual(decoded.boundPeripheralName, "EM2APP-A581")

        let lowPoll = try JSONDecoder().decode(LuxingBMSConfig.self, from: Data(#"{"pollIntervalMs":50}"#.utf8))
        XCTAssertEqual(lowPoll.pollIntervalMs, 500)
        XCTAssertTrue(lowPoll.autoConnect)
        XCTAssertFalse(lowPoll.invertCurrentPolarity)

        var profile = VehicleProfile(name: "LuXing Test", batteryPluginID: LuxingBMSDriver.pluginID)
        profile.pluginConfigs[LuxingBMSDriver.pluginID] = decoded.encodedData()
        let driver = LuxingBMSDriver()
        driver.configure(profile: profile)
        XCTAssertEqual(driver.defaultPollIntervalMs, 10_000)
        XCTAssertFalse(driver.currentConfig.autoConnect)
        XCTAssertTrue(driver.currentConfig.invertCurrentPolarity)

        XCTAssertNil(LuxingBMSConfig.decode(from: Data()))
        profile.pluginConfigs[LuxingBMSDriver.pluginID] = Data([0xFF, 0x00])
        driver.configure(profile: profile)
        XCTAssertEqual(driver.defaultPollIntervalMs, 2000)
        XCTAssertTrue(driver.currentConfig.autoConnect)
        XCTAssertFalse(driver.currentConfig.invertCurrentPolarity)
    }

    // MARK: - 10,000-Iteration Deterministic Fuzz Test

    func testLuxingBMSParser10000IterationFuzzNeverCrashes() throws {
        var prng = SeededPRNG(seed: 0x4C55_5849_4E47_0201)
        var acc = LuxingBMSFrameAccumulator()
        let driver = LuxingBMSDriver()
        let guardPolicy = LuxingBMSCommandGuardPolicy()

        let realFrame = try XCTUnwrap(LuxingBMSProtocol.data(fromHex: realCaptureEM2APPHex))
        let relayFrame = Self.makeRelayFrame(relayVoltageMv: 79_000, brandCode: 4, relayName: "JK-Fuzz")
        let cyclesFrame = Self.makeCyclesFrame(cycles: 77)
        let exFrame = try XCTUnwrap(LuxingBMSProtocol.data(fromHex: modbusException02Hex))
        let knownCounts = [
            LuxingBMSProtocol.realtimeByteCount,
            LuxingBMSProtocol.relayByteCount,
            LuxingBMSProtocol.cyclesByteCount,
            LuxingBMSProtocol.infoByteCount
        ]

        for i in 0..<10_000 {
            let mode = i % 5
            let rawData: Data
            if mode == 0 {
                let bytes = prng.nextBytes(count: prng.nextInt(220) + 2)
                rawData = Data(bytes).dropFirst(prng.nextInt(3))
            } else if mode == 1 {
                var bytes: [UInt8] = (i % 3 == 0)
                    ? [0x01, 0x83, UInt8(prng.nextInt(256))]
                    : [0x01, 0x03, UInt8(knownCounts[prng.nextInt(knownCounts.count)])]
                bytes.append(contentsOf: prng.nextBytes(count: prng.nextInt(190)))
                rawData = Data(bytes)
            } else if mode == 2 {
                let pool = [realFrame, relayFrame, cyclesFrame, exFrame]
                let base = [UInt8](pool[prng.nextInt(pool.count)])
                let prefixLen = prng.nextInt(base.count + 1)
                var bytes = Array(base[0..<prefixLen])
                bytes.append(contentsOf: prng.nextBytes(count: prng.nextInt(24)))
                rawData = Data(bytes)
            } else if mode == 3 {
                var combined = [UInt8](realFrame) + [UInt8](relayFrame)
                combined[prng.nextInt(combined.count)] ^= UInt8(1 + prng.nextInt(255))
                let sliceStart = prng.nextInt(min(4, combined.count))
                rawData = Data(combined).dropFirst(sliceStart)
            } else {
                let bc = knownCounts[prng.nextInt(knownCounts.count)]
                let payload = prng.nextBytes(count: bc)
                let frame = Self.makeModbusReply(payload: payload)
                rawData = (Data([0x5A]) + frame).dropFirst(1)
            }

            _ = LuxingBMSProtocol.isPermittedReadOnlyCommand(rawData)
            _ = LuxingBMSProtocol.verifyModbusResponse(rawData)
            _ = LuxingBMSProtocol.parseFrame(rawData, invertCurrentPolarity: (i % 2 == 1))
            _ = guardPolicy.validateOutbound(rawData, permission: .readOnlyTelemetry)
            _ = driver.ingestNotification(
                data: rawData,
                characteristicUUID: "FFE1",
                timestamp: Date(),
                uptime: Double(i) * 0.01
            )

            let expected: Int? = (i % 2 == 0) ? LuxingBMSProtocol.realtimeByteCount : nil
            let frames = acc.feed(rawData, expectedByteCount: expected)
            for frame in frames {
                _ = LuxingBMSProtocol.parseFrame(frame)
            }
            if i % 500 == 0 {
                acc.reset()
                driver.resetSession()
            }
        }
    }
}
