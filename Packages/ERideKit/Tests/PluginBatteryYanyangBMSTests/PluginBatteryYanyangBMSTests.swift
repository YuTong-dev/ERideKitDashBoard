// SPDX-License-Identifier: GPL-3.0-or-later

import ERideDomain
import Foundation
import PluginBatteryYanyangBMS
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

final class PluginBatteryYanyangBMSTests: XCTestCase {

    // MARK: - Frame Builders

    private static func putUInt16LE(_ buf: inout [UInt8], at i: Int, _ v: UInt16) {
        buf[i] = UInt8(v & 0xFF)
        buf[i + 1] = UInt8((v >> 8) & 0xFF)
    }

    private static func putUInt32LE(_ buf: inout [UInt8], at i: Int, _ v: UInt32) {
        buf[i] = UInt8(v & 0xFF)
        buf[i + 1] = UInt8((v >> 8) & 0xFF)
        buf[i + 2] = UInt8((v >> 16) & 0xFF)
        buf[i + 3] = UInt8((v >> 24) & 0xFF)
    }

    private static func putInt32LE(_ buf: inout [UInt8], at i: Int, _ v: Int32) {
        putUInt32LE(&buf, at: i, UInt32(bitPattern: v))
    }

    private static func makeModbusReply(payload: [UInt8], slaveID: UInt8 = 0x01) -> Data {
        var frame: [UInt8] = [slaveID, 0x03, UInt8(payload.count)]
        frame.append(contentsOf: payload)
        let crc = YanyangBMSProtocol.crc16Modbus(frame)
        frame.append(UInt8(crc & 0xFF))
        frame.append(UInt8((crc >> 8) & 0xFF))
        return Data(frame)
    }

    private static func makeModbusException(code: UInt8, slaveID: UInt8 = 0x01) -> Data {
        var frame: [UInt8] = [slaveID, 0x83, code]
        let crc = YanyangBMSProtocol.crc16Modbus(frame)
        frame.append(UInt8(crc & 0xFF))
        frame.append(UInt8((crc >> 8) & 0xFF))
        return Data(frame)
    }

    private static func makePackReply(
        cellCount: UInt8,
        batteryType: UInt8 = 0,
        voltageMv: UInt32,
        rawCurrentCentiADischargePos: Int32,
        powerW: UInt16 = 0
    ) -> Data {
        var p = [UInt8](repeating: 0, count: 12)
        p[0] = cellCount
        p[1] = batteryType
        putUInt32LE(&p, at: 2, voltageMv)
        putInt32LE(&p, at: 6, rawCurrentCentiADischargePos)
        putUInt16LE(&p, at: 10, powerW)
        return makeModbusReply(payload: p)
    }

    private static func makeSocTempCapReply(
        balTempC: Int,
        mosTempC: Int,
        temp1C: Int,
        temp2C: Int,
        designDeciAh: UInt16,
        actualDeciAh: UInt16,
        soc: UInt8,
        soh: UInt8 = 99
    ) -> Data {
        var p = [UInt8](repeating: 0, count: 18)
        p[0] = UInt8(clamping: balTempC + 40)
        p[1] = UInt8(clamping: mosTempC + 40)
        p[2] = UInt8(clamping: temp2C + 40)
        p[3] = UInt8(clamping: temp1C + 40)
        putUInt16LE(&p, at: 12, designDeciAh)
        putUInt16LE(&p, at: 14, actualDeciAh)
        p[16] = soc
        p[17] = soh
        return makeModbusReply(payload: p)
    }

    private static func makeCellsReply(cellsMv: [UInt16]) -> Data {
        var p = [UInt8](repeating: 0, count: cellsMv.count * 2)
        for (idx, mv) in cellsMv.enumerated() {
            putUInt16LE(&p, at: idx * 2, mv)
        }
        return makeModbusReply(payload: p)
    }

    private static func makeStatusFaultReply(runState1: UInt32, warnings: UInt32) -> Data {
        var p = [UInt8](repeating: 0, count: 12)
        putUInt32LE(&p, at: 0, runState1)
        putUInt32LE(&p, at: 8, warnings)
        return makeModbusReply(payload: p)
    }

    // MARK: - Tests

    func testCommandVectorsLinkProfileAndChannelMatching() throws {
        XCTAssertEqual(YanyangBMSProtocol.packCommand, try XCTUnwrap(YanyangBMSProtocol.data(fromHex: "01 03 00 4B 00 06 B5 DE")))
        XCTAssertEqual(YanyangBMSProtocol.socTempCapCommand, try XCTUnwrap(YanyangBMSProtocol.data(fromHex: "01 03 00 70 00 09 84 17")))
        XCTAssertEqual(YanyangBMSProtocol.tempsOnlyCommand, try XCTUnwrap(YanyangBMSProtocol.data(fromHex: "01 03 00 70 00 02 C5 D0")))
        XCTAssertEqual(YanyangBMSProtocol.capSocOnlyCommand, try XCTUnwrap(YanyangBMSProtocol.data(fromHex: "01 03 00 76 00 03 E4 11")))
        XCTAssertEqual(YanyangBMSProtocol.statusFaultCommand, try XCTUnwrap(YanyangBMSProtocol.data(fromHex: "01 03 00 98 00 06 44 27")))
        XCTAssertEqual(YanyangBMSProtocol.runStateOnlyCommand, try XCTUnwrap(YanyangBMSProtocol.data(fromHex: "01 03 00 98 00 02 45 E4")))
        XCTAssertEqual(YanyangBMSProtocol.warningsOnlyCommand, try XCTUnwrap(YanyangBMSProtocol.data(fromHex: "01 03 00 9C 00 02 04 25")))
        XCTAssertEqual(YanyangBMSProtocol.balancingCommand, try XCTUnwrap(YanyangBMSProtocol.data(fromHex: "01 03 00 8B 00 02 B4 21")))
        XCTAssertEqual(YanyangBMSProtocol.hwTypeCommand, try XCTUnwrap(YanyangBMSProtocol.data(fromHex: "01 03 00 07 00 0D 35 CE")))
        XCTAssertEqual(YanyangBMSProtocol.makeCellsCommand(cellCount: 20), try XCTUnwrap(YanyangBMSProtocol.data(fromHex: "01 03 00 51 00 14 14 14")))

        // Cell count clamping (3...32)
        XCTAssertEqual(YanyangBMSProtocol.makeCellsCommand(cellCount: 1), YanyangBMSProtocol.makeCellsCommand(cellCount: 3))
        XCTAssertEqual(YanyangBMSProtocol.makeCellsCommand(cellCount: 64), YanyangBMSProtocol.makeCellsCommand(cellCount: 32))

        let driver = YanyangBMSDriver()
        XCTAssertEqual(driver.pluginID, "battery.yanyang_bms")
        XCTAssertEqual(YanyangBMSDriver.settingsDescriptor.pluginID, "battery.yanyang_bms")
        XCTAssertEqual(YanyangBMSDriver.settingsDescriptor.slotKind, .batteryAndRange)
        XCTAssertTrue(YanyangBMSDriver.settingsDescriptor.supportsBLEScanning)
        XCTAssertFalse(YanyangBMSDriver.settingsDescriptor.supportsDedicatedSettingsSheet)
        XCTAssertFalse(driver.passiveAdvertisementOnly)

        let profile = driver.linkProfile
        XCTAssertEqual(profile.slotID, .batteryBMS)
        XCTAssertEqual(profile.serviceUUIDs, [YanyangBMSProtocol.serviceUUIDString])
        XCTAssertEqual(profile.notifyCharacteristicUUIDs, [YanyangBMSProtocol.notifyUUIDString])
        XCTAssertEqual(profile.writeCharacteristicUUIDs, [YanyangBMSProtocol.writeUUIDString])
        XCTAssertEqual(profile.additionalChannels.count, 3)
        XCTAssertEqual(
            profile.additionalChannels[0],
            BLEGATTChannel(
                serviceUUID: YanyangBMSProtocol.serviceUUIDString,
                writeCharacteristicUUID: YanyangBMSProtocol.notifyUUIDString,
                notifyCharacteristicUUID: YanyangBMSProtocol.notifyUUIDString
            )
        )
        XCTAssertEqual(
            profile.additionalChannels[1],
            BLEGATTChannel(
                serviceUUID: YanyangBMSProtocol.fff0ServiceUUIDString,
                writeCharacteristicUUID: YanyangBMSProtocol.fff2WriteUUIDString,
                notifyCharacteristicUUID: YanyangBMSProtocol.fff1NotifyUUIDString
            )
        )
        XCTAssertEqual(
            profile.additionalChannels[2],
            BLEGATTChannel(
                serviceUUID: YanyangBMSProtocol.ff00ServiceUUIDString,
                writeCharacteristicUUID: YanyangBMSProtocol.ff02WriteUUIDString,
                notifyCharacteristicUUID: YanyangBMSProtocol.ff01NotifyUUIDString
            )
        )
        XCTAssertEqual(
            profile.allCandidateServiceUUIDs,
            [
                YanyangBMSProtocol.serviceUUIDString,
                YanyangBMSProtocol.fff0ServiceUUIDString,
                YanyangBMSProtocol.ff00ServiceUUIDString
            ]
        )
        XCTAssertTrue(profile.excludedServiceUUIDs.contains(YanyangBMSProtocol.excludedNordicNUSServiceUUID))
        XCTAssertTrue(profile.excludedServiceUUIDs.contains(YanyangBMSProtocol.excludedNinebotNUSServiceUUID))

        // Channel notify UUID matching
        XCTAssertTrue(driver.notifyCharacteristicMatches("FFE1"))
        XCTAssertTrue(driver.notifyCharacteristicMatches("0000ffe1-0000-1000-8000-00805f9b34fb"))
        XCTAssertTrue(driver.notifyCharacteristicMatches("FFF1"))
        XCTAssertTrue(driver.notifyCharacteristicMatches("FF01"))
        XCTAssertTrue(driver.notifyCharacteristicMatches(""))
        XCTAssertFalse(driver.notifyCharacteristicMatches("FFE2"))
        XCTAssertFalse(driver.notifyCharacteristicMatches("FFF2"))
        XCTAssertFalse(driver.notifyCharacteristicMatches("FF02"))
        XCTAssertFalse(driver.notifyCharacteristicMatches("2A19"))

        XCTAssertNil(driver.ingestAdvertisement(BLEDiscoveredPeripheral(id: UUID(), name: "YY-BCU20S", rssi: -55), uptime: 1.0))
    }

    func testFullRegisterBlockDecodingPolarityAndBMSTelemetrySummary() throws {
        let driver = YanyangBMSDriver()
        let hs = driver.initialHandshakeCommands()
        XCTAssertEqual(hs, [YanyangBMSProtocol.packCommand])
        XCTAssertEqual(driver.pendingQuery, .pack)

        // Step 1: Pack (75..80) with leading garbage + bad CRC + authentic 20S discharge frame (+18.50A wire -> +18.50A ERideKit)
        var noisy = Data([0xAA, 0xBB, 0x01, 0x03, 0x04, 0x00, 0x00, 0x00, 0x00, 0xFF, 0xFF])
        noisy.append(Self.makePackReply(cellCount: 20, batteryType: 0, voltageMv: 76_420, rawCurrentCentiADischargePos: 1850, powerW: 1414))
        let obsPack = driver.ingestNotification(data: noisy, characteristicUUID: "FFE1", timestamp: Date(), uptime: 1.0)
        XCTAssertEqual(obsPack.count, 1)
        XCTAssertEqual(obsPack[0].origin.domain, .batteryBMS)
        XCTAssertEqual(obsPack[0].origin.pluginID, "battery.yanyang_bms")
        XCTAssertNil(obsPack[0].powerEvidence)
        XCTAssertEqual(obsPack[0].batteryVoltageVolts ?? 0, 76.42, accuracy: 0.005)
        XCTAssertEqual(obsPack[0].lineCurrentAmps ?? 0, 18.50, accuracy: 0.01)
        XCTAssertEqual(obsPack[0].powerWatts ?? 0, 76.42 * 18.50, accuracy: 1.0)
        XCTAssertEqual(obsPack[0].bmsSummary?.cellCount, 20)
        XCTAssertEqual(obsPack[0].diagnostics["yanyang.rawCurrentAmps"], "18.50")
        XCTAssertEqual(obsPack[0].diagnostics["yanyang.reportedPowerW"], "1414")
        XCTAssertNil(driver.pendingQuery)

        // Step 2: socTempCap (112..120)
        XCTAssertEqual(driver.pollCommand(nowUptime: 1.5), YanyangBMSProtocol.socTempCapCommand)
        let obsSoc = driver.ingestNotification(
            data: Self.makeSocTempCapReply(balTempC: 32, mosTempC: 39, temp1C: 26, temp2C: 28, designDeciAh: 400, actualDeciAh: 336, soc: 84, soh: 98),
            characteristicUUID: "FFF1",
            timestamp: Date(),
            uptime: 1.6
        )
        XCTAssertEqual(obsSoc.count, 1)
        XCTAssertEqual(obsSoc[0].batteryPercent ?? 0, 84.0, accuracy: 0.01)
        XCTAssertEqual(obsSoc[0].controllerTempC ?? 0, 39.0, accuracy: 0.1)
        XCTAssertEqual(obsSoc[0].bmsSummary?.mosfetTempC ?? 0, 39.0, accuracy: 0.1)
        XCTAssertEqual(obsSoc[0].bmsSummary?.cellTemperaturesC, [26.0, 28.0])
        XCTAssertEqual(obsSoc[0].bmsSummary?.designCapacityAh ?? 0, 40.0, accuracy: 0.05)
        XCTAssertEqual(obsSoc[0].bmsSummary?.remainingCapacityAh ?? 0, 33.6, accuracy: 0.05)
        XCTAssertEqual(obsSoc[0].bmsSummary?.sohPercent ?? 0, 98.0, accuracy: 0.05)
        // Retains merged pack V/I
        XCTAssertEqual(obsSoc[0].batteryVoltageVolts ?? 0, 76.42, accuracy: 0.005)
        XCTAssertEqual(obsSoc[0].lineCurrentAmps ?? 0, 18.50, accuracy: 0.01)

        // Step 3: Dynamic 20S cell voltages (81..100) split across 20B BLE MTU notifications on FF01 channel
        XCTAssertEqual(driver.pollCommand(nowUptime: 2.0), YanyangBMSProtocol.makeCellsCommand(cellCount: 20))
        let cellMvs: [UInt16] = (0..<20).map { UInt16(3810 + ($0 % 5) * 4) } // 3.810V..3.826V -> delta 16mV
        let cellsFrame = Self.makeCellsReply(cellsMv: cellMvs)
        let cellsBytes = [UInt8](cellsFrame)
        var cellObservations: [TelemetryObservation] = []
        var offset = 0
        while offset < cellsBytes.count {
            let end = min(offset + 20, cellsBytes.count)
            cellObservations.append(contentsOf: driver.ingestNotification(
                data: Data(cellsBytes[offset..<end]),
                characteristicUUID: "FF01",
                timestamp: Date(),
                uptime: 2.1
            ))
            offset = end
        }
        XCTAssertEqual(cellObservations.count, 1)
        let cellSummary = try XCTUnwrap(cellObservations[0].bmsSummary)
        XCTAssertEqual(cellSummary.cellVoltagesVolts.count, 20)
        XCTAssertEqual(cellSummary.minCellVolts ?? 0, 3.810, accuracy: 0.001)
        XCTAssertEqual(cellSummary.maxCellVolts ?? 0, 3.826, accuracy: 0.001)
        XCTAssertEqual(cellSummary.deltaCellMillivolts, 16)

        // Step 4: statusFault (152..157) — bit 28 off -> chg ON; bit 29 on -> dsg OFF; bit 7 + bit 13 + bit 15 (ignored)
        XCTAssertEqual(driver.pollCommand(nowUptime: 2.5), YanyangBMSProtocol.statusFaultCommand)
        let obsStatus = driver.ingestNotification(
            data: Self.makeStatusFaultReply(runState1: 0x2000_0000, warnings: (1 << 7) | (1 << 13) | (1 << 15)),
            characteristicUUID: "FFE1",
            timestamp: Date(),
            uptime: 2.6
        )
        XCTAssertEqual(obsStatus.count, 1)
        XCTAssertEqual(obsStatus[0].bmsSummary?.chargeMosfetOn, true)
        XCTAssertEqual(obsStatus[0].bmsSummary?.dischargeMosfetOn, false)
        XCTAssertEqual(obsStatus[0].bmsSummary?.faultSummary, "放电过流 / MOS 过温")
        XCTAssertEqual(obsStatus[0].bmsSummary?.faultCode, UInt64((1 << 7) | (1 << 13)))
        XCTAssertEqual(obsStatus[0].bmsSummary?.hasFault, true)
        XCTAssertEqual(obsStatus[0].diagnostics["yanyang.warningsRaw"], "0x0000A080")

        // Pure bit 15 (full-charge informational) must report healthy (faultCode == 0, faultSummary == nil, hasFault == false)
        XCTAssertNil(YanyangBMSProtocol.formatFaultSummary(1 << 15))
        XCTAssertEqual(YanyangBMSProtocol.effectiveFaultCode(from: 1 << 15), 0)
        let healthyWarn = try XCTUnwrap(YanyangBMSProtocol.decodeWarningsOnly([0x00, 0x80, 0x00, 0x00]))
        XCTAssertEqual(healthyWarn.effectiveFaultCode, 0)
        XCTAssertNil(healthyWarn.faultSummary)

        // Step 5: balancing (139..140)
        XCTAssertEqual(driver.pollCommand(nowUptime: 3.0), YanyangBMSProtocol.balancingCommand)
        var balPayload = [UInt8](repeating: 0, count: 4)
        Self.putUInt32LE(&balPayload, at: 0, 0x0000_0004)
        let obsBal = driver.ingestNotification(
            data: Self.makeModbusReply(payload: balPayload),
            characteristicUUID: "FFE1",
            timestamp: Date(),
            uptime: 3.1
        )
        XCTAssertEqual(obsBal.count, 1)
        XCTAssertEqual(obsBal[0].bmsSummary?.balancingActive, true)
        XCTAssertEqual(obsBal[0].diagnostics["yanyang.balancingMask"], "0x00000004")

        // Step 6: hwType (7..19)
        XCTAssertEqual(driver.pollCommand(nowUptime: 3.5), YanyangBMSProtocol.hwTypeCommand)
        var hwPayload = [UInt8](repeating: 0, count: 26)
        for (i, b) in "YY-BCU20S100A".utf8.enumerated() { hwPayload[i] = b }
        let obsHw = driver.ingestNotification(
            data: Self.makeModbusReply(payload: hwPayload),
            characteristicUUID: "FFE1",
            timestamp: Date(),
            uptime: 3.6
        )
        XCTAssertEqual(obsHw.count, 1)
        XCTAssertEqual(obsHw[0].bmsSummary?.deviceModel, "YY-BCU20S100A")
        XCTAssertEqual(obsHw[0].bmsSummary?.protocolLabel, "彦阳 YYBMS (YY-BCU20S100A)")
        XCTAssertEqual(driver.lastDeviceModel, "YY-BCU20S100A")

        // Unrelated characteristic UUID must be ignored
        let ignored = driver.ingestNotification(
            data: Self.makePackReply(cellCount: 20, voltageMv: 76_420, rawCurrentCentiADischargePos: 100),
            characteristicUUID: "FFE2",
            timestamp: Date(),
            uptime: 3.7
        )
        XCTAssertTrue(ignored.isEmpty)

        // Charging / regen current (-6.50A wire -> -6.50A ERideKit, negative discharge power)
        let regenObs = driver.ingestNotification(
            data: Self.makePackReply(cellCount: 16, voltageMv: 53_200, rawCurrentCentiADischargePos: -650),
            characteristicUUID: "FFE1",
            timestamp: Date(),
            uptime: 4.0
        )
        XCTAssertEqual(regenObs.count, 1)
        XCTAssertEqual(regenObs[0].lineCurrentAmps ?? 0, -6.50, accuracy: 0.01)
        XCTAssertEqual(regenObs[0].powerWatts ?? 0, -(53.2 * 6.5), accuracy: 1.0)

        // invertCurrentPolarity == true flips sign cleanly
        var profile = VehicleProfile(name: "Yanyang Inverted", batteryPluginID: YanyangBMSDriver.pluginID)
        profile.pluginConfigs[YanyangBMSDriver.pluginID] = YanyangBMSConfig(invertCurrentPolarity: true).encodedData()
        driver.configure(profile: profile)
        let invObs = driver.ingestNotification(
            data: Self.makePackReply(cellCount: 20, voltageMv: 76_420, rawCurrentCentiADischargePos: 1850),
            characteristicUUID: "FFE1",
            timestamp: Date(),
            uptime: 5.0
        )
        XCTAssertEqual(invObs.count, 1)
        XCTAssertEqual(invObs[0].lineCurrentAmps ?? 0, -18.50, accuracy: 0.01)
        XCTAssertEqual(invObs[0].powerWatts ?? 0, -(76.42 * 18.50), accuracy: 1.0)
    }

    func testModbus0x83ExceptionAutomaticSplitFallbackForBothBlocks() throws {
        let driver = YanyangBMSDriver(config: YanyangBMSConfig(pollIntervalMs: 2000))
        _ = driver.initialHandshakeCommands()

        // 1. Pack arrives (16S)
        let rPack = driver.ingestNotification(
            data: Self.makePackReply(cellCount: 16, voltageMv: 53_200, rawCurrentCentiADischargePos: 1200),
            characteristicUUID: "FFE1",
            timestamp: Date(),
            uptime: 1.0
        )
        XCTAssertEqual(rPack.count, 1)

        // 2. socTempCap (112..120) returns Modbus 0x83 exception 0x02 -> auto-splits into 112..113 & 118..120!
        XCTAssertEqual(driver.pollCommand(nowUptime: 1.5), YanyangBMSProtocol.socTempCapCommand)
        let rExSoc = driver.ingestNotification(
            data: Self.makeModbusException(code: 0x02),
            characteristicUUID: "FFE1",
            timestamp: Date(),
            uptime: 1.6
        )
        XCTAssertTrue(rExSoc.isEmpty, "Modbus 0x83 exception must not emit a fake telemetry observation")
        XCTAssertTrue(driver.isSplitSocTempCapActive)
        XCTAssertEqual(driver.lastModbusExceptionCode, 0x02)
        XCTAssertNotNil(driver.lastDiagnosticMessage)
        XCTAssertEqual(driver.frameStats.validExceptionFrames, 1)

        // Next poll emits tempsOnly (112..113)
        XCTAssertEqual(driver.pollCommand(nowUptime: 2.0), YanyangBMSProtocol.tempsOnlyCommand)
        let rTemps = driver.ingestNotification(
            data: Self.makeModbusReply(payload: [70, 74, 65, 63]), // bal 30C, mos 34C, T2 25C, T1 23C
            characteristicUUID: "FFE1",
            timestamp: Date(),
            uptime: 2.1
        )
        XCTAssertEqual(rTemps.count, 1)
        XCTAssertEqual(rTemps[0].bmsSummary?.mosfetTempC ?? 0, 34.0, accuracy: 0.1)
        XCTAssertEqual(rTemps[0].bmsSummary?.cellTemperaturesC, [23.0, 25.0])
        XCTAssertEqual(rTemps[0].diagnostics["yanyang.splitSocTempCap"], "1")

        // Next poll emits capSocOnly (118..120) with actualAh == 0 -> derives remainingAh from design * SOC
        XCTAssertEqual(driver.pollCommand(nowUptime: 2.5), YanyangBMSProtocol.capSocOnlyCommand)
        var capPayload = [UInt8](repeating: 0, count: 6)
        Self.putUInt16LE(&capPayload, at: 0, 500) // 50.0Ah design
        Self.putUInt16LE(&capPayload, at: 2, 0)   // 0 -> derive remaining
        capPayload[4] = 72                        // 72% SOC
        capPayload[5] = 100                       // 100% SOH
        let rCap = driver.ingestNotification(
            data: Self.makeModbusReply(payload: capPayload),
            characteristicUUID: "FFE1",
            timestamp: Date(),
            uptime: 2.6
        )
        XCTAssertEqual(rCap.count, 1)
        XCTAssertEqual(rCap[0].batteryPercent ?? 0, 72.0, accuracy: 0.01)
        XCTAssertEqual(rCap[0].bmsSummary?.designCapacityAh ?? 0, 50.0, accuracy: 0.05)
        XCTAssertEqual(rCap[0].bmsSummary?.remainingCapacityAh ?? 0, 36.0, accuracy: 0.05)

        // 3. Cells (16S) completes cleanly
        XCTAssertEqual(driver.pollCommand(nowUptime: 3.0), YanyangBMSProtocol.makeCellsCommand(cellCount: 16))
        let rCells = driver.ingestNotification(
            data: Self.makeCellsReply(cellsMv: [UInt16](repeating: 3325, count: 16)),
            characteristicUUID: "FFE1",
            timestamp: Date(),
            uptime: 3.1
        )
        XCTAssertEqual(rCells.count, 1)

        // 4. statusFault (152..157) returns Modbus 0x83 exception 0x03 -> auto-splits into 152..153 & 156..157!
        XCTAssertEqual(driver.pollCommand(nowUptime: 3.5), YanyangBMSProtocol.statusFaultCommand)
        let rExStatus = driver.ingestNotification(
            data: Self.makeModbusException(code: 0x03),
            characteristicUUID: "FFE1",
            timestamp: Date(),
            uptime: 3.6
        )
        XCTAssertTrue(rExStatus.isEmpty)
        XCTAssertTrue(driver.isSplitStatusFaultActive)
        XCTAssertEqual(driver.lastModbusExceptionCode, 0x03)

        // Next poll emits runStateOnly (152..153)
        XCTAssertEqual(driver.pollCommand(nowUptime: 4.0), YanyangBMSProtocol.runStateOnlyCommand)
        var rsPayload = [UInt8](repeating: 0, count: 4)
        Self.putUInt32LE(&rsPayload, at: 0, 0x1000_0000) // bit 28 charge prot active -> charge MOS OFF, discharge MOS ON
        let rRs = driver.ingestNotification(
            data: Self.makeModbusReply(payload: rsPayload),
            characteristicUUID: "FFE1",
            timestamp: Date(),
            uptime: 4.1
        )
        XCTAssertEqual(rRs.count, 1)
        XCTAssertEqual(rRs[0].bmsSummary?.chargeMosfetOn, false)
        XCTAssertEqual(rRs[0].bmsSummary?.dischargeMosfetOn, true)

        // Next poll emits warningsOnly (156..157)
        XCTAssertEqual(driver.pollCommand(nowUptime: 4.5), YanyangBMSProtocol.warningsOnlyCommand)
        var warnPayload = [UInt8](repeating: 0, count: 4)
        Self.putUInt32LE(&warnPayload, at: 0, 1 << 0) // cell overvoltage
        let rWarn = driver.ingestNotification(
            data: Self.makeModbusReply(payload: warnPayload),
            characteristicUUID: "FFE1",
            timestamp: Date(),
            uptime: 4.6
        )
        XCTAssertEqual(rWarn.count, 1)
        XCTAssertEqual(rWarn[0].bmsSummary?.faultSummary, "单体过压")
        XCTAssertEqual(rWarn[0].diagnostics["yanyang.splitStatusFault"], "1")

        // Drain balancing + hwType to complete Cycle 0, then verify Cycle 1 remembers splitSocTempCap directly!
        XCTAssertEqual(driver.pollCommand(nowUptime: 5.0), YanyangBMSProtocol.balancingCommand)
        _ = driver.ingestNotification(data: Self.makeModbusReply(payload: [0, 0, 0, 0]), characteristicUUID: "FFE1", timestamp: Date(), uptime: 5.1)
        XCTAssertEqual(driver.pollCommand(nowUptime: 5.5), YanyangBMSProtocol.hwTypeCommand)
        var hwEmpty = [UInt8](repeating: 0, count: 26)
        hwEmpty[0] = UInt8(ascii: "Y")
        _ = driver.ingestNotification(data: Self.makeModbusReply(payload: hwEmpty), characteristicUUID: "FFE1", timestamp: Date(), uptime: 5.6)

        // Cycle 1 starts immediately (5.8 - 1.0 >= 2.0s) and remembers split mode (tempsOnly -> capSocOnly)
        XCTAssertEqual(driver.pollCommand(nowUptime: 5.8), YanyangBMSProtocol.packCommand)
        _ = driver.ingestNotification(data: Self.makePackReply(cellCount: 16, voltageMv: 53_200, rawCurrentCentiADischargePos: 1200), characteristicUUID: "FFE1", timestamp: Date(), uptime: 5.9)
        XCTAssertEqual(driver.pollCommand(nowUptime: 6.1), YanyangBMSProtocol.tempsOnlyCommand)
        _ = driver.ingestNotification(data: Self.makeModbusReply(payload: [70, 74, 65, 63]), characteristicUUID: "FFE1", timestamp: Date(), uptime: 6.2)
        XCTAssertEqual(driver.pollCommand(nowUptime: 6.4), YanyangBMSProtocol.capSocOnlyCommand)
        _ = driver.ingestNotification(data: Self.makeModbusReply(payload: capPayload), characteristicUUID: "FFE1", timestamp: Date(), uptime: 6.5)

        // Cycle 1 finished at 6.5 (started at 5.8, pollIntervalMs = 2000 -> next cycle at >= 7.8)
        XCTAssertNil(driver.pollCommand(nowUptime: 7.0))
        XCTAssertNil(driver.pollCommand(nowUptime: 7.7))
        // Cycle 2 (even cycle) starts at 7.8 and remembers BOTH splitSocTempCap AND splitStatusFault!
        XCTAssertEqual(driver.pollCommand(nowUptime: 7.8), YanyangBMSProtocol.packCommand)
    }

    func testSingleInFlightPacingTimeoutAndInterStepSpacing() {
        let driver = YanyangBMSDriver(config: YanyangBMSConfig(pollIntervalMs: 2000))
        XCTAssertEqual(driver.initialHandshakeCommands(), [YanyangBMSProtocol.packCommand])

        // No reply yet: first poll tick anchors sent time and returns nil (in flight)
        XCTAssertNil(driver.pollCommand(nowUptime: 1.0))
        XCTAssertNil(driver.pollCommand(nowUptime: 2.0)) // 1.0s < 1.5s
        XCTAssertNil(driver.pollCommand(nowUptime: 2.4)) // 1.4s < 1.5s
        // At 1.5s timeout before first valid frame: retries packCommand
        XCTAssertEqual(driver.pollCommand(nowUptime: 2.5), YanyangBMSProtocol.packCommand)

        // Pack reply arrives at t = 2.6
        let obs = driver.ingestNotification(
            data: Self.makePackReply(cellCount: 16, voltageMv: 52_000, rawCurrentCentiADischargePos: 500),
            characteristicUUID: "FFE1",
            timestamp: Date(),
            uptime: 2.6
        )
        XCTAssertEqual(obs.count, 1)

        // Inter-step spacing guard: < 0.15s returns nil, >= 0.15s advances to socTempCap
        XCTAssertNil(driver.pollCommand(nowUptime: 2.65))
        XCTAssertNil(driver.pollCommand(nowUptime: 2.74))
        XCTAssertEqual(driver.pollCommand(nowUptime: 2.75), YanyangBMSProtocol.socTempCapCommand)

        // While socTempCap is in flight (< 1.5s), must NEVER emit another command
        XCTAssertNil(driver.pollCommand(nowUptime: 3.50))
        XCTAssertNil(driver.pollCommand(nowUptime: 4.20))

        // After 1.5s in-flight timeout (with valid session already confirmed), drops socTempCap and advances to cells(16)
        XCTAssertEqual(driver.pollCommand(nowUptime: 4.25), YanyangBMSProtocol.makeCellsCommand(cellCount: 16))
    }

    func testAccumulatorMTUChunkingEchoSkippingAndGarbageResync() {
        var acc = YanyangBMSFrameAccumulator()
        let echoPack = YanyangBMSProtocol.packCommand
        let packReply = Self.makePackReply(cellCount: 20, voltageMv: 72_000, rawCurrentCentiADischargePos: 1000)
        let exReply = Self.makeModbusException(code: 0x02)

        // Build stream: garbage + echoed 8B pack request + bad CRC frame + valid packReply + valid 0x83 exception
        var stream: [UInt8] = [0xFF, 0x00, 0x55, 0xAA]
        stream.append(contentsOf: [UInt8](echoPack))
        stream.append(contentsOf: [0x01, 0x03, 0x04, 0x11, 0x22, 0x33, 0x44, 0x00, 0x00]) // bad CRC
        stream.append(contentsOf: [UInt8](packReply))
        stream.append(contentsOf: [UInt8](exReply))

        // Feed byte-by-byte to stress chunk boundary splitting (including [0x01] / [0x03] boundary)
        var emitted: [YanyangRawFrame] = []
        for b in stream {
            emitted.append(contentsOf: acc.feed(Data([b])))
        }

        XCTAssertEqual(emitted.count, 2)
        if case .holdingRegisters(let payload, let raw) = emitted[0] {
            XCTAssertEqual(payload.count, 12)
            XCTAssertEqual(raw, packReply)
        } else {
            XCTFail("Expected holdingRegisters frame")
        }
        if case .modbusException(let code, let raw) = emitted[1] {
            XCTAssertEqual(code, 0x02)
            XCTAssertEqual(raw, exReply)
        } else {
            XCTFail("Expected modbusException frame")
        }
        XCTAssertEqual(acc.validFrames, 1)
        XCTAssertEqual(acc.validExceptionFrames, 1)
        XCTAssertEqual(acc.checksumErrors, 1) // ONLY the intentional bad-CRC frame, NOT the echoed request!
    }

    func testSentinelsAndOverflowSanitization() {
        // Invalid cellCount (2 or 33) or voltage out of 5...150V rejected
        var badCells = [UInt8](repeating: 0, count: 12)
        badCells[0] = 2; Self.putUInt32LE(&badCells, at: 2, 50_000)
        XCTAssertNil(YanyangBMSProtocol.decodePack(badCells))

        var badVolt = [UInt8](repeating: 0, count: 12)
        badVolt[0] = 20; Self.putUInt32LE(&badVolt, at: 2, 200_000) // 200V > 150V
        XCTAssertNil(YanyangBMSProtocol.decodePack(badVolt))

        // Int32.max / Int32.min current sentinels produce nil current & nil power without crashing
        var sentinelCur = [UInt8](repeating: 0, count: 12)
        sentinelCur[0] = 20
        Self.putUInt32LE(&sentinelCur, at: 2, 72_000)
        Self.putInt32LE(&sentinelCur, at: 6, Int32.max)
        Self.putUInt16LE(&sentinelCur, at: 10, 0xFFFF)
        let decoded = YanyangBMSProtocol.decodePack(sentinelCur)
        XCTAssertNotNil(decoded)
        XCTAssertNil(decoded?.rawCurrentAmps)
        XCTAssertNil(decoded?.dischargeCurrentAmps)
        XCTAssertNil(decoded?.dischargePowerWatts)
        XCTAssertNil(decoded?.reportedPowerWatts)

        // Zero current with invertCurrentPolarity never emits -0.0
        var zeroCur = [UInt8](repeating: 0, count: 12)
        zeroCur[0] = 16
        Self.putUInt32LE(&zeroCur, at: 2, 52_000)
        Self.putInt32LE(&zeroCur, at: 6, 0)
        let zDecoded = YanyangBMSProtocol.decodePack(zeroCur, invertCurrentPolarity: true)
        XCTAssertEqual(zDecoded?.dischargeCurrentAmps?.sign, FloatingPointSign.plus)
        XCTAssertEqual(zDecoded?.dischargePowerWatts?.sign, FloatingPointSign.plus)

        // Temp sentinels 0x00 / 0xFF rejected; SOC > 100 rejected
        XCTAssertNil(YanyangBMSProtocol.decodeOffsetTemp(0x00))
        XCTAssertNil(YanyangBMSProtocol.decodeOffsetTemp(0xFF))
        var badSoc = [UInt8](repeating: 0, count: 18)
        badSoc[16] = 101; badSoc[17] = 100
        XCTAssertNil(YanyangBMSProtocol.decodeSocTempCap(badSoc))
    }

    func testNonZeroStartIndexDataSlicesSafeAcrossAllAPIs() throws {
        let reqPack = YanyangBMSProtocol.packCommand
        let slicedReq = (Data([0xDE, 0xAD]) + reqPack).dropFirst(2)
        XCTAssertNotEqual(slicedReq.startIndex, 0)
        XCTAssertTrue(YanyangBMSProtocol.verifyModbusReadRequest(slicedReq))

        let policy = YanyangBMSCommandGuardPolicy()
        XCTAssertEqual(policy.validateOutbound(slicedReq, permission: .readOnlyTelemetry), .allowed)

        let packReply = Self.makePackReply(cellCount: 20, voltageMv: 76_420, rawCurrentCentiADischargePos: 1500)
        let slicedReply = (Data([0xBE, 0xEF, 0x42]) + packReply).dropFirst(3)
        XCTAssertNotEqual(slicedReply.startIndex, 0)
        XCTAssertTrue(YanyangBMSProtocol.verifyModbusResponse(slicedReply))

        let exReply = Self.makeModbusException(code: 0x02)
        let slicedEx = (Data([0xAA, 0xBB]) + exReply).dropFirst(2)
        XCTAssertNotEqual(slicedEx.startIndex, 0)
        XCTAssertTrue(YanyangBMSProtocol.verifyModbusException(slicedEx))

        var acc = YanyangBMSFrameAccumulator()
        let out1 = acc.feed(slicedReply)
        XCTAssertEqual(out1.count, 1)
        let out2 = acc.feed(slicedEx)
        XCTAssertEqual(out2.count, 1)

        let driver = YanyangBMSDriver()
        let obs = driver.ingestNotification(data: slicedReply, characteristicUUID: "FFE1", timestamp: Date(), uptime: 1.0)
        XCTAssertEqual(obs.count, 1)
        XCTAssertEqual(obs[0].batteryVoltageVolts ?? 0, 76.42, accuracy: 0.005)
        XCTAssertEqual(obs[0].lineCurrentAmps ?? 0, 15.0, accuracy: 0.01)

        let cfgData = try XCTUnwrap(YanyangBMSConfig(
            autoConnect: false,
            pollIntervalMs: 3500,
            invertCurrentPolarity: true,
            whitelistedNameKeywords: ["MYPACK"],
            boundPeripheralName: "YY-Test"
        ).encodedData())
        let slicedCfg = (Data([0x99, 0x88]) + cfgData).dropFirst(2)
        XCTAssertNotEqual(slicedCfg.startIndex, 0)
        let decodedCfg = try XCTUnwrap(YanyangBMSConfig.decode(from: slicedCfg))
        XCTAssertFalse(decodedCfg.autoConnect)
        XCTAssertEqual(decodedCfg.pollIntervalMs, 3500)
        XCTAssertTrue(decodedCfg.invertCurrentPolarity)
        XCTAssertEqual(decodedCfg.whitelistedNameKeywords, ["MYPACK"])
        XCTAssertEqual(decodedCfg.boundPeripheralName, "YY-Test")
    }

    func testCommandGuardPolicyFailClosedMatrix() throws {
        let policy = YanyangBMSCommandGuardPolicy()

        var allowedRequests: [Data] = [
            YanyangBMSProtocol.packCommand,
            YanyangBMSProtocol.socTempCapCommand,
            YanyangBMSProtocol.tempsOnlyCommand,
            YanyangBMSProtocol.capSocOnlyCommand,
            YanyangBMSProtocol.statusFaultCommand,
            YanyangBMSProtocol.runStateOnlyCommand,
            YanyangBMSProtocol.warningsOnlyCommand,
            YanyangBMSProtocol.balancingCommand,
            YanyangBMSProtocol.hwTypeCommand
        ]
        for cellCount in [3, 16, 20, 24, 32] {
            allowedRequests.append(YanyangBMSProtocol.makeCellsCommand(cellCount: cellCount))
        }

        for req in allowedRequests {
            XCTAssertEqual(policy.validateOutbound(req, permission: .readOnlyTelemetry), .allowed)
            XCTAssertFalse(policy.validateOutbound(req, permission: .whitelistedDisplayControl).isAllowed)
            XCTAssertFalse(policy.validateOutbound(req, permission: .explicitUserPairing).isAllowed)
        }

        let forbiddenHexes = [
            "01 06 00 4B 00 01 38 1C",       // FC 0x06 write single register (valid CRC!)
            "01 10 00 4B 00 01 02 00 01 68 2B", // FC 0x10 write multiple registers (valid CRC!)
            "02 03 00 4B 00 06 B5 ED",       // Wrong slave ID 0x02 (valid CRC!)
            "00 03 00 4B 00 06 B4 0F",       // Broadcast slave ID 0x00 (valid CRC!)
            "01 03 00 32 00 04 E5 C6",       // Non-whitelisted startAddr 50 (valid CRC!)
            "01 03 00 4B 00 07 74 1E",       // Exceeds pack block maxQty 6 (valid CRC!)
            "01 03 00 51 00 21 D4 03",       // qty == 33 > 32 (valid CRC!)
            "01 03 00 4B 00 00 35 DC",       // qty == 0 (valid CRC!)
            "01 03 00 4B 00 06 B5 DF",       // Bad CRC (last bit flipped)
            "01 83 02 C0 F1",                // Exception frame (5B)
            "01 03 00 4B",                   // Truncated
            "01 03 00 4B 00 06 B5 DE 00"     // Oversized (9B)
        ]
        var forbidden = try forbiddenHexes.map { try XCTUnwrap(YanyangBMSProtocol.data(fromHex: $0)) }
        forbidden.append(Data())

        for perm in [BLELinkPermission.readOnlyTelemetry, .whitelistedDisplayControl, .explicitUserPairing] {
            for frame in forbidden {
                XCTAssertFalse(policy.validateOutbound(frame, permission: perm).isAllowed)
            }
        }
    }

    func testMatchConfidenceCollisionRejectionAndBinding() {
        let driver = YanyangBMSDriver(config: YanyangBMSConfig(whitelistedNameKeywords: ["CUSTOMYY"]))
        let boundID = UUID()

        // Ensure BLELinkProfile.excludedNameKeywords does NOT contain bare "LB" or "FD" (hex MAC safety)
        XCTAssertFalse(driver.linkProfile.excludedNameKeywords.contains("LB"))
        XCTAssertFalse(driver.linkProfile.excludedNameKeywords.contains("FD"))

        // Unbound generic FFE0 / FFF0 / FF00 -> 0 (anti-blind-connect!)
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: UUID(), name: "BLE-UART", rssi: -50, advertisedServiceUUIDs: ["FFE0"]), boundPeripheralID: nil), 0)
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: UUID(), name: "SmartBMS", rssi: -50, advertisedServiceUUIDs: ["FFF0"]), boundPeripheralID: nil), 0)
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: UUID(), name: "", rssi: -50, advertisedServiceUUIDs: ["FFE0"]), boundPeripheralID: nil), 0)

        // Restricted NUS 6E400001* -> 0 even when bound and named YY-*
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: boundID, name: "YY-BCU20S", rssi: -45, advertisedServiceUUIDs: ["6E400001-B5A3-F393-E0A9-E50E24DCCA9E"]), boundPeripheralID: boundID), 0)
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: boundID, name: "YY-BCU20S", rssi: -45, advertisedServiceUUIDs: ["6E400001-0000-0000-006E-696E65626F74"]), boundPeripheralID: boundID), 0)

        // Cross-vendor excluded names -> 0 even when bound!
        let excludedNames = [
            "JK-B2A20S20P", "JIKONG", "JK_BMS",
            "ANT-BMS", "ANT_20S", "ANTBMS", "ANT",
            "DL-40D63C3223A2", "DALY-BMS", "DL_16S",
            "JBD-SP17S", "XIAOXIANG",
            "LB", "LB-72182", "LINGBO", "LBMC-072", "凌博",
            "FARD-72680", "FARDRIVER", "FD-84530", "FD",
            "NINEBOT-GT2", "NB-123", "SEGWAY", "M365-PRO",
            "EM2APP-E005", "EM02-1234", "CJ01-8899",
            "BLUEBABE-72V", "LANBAO-01",
            "HBB1000000001SOC046"
        ]
        for excluded in excludedNames {
            let p = BLEDiscoveredPeripheral(id: boundID, name: excluded, rssi: -45, advertisedServiceUUIDs: ["FFE0"])
            XCTAssertEqual(driver.matchConfidence(for: p, boundPeripheralID: boundID), 0, "Expected 0 for \(excluded)")
        }

        // Valid Yanyang / Heltec / NIU_+FFE0 matches
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: UUID(), name: "YY-BCU20S100A", rssi: -50, advertisedServiceUUIDs: ["FFE0"]), boundPeripheralID: nil), 95)
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: UUID(), name: "YY-40D6FD3223A2", rssi: -50, advertisedServiceUUIDs: ["FFE0"]), boundPeripheralID: nil), 95)
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: UUID(), name: "YY_72V", rssi: -50, advertisedServiceUUIDs: ["FFF0"]), boundPeripheralID: nil), 90)
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: UUID(), name: "YYBMS-01", rssi: -50, advertisedServiceUUIDs: []), boundPeripheralID: nil), 85)
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: UUID(), name: "YANYANG-Pack", rssi: -50, advertisedServiceUUIDs: ["FFE0"]), boundPeripheralID: nil), 95)
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: UUID(), name: "YYBCU-16S", rssi: -50, advertisedServiceUUIDs: ["FFE0"]), boundPeripheralID: nil), 95)
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: UUID(), name: "彦阳BMS-72V", rssi: -50, advertisedServiceUUIDs: ["FFE0"]), boundPeripheralID: nil), 95)
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: UUID(), name: "HELTEC-BMS", rssi: -50, advertisedServiceUUIDs: ["FFE0"]), boundPeripheralID: nil), 85)
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: UUID(), name: "HT-S20", rssi: -50, advertisedServiceUUIDs: []), boundPeripheralID: nil), 75)
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: UUID(), name: "NIU_PACK01", rssi: -50, advertisedServiceUUIDs: ["FFE0"]), boundPeripheralID: nil), 65)
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: UUID(), name: "NIU_PACK01", rssi: -50, advertisedServiceUUIDs: []), boundPeripheralID: nil), 0)
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: UUID(), name: "MyCustomYY", rssi: -50, advertisedServiceUUIDs: ["FFE0"]), boundPeripheralID: nil), 90)

        // Bound custom peripheral -> 100
        let customBound = BLEDiscoveredPeripheral(id: boundID, name: "MyRenamed72V", rssi: -45, advertisedServiceUUIDs: ["FFE0"])
        XCTAssertEqual(driver.matchConfidence(for: customBound, boundPeripheralID: boundID), 100)
    }

    func testConfigLossyDecodingClampingAndAutoConnectPersistence() throws {
        let messyJSON = #"{"autoConnect":false,"pollIntervalMs":999999,"invertCurrentPolarity":true,"whitelistedNameKeywords":[" yy_custom ","","YY_CUSTOM"],"boundPeripheralName":"  MyYY  "}"#
        let decoded = try JSONDecoder().decode(YanyangBMSConfig.self, from: Data(messyJSON.utf8))
        XCTAssertFalse(decoded.autoConnect)
        XCTAssertEqual(decoded.pollIntervalMs, 10_000)
        XCTAssertTrue(decoded.invertCurrentPolarity)
        XCTAssertEqual(decoded.whitelistedNameKeywords, ["YY_CUSTOM"])
        XCTAssertEqual(decoded.boundPeripheralName, "MyYY")

        let lowPoll = try JSONDecoder().decode(YanyangBMSConfig.self, from: Data(#"{"pollIntervalMs":50}"#.utf8))
        XCTAssertTrue(lowPoll.autoConnect)
        XCTAssertEqual(lowPoll.pollIntervalMs, 500)

        var profile = VehicleProfile(name: "YY Test", batteryPluginID: YanyangBMSDriver.pluginID)
        profile.pluginConfigs[YanyangBMSDriver.pluginID] = decoded.encodedData()
        let driver = YanyangBMSDriver()
        driver.configure(profile: profile)
        XCTAssertEqual(driver.pollCycleIntervalMs, 10_000)
        XCTAssertEqual(driver.defaultPollIntervalMs, YanyangBMSProtocol.pollTickIntervalMs)
        XCTAssertFalse(driver.currentConfig.autoConnect)
        XCTAssertTrue(driver.currentConfig.invertCurrentPolarity)

        // Corrupt config falls back safely
        XCTAssertNil(YanyangBMSConfig.decode(from: Data()))
        profile.pluginConfigs[YanyangBMSDriver.pluginID] = Data([0xFF, 0x00])
        driver.configure(profile: profile)
        XCTAssertEqual(driver.pollCycleIntervalMs, 2000)
        XCTAssertTrue(driver.currentConfig.autoConnect)
        XCTAssertFalse(driver.currentConfig.invertCurrentPolarity)
    }

    func testYanyangBMSParser10000IterationFuzzNeverCrashes() {
        var prng = SeededPRNG(seed: 0x5959_424D_5346_555A)
        var acc = YanyangBMSFrameAccumulator()
        let driver = YanyangBMSDriver()
        let guardPolicy = YanyangBMSCommandGuardPolicy()
        let realPack = Self.makePackReply(cellCount: 20, voltageMv: 76_420, rawCurrentCentiADischargePos: 1200)
        let realSoc = Self.makeSocTempCapReply(balTempC: 30, mosTempC: 35, temp1C: 25, temp2C: 26, designDeciAh: 400, actualDeciAh: 320, soc: 80)
        let realEx = Self.makeModbusException(code: 0x02)

        _ = driver.initialHandshakeCommands()

        for i in 0..<10_000 {
            let mode = i % 5
            let rawData: Data
            if mode == 0 {
                let bytes = prng.nextBytes(count: prng.nextInt(160) + 2)
                rawData = Data(bytes).dropFirst(prng.nextInt(3))
            } else if mode == 1 {
                var bytes: [UInt8] = (i % 2 == 0)
                    ? [0x01, 0x03, UInt8(prng.nextInt(256))]
                    : [0x01, 0x83, UInt8(prng.nextInt(256))]
                bytes.append(contentsOf: prng.nextBytes(count: prng.nextInt(96)))
                rawData = Data(bytes)
            } else if mode == 2 {
                let base = (i % 3 == 0) ? realPack : ((i % 3 == 1) ? realSoc : realEx)
                let prefixLen = prng.nextInt(base.count + 1)
                var bytes = [UInt8](base.prefix(prefixLen))
                bytes.append(contentsOf: prng.nextBytes(count: prng.nextInt(20)))
                rawData = Data(bytes)
            } else if mode == 3 {
                var combined = [UInt8](realPack) + [UInt8](realSoc) + [UInt8](realEx)
                if !combined.isEmpty {
                    combined[prng.nextInt(combined.count)] ^= UInt8(1 + prng.nextInt(255))
                }
                let sliceStart = prng.nextInt(min(4, combined.count + 1))
                rawData = Data(combined).dropFirst(sliceStart)
            } else {
                if i % 3 == 0 {
                    // CRC-valid 0x83 exception with fuzzed code
                    let ex = Self.makeModbusException(code: UInt8(prng.nextInt(256)))
                    rawData = (Data([0x55]) + ex).dropFirst(1)
                } else {
                    // CRC-valid FC 0x03 reply with fuzzed even byteCount & payload
                    let regCount = 1 + prng.nextInt(32)
                    let payload = prng.nextBytes(count: regCount * 2)
                    let frame = Self.makeModbusReply(payload: payload)
                    rawData = (Data([0x77]) + frame).dropFirst(1)
                }
            }

            _ = YanyangBMSProtocol.verifyModbusReadRequest(rawData)
            _ = YanyangBMSProtocol.verifyModbusResponse(rawData)
            _ = YanyangBMSProtocol.verifyModbusException(rawData)
            _ = guardPolicy.validateOutbound(rawData, permission: .readOnlyTelemetry)
            _ = driver.ingestNotification(data: rawData, characteristicUUID: "FFE1", timestamp: Date(), uptime: Double(i) * 0.05)
            _ = driver.pollCommand(nowUptime: Double(i) * 0.05)

            let frames = acc.feed(rawData)
            for frame in frames {
                if case .holdingRegisters(let payload, _) = frame {
                    _ = YanyangBMSProtocol.decodePack(payload)
                    _ = YanyangBMSProtocol.decodeSocTempCap(payload)
                    _ = YanyangBMSProtocol.decodeTempsOnly(payload)
                    _ = YanyangBMSProtocol.decodeCapSocOnly(payload)
                    _ = YanyangBMSProtocol.decodeCells(payload, expectedCount: payload.count / 2)
                    _ = YanyangBMSProtocol.decodeStatusFault(payload)
                    _ = YanyangBMSProtocol.decodeBalancing(payload)
                    _ = YanyangBMSProtocol.decodeHwType(payload)
                }
            }

            if i % 500 == 0 {
                acc.reset()
                driver.resetSession()
                _ = driver.initialHandshakeCommands()
            }
        }
    }
}
