// SPDX-License-Identifier: GPL-3.0-or-later

import ERideDomain
import Foundation
import PluginBatteryJBDBMS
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

final class PluginBatteryJBDBMSTests: XCTestCase {
    // Verified read-only 7-byte request vectors
    private let reqBasicInfoHex = "DDA50300FFFD77"
    private let reqCellVoltagesHex = "DDA50400FFFC77"
    private let reqHardwareVersionHex = "DDA50500FFFB77"

    // Verified JBD response vectors (checksums validated via two's complement BE)
    // 0x03 Standard 0.01A/0.01Ah discharge: 75.60V, -18.50A wire (+18.50A ERideKit), 25.60/32.00Ah, 42 cyc, 2025-06-15,
    // balanceMask 0x00020005, prot 0x0000, SW 2.4, SOC 80%, CHG+DSG ON, 20S, temps [24.5, 25.1]C (34B)
    private let rspBasicStandardDischargeHex = "DD03001B1D88F8C60A000C80002A32CF00050002000024500314020BA00BA6F9D177"

    // 0x03 Standard 0.01A charge with extra byte 0x00 (bit 7 clear): 79.20V, +12.50A wire (-12.50A ERideKit),
    // 30.00/32.00Ah, 43 cyc, prot 0x1201 (OVP + Dsg OCP + MOS Lock), SW 2.5, SOC 94%, CHG ON / DSG OFF,
    // 20S, temps [31.0, -5.0]C (35B)
    private let rspBasicStandardChargeFaultsHex = "DD03001C1EF004E20BB80C80002B32CF000000001201255E0114020BE10A7900F95977"

    // 0x03 High-current 0.1A/0.1Ah (0x80 flag at msg[27 + 2*1]): 72.00V, -65.0A wire (+65.0A ERideKit),
    // 45.0/60.0Ah, 10 cyc, 2026-01-20, prot 0x0400 (Short Circuit), SW 3.1, SOC 75%, CHG OFF / DSG ON,
    // 20S, temp [28.0]C (33B)
    private let rspBasicHighCurrentHex = "DD03001A1C20FD7601C20258000A3434000000000400314B0214010BC380FAC377"

    // 0x03 Sentinel / out-of-range payload: 0xFFFF V/rem/des/cyc/date, Int16.min current, 0x8000 unknown fault,
    // 0xFF SOC & cellCount, out-of-range temps [0x0000, 0xFFFF, -73.1C, +176.9C] (38B)
    private let rspBasicSentinelHex = "DD03001FFFFF8000FFFFFFFFFFFFFFFF00000000800010FF00FF040000FFFF07D01194EF5F77"

    // 0x04 4-cell voltages: [3780, 3785, 3772, 3790] mV -> min 3.772 (#3), max 3.790 (#4), delta 18 mV (15B)
    private let rspCells4Hex = "DD0400080EC40EC90EBC0ECEFCA977"

    // 0x04 20-cell voltages: 3780..3804 mV (delta 24 mV, 47B -> spans 3 x 20B BLE MTU notifications)
    private let rspCells20Hex = "DD0400280EC40EC80ECC0ED00ED40ED80EDC0EC40EC80ECC0ED00ED40ED80EDC0EC40EC80ECC0ED00ED40ED8EE8C77"

    // 0x05 Hardware version ASCII: "SP20S003A-L20S-100A" (26B -> spans 2 x 20B BLE MTU notifications)
    private let rspHWVersionHex = "DD0500135350323053303033412D4C3230532D31303041FB9477"

    // Status 0x80 command error reply for 0x05 (7B)
    private let rspErrorStatus80Hex = "DD058000FF8077"

    func testReadRequestsLinkProfileAndPollCycleContract() throws {
        let req03 = try XCTUnwrap(JBDBMSProtocol.data(fromHex: reqBasicInfoHex))
        let req04 = try XCTUnwrap(JBDBMSProtocol.data(fromHex: reqCellVoltagesHex))
        let req05 = try XCTUnwrap(JBDBMSProtocol.data(fromHex: reqHardwareVersionHex))

        XCTAssertEqual(JBDBMSProtocol.queryBasicInfo, req03)
        XCTAssertEqual(JBDBMSProtocol.queryCellVoltages, req04)
        XCTAssertEqual(JBDBMSProtocol.queryHardwareVersion, req05)
        XCTAssertEqual(JBDBMSProtocol.buildReadRequest(command: .basicInfo), req03)
        XCTAssertEqual(JBDBMSProtocol.buildReadRequest(command: .cellVoltages), req04)
        XCTAssertEqual(JBDBMSProtocol.buildReadRequest(command: .hardwareVersion), req05)
        XCTAssertTrue(JBDBMSProtocol.verifyReadRequest(req03))
        XCTAssertTrue(JBDBMSProtocol.verifyReadRequest(req04))
        XCTAssertTrue(JBDBMSProtocol.verifyReadRequest(req05))
        XCTAssertEqual(JBDBMSProtocol.hexString(of: req03), "DD A5 03 00 FF FD 77")

        let driver = JBDBMSDriver()
        XCTAssertEqual(driver.pluginID, "battery.jbd_bms")
        XCTAssertEqual(JBDBMSDriver.settingsDescriptor.pluginID, "battery.jbd_bms")
        XCTAssertEqual(JBDBMSDriver.settingsDescriptor.slotKind, .batteryAndRange)
        XCTAssertEqual(JBDBMSDriver.settingsDescriptor.displayName, "JBD / 嘉佰达·小象智能 BMS")
        XCTAssertTrue(JBDBMSDriver.settingsDescriptor.supportsBLEScanning)
        XCTAssertFalse(JBDBMSDriver.settingsDescriptor.supportsDedicatedSettingsSheet)
        XCTAssertFalse(driver.passiveAdvertisementOnly)
        XCTAssertEqual(driver.defaultPollIntervalMs, 2000)

        XCTAssertEqual(driver.linkProfile.slotID, .batteryBMS)
        XCTAssertEqual(driver.linkProfile.serviceUUIDs, [JBDBMSProtocol.serviceUUIDString])
        XCTAssertEqual(driver.linkProfile.notifyCharacteristicUUIDs, [JBDBMSProtocol.notifyCharacteristicUUIDString])
        XCTAssertEqual(driver.linkProfile.writeCharacteristicUUIDs, [JBDBMSProtocol.writeCharacteristicUUIDString])
        XCTAssertEqual(driver.linkProfile.writeCharacteristicUUIDs.first, JBDBMSProtocol.writeCharacteristicUUIDString)
        XCTAssertTrue(driver.linkProfile.excludedServiceUUIDs.contains(JBDBMSProtocol.excludedNordicNUSServiceUUID))
        XCTAssertTrue(driver.linkProfile.excludedServiceUUIDs.contains(JBDBMSProtocol.excludedNinebotNUSServiceUUID))

        // Handshake and poll schedule: default cellPollEveryNCycles == 3
        let handshake = driver.initialHandshakeCommands()
        XCTAssertEqual(handshake, [req03, req05])
        for cmd in handshake {
            XCTAssertEqual(driver.commandGuard.validateOutbound(cmd, permission: .readOnlyTelemetry), .allowed)
        }

        XCTAssertEqual(driver.pollCommand(nowUptime: 1.0), req03)
        XCTAssertEqual(driver.pollCommands(nowUptime: 2.0), [req03, req04]) // cycle 0
        XCTAssertEqual(driver.pollCommands(nowUptime: 4.0), [req03])        // cycle 1
        XCTAssertEqual(driver.pollCommands(nowUptime: 6.0), [req03])        // cycle 2
        XCTAssertEqual(driver.pollCommands(nowUptime: 8.0), [req03, req04]) // cycle 3

        // Reset restores cycle 0 and custom cellPollEveryNCycles == 2 alternates
        var profile = VehicleProfile(name: "JBD Poll 2", batteryPluginID: JBDBMSDriver.pluginID)
        profile.pluginConfigs[JBDBMSDriver.pluginID] = JBDBMSConfig(cellPollEveryNCycles: 2).encodedData()
        driver.configure(profile: profile)
        driver.resetSession()
        XCTAssertEqual(driver.pollCommands(nowUptime: 10.0), [req03, req04])
        XCTAssertEqual(driver.pollCommands(nowUptime: 12.0), [req03])
        XCTAssertEqual(driver.pollCommands(nowUptime: 14.0), [req03, req04])

        XCTAssertNil(driver.ingestAdvertisement(BLEDiscoveredPeripheral(id: UUID(), name: "JBD-SP20S003", rssi: -55), uptime: 1.0))
    }

    func testStandardHighCurrentCellsAndHWVersionAcross20BMTUSplits() throws {
        let driver = JBDBMSDriver()
        let stdDsg = try XCTUnwrap(JBDBMSProtocol.data(fromHex: rspBasicStandardDischargeHex))
        let hwVer = try XCTUnwrap(JBDBMSProtocol.data(fromHex: rspHWVersionHex))
        let cells20 = try XCTUnwrap(JBDBMSProtocol.data(fromHex: rspCells20Hex))
        let cells4 = try XCTUnwrap(JBDBMSProtocol.data(fromHex: rspCells4Hex))
        let stdChg = try XCTUnwrap(JBDBMSProtocol.data(fromHex: rspBasicStandardChargeFaultsHex))
        let hiDsg = try XCTUnwrap(JBDBMSProtocol.data(fromHex: rspBasicHighCurrentHex))

        // 1. Standard 0.01A discharge frame split across 20B MTU chunks (20B + 14B)
        let stdBytes = [UInt8](stdDsg)
        XCTAssertTrue(driver.ingestNotification(data: Data(stdBytes[0..<20]), characteristicUUID: "FF01", timestamp: Date(), uptime: 1.0).isEmpty)
        let obsStd = driver.ingestNotification(data: Data(stdBytes[20..<stdBytes.count]), characteristicUUID: "FF01", timestamp: Date(), uptime: 1.1)
        XCTAssertEqual(obsStd.count, 1)

        let o1 = obsStd[0]
        XCTAssertEqual(o1.origin.domain, .batteryBMS)
        XCTAssertEqual(o1.origin.pluginID, "battery.jbd_bms")
        XCTAssertNil(o1.powerEvidence)
        XCTAssertEqual(o1.batteryVoltageVolts ?? 0, 75.60, accuracy: 0.01)
        XCTAssertEqual(o1.batteryPercent ?? 0, 80.0, accuracy: 0.01)
        XCTAssertEqual(o1.lineCurrentAmps ?? 0, 18.50, accuracy: 0.01)
        XCTAssertEqual(o1.powerWatts ?? 0, 75.60 * 18.50, accuracy: 0.1)
        XCTAssertEqual(o1.controllerTempC ?? 0, 25.1, accuracy: 0.1)
        XCTAssertEqual(o1.diagnostics["jbd.scale"], "0.01A")
        XCTAssertEqual(o1.diagnostics["jbd.highCurrentScale"], "0")
        XCTAssertEqual(o1.diagnostics["jbd.rawCurrentAmps"], "-18.50")
        XCTAssertEqual(o1.diagnostics["jbd.productionDate"], "2025-06-15")
        XCTAssertEqual(o1.diagnostics["jbd.balancingMask"], "0x00020005")

        let s1 = try XCTUnwrap(o1.bmsSummary)
        XCTAssertEqual(s1.cellCount, 20)
        XCTAssertEqual(s1.remainingCapacityAh ?? 0, 25.60, accuracy: 0.01)
        XCTAssertEqual(s1.designCapacityAh ?? 0, 32.00, accuracy: 0.01)
        XCTAssertEqual(s1.cycleCount, 42)
        XCTAssertEqual(s1.cellTemperaturesC.count, 2)
        XCTAssertEqual(s1.cellTemperaturesC[0], 24.5, accuracy: 0.1)
        XCTAssertEqual(s1.cellTemperaturesC[1], 25.1, accuracy: 0.1)
        XCTAssertEqual(s1.chargeMosfetOn, true)
        XCTAssertEqual(s1.dischargeMosfetOn, true)
        XCTAssertEqual(s1.balancingActive, true)
        XCTAssertEqual(s1.faultCode, 0)
        XCTAssertNil(s1.faultSummary)
        XCTAssertFalse(s1.hasFault)
        XCTAssertEqual(s1.firmwareVersion, "2.4")
        XCTAssertEqual(s1.protocolLabel, "嘉佰达 / 小象 JBD (v2.4)")

        // 2. 0x05 Hardware Version split across 20B chunks (20B + 6B)
        let hwBytes = [UInt8](hwVer)
        XCTAssertTrue(driver.ingestNotification(data: Data(hwBytes[0..<20]), characteristicUUID: "0000ff01-0000-1000-8000-00805f9b34fb", timestamp: Date(), uptime: 1.2).isEmpty)
        let obsHW = driver.ingestNotification(data: Data(hwBytes[20..<hwBytes.count]), characteristicUUID: "0000ff01-0000-1000-8000-00805f9b34fb", timestamp: Date(), uptime: 1.3)
        XCTAssertEqual(obsHW.count, 1)
        XCTAssertEqual(obsHW[0].bmsSummary?.deviceModel, "SP20S003A-L20S-100A")
        XCTAssertEqual(obsHW[0].diagnostics["jbd.hardwareModel"], "SP20S003A-L20S-100A")
        // Merged SessionState retains previous 0x03 pack metrics
        XCTAssertEqual(obsHW[0].batteryVoltageVolts ?? 0, 75.60, accuracy: 0.01)
        XCTAssertEqual(obsHW[0].batteryPercent ?? 0, 80.0, accuracy: 0.01)
        XCTAssertEqual(obsHW[0].lineCurrentAmps ?? 0, 18.50, accuracy: 0.01)

        // 3. 0x04 20-cell voltages split across 3 x 20B MTU chunks (20 + 20 + 7)
        let c20Bytes = [UInt8](cells20)
        XCTAssertTrue(driver.ingestNotification(data: Data(c20Bytes[0..<20]), characteristicUUID: "FF01", timestamp: Date(), uptime: 1.4).isEmpty)
        XCTAssertTrue(driver.ingestNotification(data: Data(c20Bytes[20..<40]), characteristicUUID: "FF01", timestamp: Date(), uptime: 1.5).isEmpty)
        let obsC20 = driver.ingestNotification(data: Data(c20Bytes[40..<c20Bytes.count]), characteristicUUID: "FF01", timestamp: Date(), uptime: 1.6)
        XCTAssertEqual(obsC20.count, 1)
        let s20 = try XCTUnwrap(obsC20[0].bmsSummary)
        XCTAssertEqual(s20.cellVoltagesVolts.count, 20)
        XCTAssertEqual(s20.minCellVolts ?? 0, 3.780, accuracy: 0.001)
        XCTAssertEqual(s20.maxCellVolts ?? 0, 3.804, accuracy: 0.001)
        XCTAssertEqual(s20.deltaCellMillivolts, 24)
        XCTAssertEqual(s20.resolvedDeltaCellMillivolts, 24)
        XCTAssertEqual(s20.deviceModel, "SP20S003A-L20S-100A")
        XCTAssertEqual(obsC20[0].batteryVoltageVolts ?? 0, 75.60, accuracy: 0.01)

        // 4. 0x04 4-cell voltages exact min/max indices
        let obsC4 = driver.ingestNotification(data: cells4, characteristicUUID: "FF01", timestamp: Date(), uptime: 1.7)
        XCTAssertEqual(obsC4.count, 1)
        XCTAssertEqual(driver.lastCellVoltages?.minCellIndex, 3)
        XCTAssertEqual(driver.lastCellVoltages?.maxCellIndex, 4)
        XCTAssertEqual(obsC4[0].bmsSummary?.deltaCellMillivolts, 18)

        // 5. Standard 0.01A charging frame (+12.50A wire -> -12.50A ERideKit) with sub-zero temp and faults
        let obsChg = driver.ingestNotification(data: stdChg, characteristicUUID: "FF01", timestamp: Date(), uptime: 2.0)
        XCTAssertEqual(obsChg.count, 1)
        XCTAssertEqual(obsChg[0].batteryVoltageVolts ?? 0, 79.20, accuracy: 0.01)
        XCTAssertEqual(obsChg[0].lineCurrentAmps ?? 0, -12.50, accuracy: 0.01)
        XCTAssertEqual(obsChg[0].powerWatts ?? 0, -(79.20 * 12.50), accuracy: 0.1)
        XCTAssertEqual(obsChg[0].batteryPercent ?? 0, 94.0, accuracy: 0.01)
        XCTAssertEqual(obsChg[0].controllerTempC ?? 0, 31.0, accuracy: 0.1)
        XCTAssertEqual(obsChg[0].bmsSummary?.cellTemperaturesC.count, 2)
        XCTAssertEqual(obsChg[0].bmsSummary?.cellTemperaturesC[1] ?? 0, -5.0, accuracy: 0.1)
        XCTAssertEqual(obsChg[0].diagnostics["jbd.scale"], "0.01A")
        XCTAssertEqual(obsChg[0].bmsSummary?.hasFault, true)
        XCTAssertEqual(obsChg[0].bmsSummary?.faultCode, 0x1201)
        XCTAssertEqual(obsChg[0].bmsSummary?.faultSummary, "单体过压 / 放电过流 / MOS 软件锁定")
        XCTAssertEqual(obsChg[0].bmsSummary?.chargeMosfetOn, true)
        XCTAssertEqual(obsChg[0].bmsSummary?.dischargeMosfetOn, false)

        // 6. High-current /10 scale flag (msg[27 + 2 * tempCount] & 0x80)
        let obsHi = driver.ingestNotification(data: hiDsg, characteristicUUID: "FF01", timestamp: Date(), uptime: 3.0)
        XCTAssertEqual(obsHi.count, 1)
        XCTAssertEqual(obsHi[0].batteryVoltageVolts ?? 0, 72.00, accuracy: 0.01)
        XCTAssertEqual(obsHi[0].lineCurrentAmps ?? 0, 65.0, accuracy: 0.1)
        XCTAssertEqual(obsHi[0].powerWatts ?? 0, 72.00 * 65.0, accuracy: 1.0)
        XCTAssertEqual(obsHi[0].batteryPercent ?? 0, 75.0, accuracy: 0.01)
        XCTAssertEqual(obsHi[0].controllerTempC ?? 0, 28.0, accuracy: 0.1)
        XCTAssertEqual(obsHi[0].diagnostics["jbd.scale"], "0.1A")
        XCTAssertEqual(obsHi[0].diagnostics["jbd.highCurrentScale"], "1")
        let sHi = try XCTUnwrap(obsHi[0].bmsSummary)
        XCTAssertEqual(sHi.remainingCapacityAh ?? 0, 45.0, accuracy: 0.1)
        XCTAssertEqual(sHi.designCapacityAh ?? 0, 60.0, accuracy: 0.1)
        XCTAssertEqual(sHi.cycleCount, 10)
        XCTAssertEqual(sHi.chargeMosfetOn, false)
        XCTAssertEqual(sHi.dischargeMosfetOn, true)
        XCTAssertEqual(sHi.faultCode, 0x0400)
        XCTAssertEqual(sHi.faultSummary, "短路保护")
        XCTAssertEqual(sHi.protocolLabel, "嘉佰达 JBD (大电流 v3.1)")

        // 7. Unrelated characteristic UUID ignored
        XCTAssertTrue(driver.ingestNotification(data: stdDsg, characteristicUUID: "FF02", timestamp: Date(), uptime: 3.5).isEmpty)

        // 8. invertCurrentPolarity flips sign cleanly
        var profile = VehicleProfile(name: "JBD Inverted", batteryPluginID: JBDBMSDriver.pluginID)
        profile.pluginConfigs[JBDBMSDriver.pluginID] = JBDBMSConfig(invertCurrentPolarity: true).encodedData()
        driver.configure(profile: profile)
        let obsInv = driver.ingestNotification(data: stdDsg, characteristicUUID: "FF01", timestamp: Date(), uptime: 4.0)
        XCTAssertEqual(obsInv.count, 1)
        XCTAssertEqual(obsInv[0].lineCurrentAmps ?? 0, -18.50, accuracy: 0.01)
        XCTAssertEqual(obsInv[0].powerWatts ?? 0, -(75.60 * 18.50), accuracy: 0.1)
    }

    func testProtectionFlagMatrixAndSentinelSanitization() throws {
        // Verify all 13 documented protection bits individually
        XCTAssertEqual(JBDBMSProtocol.decodeProtectionFaults(0).tags, [])
        XCTAssertNil(JBDBMSProtocol.decodeProtectionFaults(0).summary)

        for entry in JBDBMSProtocol.protectionFlagDescriptions {
            let decoded = JBDBMSProtocol.decodeProtectionFaults(UInt16(1) << entry.bit)
            XCTAssertEqual(decoded.tags, [entry.code])
            XCTAssertEqual(decoded.summary, entry.label)
        }

        // Unknown upper bit fallback
        let unknownFault = JBDBMSProtocol.decodeProtectionFaults(0x8000)
        XCTAssertEqual(unknownFault.tags, ["0x8000"])
        XCTAssertEqual(unknownFault.summary, "保护状态 0x8000")

        // Sentinel 0x03 frame must sanitize all sentinels/out-of-range values to nil/empty
        let sentinelData = try XCTUnwrap(JBDBMSProtocol.data(fromHex: rspBasicSentinelHex))
        guard case .basicInfo(let sent) = JBDBMSProtocol.parseFrame(sentinelData) else {
            return XCTFail("Expected basicInfo for sentinel frame")
        }
        XCTAssertNil(sent.packVoltageVolts)
        XCTAssertNil(sent.rawCurrentAmps)
        XCTAssertNil(sent.dischargeCurrentAmps)
        XCTAssertNil(sent.dischargePowerWatts)
        XCTAssertNil(sent.remainingCapacityAh)
        XCTAssertNil(sent.designCapacityAh)
        XCTAssertNil(sent.cycleCount)
        XCTAssertNil(sent.productionDate)
        XCTAssertNil(sent.socPercent)
        XCTAssertNil(sent.cellCount)
        XCTAssertTrue(sent.temperaturesC.isEmpty)
        XCTAssertEqual(sent.protectionCode, 0x8000)
        XCTAssertEqual(sent.faultSummary, "保护状态 0x8000")

        // All-sentinel 0x04 cell voltages frame returns nil cleanly
        let allSentinelCellsPayload: [UInt8] = [0x00, 0x00, 0xFF, 0xFF]
        let crc = JBDBMSProtocol.computeChecksum([0x00, 0x04] + allSentinelCellsPayload)
        let badCellsBytes: [UInt8] = [0xDD, 0x04, 0x00, 0x04] + allSentinelCellsPayload + [UInt8(crc >> 8), UInt8(crc & 0xFF), 0x77]
        let badCellsFrame = Data(badCellsBytes)
        XCTAssertTrue(JBDBMSProtocol.verifyResponseFrame(badCellsFrame))
        XCTAssertNil(JBDBMSProtocol.parseFrame(badCellsFrame))
    }

    func testErrorReplyStatus80EchoSkipAndCorruptedByteResync() throws {
        let req03 = try XCTUnwrap(JBDBMSProtocol.data(fromHex: reqBasicInfoHex))
        let err80 = try XCTUnwrap(JBDBMSProtocol.data(fromHex: rspErrorStatus80Hex))
        let stdDsg = try XCTUnwrap(JBDBMSProtocol.data(fromHex: rspBasicStandardDischargeHex))
        let cells4 = try XCTUnwrap(JBDBMSProtocol.data(fromHex: rspCells4Hex))

        var badCRC = [UInt8](stdDsg)
        badCRC[badCRC.count - 2] ^= 0xFF

        var badTrailer = [UInt8](cells4)
        badTrailer[badTrailer.count - 1] = 0x76

        var stream: [UInt8] = [0x00, 0xFF, 0xAA, 0xDD, 0x03, 0x00, 0x05] // noise + impossible short 0x03 header
        stream.append(contentsOf: [UInt8](req03))       // echoed read request -> skipped cleanly
        stream.append(contentsOf: badCRC)               // corrupted CRC -> checksumError + resync
        stream.append(contentsOf: badTrailer)           // corrupted trailer -> checksumError + resync
        stream.append(contentsOf: [UInt8](err80))       // valid status 0x80 error reply
        stream.append(contentsOf: [UInt8](stdDsg))      // valid 0x03 basic info
        stream.append(contentsOf: [UInt8](cells4))      // valid 0x04 cells

        var acc = JBDBMSFrameAccumulator()
        var extracted: [Data] = []
        var offset = 0
        while offset < stream.count {
            let end = min(offset + 20, stream.count)
            extracted.append(contentsOf: acc.feed(Data(stream[offset..<end])))
            offset = end
        }

        XCTAssertEqual(extracted, [err80, stdDsg, cells4])
        XCTAssertEqual(acc.validFrames, 3)
        XCTAssertEqual(acc.errorStatusFrames, 1)
        XCTAssertEqual(acc.checksumErrors, 2)

        // Parse status 0x80 directly and via driver
        guard case .commandError(let err) = JBDBMSProtocol.parseFrame(err80) else {
            return XCTFail("Expected commandError")
        }
        XCTAssertEqual(err.command, .hardwareVersion)
        XCTAssertEqual(err.statusByte, 0x80)

        let driver = JBDBMSDriver()
        let obsErr = driver.ingestNotification(data: err80, characteristicUUID: "FF01", timestamp: Date(), uptime: 1.0)
        XCTAssertTrue(obsErr.isEmpty)
        XCTAssertEqual(driver.lastErrorReply?.command, .hardwareVersion)
        XCTAssertEqual(driver.errorStatusFrames, 1)
        XCTAssertEqual(driver.frameStats.validFrames, 1)
        XCTAssertEqual(driver.frameStats.checksumErrors, 0)
    }

    func testNonZeroStartIndexDataSlicesSafeAcrossAllAPIs() throws {
        let req03 = try XCTUnwrap(JBDBMSProtocol.data(fromHex: reqBasicInfoHex))
        let slicedReq = (Data([0xAA, 0xBB]) + req03).dropFirst(2)
        XCTAssertNotEqual(slicedReq.startIndex, 0)
        XCTAssertTrue(JBDBMSProtocol.verifyReadRequest(slicedReq))

        let policy = JBDBMSCommandGuardPolicy()
        XCTAssertEqual(policy.validateOutbound(slicedReq, permission: .readOnlyTelemetry), .allowed)

        let stdDsg = try XCTUnwrap(JBDBMSProtocol.data(fromHex: rspBasicStandardDischargeHex))
        let slicedBasic = (Data([0xDE, 0xAD]) + stdDsg).dropFirst(2)
        XCTAssertNotEqual(slicedBasic.startIndex, 0)
        XCTAssertTrue(JBDBMSProtocol.verifyResponseFrame(slicedBasic))
        XCTAssertNotNil(JBDBMSProtocol.parseFrame(slicedBasic))

        let cells4 = try XCTUnwrap(JBDBMSProtocol.data(fromHex: rspCells4Hex))
        let slicedCells = (Data([0xBE, 0xEF, 0x42]) + cells4).dropFirst(3)
        XCTAssertNotEqual(slicedCells.startIndex, 0)
        XCTAssertNotNil(JBDBMSProtocol.parseFrame(slicedCells))

        let hwVer = try XCTUnwrap(JBDBMSProtocol.data(fromHex: rspHWVersionHex))
        let slicedHW = (Data([0x11, 0x22, 0x33, 0x44]) + hwVer).dropFirst(4)
        XCTAssertNotEqual(slicedHW.startIndex, 0)
        XCTAssertNotNil(JBDBMSProtocol.parseFrame(slicedHW))

        var acc = JBDBMSFrameAccumulator()
        XCTAssertEqual(acc.feed(slicedBasic), [stdDsg])
        XCTAssertEqual(acc.feed(slicedCells), [cells4])
        XCTAssertEqual(acc.feed(slicedHW), [hwVer])

        let driver = JBDBMSDriver()
        let obs = driver.ingestNotification(data: slicedBasic, characteristicUUID: "FF01", timestamp: Date(), uptime: 1.0)
        XCTAssertEqual(obs.count, 1)
        XCTAssertEqual(obs[0].batteryPercent ?? 0, 80.0, accuracy: 0.01)

        let cfgData = try XCTUnwrap(JBDBMSConfig(
            autoConnect: false,
            pollIntervalMs: 1500,
            cellPollEveryNCycles: 5,
            invertCurrentPolarity: true,
            whitelistedNameKeywords: ["MYJBD"],
            boundPeripheralName: "Pack72V"
        ).encodedData())
        let slicedCfg = (Data([0x99, 0x88]) + cfgData).dropFirst(2)
        XCTAssertNotEqual(slicedCfg.startIndex, 0)
        let decodedCfg = try XCTUnwrap(JBDBMSConfig.decode(from: slicedCfg))
        XCTAssertFalse(decodedCfg.autoConnect)
        XCTAssertEqual(decodedCfg.pollIntervalMs, 1500)
        XCTAssertEqual(decodedCfg.cellPollEveryNCycles, 5)
        XCTAssertTrue(decodedCfg.invertCurrentPolarity)
        XCTAssertEqual(decodedCfg.whitelistedNameKeywords, ["MYJBD"])
        XCTAssertEqual(decodedCfg.boundPeripheralName, "Pack72V")
    }

    func testCommandGuardPolicyFailClosedMatrix() throws {
        let policy = JBDBMSCommandGuardPolicy()
        let allowed = JBDBMSReadOnlyCommand.allCases.map { JBDBMSProtocol.buildReadRequest(command: $0) }

        for req in allowed {
            XCTAssertEqual(policy.validateOutbound(req, permission: .readOnlyTelemetry), .allowed)
            XCTAssertFalse(policy.validateOutbound(req, permission: .whitelistedDisplayControl).isAllowed)
            XCTAssertFalse(policy.validateOutbound(req, permission: .explicitUserPairing).isAllowed)
        }

        let forbiddenHexes = [
            "DD5AE1020002FF1B77", // 0x5A write mode + 0xE1 MOS control
            "DD5A00025678FF3077", // 0x5A write mode enter factory config
            "DD5A0300FFFD77",     // 7B frame with 0x5A write mode
            "DDA5E100FF1F77",     // 0xA5 mode with 0xE1 MOS opcode
            "DDA50000000077",     // 0x00 unlisted opcode
            "DDA50600FFFA77",     // 0x06 unlisted opcode
            "DDA5FA00FF0677",     // 0xFA unlisted opcode
            "DDA5030100FFFC77",   // 8B frame with non-zero length byte
            "DDA50301FFFC77",     // 7B frame with non-zero length byte
            "DDA50300FFFE77",     // bad checksum
            "DDA50300FFFD76",     // bad trailer (not 0x77)
            "DEA50300FFFD77",     // bad start byte (not 0xDD)
            "DDA50300",           // truncated
            "DDA50300FFFD7700"    // trailing extra byte
        ]
        var forbidden = try forbiddenHexes.map { try XCTUnwrap(JBDBMSProtocol.data(fromHex: $0)) }
        forbidden.append(Data())

        for perm in [BLELinkPermission.readOnlyTelemetry, .whitelistedDisplayControl, .explicitUserPairing] {
            for frame in forbidden {
                XCTAssertFalse(
                    policy.validateOutbound(frame, permission: perm).isAllowed,
                    "Expected command guard to reject \(JBDBMSProtocol.hexString(of: frame)) under \(perm)"
                )
            }
        }
    }

    func testMatchConfidenceCollisionRejectionAndBinding() {
        let driver = JBDBMSDriver(config: JBDBMSConfig(whitelistedNameKeywords: ["CUSTOMJBD"]))
        let boundID = UUID()

        // Ensure excludedNameKeywords avoids bare "LB"/"FD" to preserve MAC hex safety
        XCTAssertFalse(driver.linkProfile.excludedNameKeywords.contains("LB"))
        XCTAssertFalse(driver.linkProfile.excludedNameKeywords.contains("FD"))

        // Unbound generic FF00 peripherals -> 0 (anti-blind-connect)
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: UUID(), name: "", rssi: -50, advertisedServiceUUIDs: ["FF00"]), boundPeripheralID: nil), 0)
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: UUID(), name: "BLE-UART", rssi: -50, advertisedServiceUUIDs: ["FF00"]), boundPeripheralID: nil), 0)
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: UUID(), name: "SmartBMS", rssi: -50, advertisedServiceUUIDs: [JBDBMSProtocol.serviceUUIDString]), boundPeripheralID: nil), 0)
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: UUID(), name: "SP20S003", rssi: -50, advertisedServiceUUIDs: ["FF00"]), boundPeripheralID: nil), 0)
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: UUID(), name: "ALLTIME-SENSOR", rssi: -50, advertisedServiceUUIDs: ["FF00"]), boundPeripheralID: nil), 0)

        // Restricted NUS 6E400001* -> 0 even when bound and named JBD-*
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: boundID, name: "JBD-SP20S003", rssi: -45, advertisedServiceUUIDs: ["6E400001-B5A3-F393-E0A9-E50E24DCCA9E"]), boundPeripheralID: boundID), 0)
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: boundID, name: "JBD-SP20S003", rssi: -45, advertisedServiceUUIDs: ["6E400001-0000-0000-006E-696E65626F74"]), boundPeripheralID: boundID), 0)

        // FFE0 / FFF0 without FF00 -> 0 even when bound
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: boundID, name: "JBD-SP20S003", rssi: -45, advertisedServiceUUIDs: ["FFE0"]), boundPeripheralID: boundID), 0)
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: boundID, name: "JBD-SP20S003", rssi: -45, advertisedServiceUUIDs: ["FFF0"]), boundPeripheralID: boundID), 0)

        // Cross-vendor excluded keywords -> 0 even when bound on FF00
        let excludedNames = [
            "JK-B2A20S20P", "JK_BMS", "JIKONG",
            "ANT-BLE24P", "ANT_20S", "ANTBMS", "ANT",
            "DL-40D63C3223A2", "DL_16S", "DLBMS", "DALY-BMS", "DALYBMS",
            "TP_BMS01", "TP-16S", "TIANPOWER",
            "YY-BMS", "YANYANG",
            "LB", "LB-72182", "LB72182", "LB_01", "LINGBO", "LBMC-072", "X260", "凌博控制器",
            "FARD-72680", "FARDRIVER", "FD-84530", "FD_01", "FD", "YQ-FOC", "YUANQU", "YUNQU", "ControlDM",
            "APT-96600", "APT_FOC",
            "NINEBOT-GT2", "NB-123", "SEGWAY-P100", "MISCOOTER", "M365-PRO",
            "OPENCAN-01", "SLCAN-BRIDGE", "GVRET"
        ]
        for excluded in excludedNames {
            let p = BLEDiscoveredPeripheral(id: boundID, name: excluded, rssi: -45, advertisedServiceUUIDs: ["FF00"])
            XCTAssertEqual(driver.matchConfidence(for: p, boundPeripheralID: boundID), 0, "Expected 0 for \(excluded)")
        }

        // Explicit JBD/Xiaoxiang/Jiabaida/LLT/Overkill/Titan/SBL whitelist + MAC hex FD safety
        let validNames = [
            "JBD-SP20S003", "JBD_16S", "JBD-40D6FD3223A2", "JBDBMS",
            "XiaoXiang-BMS", "Jiabaida-20S", "嘉佰达保护板", "小象智能BMS",
            "LLT-POWER", "LLTBMS", "LLT20S",
            "OverkillSolar-100A",
            "TITAN-BMS", "TITAN-100AH",
            "SBL-12V100",
            "MyCustomJBD"
        ]
        for validName in validNames {
            let withFF00 = BLEDiscoveredPeripheral(id: UUID(), name: validName, rssi: -50, advertisedServiceUUIDs: ["FF00"])
            XCTAssertEqual(driver.matchConfidence(for: withFF00, boundPeripheralID: nil), 90, "Expected 90 on FF00 for \(validName)")
            let withoutSvc = BLEDiscoveredPeripheral(id: UUID(), name: validName, rssi: -50, advertisedServiceUUIDs: [])
            XCTAssertEqual(driver.matchConfidence(for: withoutSvc, boundPeripheralID: nil), 80, "Expected 80 without services for \(validName)")
        }

        // localName fallback also matches
        let localNameOnly = BLEDiscoveredPeripheral(id: UUID(), name: "", rssi: -52, advertisedServiceUUIDs: ["FF00"], localName: "JBD-SP17S")
        XCTAssertEqual(driver.matchConfidence(for: localNameOnly, boundPeripheralID: nil), 90)

        // Bound custom peripheral -> 100
        let customBound = BLEDiscoveredPeripheral(id: boundID, name: "My72VPack", rssi: -45, advertisedServiceUUIDs: ["FF00"])
        XCTAssertEqual(driver.matchConfidence(for: customBound, boundPeripheralID: boundID), 100)
    }

    func testConfigLossyDecodingClampingAndProfileRoundtrip() throws {
        let messyJSON = #"{"autoConnect":false,"pollIntervalMs":999999,"cellPollEveryNCycles":99,"invertCurrentPolarity":true,"whitelistedNameKeywords":["  jbd_custom ","","JBD_CUSTOM"],"boundPeripheralName":"  MyJBD  "}"#
        let decoded = try JSONDecoder().decode(JBDBMSConfig.self, from: Data(messyJSON.utf8))
        XCTAssertFalse(decoded.autoConnect)
        XCTAssertEqual(decoded.pollIntervalMs, 10_000)
        XCTAssertEqual(decoded.cellPollEveryNCycles, 10)
        XCTAssertTrue(decoded.invertCurrentPolarity)
        XCTAssertEqual(decoded.whitelistedNameKeywords, ["JBD_CUSTOM"])
        XCTAssertEqual(decoded.boundPeripheralName, "MyJBD")

        let lowClamped = try JSONDecoder().decode(JBDBMSConfig.self, from: Data(#"{"pollIntervalMs":50,"cellPollEveryNCycles":0}"#.utf8))
        XCTAssertTrue(lowClamped.autoConnect)
        XCTAssertEqual(lowClamped.pollIntervalMs, 250)
        XCTAssertEqual(lowClamped.cellPollEveryNCycles, 1)

        var profile = VehicleProfile(name: "JBD Test", batteryPluginID: JBDBMSDriver.pluginID)
        profile.pluginConfigs[JBDBMSDriver.pluginID] = decoded.encodedData()
        let driver = JBDBMSDriver()
        driver.configure(profile: profile)
        XCTAssertEqual(driver.defaultPollIntervalMs, 10_000)
        XCTAssertEqual(driver.currentConfig.cellPollEveryNCycles, 10)
        XCTAssertTrue(driver.currentConfig.invertCurrentPolarity)
        XCTAssertFalse(driver.currentConfig.autoConnect)

        // Corrupt / empty config falls back safely
        XCTAssertNil(JBDBMSConfig.decode(from: Data()))
        profile.pluginConfigs[JBDBMSDriver.pluginID] = Data([0xFF, 0x00])
        driver.configure(profile: profile)
        XCTAssertEqual(driver.defaultPollIntervalMs, 2000)
        XCTAssertEqual(driver.currentConfig.cellPollEveryNCycles, 3)
        XCTAssertTrue(driver.currentConfig.autoConnect)
    }

    func testJBDBMSParser10000IterationFuzzNeverCrashes() throws {
        var prng = SeededPRNG(seed: 0x4A42_4442_4D53_0001)
        var acc = JBDBMSFrameAccumulator()
        let driver = JBDBMSDriver()
        let guardPolicy = JBDBMSCommandGuardPolicy()
        let real03 = try XCTUnwrap(JBDBMSProtocol.data(fromHex: rspBasicStandardDischargeHex))
        let real03Hi = try XCTUnwrap(JBDBMSProtocol.data(fromHex: rspBasicHighCurrentHex))
        let real04 = try XCTUnwrap(JBDBMSProtocol.data(fromHex: rspCells20Hex))
        let real05 = try XCTUnwrap(JBDBMSProtocol.data(fromHex: rspHWVersionHex))

        for i in 0..<10_000 {
            let mode = i % 5
            let rawData: Data
            if mode == 0 {
                // Random byte noise with non-zero Data slice offset
                let bytes = prng.nextBytes(count: prng.nextInt(180) + 2)
                rawData = Data(bytes).dropFirst(prng.nextInt(3))
            } else if mode == 1 {
                // Random 0xDD header with arbitrary command, status, length & payload
                let cmds: [UInt8] = [0x03, 0x04, 0x05, 0xA5, 0x5A, 0xE1, UInt8(prng.nextInt(256))]
                let statuses: [UInt8] = [0x00, 0x80, UInt8(prng.nextInt(256))]
                var bytes: [UInt8] = [
                    0xDD,
                    cmds[prng.nextInt(cmds.count)],
                    statuses[prng.nextInt(statuses.count)],
                    UInt8(prng.nextInt(256))
                ]
                bytes.append(contentsOf: prng.nextBytes(count: prng.nextInt(120)))
                rawData = Data(bytes)
            } else if mode == 2 {
                // Truncated valid frames with trailing garbage
                let pool = [real03, real03Hi, real04, real05]
                let base = pool[prng.nextInt(pool.count)]
                let baseBytes = [UInt8](base)
                let prefixLen = prng.nextInt(baseBytes.count + 1)
                var bytes = Array(baseBytes[0..<prefixLen])
                bytes.append(contentsOf: prng.nextBytes(count: prng.nextInt(24)))
                rawData = Data(bytes)
            } else if mode == 3 {
                // Mutated concatenated valid frames sliced at non-zero startIndex
                var combined = [UInt8](real03) + [UInt8](real04) + [UInt8](real05)
                if !combined.isEmpty {
                    combined[prng.nextInt(combined.count)] ^= UInt8(1 + prng.nextInt(255))
                }
                let sliceStart = prng.nextInt(min(4, combined.count + 1))
                rawData = Data(combined).dropFirst(sliceStart)
            } else {
                // Valid-CRC JBD response frame with fuzzed payload (0x03, 0x04, 0x05, or 0x80 error)
                let sub = i % 4
                let cmd: UInt8
                let status: UInt8
                let payloadLen: Int
                if sub == 0 {
                    cmd = 0x03; status = 0x00; payloadLen = 23 + prng.nextInt(25)
                } else if sub == 1 {
                    cmd = 0x04; status = 0x00; payloadLen = (1 + prng.nextInt(32)) * 2
                } else if sub == 2 {
                    cmd = 0x05; status = 0x00; payloadLen = prng.nextInt(40)
                } else {
                    cmd = [0x03, 0x04, 0x05][prng.nextInt(3)]; status = 0x80; payloadLen = prng.nextInt(4)
                }
                let payload = prng.nextBytes(count: payloadLen)
                let crcInput: [UInt8] = [status, UInt8(payloadLen)] + payload
                let crc = JBDBMSProtocol.computeChecksum(crcInput)
                let frame: [UInt8] = [0xDD, cmd] + crcInput + [UInt8(crc >> 8), UInt8(crc & 0xFF), 0x77]
                rawData = Data([UInt8(0x55)] + frame).dropFirst(1)
            }

            _ = JBDBMSProtocol.verifyReadRequest(rawData)
            _ = JBDBMSProtocol.verifyResponseFrame(rawData)
            _ = JBDBMSProtocol.parseFrame(rawData, invertCurrentPolarity: (i % 2 == 0))
            _ = guardPolicy.validateOutbound(rawData, permission: .readOnlyTelemetry)
            _ = driver.ingestNotification(data: rawData, characteristicUUID: "FF01", timestamp: Date(), uptime: Double(i) * 0.01)

            let frames = acc.feed(rawData)
            for frame in frames {
                _ = JBDBMSProtocol.parseFrame(frame)
            }
            if i % 500 == 0 {
                acc.reset()
                driver.resetSession()
            }
        }
    }
}
