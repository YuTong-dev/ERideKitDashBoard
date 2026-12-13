// SPDX-License-Identifier: GPL-3.0-or-later

import ERideDomain
import Foundation
import PluginBatteryDalyBMS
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

final class PluginBatteryDalyBMSTests: XCTestCase {
    // Verified request vectors
    private let req90Host40Hex = "A540900800000000000000007D"
    private let req90Host80Hex = "A58090080000000000000000BD"
    private let req98Host40Hex = "A5409808000000000000000085"
    private let reqModbusBulkHex = "D2030000003ED7B9"
    private let reqModbus81BulkHex = "8103000000405BFA"
    private let reqModbusPackHex = "D203002800039660"

    // Verified 0xA5 response vectors
    private let rsp90ChargeHex = "A50190080222022175AD035701"
    private let rsp90DischargeHex = "A5019008020001FF73D4026CF5"
    private let rsp90CurrentSentinelHex = "A501900802080208FFFF03E83B"
    private let rsp91CellExtremeHex = "A50191080D9D040D860B00008B"
    private let rsp92TempNormalHex = "A50192084801420200000000CD"
    private let rsp92TempSentinelHex = "A5019208FF0100020000000042"
    private let rsp93MOSHex = "A50193080201014A000060E0CF"
    private let rsp94CountsHex = "A50194081004000100008E00E5"
    private let rsp95Frame1Hex = "A5019508010D160D180D1B00B4"
    private let rsp95Frame2Hex = "A5019508020D20FFFFFFFF006E"
    private let rsp95EndSentinelHex = "A5019508FF0000000000000042"
    private let rsp96TempMultiHex = "A5019608014445004600000014"
    private let rsp97BalancingHex = "A5019708080400000000000051"
    private let rsp98FaultsHex = "A501980801000401000000004C"
    private let rsp98CleanHex = "A5019808000000000000000046"

    // Verified 0xD2 0x03 129-byte Modbus-RTU response vectors
    private let rspModbusDischargeHex = "D2037C0D160D170D180D190D1A0D1B0D1C0D1D0D1E0D1F0D200D210D220D230D240D250000000000000000000000000000000000000000000000000000000000000000004400450046004700000000000000000219743603110D250D160000000000000000000000000000000000000000000000000000000100000000000091AE"
    private let rspModbusChargeHex = "D2037C0D160D170D180D190D1A0D1B0D1C0D1D0D1E0D1F0D200D210D220D230D240D25000000000000000000000000000000000000000000000000000000000000000000440045004600470000000000000000022275AD03570D250D16000000000000000000000000000000000000000000000000000000000000000000000ED2"

    private static func putUInt16BE(_ bytes: inout [UInt8], offset: Int, _ value: UInt16) {
        bytes[offset] = UInt8((value >> 8) & 0xFF)
        bytes[offset + 1] = UInt8(value & 0xFF)
    }

    private static func putUInt16LE(_ bytes: inout [UInt8], offset: Int, _ value: UInt16) {
        bytes[offset] = UInt8(value & 0xFF)
        bytes[offset + 1] = UInt8((value >> 8) & 0xFF)
    }

    private static func makeModbusD2Frame(
        cellsMv: [UInt16],
        extraCellAt17Mv: UInt16? = nil,
        tempsRaw: [UInt16],
        extraTempAt3Raw: UInt16? = nil,
        voltageDeciV: UInt16,
        currentRaw: UInt16,
        socDeciPct: UInt16,
        remainingDeciAh: UInt16,
        cellCount: UInt16,
        tempCount: UInt16,
        cycles: UInt16,
        balancingRaw: UInt16,
        chargeMosRaw: UInt16,
        dischargeMosRaw: UInt16,
        deltaMv: UInt16,
        faultWords: (UInt16, UInt16, UInt16, UInt16)
    ) -> Data {
        var frame = [UInt8](repeating: 0, count: 129)
        frame[0] = 0xD2
        frame[1] = 0x03
        frame[2] = 124
        for (i, mv) in cellsMv.enumerated() where i < 32 {
            putUInt16BE(&frame, offset: 3 + i * 2, mv)
        }
        if let extra = extraCellAt17Mv {
            putUInt16BE(&frame, offset: 3 + 16 * 2, extra)
        }
        for (i, t) in tempsRaw.enumerated() where i < 8 {
            putUInt16BE(&frame, offset: 3 + 64 + i * 2, t)
        }
        if let extraT = extraTempAt3Raw {
            putUInt16BE(&frame, offset: 3 + 64 + 2 * 2, extraT)
        }
        putUInt16BE(&frame, offset: 3 + 80, voltageDeciV)
        putUInt16BE(&frame, offset: 3 + 82, currentRaw)
        putUInt16BE(&frame, offset: 3 + 84, socDeciPct)
        putUInt16BE(&frame, offset: 3 + 96, remainingDeciAh)
        putUInt16BE(&frame, offset: 3 + 98, cellCount)
        putUInt16BE(&frame, offset: 3 + 100, tempCount)
        putUInt16BE(&frame, offset: 3 + 102, cycles)
        putUInt16BE(&frame, offset: 3 + 104, balancingRaw)
        putUInt16BE(&frame, offset: 3 + 106, chargeMosRaw)
        putUInt16BE(&frame, offset: 3 + 108, dischargeMosRaw)
        putUInt16BE(&frame, offset: 3 + 112, deltaMv)
        putUInt16BE(&frame, offset: 3 + 116, faultWords.0)
        putUInt16BE(&frame, offset: 3 + 118, faultWords.1)
        putUInt16BE(&frame, offset: 3 + 120, faultWords.2)
        putUInt16BE(&frame, offset: 3 + 122, faultWords.3)
        let crc = DalyBMSProtocol.crc16Modbus(Array(frame[0..<127]))
        putUInt16LE(&frame, offset: 127, crc)
        return Data(frame)
    }

    private static func makeModbus81ReplyFrame(
        byteCount: UInt8 = 128,
        cellsMv: [UInt16],
        tempsRaw: [UInt16],
        voltageDeciV: UInt16,
        currentRaw: UInt16,
        socDeciPct: UInt16,
        cellCount: UInt16,
        tempCount: UInt16
    ) -> Data {
        let totalLen = Int(byteCount) + 5
        var frame = [UInt8](repeating: 0, count: totalLen)
        frame[0] = 0x51
        frame[1] = 0x03
        frame[2] = byteCount
        for (i, mv) in cellsMv.enumerated() where i < 48 && (3 + i * 2 + 2) <= totalLen - 2 {
            putUInt16BE(&frame, offset: 3 + i * 2, mv)
        }
        for (i, t) in tempsRaw.enumerated() where i < 8 && (3 + 96 + i * 2 + 2) <= totalLen - 2 {
            putUInt16BE(&frame, offset: 3 + 96 + i * 2, t)
        }
        if Int(byteCount) >= 124 {
            putUInt16BE(&frame, offset: 3 + 112, voltageDeciV)
            putUInt16BE(&frame, offset: 3 + 114, currentRaw)
            putUInt16BE(&frame, offset: 3 + 116, socDeciPct)
            putUInt16BE(&frame, offset: 3 + 120, cellCount)
            putUInt16BE(&frame, offset: 3 + 122, tempCount)
        }
        let crc = DalyBMSProtocol.crc16Modbus(Array(frame[0..<(totalLen - 2)]))
        putUInt16LE(&frame, offset: totalLen - 2, crc)
        return Data(frame)
    }

    func testRequestsAutoDetectionAndLinkProfileContract() throws {
        let req90_40 = try XCTUnwrap(DalyBMSProtocol.data(fromHex: req90Host40Hex))
        let req90_80 = try XCTUnwrap(DalyBMSProtocol.data(fromHex: req90Host80Hex))
        let req98_40 = try XCTUnwrap(DalyBMSProtocol.data(fromHex: req98Host40Hex))
        let reqBulk = try XCTUnwrap(DalyBMSProtocol.data(fromHex: reqModbusBulkHex))
        let req81Bulk = try XCTUnwrap(DalyBMSProtocol.data(fromHex: reqModbus81BulkHex))
        let reqPack = try XCTUnwrap(DalyBMSProtocol.data(fromHex: reqModbusPackHex))

        XCTAssertEqual(DalyBMSProtocol.buildA5ReadRequest(command: .packStatus, hostAddress: 0x40), req90_40)
        XCTAssertEqual(DalyBMSProtocol.buildA5ReadRequest(command: .packStatus, hostAddress: 0x80), req90_80)
        XCTAssertEqual(DalyBMSProtocol.buildA5ReadRequest(command: .faultFlags, hostAddress: 0x40), req98_40)
        XCTAssertEqual(DalyBMSProtocol.queryModbusBulk, reqBulk)
        XCTAssertEqual(DalyBMSProtocol.queryModbus81Bulk, req81Bulk)
        XCTAssertEqual(DalyBMSProtocol.buildModbus81ReadRequest(startRegister: 0x0000, registerCount: 64), req81Bulk)
        XCTAssertEqual(DalyBMSProtocol.buildModbusReadRequest(startRegister: 0x0028, registerCount: 3), reqPack)
        XCTAssertTrue(DalyBMSProtocol.verifyA5ReadRequest(req90_40))
        XCTAssertTrue(DalyBMSProtocol.verifyA5ReadRequest(req90_80))
        XCTAssertTrue(DalyBMSProtocol.verifyModbusReadRequest(reqBulk))
        XCTAssertTrue(DalyBMSProtocol.verifyModbusReadRequest(req81Bulk))
        XCTAssertTrue(DalyBMSProtocol.verifyModbus81ReadRequest(req81Bulk))
        XCTAssertFalse(DalyBMSProtocol.verifyModbus81ReadRequest(reqBulk))
        XCTAssertTrue(DalyBMSProtocol.verifyModbusReadRequest(reqPack))

        let driver = DalyBMSDriver()
        XCTAssertEqual(driver.pluginID, "battery.daly_bms")
        XCTAssertEqual(driver.linkProfile.slotID, .batteryBMS)
        XCTAssertEqual(driver.linkProfile.serviceUUIDs, [DalyBMSProtocol.serviceUUIDString])
        XCTAssertEqual(driver.linkProfile.notifyCharacteristicUUIDs, [DalyBMSProtocol.notifyUUIDString])
        XCTAssertEqual(driver.linkProfile.writeCharacteristicUUIDs, [DalyBMSProtocol.writeUUIDString])
        XCTAssertEqual(driver.linkProfile.writeCharacteristicUUIDs.first, DalyBMSProtocol.writeUUIDString)
        XCTAssertEqual(
            driver.linkProfile.additionalChannels,
            [BLEGATTChannel(serviceUUID: "FFE0", writeCharacteristicUUID: "FFE1", notifyCharacteristicUUID: "FFE1")]
        )
        XCTAssertEqual(driver.linkProfile.allCandidateServiceUUIDs, [DalyBMSProtocol.serviceUUIDString, "FFE0"])
        XCTAssertTrue(driver.notifyCharacteristicMatches("FFF1"))
        XCTAssertTrue(driver.notifyCharacteristicMatches(DalyBMSProtocol.notifyUUIDString))
        XCTAssertTrue(driver.notifyCharacteristicMatches("FFE1"))
        XCTAssertTrue(driver.notifyCharacteristicMatches(DalyBMSProtocol.ffe1CharacteristicUUIDString))
        XCTAssertFalse(driver.notifyCharacteristicMatches("FFF2"))
        XCTAssertTrue(driver.linkProfile.excludedServiceUUIDs.contains(DalyBMSProtocol.excludedNordicNUSServiceUUID))
        XCTAssertTrue(driver.linkProfile.excludedServiceUUIDs.contains(DalyBMSProtocol.excludedNinebotNUSServiceUUID))

        // .auto probes all three generations: 0xD2 -> 0x81 -> 0xA5
        XCTAssertEqual(driver.initialHandshakeCommands(), [reqBulk, req81Bulk, req90_80])
        XCTAssertEqual(driver.pollCommand(nowUptime: 1.0), reqBulk)
        XCTAssertEqual(driver.pollCommand(nowUptime: 2.0), req81Bulk)
        XCTAssertEqual(driver.pollCommand(nowUptime: 3.0), req90_80)
        XCTAssertEqual(driver.pollCommand(nowUptime: 4.0), reqBulk)
        XCTAssertNil(driver.ingestAdvertisement(BLEDiscoveredPeripheral(id: UUID(), name: "DL-40D63C3223A2", rssi: -55), uptime: 1.0))

        // Receiving a 0xA5 frame locks .auto polling to .classicA5
        let rsp90 = try XCTUnwrap(DalyBMSProtocol.data(fromHex: rsp90DischargeHex))
        _ = driver.ingestNotification(data: rsp90, characteristicUUID: "FFF1", timestamp: Date(), uptime: 5.0)
        XCTAssertEqual(driver.detectedProtocolVariant, .classicA5)
        let pollA5 = try XCTUnwrap(driver.pollCommand(nowUptime: 6.0))
        XCTAssertEqual([UInt8](pollA5)[0], 0xA5)

        // Reset unlocks auto detection; receiving 0xD2 locks .auto polling to .modbusD2
        driver.resetSession()
        XCTAssertNil(driver.detectedProtocolVariant)
        XCTAssertNil(driver.lastPackStatus)
        let rspD2 = try XCTUnwrap(DalyBMSProtocol.data(fromHex: rspModbusDischargeHex))
        _ = driver.ingestNotification(data: rspD2, characteristicUUID: "FFF1", timestamp: Date(), uptime: 7.0)
        XCTAssertEqual(driver.detectedProtocolVariant, .modbusD2)
        XCTAssertEqual(driver.initialHandshakeCommands(), [reqBulk])
        XCTAssertEqual(driver.pollCommand(nowUptime: 8.0), reqBulk)

        // Reset unlocks auto detection; receiving 0x51 locks .auto polling to .modbus81
        driver.resetSession()
        XCTAssertNil(driver.detectedProtocolVariant)
        let rsp81 = Self.makeModbus81ReplyFrame(
            cellsMv: [3350, 3360],
            tempsRaw: [65],
            voltageDeciV: 650,
            currentRaw: 29920,
            socDeciPct: 512,
            cellCount: 2,
            tempCount: 1
        )
        _ = driver.ingestNotification(data: rsp81, characteristicUUID: "FFE1", timestamp: Date(), uptime: 9.0)
        XCTAssertEqual(driver.detectedProtocolVariant, .modbus81)
        XCTAssertEqual(driver.initialHandshakeCommands(), [req81Bulk])
        XCTAssertEqual(driver.pollCommand(nowUptime: 10.0), req81Bulk)
    }

    func testDecodeClassicA5VectorsAndSentinels() throws {
        let driver = DalyBMSDriver()

        // 0x90 Charge (+12.5A wire -> -12.5A ERideKit)
        let charge90 = try XCTUnwrap(DalyBMSProtocol.data(fromHex: rsp90ChargeHex))
        let obsCharge = driver.ingestNotification(data: charge90, characteristicUUID: "FFF1", timestamp: Date(), uptime: 1.0)
        XCTAssertEqual(obsCharge.count, 1)
        XCTAssertEqual(obsCharge[0].origin.domain, .batteryBMS)
        XCTAssertEqual(obsCharge[0].origin.pluginID, "battery.daly_bms")
        XCTAssertNil(obsCharge[0].powerEvidence)
        XCTAssertEqual(obsCharge[0].batteryVoltageVolts ?? 0, 54.6, accuracy: 0.01)
        XCTAssertEqual(obsCharge[0].lineCurrentAmps ?? 0, -12.5, accuracy: 0.01)
        XCTAssertEqual(obsCharge[0].powerWatts ?? 0, -682.5, accuracy: 0.1)
        XCTAssertEqual(obsCharge[0].batteryPercent ?? 0, 85.5, accuracy: 0.01)
        XCTAssertEqual(obsCharge[0].diagnostics["daly.acqVoltageV"], "54.5")
        XCTAssertEqual(obsCharge[0].diagnostics["daly.rawCurrentAmps"], "12.5")

        // 0x90 Discharge (-34.8A wire -> +34.8A ERideKit)
        let dsg90 = try XCTUnwrap(DalyBMSProtocol.data(fromHex: rsp90DischargeHex))
        let obsDsg = driver.ingestNotification(data: dsg90, characteristicUUID: "0000fff1-0000-1000-8000-00805f9b34fb", timestamp: Date(), uptime: 2.0)
        XCTAssertEqual(obsDsg.count, 1)
        XCTAssertEqual(obsDsg[0].batteryVoltageVolts ?? 0, 51.2, accuracy: 0.01)
        XCTAssertEqual(obsDsg[0].lineCurrentAmps ?? 0, 34.8, accuracy: 0.01)
        XCTAssertEqual(obsDsg[0].powerWatts ?? 0, 1781.76, accuracy: 0.1)
        XCTAssertEqual(obsDsg[0].batteryPercent ?? 0, 62.0, accuracy: 0.01)

        // 0x90 Current 0xFFFF sentinel
        let sentinel90 = try XCTUnwrap(DalyBMSProtocol.data(fromHex: rsp90CurrentSentinelHex))
        if case .a5PackStatus(let packSentinel) = DalyBMSProtocol.parseFrame(sentinel90) {
            XCTAssertEqual(packSentinel.packVoltageVolts ?? 0, 52.0, accuracy: 0.01)
            XCTAssertNil(packSentinel.rawCurrentAmps)
            XCTAssertNil(packSentinel.dischargeCurrentAmps)
            XCTAssertNil(packSentinel.dischargePowerWatts)
            XCTAssertEqual(packSentinel.socPercent ?? 0, 100.0, accuracy: 0.01)
        } else {
            XCTFail("Expected a5PackStatus")
        }

        // 0x91 Max/Min Cell, 0x92 Normal + Sentinel Temps, 0x93 MOS, 0x94 Counts
        let obs91 = driver.ingestNotification(data: try XCTUnwrap(DalyBMSProtocol.data(fromHex: rsp91CellExtremeHex)), characteristicUUID: "FFF1", timestamp: Date(), uptime: 3.0)
        XCTAssertEqual(obs91.count, 1)
        XCTAssertEqual(driver.lastCellExtreme?.maxCellVoltageVolts ?? 0, 3.485, accuracy: 0.001)
        XCTAssertEqual(driver.lastCellExtreme?.maxCellIndex, 4)
        XCTAssertEqual(driver.lastCellExtreme?.minCellVoltageVolts ?? 0, 3.462, accuracy: 0.001)
        XCTAssertEqual(driver.lastCellExtreme?.minCellIndex, 11)
        XCTAssertEqual(driver.lastCellExtreme?.deltaCellMv ?? 0, 23.0, accuracy: 0.1)

        let obs92 = driver.ingestNotification(data: try XCTUnwrap(DalyBMSProtocol.data(fromHex: rsp92TempNormalHex)), characteristicUUID: "FFF1", timestamp: Date(), uptime: 4.0)
        XCTAssertEqual(obs92[0].controllerTempC ?? 0, 32.0, accuracy: 0.01)
        XCTAssertEqual(driver.lastTempExtreme?.minTempC ?? 0, 26.0, accuracy: 0.01)
        if case .a5TempExtreme(let sentTemp) = DalyBMSProtocol.parseFrame(try XCTUnwrap(DalyBMSProtocol.data(fromHex: rsp92TempSentinelHex))) {
            XCTAssertNil(sentTemp.maxTempC)
            XCTAssertNil(sentTemp.minTempC)
        } else {
            XCTFail("Expected a5TempExtreme")
        }

        let obs93 = driver.ingestNotification(data: try XCTUnwrap(DalyBMSProtocol.data(fromHex: rsp93MOSHex)), characteristicUUID: "FFF1", timestamp: Date(), uptime: 5.0)
        XCTAssertEqual(obs93[0].diagnostics["daly.bmsState"], "2")
        XCTAssertEqual(obs93[0].diagnostics["daly.chargingMOSFET"], "1")
        XCTAssertEqual(obs93[0].diagnostics["daly.dischargingMOSFET"], "1")
        XCTAssertEqual(obs93[0].diagnostics["daly.remainingAh"], "24.800")

        let obs94 = driver.ingestNotification(data: try XCTUnwrap(DalyBMSProtocol.data(fromHex: rsp94CountsHex)), characteristicUUID: "FFF1", timestamp: Date(), uptime: 6.0)
        XCTAssertEqual(obs94[0].diagnostics["daly.activeCells"], "16")
        XCTAssertEqual(obs94[0].diagnostics["daly.cycles"], "142")
        XCTAssertEqual(obs94[0].diagnostics["daly.loadConnected"], "1")

        // 0x95 Multi-frame cells + 0xFF sentinel + 0x96 multi-frame temps + 0x97 balancing + 0x98 faults
        _ = driver.ingestNotification(data: try XCTUnwrap(DalyBMSProtocol.data(fromHex: rsp95Frame1Hex)), characteristicUUID: "FFF1", timestamp: Date(), uptime: 7.0)
        _ = driver.ingestNotification(data: try XCTUnwrap(DalyBMSProtocol.data(fromHex: rsp95Frame2Hex)), characteristicUUID: "FFF1", timestamp: Date(), uptime: 7.1)
        _ = driver.ingestNotification(data: try XCTUnwrap(DalyBMSProtocol.data(fromHex: rsp95EndSentinelHex)), characteristicUUID: "FFF1", timestamp: Date(), uptime: 7.2)
        XCTAssertEqual(driver.cachedCellVoltagesVolts.count, 4)
        XCTAssertEqual(driver.cachedCellVoltagesVolts[0], 3.350, accuracy: 0.001)
        XCTAssertEqual(driver.cachedCellVoltagesVolts[3], 3.360, accuracy: 0.001)

        let obs96 = driver.ingestNotification(data: try XCTUnwrap(DalyBMSProtocol.data(fromHex: rsp96TempMultiHex)), characteristicUUID: "FFF1", timestamp: Date(), uptime: 8.0)
        XCTAssertEqual(obs96[0].diagnostics["daly.temp1C"], "28")
        XCTAssertEqual(obs96[0].diagnostics["daly.temp2C"], "29")
        XCTAssertNil(obs96[0].diagnostics["daly.temp3C"])
        XCTAssertEqual(obs96[0].diagnostics["daly.temp4C"], "30")

        let obs97 = driver.ingestNotification(data: try XCTUnwrap(DalyBMSProtocol.data(fromHex: rsp97BalancingHex)), characteristicUUID: "FFF1", timestamp: Date(), uptime: 9.0)
        XCTAssertEqual(obs97[0].diagnostics["daly.balancingActiveCount"], "2")
        XCTAssertEqual(driver.lastBalancing?.activeCellIndices, [4, 11])

        let obs98 = driver.ingestNotification(data: try XCTUnwrap(DalyBMSProtocol.data(fromHex: rsp98FaultsHex)), characteristicUUID: "FFF1", timestamp: Date(), uptime: 10.0)
        XCTAssertEqual(obs98[0].diagnostics["daly.errors"], "0x0100040100000000")
        XCTAssertTrue((obs98[0].diagnostics["daly.errorSummary"] ?? "").contains("Cell OVP L1"))
        XCTAssertTrue((obs98[0].diagnostics["daly.errorSummary"] ?? "").contains("Discharge OCP L1"))
        XCTAssertTrue((obs98[0].diagnostics["daly.errorSummary"] ?? "").contains("Cell Diff High"))

        // Merged SessionState continuity + BMSTelemetrySummary check on 0x98
        XCTAssertEqual(obs98[0].batteryVoltageVolts ?? 0, 51.2, accuracy: 0.01)
        XCTAssertEqual(obs98[0].lineCurrentAmps ?? 0, 34.8, accuracy: 0.01)
        XCTAssertEqual(obs98[0].batteryPercent ?? 0, 62.0, accuracy: 0.01)
        XCTAssertEqual(obs98[0].controllerTempC ?? 0, 32.0, accuracy: 0.01)
        let a5Summary = try XCTUnwrap(obs98[0].bmsSummary)
        XCTAssertEqual(a5Summary.cellCount, 16)
        XCTAssertEqual(a5Summary.cellVoltagesVolts.count, 4)
        XCTAssertEqual(a5Summary.minCellVolts ?? 0, 3.350, accuracy: 0.001)
        XCTAssertEqual(a5Summary.maxCellVolts ?? 0, 3.360, accuracy: 0.001)
        XCTAssertEqual(a5Summary.deltaCellMillivolts, 10)
        XCTAssertEqual(a5Summary.remainingCapacityAh ?? 0, 24.8, accuracy: 0.01)
        XCTAssertEqual(a5Summary.cycleCount, 142)
        XCTAssertEqual(a5Summary.cellTemperaturesC, [28.0, 29.0, 30.0])
        XCTAssertEqual(a5Summary.chargeMosfetOn, true)
        XCTAssertEqual(a5Summary.dischargeMosfetOn, true)
        XCTAssertEqual(a5Summary.balancingActive, true)
        XCTAssertEqual(a5Summary.faultCode, 0x0100_0401_0000_0000)
        XCTAssertTrue((a5Summary.faultSummary ?? "").contains("Cell OVP L1"))
        XCTAssertEqual(a5Summary.protocolLabel, "达锂 Daly (经典 0xA5)")

        // Clean 0x98 clears errorSummary & bmsSummary faultCode/faultSummary
        let obs98Clean = driver.ingestNotification(data: try XCTUnwrap(DalyBMSProtocol.data(fromHex: rsp98CleanHex)), characteristicUUID: "FFF1", timestamp: Date(), uptime: 11.0)
        XCTAssertEqual(obs98Clean[0].diagnostics["daly.errors"], "0x0000000000000000")
        XCTAssertNil(obs98Clean[0].diagnostics["daly.errorSummary"])
        XCTAssertEqual(obs98Clean[0].bmsSummary?.faultCode, 0)
        XCTAssertNil(obs98Clean[0].bmsSummary?.faultSummary)

        // Unrelated characteristic UUID ignored
        XCTAssertTrue(driver.ingestNotification(data: dsg90, characteristicUUID: "FFF2", timestamp: Date(), uptime: 12.0).isEmpty)
        XCTAssertTrue(driver.ingestNotification(data: dsg90, characteristicUUID: "FFE2", timestamp: Date(), uptime: 12.1).isEmpty)

        // invertCurrentPolarity flips sign cleanly
        var profile = VehicleProfile(name: "Daly Inverted", batteryPluginID: DalyBMSDriver.pluginID)
        profile.pluginConfigs[DalyBMSDriver.pluginID] = DalyBMSConfig(invertCurrentPolarity: true).encodedData()
        driver.configure(profile: profile)
        let obsInverted = driver.ingestNotification(data: dsg90, characteristicUUID: "FFF1", timestamp: Date(), uptime: 13.0)
        XCTAssertEqual(obsInverted[0].lineCurrentAmps ?? 0, -34.8, accuracy: 0.01)
        XCTAssertEqual(obsInverted[0].powerWatts ?? 0, -1781.76, accuracy: 0.1)
    }

    func testDecodeModbusD2VectorsBadChecksumsAndVariantFilter() throws {
        let d2Discharge = try XCTUnwrap(DalyBMSProtocol.data(fromHex: rspModbusDischargeHex))
        let d2Charge = try XCTUnwrap(DalyBMSProtocol.data(fromHex: rspModbusChargeHex))
        let a5Discharge = try XCTUnwrap(DalyBMSProtocol.data(fromHex: rsp90DischargeHex))

        let driver = DalyBMSDriver()
        let obsDsg = driver.ingestNotification(data: d2Discharge, characteristicUUID: "FFF1", timestamp: Date(), uptime: 1.0)
        XCTAssertEqual(obsDsg.count, 1)
        XCTAssertEqual(obsDsg[0].batteryVoltageVolts ?? 0, 53.7, accuracy: 0.01)
        XCTAssertEqual(obsDsg[0].lineCurrentAmps ?? 0, 25.0, accuracy: 0.01)
        XCTAssertEqual(obsDsg[0].powerWatts ?? 0, 1342.5, accuracy: 0.1)
        XCTAssertEqual(obsDsg[0].batteryPercent ?? 0, 78.5, accuracy: 0.01)
        XCTAssertEqual(obsDsg[0].controllerTempC ?? 0, 31.0, accuracy: 0.01)
        XCTAssertEqual(driver.lastModbusReading?.cells.count, 16)
        XCTAssertEqual(driver.lastModbusReading?.maxCellVoltageVolts ?? 0, 3.365, accuracy: 0.001)
        XCTAssertEqual(driver.lastModbusReading?.minCellVoltageVolts ?? 0, 3.350, accuracy: 0.001)
        XCTAssertEqual(driver.lastModbusReading?.deltaCellMv ?? 0, 15.0, accuracy: 0.1)

        let obsChg = driver.ingestNotification(data: d2Charge, characteristicUUID: "FFF1", timestamp: Date(), uptime: 2.0)
        XCTAssertEqual(obsChg.count, 1)
        XCTAssertEqual(obsChg[0].batteryVoltageVolts ?? 0, 54.6, accuracy: 0.01)
        XCTAssertEqual(obsChg[0].lineCurrentAmps ?? 0, -12.5, accuracy: 0.01)
        XCTAssertEqual(obsChg[0].powerWatts ?? 0, -682.5, accuracy: 0.1)
        XCTAssertEqual(obsChg[0].batteryPercent ?? 0, 85.5, accuracy: 0.01)

        // Bad sum8 on 0xA5 and bad CRC-16 on 0xD2 rejected
        var badA5 = [UInt8](a5Discharge)
        badA5[12] ^= 0xFF
        XCTAssertTrue(driver.ingestNotification(data: Data(badA5), characteristicUUID: "FFF1", timestamp: Date(), uptime: 3.0).isEmpty)
        XCTAssertEqual(driver.frameStats.checksumErrors, 1)

        var badD2 = [UInt8](d2Discharge)
        badD2[badD2.count - 1] ^= 0xFF
        XCTAssertTrue(driver.ingestNotification(data: Data(badD2), characteristicUUID: "FFF1", timestamp: Date(), uptime: 4.0).isEmpty)
        XCTAssertEqual(driver.frameStats.checksumErrors, 2)

        // Strict variant filtering across all 3 variants
        XCTAssertNil(DalyBMSProtocol.parseFrame(a5Discharge, variant: .modbusD2))
        XCTAssertNil(DalyBMSProtocol.parseFrame(a5Discharge, variant: .modbus81))
        XCTAssertNil(DalyBMSProtocol.parseFrame(d2Discharge, variant: .classicA5))
        XCTAssertNil(DalyBMSProtocol.parseFrame(d2Discharge, variant: .modbus81))
    }

    func testDecodeModbusD2FullRegisters0x30To0x3DAndBMSSummary() throws {
        let cells16: [UInt16] = (0..<16).map { UInt16(4127 + $0) }
        let fullD2 = Self.makeModbusD2Frame(
            cellsMv: cells16,
            extraCellAt17Mv: 3999, // must be trimmed by 0x0031 cellCount = 16
            tempsRaw: [62, 66],    // 22°C, 26°C
            extraTempAt3Raw: 90,   // must be trimmed by 0x0032 tempCount = 2
            voltageDeciV: 745,     // 74.5V
            currentRaw: 29850,     // -15.0A wire -> +15.0A ERideKit discharge
            socDeciPct: 865,       // 86.5%
            remainingDeciAh: 432,  // 43.2Ah
            cellCount: 16,
            tempCount: 2,
            cycles: 57,
            balancingRaw: 1,
            chargeMosRaw: 1,
            dischargeMosRaw: 0,
            deltaMv: 15,
            faultWords: (0x0001, 0x0002, 0x0003, 0x0004)
        )

        let driver = DalyBMSDriver()
        let obs = driver.ingestNotification(data: fullD2, characteristicUUID: "FFF1", timestamp: Date(), uptime: 10.0)
        XCTAssertEqual(obs.count, 1)
        XCTAssertEqual(driver.detectedProtocolVariant, .modbusD2)

        let reading = try XCTUnwrap(driver.lastModbusReading)
        XCTAssertEqual(reading.protocolVariant, .modbusD2)
        XCTAssertEqual(reading.cells.count, 16)
        XCTAssertEqual(reading.cellCount, 16)
        XCTAssertEqual(reading.temperatures.count, 2)
        XCTAssertEqual(reading.tempSensorCount, 2)
        XCTAssertEqual(reading.remainingCapacityAh ?? 0, 43.2, accuracy: 0.01)
        XCTAssertEqual(reading.cycles, 57)
        XCTAssertEqual(reading.balancingActive, true)
        XCTAssertEqual(reading.chargeMosfetOn, true)
        XCTAssertEqual(reading.dischargeMosfetOn, false)
        XCTAssertEqual(reading.deltaCellMv ?? 0, 15.0, accuracy: 0.1)
        XCTAssertEqual(reading.faultCode, 0x0001_0002_0003_0004)
        XCTAssertEqual(reading.faultSummary, "达锂告警 0x1000200030004")

        let summary = try XCTUnwrap(obs[0].bmsSummary)
        XCTAssertEqual(summary.cellCount, 16)
        XCTAssertEqual(summary.cellVoltagesVolts.count, 16)
        XCTAssertEqual(summary.minCellVolts ?? 0, 4.127, accuracy: 0.001)
        XCTAssertEqual(summary.maxCellVolts ?? 0, 4.142, accuracy: 0.001)
        XCTAssertEqual(summary.deltaCellMillivolts, 15)
        XCTAssertEqual(summary.remainingCapacityAh ?? 0, 43.2, accuracy: 0.01)
        XCTAssertEqual(summary.cycleCount, 57)
        XCTAssertEqual(summary.cellTemperaturesC, [22.0, 26.0])
        XCTAssertEqual(summary.chargeMosfetOn, true)
        XCTAssertEqual(summary.dischargeMosfetOn, false)
        XCTAssertEqual(summary.balancingActive, true)
        XCTAssertEqual(summary.faultCode, 0x0001_0002_0003_0004)
        XCTAssertEqual(summary.faultSummary, "达锂告警 0x1000200030004")
        XCTAssertEqual(summary.protocolLabel, "达锂 / 百衡 (Modbus 0xD2)")
        XCTAssertTrue(summary.hasFault)

        // Follow-up clean 0xD2 frame clears fault code & summary and flips MOSFET/balancing states
        let cleanD2 = Self.makeModbusD2Frame(
            cellsMv: cells16,
            tempsRaw: [63, 64],
            voltageDeciV: 746,
            currentRaw: 30000,
            socDeciPct: 870,
            remainingDeciAh: 435,
            cellCount: 16,
            tempCount: 2,
            cycles: 57,
            balancingRaw: 0,
            chargeMosRaw: 1,
            dischargeMosRaw: 1,
            deltaMv: 15,
            faultWords: (0, 0, 0, 0)
        )
        let obsClean = driver.ingestNotification(data: cleanD2, characteristicUUID: "FFE1", timestamp: Date(), uptime: 11.0)
        XCTAssertEqual(obsClean.count, 1)
        let cleanSummary = try XCTUnwrap(obsClean[0].bmsSummary)
        XCTAssertEqual(cleanSummary.faultCode, 0)
        XCTAssertNil(cleanSummary.faultSummary)
        XCTAssertFalse(cleanSummary.hasFault)
        XCTAssertEqual(cleanSummary.balancingActive, false)
        XCTAssertEqual(cleanSummary.dischargeMosfetOn, true)

        // 0xFFFF sentinels in 0x0030..0x0038 must sanitize cleanly
        let sentinelD2 = Self.makeModbusD2Frame(
            cellsMv: [3800, 3810],
            tempsRaw: [65],
            voltageDeciV: 0xFFFF,
            currentRaw: 0xFFFF,
            socDeciPct: 0xFFFF,
            remainingDeciAh: 0xFFFF,
            cellCount: 0xFFFF,
            tempCount: 0xFFFF,
            cycles: 0xFFFF,
            balancingRaw: 0xFFFF,
            chargeMosRaw: 0xFFFF,
            dischargeMosRaw: 0xFFFF,
            deltaMv: 0xFFFF,
            faultWords: (0, 0, 0, 0)
        )
        if case .modbusStatus(let s) = DalyBMSProtocol.parseFrame(sentinelD2, variant: .modbusD2) {
            XCTAssertNil(s.packVoltageVolts)
            XCTAssertNil(s.rawCurrentAmps)
            XCTAssertNil(s.socPercent)
            XCTAssertNil(s.remainingCapacityAh)
            XCTAssertNil(s.cycles)
            XCTAssertNil(s.balancingActive)
            XCTAssertNil(s.chargeMosfetOn)
            XCTAssertNil(s.dischargeMosfetOn)
            XCTAssertEqual(s.cellCount, 2)
            XCTAssertEqual(s.deltaCellMv ?? 0, 10.0, accuracy: 0.1)
        } else {
            XCTFail("Expected .modbusStatus")
        }
    }

    func testDecodeModbus81_48S_Reply51_MTUFragmentation_AndFFE1Channel() throws {
        let cells48: [UInt16] = (0..<48).map { UInt16(3320 + $0) }
        let temps8: [UInt16] = (0..<8).map { UInt16(60 + $0) } // 20°C..27°C
        let frame48S = Self.makeModbus81ReplyFrame(
            byteCount: 128,
            cellsMv: cells48,
            tempsRaw: temps8,
            voltageDeciV: 1608, // 160.8V (48S LFP)
            currentRaw: 29920,  // -8.0A wire -> +8.0A ERideKit discharge
            socDeciPct: 512,    // 51.2%
            cellCount: 48,
            tempCount: 8
        )
        XCTAssertEqual(frame48S.count, 133)
        XCTAssertTrue(DalyBMSProtocol.verifyModbus81Response(frame48S))
        XCTAssertTrue(DalyBMSProtocol.verifyModbusResponse(frame48S))

        // Strict variant filtering for 0x51
        XCTAssertNil(DalyBMSProtocol.parseFrame(frame48S, variant: .classicA5))
        XCTAssertNil(DalyBMSProtocol.parseFrame(frame48S, variant: .modbusD2))
        XCTAssertNotNil(DalyBMSProtocol.parseFrame(frame48S, variant: .modbus81))

        // High-voltage 48S NCM pack (201.6V) must not be dropped by a 200V cap
        let frame201V = Self.makeModbus81ReplyFrame(
            byteCount: 128,
            cellsMv: [UInt16](repeating: 4200, count: 48),
            tempsRaw: [65],
            voltageDeciV: 2016,
            currentRaw: 30000,
            socDeciPct: 1000,
            cellCount: 48,
            tempCount: 1
        )
        if case .modbusStatus(let highV) = DalyBMSProtocol.parseFrame(frame201V, variant: .modbus81) {
            XCTAssertEqual(highV.packVoltageVolts ?? 0, 201.6, accuracy: 0.05)
        } else {
            XCTFail("Expected 48S 201.6V frame to decode")
        }

        // Short 0x51 frame (byteCount < 124) returns nil cleanly
        let short51 = Self.makeModbus81ReplyFrame(
            byteCount: 4,
            cellsMv: [3350, 3360],
            tempsRaw: [],
            voltageDeciV: 0,
            currentRaw: 0,
            socDeciPct: 0,
            cellCount: 0,
            tempCount: 0
        )
        XCTAssertTrue(DalyBMSProtocol.verifyModbus81Response(short51))
        XCTAssertNil(DalyBMSProtocol.parseFrame(short51, variant: .auto))

        // 20B MTU fragmentation + echoed 0x81 request + bad-CRC 0x51 resync over FFE1
        let echo81 = DalyBMSProtocol.queryModbus81Bulk
        var bad51 = [UInt8](frame48S)
        bad51[bad51.count - 1] ^= 0xFF
        var stream: [UInt8] = [0x00, 0xFF, 0x81, 0x99] // garbage
        stream.append(contentsOf: [UInt8](echo81))      // echoed 8B 0x81 request skipped without checksum error
        stream.append(contentsOf: bad51)                // corrupted 0x51 resyncs cleanly
        stream.append(contentsOf: [UInt8](frame48S))    // authentic 133B 48S frame

        let driver = DalyBMSDriver()
        var observations: [TelemetryObservation] = []
        var offset = 0
        while offset < stream.count {
            let end = min(offset + 20, stream.count)
            let chunk = Data(stream[offset..<end])
            let charUUID = (offset % 40 == 0) ? "FFE1" : "0000ffe1-0000-1000-8000-00805f9b34fb"
            observations.append(contentsOf: driver.ingestNotification(data: chunk, characteristicUUID: charUUID, timestamp: Date(), uptime: 20.0))
            offset = end
        }

        XCTAssertEqual(observations.count, 1)
        XCTAssertEqual(driver.detectedProtocolVariant, .modbus81)
        XCTAssertEqual(driver.frameStats.validFrames, 1)
        XCTAssertEqual(driver.frameStats.checksumErrors, 1)

        let obs = observations[0]
        XCTAssertEqual(obs.batteryVoltageVolts ?? 0, 160.8, accuracy: 0.05)
        XCTAssertEqual(obs.lineCurrentAmps ?? 0, 8.0, accuracy: 0.05)
        XCTAssertEqual(obs.powerWatts ?? 0, 1286.4, accuracy: 0.5)
        XCTAssertEqual(obs.batteryPercent ?? 0, 51.2, accuracy: 0.05)
        XCTAssertEqual(obs.controllerTempC ?? 0, 27.0, accuracy: 0.05)
        XCTAssertEqual(obs.diagnostics["daly.protocol"], "modbus_81")
        XCTAssertEqual(obs.diagnostics["daly.frameType"], "0x51_0x03")

        let summary = try XCTUnwrap(obs.bmsSummary)
        XCTAssertEqual(summary.cellCount, 48)
        XCTAssertEqual(summary.cellVoltagesVolts.count, 48)
        XCTAssertEqual(summary.minCellVolts ?? 0, 3.320, accuracy: 0.001)
        XCTAssertEqual(summary.maxCellVolts ?? 0, 3.367, accuracy: 0.001)
        XCTAssertEqual(summary.deltaCellMillivolts, 47)
        XCTAssertEqual(summary.cellTemperaturesC, [20.0, 21.0, 22.0, 23.0, 24.0, 25.0, 26.0, 27.0])
        XCTAssertEqual(summary.protocolLabel, "达锂 / 百衡 (Modbus 0x81)")
        XCTAssertEqual(summary.faultCode, 0)
        XCTAssertNil(summary.faultSummary)

        // Fragmented echoed 0x81 request produces zero checksum errors
        var echoAcc = DalyBMSFrameAccumulator()
        XCTAssertTrue(echoAcc.feed(echo81.prefix(5)).isEmpty)
        XCTAssertTrue(echoAcc.feed(echo81.dropFirst(5)).isEmpty)
        XCTAssertEqual(echoAcc.checksumErrors, 0)
    }

    func testMTU20ByteFragmentationConcatenationEchoAndGarbageResync() throws {
        let a5_90 = try XCTUnwrap(DalyBMSProtocol.data(fromHex: rsp90DischargeHex))
        let a5_93 = try XCTUnwrap(DalyBMSProtocol.data(fromHex: rsp93MOSHex))
        let d2 = try XCTUnwrap(DalyBMSProtocol.data(fromHex: rspModbusChargeHex))
        let echoA5_40 = try XCTUnwrap(DalyBMSProtocol.data(fromHex: req90Host40Hex))
        let echoA5_80 = try XCTUnwrap(DalyBMSProtocol.data(fromHex: req90Host80Hex))
        let echoD2 = try XCTUnwrap(DalyBMSProtocol.data(fromHex: reqModbusBulkHex))

        var stream: [UInt8] = [0x00, 0xFF, 0x12, 0xA5, 0x01, 0x90, 0x08] // false 0xA5 header + garbage
        stream.append(contentsOf: [UInt8](echoA5_40)) // echoed 0x40 request skipped
        stream.append(contentsOf: [UInt8](a5_90))     // back-to-back 13B frame 1
        stream.append(contentsOf: [UInt8](a5_93))     // back-to-back 13B frame 2
        stream.append(contentsOf: [UInt8](echoA5_80)) // echoed 0x80 request skipped
        stream.append(contentsOf: [UInt8](echoD2))    // echoed 8B D2 request skipped
        stream.append(contentsOf: [0xD2, 0x03, 0x04, 0x11, 0x22, 0x33, 0x44, 0x00, 0x00]) // bad CRC D2 resyncs by 1 byte
        stream.append(contentsOf: [UInt8](d2))        // 129B Modbus frame split across 20B MTUs

        var acc = DalyBMSFrameAccumulator()
        var out: [Data] = []
        var offset = 0
        while offset < stream.count {
            let end = min(offset + 20, stream.count)
            out.append(contentsOf: acc.feed(Data(stream[offset..<end])))
            offset = end
        }

        XCTAssertEqual(out, [a5_90, a5_93, d2])
        XCTAssertEqual(acc.validFrames, 3)
    }

    func testFragmentedEchoedModbusRequestsAbove0100ProduceZeroChecksumErrors() throws {
        // startRegister = 0x0200, registerCount = 2 -> D2 03 02 00 00 02 D6 10 (byteCount-alias 0x02 -> expectedLen 7)
        let req0200 = try XCTUnwrap(DalyBMSProtocol.data(fromHex: "D20302000002D610"))
        XCTAssertEqual(DalyBMSProtocol.buildModbusReadRequest(startRegister: 0x0200, registerCount: 2), req0200)

        // startRegister = 0x0100, registerCount = 1 -> D2 03 01 00 00 01 96 55 (odd byteCount-alias 0x01)
        let req0100 = try XCTUnwrap(DalyBMSProtocol.data(fromHex: "D203010000019655"))
        XCTAssertEqual(DalyBMSProtocol.buildModbusReadRequest(startRegister: 0x0100, registerCount: 1), req0100)

        var acc = DalyBMSFrameAccumulator()

        // Split 7B + 1B for 0x0200 echoed request
        let out0200a = acc.feed(req0200.prefix(7))
        let out0200b = acc.feed(req0200.dropFirst(7))
        XCTAssertTrue(out0200a.isEmpty)
        XCTAssertTrue(out0200b.isEmpty)
        XCTAssertEqual(acc.checksumErrors, 0)

        // Split 5B + 3B for 0x0100 echoed request
        let out0100a = acc.feed(req0100.prefix(5))
        let out0100b = acc.feed(req0100.dropFirst(5))
        XCTAssertTrue(out0100a.isEmpty)
        XCTAssertTrue(out0100b.isEmpty)
        XCTAssertEqual(acc.checksumErrors, 0)

        // Genuine 7-byte 1-register Modbus response still emits immediately at 7 bytes
        let rspBody: [UInt8] = [0xD2, 0x03, 0x02, 0x0D, 0x16]
        let rspCRC = DalyBMSProtocol.crc16Modbus(rspBody)
        let rsp7B = Data(rspBody + [UInt8(rspCRC & 0xFF), UInt8(rspCRC >> 8)])
        XCTAssertEqual(acc.feed(rsp7B), [rsp7B])
        XCTAssertEqual(acc.checksumErrors, 0)
        XCTAssertEqual(acc.validFrames, 1)
    }

    func testNonZeroStartIndexDataSlicesSafeAcrossAllAPIs() throws {
        let reqA5 = try XCTUnwrap(DalyBMSProtocol.data(fromHex: req90Host80Hex))
        let slicedReqA5 = (Data([0xAA, 0xBB]) + reqA5).dropFirst(2)
        XCTAssertNotEqual(slicedReqA5.startIndex, 0)
        XCTAssertTrue(DalyBMSProtocol.verifyA5ReadRequest(slicedReqA5))
        XCTAssertTrue(DalyBMSProtocol.verifyA5Checksum(slicedReqA5))

        let reqD2 = try XCTUnwrap(DalyBMSProtocol.data(fromHex: reqModbusBulkHex))
        let slicedReqD2 = (Data([0x11, 0x22, 0x33]) + reqD2).dropFirst(3)
        XCTAssertNotEqual(slicedReqD2.startIndex, 0)
        XCTAssertTrue(DalyBMSProtocol.verifyModbusReadRequest(slicedReqD2))

        let req81 = try XCTUnwrap(DalyBMSProtocol.data(fromHex: reqModbus81BulkHex))
        let slicedReq81 = (Data([0x44, 0x55, 0x66]) + req81).dropFirst(3)
        XCTAssertNotEqual(slicedReq81.startIndex, 0)
        XCTAssertTrue(DalyBMSProtocol.verifyModbus81ReadRequest(slicedReq81))
        XCTAssertTrue(DalyBMSProtocol.verifyModbusReadRequest(slicedReq81))

        let policy = DalyBMSCommandGuardPolicy()
        XCTAssertEqual(policy.validateOutbound(slicedReqA5, permission: .readOnlyTelemetry), .allowed)
        XCTAssertEqual(policy.validateOutbound(slicedReqD2, permission: .readOnlyTelemetry), .allowed)
        XCTAssertEqual(policy.validateOutbound(slicedReq81, permission: .readOnlyTelemetry), .allowed)

        let rspA5 = try XCTUnwrap(DalyBMSProtocol.data(fromHex: rsp90DischargeHex))
        let slicedRspA5 = (Data([0xDE, 0xAD]) + rspA5).dropFirst(2)
        XCTAssertNotEqual(slicedRspA5.startIndex, 0)
        XCTAssertNotNil(DalyBMSProtocol.parseFrame(slicedRspA5))

        let rspD2 = try XCTUnwrap(DalyBMSProtocol.data(fromHex: rspModbusDischargeHex))
        let slicedRspD2 = (Data([0xBE, 0xEF, 0x42]) + rspD2).dropFirst(3)
        XCTAssertNotEqual(slicedRspD2.startIndex, 0)
        XCTAssertTrue(DalyBMSProtocol.verifyModbusResponse(slicedRspD2))
        XCTAssertNotNil(DalyBMSProtocol.parseFrame(slicedRspD2))

        let rsp81 = Self.makeModbus81ReplyFrame(
            cellsMv: [3400, 3410],
            tempsRaw: [65],
            voltageDeciV: 650,
            currentRaw: 29920,
            socDeciPct: 512,
            cellCount: 2,
            tempCount: 1
        )
        let slicedRsp81 = (Data([0xCA, 0xFE, 0x01]) + rsp81).dropFirst(3)
        XCTAssertNotEqual(slicedRsp81.startIndex, 0)
        XCTAssertTrue(DalyBMSProtocol.verifyModbus81Response(slicedRsp81))
        XCTAssertNotNil(DalyBMSProtocol.parseFrame(slicedRsp81))

        let slicedMfgData = Data([0xAA, 0xBB, 0x02, 0x01, 0x10, 0x20]).dropFirst(2)
        XCTAssertNotEqual(slicedMfgData.startIndex, 0)
        XCTAssertEqual(DalyBMSProtocol.extractManufacturerCompanyID(from: slicedMfgData), 0x0102)

        var acc = DalyBMSFrameAccumulator()
        XCTAssertEqual(acc.feed(slicedRspA5), [rspA5])
        XCTAssertEqual(acc.feed(slicedRspD2), [rspD2])
        XCTAssertEqual(acc.feed(slicedRsp81), [rsp81])

        let driver = DalyBMSDriver()
        let obs = driver.ingestNotification(data: slicedRspA5, characteristicUUID: "FFF1", timestamp: Date(), uptime: 1.0)
        XCTAssertEqual(obs.count, 1)
        XCTAssertEqual(obs[0].batteryPercent ?? 0, 62.0, accuracy: 0.01)

        let obs81 = driver.ingestNotification(data: slicedRsp81, characteristicUUID: "FFE1", timestamp: Date(), uptime: 2.0)
        XCTAssertEqual(obs81.count, 1)
        XCTAssertEqual(obs81[0].batteryPercent ?? 0, 51.2, accuracy: 0.05)

        let renamedMfgPeriph = BLEDiscoveredPeripheral(
            id: UUID(),
            name: "RenamedPack",
            rssi: -50,
            advertisedServiceUUIDs: ["FFE0"],
            manufacturerData: slicedMfgData
        )
        XCTAssertEqual(driver.matchConfidence(for: renamedMfgPeriph, boundPeripheralID: nil), 80)

        let cfgData = try XCTUnwrap(DalyBMSConfig(
            autoConnect: false,
            protocolVariant: .modbus81,
            hostAddress: 0x40,
            pollIntervalMs: 500,
            pollExtendedFrames: false,
            invertCurrentPolarity: true
        ).encodedData())
        let slicedCfg = (Data([0x99, 0x88]) + cfgData).dropFirst(2)
        XCTAssertNotEqual(slicedCfg.startIndex, 0)
        let decodedCfg = try XCTUnwrap(DalyBMSConfig.decode(from: slicedCfg))
        XCTAssertFalse(decodedCfg.autoConnect)
        XCTAssertEqual(decodedCfg.protocolVariant, .modbus81)
        XCTAssertEqual(decodedCfg.hostAddress, 0x40)
        XCTAssertEqual(decodedCfg.pollIntervalMs, 500)
        XCTAssertFalse(decodedCfg.pollExtendedFrames)
        XCTAssertTrue(decodedCfg.invertCurrentPolarity)
    }

    func testCommandGuardPolicyFailClosedMatrix() throws {
        let policy = DalyBMSCommandGuardPolicy()
        var allowedRequests: [Data] = DalyReadOnlyCommand.allCases.flatMap { cmd in
            [
                DalyBMSProtocol.buildA5ReadRequest(command: cmd, hostAddress: 0x40),
                DalyBMSProtocol.buildA5ReadRequest(command: cmd, hostAddress: 0x80)
            ]
        }
        allowedRequests.append(DalyBMSProtocol.queryModbusBulk)
        allowedRequests.append(DalyBMSProtocol.buildModbusReadRequest(startRegister: 0x0028, registerCount: 3))
        allowedRequests.append(DalyBMSProtocol.queryModbus81Bulk)
        allowedRequests.append(DalyBMSProtocol.buildModbus81ReadRequest(startRegister: 0x0010, registerCount: 8))

        for req in allowedRequests {
            XCTAssertEqual(policy.validateOutbound(req, permission: .readOnlyTelemetry), .allowed)
            XCTAssertFalse(policy.validateOutbound(req, permission: .whitelistedDisplayControl).isAllowed)
            XCTAssertFalse(policy.validateOutbound(req, permission: .explicitUserPairing).isAllowed)
        }

        let forbiddenHexes = [
            "A540D9080000000000000000C6", // 0xD9 discharge MOS write
            "A540DA080100000000000000C8", // 0xDA charge MOS write
            "A5402108030000000000000011", // 0x21 SOC/param write
            "A54050080E000000000000004B", // 0x50 OVP/UVP write
            "A540D8080000000000000000C5", // 0xD8 reset
            "A540900801000000000000007E", // 0x90 non-zero payload
            "A501900800000000000000003E", // 0x01 slave addr instead of host 0x40/0x80
            "A5409008000000000000000082", // bad sum8
            "D20600A500014B8A",           // 0xD2 Modbus 0x06 write single
            "D20600A600007A4A",           // 0xD2 Modbus 0x06 write single
            "D21000A50001020001F650",     // 0xD2 Modbus 0x10 write multiple
            "D2030000003ED746",           // 0xD2 Modbus bad CRC
            "D2030000000045A9",           // 0xD2 Modbus qty == 0
            "810600A5000147E9",           // 0x81 Modbus 0x06 write single (valid CRC, MUST block!)
            "811000A500010200011EA3",     // 0x81 Modbus 0x10 write multiple (valid CRC, MUST block!)
            "8103000000005A0A",           // 0x81 Modbus qty == 0
            "81030000007EDA2A",           // 0x81 Modbus qty == 126 (> 125)
            "8103000000405B00",           // 0x81 Modbus bad CRC
            "510300000040486A",           // 0x51 reply header sent outbound
            "A54090",                     // truncated A5
            "D2030000",                   // truncated D2
            "81030000"                    // truncated 81
        ]
        var forbidden = try forbiddenHexes.map { try XCTUnwrap(DalyBMSProtocol.data(fromHex: $0)) }
        forbidden.append(Data())

        for perm in [BLELinkPermission.readOnlyTelemetry, .whitelistedDisplayControl, .explicitUserPairing] {
            for frame in forbidden {
                XCTAssertFalse(policy.validateOutbound(frame, permission: perm).isAllowed)
            }
        }
    }

    func testMatchConfidenceCollisionRejectionAndMACSafety() {
        let driver = DalyBMSDriver(config: DalyBMSConfig(whitelistedNameKeywords: ["CUSTOMDALY"]))
        let boundID = UUID()

        // Ensure BLELinkProfile.excludedNameKeywords does NOT contain bare "LB" or "FD" (substring collision safety)
        XCTAssertFalse(driver.linkProfile.excludedNameKeywords.contains("LB"))
        XCTAssertFalse(driver.linkProfile.excludedNameKeywords.contains("FD"))

        // Unbound generic FFF0 & FFE0 without Daly whitelist or manufacturer ID -> 0
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: UUID(), name: "BLE-UART", rssi: -50, advertisedServiceUUIDs: ["FFF0"]), boundPeripheralID: nil), 0)
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: UUID(), name: "SmartBMS", rssi: -50, advertisedServiceUUIDs: ["FFF0"]), boundPeripheralID: nil), 0)
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: UUID(), name: "", rssi: -50, advertisedServiceUUIDs: [DalyBMSProtocol.serviceUUIDString]), boundPeripheralID: nil), 0)
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: UUID(), name: "BLE-UART", rssi: -50, advertisedServiceUUIDs: ["FFE0"]), boundPeripheralID: nil), 0)
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: UUID(), name: "SmartBMS", rssi: -50, advertisedServiceUUIDs: ["FFE0"]), boundPeripheralID: nil), 0)
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: UUID(), name: "", rssi: -50, advertisedServiceUUIDs: [DalyBMSProtocol.ffe0ServiceUUIDString]), boundPeripheralID: nil), 0)

        // FF00 without FFF0 -> 0 even for bound DL-* (JBD service isolation)
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: boundID, name: "DL-40D63C3223A2", rssi: -45, advertisedServiceUUIDs: ["FF00"]), boundPeripheralID: boundID), 0)

        // Daly / 100Balance on FFE0 fallback channel matches cleanly (bound = 100, unbound = 85)
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: boundID, name: "DL-40D63C3223A2", rssi: -45, advertisedServiceUUIDs: ["FFE0"]), boundPeripheralID: boundID), 100)
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: UUID(), name: "DL-40D63C3223A2", rssi: -45, advertisedServiceUUIDs: ["FFE0"]), boundPeripheralID: nil), 85)
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: UUID(), name: "100BALANCE-48S", rssi: -45, advertisedServiceUUIDs: ["FFF0"]), boundPeripheralID: nil), 90)
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: UUID(), name: "100BALANCE-48S", rssi: -45, advertisedServiceUUIDs: ["FFE0"]), boundPeripheralID: nil), 85)
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: UUID(), name: "100Balance_BMS", rssi: -45, advertisedServiceUUIDs: []), boundPeripheralID: nil), 80)

        // All 6 Daly manufacturer IDs (2-byte LE) match renamed packs on FFF0 / FFE0 / no-UUID
        for companyID in DalyBMSProtocol.manufacturerCompanyIDs {
            let mfgData = Data([UInt8(companyID & 0xFF), UInt8((companyID >> 8) & 0xFF), 0x11, 0x22])
            let pFFF0 = BLEDiscoveredPeripheral(id: UUID(), name: "My72VPack", rssi: -50, advertisedServiceUUIDs: ["FFF0"], manufacturerData: mfgData)
            let pFFE0 = BLEDiscoveredPeripheral(id: UUID(), name: "My72VPack", rssi: -50, advertisedServiceUUIDs: ["FFE0"], manufacturerData: mfgData)
            let pNone = BLEDiscoveredPeripheral(id: UUID(), name: "", rssi: -50, advertisedServiceUUIDs: [], manufacturerData: mfgData)
            XCTAssertEqual(driver.matchConfidence(for: pFFF0, boundPeripheralID: nil), 85)
            XCTAssertEqual(driver.matchConfidence(for: pFFE0, boundPeripheralID: nil), 80)
            XCTAssertEqual(driver.matchConfidence(for: pNone, boundPeripheralID: nil), 75)
        }

        // Non-Daly / truncated / byte-swapped manufacturer IDs rejected
        let jkMfg = Data([0x65, 0x0B, 0x00, 0x00]) // 0x0B65 JK
        let shortMfg = Data([0x02])
        let swappedMfg = Data([0x01, 0x02]) // 0x0201 LE != 0x0102
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: UUID(), name: "My72VPack", rssi: -50, advertisedServiceUUIDs: ["FFE0"], manufacturerData: jkMfg), boundPeripheralID: nil), 0)
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: UUID(), name: "My72VPack", rssi: -50, advertisedServiceUUIDs: ["FFF0"], manufacturerData: shortMfg), boundPeripheralID: nil), 0)
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: UUID(), name: "My72VPack", rssi: -50, advertisedServiceUUIDs: ["FFF0"], manufacturerData: swappedMfg), boundPeripheralID: nil), 0)

        // Restricted 6E400001* -> 0 even when bound, named DL-*, AND carrying Daly manufacturer ID
        let dalyMfg0102 = Data([0x02, 0x01, 0xAA])
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: boundID, name: "DL-40D63C3223A2", rssi: -40, advertisedServiceUUIDs: ["6E400001-B5A3-F393-E0A9-E50E24DCCA9E"], manufacturerData: dalyMfg0102), boundPeripheralID: boundID), 0)

        // Lingbo + other cross-vendor names -> 0 even if bound on FFF0/FFE0 or carrying Daly manufacturer ID!
        let excludedNames = [
            "LB", "LB-72182", "LB72182", "LB_01", "LINGBO", "LBMC-072", "X260", "凌博控制器",
            "JK-B2A8S20P", "JIKONG", "JK_BMS",
            "ANT-BMS", "ANT_20S", "ANTBMS",
            "FARD-72680", "FARDRIVER", "FD-84530", "FD_01", "FD", "YQ-FOC", "YUANQU", "YUNQU", "ControlDM",
            "JBD-SP17S", "XIAOXIANG-BMS",
            "NINEBOT-GT2", "NB-123", "SEGWAY-P100", "MISCOOTER", "M365-PRO",
            "OPENCAN-01", "SLCAN-BRIDGE", "GVRET"
        ]
        for excluded in excludedNames {
            let p = BLEDiscoveredPeripheral(id: boundID, name: excluded, rssi: -45, advertisedServiceUUIDs: ["FFF0"], manufacturerData: dalyMfg0102)
            XCTAssertEqual(driver.matchConfidence(for: p, boundPeripheralID: boundID), 0, "Expected 0 for \(excluded)")
            let pFFE0 = BLEDiscoveredPeripheral(id: boundID, name: excluded, rssi: -45, advertisedServiceUUIDs: ["FFE0"], manufacturerData: dalyMfg0102)
            XCTAssertEqual(driver.matchConfidence(for: pFFE0, boundPeripheralID: boundID), 0, "Expected 0 on FFE0 for \(excluded)")
        }

        // Valid Daly names including "DLBMS" and "DL-40D6FD3223A2" (hex FD inside MAC!) -> 90 on FFF0
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: UUID(), name: "DLBMS", rssi: -45, advertisedServiceUUIDs: ["FFF0"]), boundPeripheralID: nil), 90)
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: UUID(), name: "DL-40D6FD3223A2", rssi: -45, advertisedServiceUUIDs: ["FFF0"]), boundPeripheralID: nil), 90)
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: UUID(), name: "DL_16S", rssi: -45, advertisedServiceUUIDs: ["FFF0"]), boundPeripheralID: nil), 90)
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: UUID(), name: "DALYBMS", rssi: -45, advertisedServiceUUIDs: [DalyBMSProtocol.serviceUUIDString]), boundPeripheralID: nil), 90)
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: UUID(), name: "DALY-BMS-01", rssi: -45, advertisedServiceUUIDs: []), boundPeripheralID: nil), 80)
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: UUID(), name: "MyCustomDaly", rssi: -45, advertisedServiceUUIDs: ["FFF0"]), boundPeripheralID: nil), 90)

        // Bound custom peripheral -> 100
        let customBound = BLEDiscoveredPeripheral(id: boundID, name: "MyPack", rssi: -45, advertisedServiceUUIDs: ["FFF0"])
        XCTAssertEqual(driver.matchConfidence(for: customBound, boundPeripheralID: boundID), 100)
    }

    func testConfigLossyDecodingClampingAndProfileRoundtrip() throws {
        let messyJSON = #"{"autoConnect":false,"protocolVariant":"unknown","hostAddress":99,"pollIntervalMs":999999,"pollExtendedFrames":false,"invertCurrentPolarity":true,"whitelistedNameKeywords":["  dl_custom ","","DL_CUSTOM"],"boundPeripheralName":"  MyDaly  "}"#
        let decoded = try JSONDecoder().decode(DalyBMSConfig.self, from: Data(messyJSON.utf8))
        XCTAssertFalse(decoded.autoConnect)
        XCTAssertEqual(decoded.protocolVariant, .auto)
        XCTAssertEqual(decoded.hostAddress, 0x80)
        XCTAssertEqual(decoded.pollIntervalMs, 10_000)
        XCTAssertFalse(decoded.pollExtendedFrames)
        XCTAssertTrue(decoded.invertCurrentPolarity)
        XCTAssertEqual(decoded.whitelistedNameKeywords, ["DL_CUSTOM"])
        XCTAssertEqual(decoded.boundPeripheralName, "MyDaly")

        let lowPollAndHost40 = try JSONDecoder().decode(DalyBMSConfig.self, from: Data(#"{"pollIntervalMs":10,"hostAddress":64,"protocolVariant":"modbus_81"}"#.utf8))
        XCTAssertEqual(lowPollAndHost40.pollIntervalMs, 250)
        XCTAssertEqual(lowPollAndHost40.hostAddress, 0x40)
        XCTAssertEqual(lowPollAndHost40.protocolVariant, .modbus81)

        var profile = VehicleProfile(name: "Daly Test", batteryPluginID: DalyBMSDriver.pluginID)
        profile.pluginConfigs[DalyBMSDriver.pluginID] = decoded.encodedData()
        let driver = DalyBMSDriver()
        driver.configure(profile: profile)
        XCTAssertEqual(driver.defaultPollIntervalMs, 10_000)
        XCTAssertTrue(driver.currentConfig.invertCurrentPolarity)

        // Corrupt config falls back safely
        XCTAssertNil(DalyBMSConfig.decode(from: Data()))
        profile.pluginConfigs[DalyBMSDriver.pluginID] = Data([0xFF, 0x00])
        driver.configure(profile: profile)
        XCTAssertEqual(driver.defaultPollIntervalMs, 1000)
        XCTAssertEqual(driver.currentConfig.hostAddress, 0x80)
        XCTAssertTrue(driver.currentConfig.autoConnect)
    }

    func testDalyBMSConfigAutoConnectDefaultsTrueAndPersistsFalse() throws {
        let legacyJSON = #"{"protocolVariant":"auto","pollIntervalMs":1000}"#
        let decodedLegacy = try JSONDecoder().decode(DalyBMSConfig.self, from: Data(legacyJSON.utf8))
        XCTAssertTrue(decodedLegacy.autoConnect)

        let driver = DalyBMSDriver()
        XCTAssertTrue(driver.currentConfig.autoConnect)

        var profile = VehicleProfile(name: "Daly AutoConnect False", batteryPluginID: DalyBMSDriver.pluginID)
        profile.pluginConfigs[DalyBMSDriver.pluginID] = DalyBMSConfig(autoConnect: false).encodedData()
        driver.configure(profile: profile)
        XCTAssertFalse(driver.currentConfig.autoConnect)
        XCTAssertFalse(DalyBMSConfig.decode(from: profile).autoConnect)
    }

    func testDalyBMSParser10000IterationFuzzNeverCrashes() throws {
        var prng = SeededPRNG(seed: 0x4441_4C59_424D_5301)
        var acc = DalyBMSFrameAccumulator()
        let driver = DalyBMSDriver()
        let guardPolicy = DalyBMSCommandGuardPolicy()
        let realA5 = try XCTUnwrap(DalyBMSProtocol.data(fromHex: rsp90DischargeHex))
        let realD2 = try XCTUnwrap(DalyBMSProtocol.data(fromHex: rspModbusDischargeHex))
        let real81 = Self.makeModbus81ReplyFrame(
            cellsMv: (0..<16).map { UInt16(3350 + $0) },
            tempsRaw: [65, 66],
            voltageDeciV: 540,
            currentRaw: 29900,
            socDeciPct: 750,
            cellCount: 16,
            tempCount: 2
        )

        for i in 0..<10_000 {
            let mode = i % 5
            let rawData: Data
            if mode == 0 {
                // Random byte noise with non-zero Data slice offset
                let bytes = prng.nextBytes(count: prng.nextInt(200) + 2)
                rawData = Data(bytes).dropFirst(prng.nextInt(3))
            } else if mode == 1 {
                // Random 0xA5, 0xD2 0x03, 0x51 0x03, or 0x81 0x03 header with arbitrary length & payload
                var bytes: [UInt8]
                switch i % 4 {
                case 0: bytes = [0xA5, 0x01, UInt8(0x90 + prng.nextInt(9)), 0x08]
                case 1: bytes = [0xD2, 0x03, UInt8(prng.nextInt(256))]
                case 2: bytes = [0x51, 0x03, UInt8(prng.nextInt(256))]
                default: bytes = [0x81, 0x03, UInt8(prng.nextInt(256))]
                }
                bytes.append(contentsOf: prng.nextBytes(count: prng.nextInt(140)))
                rawData = Data(bytes)
            } else if mode == 2 {
                // Truncated valid frames with trailing garbage
                let base: Data = (i % 3 == 0) ? realA5 : ((i % 3 == 1) ? realD2 : real81)
                let prefixLen = prng.nextInt(base.count + 1)
                var bytes = Array(base.prefix(prefixLen))
                bytes.append(contentsOf: prng.nextBytes(count: prng.nextInt(24)))
                rawData = Data(bytes)
            } else if mode == 3 {
                // Mutated concatenated 0xA5 + 0xD2 + 0x51 frames sliced at non-zero startIndex
                var combined = [UInt8](realA5) + [UInt8](realD2) + [UInt8](real81)
                if !combined.isEmpty {
                    combined[prng.nextInt(combined.count)] ^= UInt8(1 + prng.nextInt(255))
                }
                let sliceStart = prng.nextInt(min(4, combined.count + 1))
                rawData = Data(combined).dropFirst(sliceStart)
            } else {
                // Valid checksum/CRC 0xA5, 0xD2, or 0x51 frame with fuzzed payload bytes
                if i % 3 == 0 {
                    var body: [UInt8] = [0xA5, 0x01, UInt8(0x90 + prng.nextInt(9)), 0x08]
                    body.append(contentsOf: prng.nextBytes(count: 8))
                    body.append(DalyBMSProtocol.computeSum8(body))
                    rawData = Data([0x77] + body).dropFirst(1)
                } else if i % 3 == 1 {
                    let regCount = 1 + prng.nextInt(62)
                    var body: [UInt8] = [0xD2, 0x03, UInt8(regCount * 2)]
                    body.append(contentsOf: prng.nextBytes(count: regCount * 2))
                    let crc = DalyBMSProtocol.crc16Modbus(body)
                    let frame = body + [UInt8(crc & 0xFF), UInt8(crc >> 8)]
                    rawData = Data([0x88] + frame).dropFirst(1)
                } else {
                    let regCount = 62 + prng.nextInt(6)
                    var body: [UInt8] = [0x51, 0x03, UInt8(regCount * 2)]
                    body.append(contentsOf: prng.nextBytes(count: regCount * 2))
                    let crc = DalyBMSProtocol.crc16Modbus(body)
                    let frame = body + [UInt8(crc & 0xFF), UInt8(crc >> 8)]
                    rawData = Data([0x99] + frame).dropFirst(1)
                }
            }

            _ = DalyBMSProtocol.verifyA5ReadRequest(rawData)
            _ = DalyBMSProtocol.verifyModbusReadRequest(rawData)
            _ = DalyBMSProtocol.verifyModbus81ReadRequest(rawData)
            _ = DalyBMSProtocol.verifyModbusResponse(rawData)
            _ = DalyBMSProtocol.verifyModbus81Response(rawData)
            _ = DalyBMSProtocol.extractManufacturerCompanyID(from: rawData)
            _ = DalyBMSProtocol.parseFrame(rawData)
            _ = guardPolicy.validateOutbound(rawData, permission: .readOnlyTelemetry)
            let notifyUUID = (i % 2 == 0) ? "FFF1" : "FFE1"
            _ = driver.ingestNotification(data: rawData, characteristicUUID: notifyUUID, timestamp: Date(), uptime: Double(i) * 0.01)

            let frames = acc.feed(rawData)
            for frame in frames {
                _ = DalyBMSProtocol.parseFrame(frame)
            }
            if i % 500 == 0 {
                acc.reset()
                driver.resetSession()
            }
        }
    }
}
