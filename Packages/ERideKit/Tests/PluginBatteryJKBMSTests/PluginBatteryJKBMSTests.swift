// SPDX-License-Identifier: GPL-3.0-or-later

import ERideDomain
import Foundation
import PluginBatteryJKBMS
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

final class PluginBatteryJKBMSTests: XCTestCase {
    // Verified clean-room JK02 20-byte request vectors (`AA 55 90 EB ... sum8`)
    private let req96Hex = "AA5590EB96000000000000000000000000000010"
    private let req97Hex = "AA5590EB97000000000000000000000000000011"

    // Verified clean-room JK02 300-byte response vectors (`55 AA EB 90 ... sum8`)
    // 0x02 24S Discharging: 16 cells (3.850..3.865V), 61.720V, -15.000A raw (discharge +15.000A), T1=26.5C, T2=25.8C, MOS=34.2C, SOC=78%
    private let v02_24sDischargeHex = "55AAEB9002010A0F0B0F0C0F0D0F0E0F0F0F100F110F120F130F140F150F160F170F180F190F00000000000000000000000000000000FFFF0000110F0F000F0032003200320032003200320032003200320032003200320032003200320032000000000000000000000000000000000000000000000018F1000068200E0068C5FFFF09010201560100000000004E685B0000307500002A000000E03913006200000000000000010100000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000007F"

    // 0x02 24S Charging + Fault + Disconnected T2: 61.720V, +12.500A raw (charge -12.500A), T1=26.5C, T2=0x8000 (nil), MOS=34.2C, errors=0x1008
    private let v02_24sChargeFaultHex = "55AAEB9002020A0F0B0F0C0F0D0F0E0F0F0F100F110F120F130F140F150F160F170F180F190F00000000000000000000000000000000FFFF0000110F0F000F0032003200320032003200320032003200320032003200320032003200320032000000000000000000000000000000000000000000000018F10000ACC50B00D430000009010080560108100000004E685B0000307500002A000000E0391300620000000000000001010000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000D4"

    // 0x02 32S 28-cell Charging: 101.178V, +20.000A raw (charge -20.000A), T1=24.0C, T2=-5.5C, MOS@144=38.5C, bal=+1.250A, balAct=1, SOC=64%
    private let v02_32sChargeHex = "55AAEB900203100E110E120E130E140E150E160E170E180E190E1A0E1B0E1C0E1D0E1E0E1F0E200E210E220E230E240E250E260E270E280E290E2A0E2B0E0000000000000000FFFFFF0F1E0E1B001B002D002D002D002D002D002D002D002D002D002D002D002D002D002D002D002D002D002D002D002D002D002D002D002D002D002D002D002D0000000000000000008101000000003A8B010088E01E00204E0000F000C9FF00000000E2040140007D000050C3000012000000A0BB0D006300000000A302000101000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000CA"

    // 0x01 Settings: 16 cells, UVP=2.800V, OVP=4.200V, maxChg=20A, maxDsg=80A, all switches ON
    private let v01_settingsHex = "55AAEB900101800C0000F00A0000B80B000068100000361000000A00000054100000B80B000068100000000000008C0A0000204E00000000000000000000803801000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000001000000001000000010000000100000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000FC"

    // 0x03 Device Info: Vendor="JK-B2A24S20P", HW="11.XW", SW="11.26", uptime=172800s, powerOn=15, devName="JK-B2A24S20P", mfg="240515", SN="JK240515001"
    private let v03_deviceInfoHex = "55AAEB9003014A4B2D4232413234533230500000000031312E585700000031312E323600000000A302000F0000004A4B2D423241323453323050000000003132333400000000000000000000000032343035313500004A4B3234303531353030313132333400000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000049"

    func testRequestFramesAndLinkProfileContracts() throws {
        let req96 = try XCTUnwrap(JKBMSProtocol.data(fromHex: req96Hex))
        let req97 = try XCTUnwrap(JKBMSProtocol.data(fromHex: req97Hex))
        XCTAssertEqual(JKBMSProtocol.queryCellInfo, req96)
        XCTAssertEqual(JKBMSProtocol.queryDeviceInfo, req97)
        XCTAssertTrue(JKBMSProtocol.verifyRequestChecksum(req96))
        XCTAssertTrue(JKBMSProtocol.verifyRequestChecksum(req97))

        let driver = JKBMSDriver()
        XCTAssertEqual(driver.pluginID, "battery.jk_bms")
        XCTAssertEqual(driver.linkProfile.slotID, .batteryBMS)
        XCTAssertEqual(driver.linkProfile.serviceUUIDs, [JKBMSProtocol.serviceUUIDString])
        XCTAssertEqual(driver.linkProfile.allCandidateServiceUUIDs, [JKBMSProtocol.serviceUUIDString])
        XCTAssertEqual(driver.linkProfile.notifyCharacteristicUUIDs, [JKBMSProtocol.notifyCharacteristicUUIDString])
        XCTAssertEqual(driver.linkProfile.writeCharacteristicUUIDs, [
            JKBMSProtocol.writeCharacteristicUUIDString,
            JKBMSProtocol.fallbackWriteCharacteristicUUIDString
        ])
        XCTAssertEqual(driver.linkProfile.additionalChannels, [
            BLEGATTChannel(
                serviceUUID: JKBMSProtocol.serviceUUIDString,
                writeCharacteristicUUID: JKBMSProtocol.fallbackWriteCharacteristicUUIDString,
                notifyCharacteristicUUID: JKBMSProtocol.notifyCharacteristicUUIDString
            )
        ])
        XCTAssertTrue(driver.linkProfile.excludedServiceUUIDs.contains(JKBMSProtocol.excludedNordicNUSServiceUUID))
        XCTAssertTrue(driver.linkProfile.excludedServiceUUIDs.contains(JKBMSProtocol.excludedNinebotNUSServiceUUID))
        XCTAssertEqual(driver.initialHandshakeCommands(), [req97, req96])
        XCTAssertEqual(driver.pollCommand(nowUptime: 1.0), req96)
        XCTAssertNil(driver.ingestAdvertisement(BLEDiscoveredPeripheral(id: UUID(), name: "JK-B2A24S", rssi: -50), uptime: 1.0))
    }

    func testDecodeHexVectors24S32SSettingsDeviceInfoAndBadChecksum() throws {
        let driver = JKBMSDriver()

        // 1. 0x02 24S Discharging
        let dsgData = try XCTUnwrap(JKBMSProtocol.data(fromHex: v02_24sDischargeHex))
        let obsDsg = driver.ingestNotification(data: dsgData, characteristicUUID: "FFE1", timestamp: Date(), uptime: 10.0)
        XCTAssertEqual(obsDsg.count, 1)
        XCTAssertEqual(obsDsg[0].origin.domain, .batteryBMS)
        XCTAssertEqual(obsDsg[0].origin.pluginID, "battery.jk_bms")
        XCTAssertEqual(obsDsg[0].batteryVoltageVolts ?? 0, 61.720, accuracy: 0.001)
        XCTAssertEqual(obsDsg[0].batteryPercent ?? 0, 78.0, accuracy: 0.01)
        // ERideKit convention: +discharge / -charge
        XCTAssertEqual(obsDsg[0].lineCurrentAmps ?? 0, 15.0, accuracy: 0.001)
        XCTAssertEqual(obsDsg[0].powerWatts ?? 0, 925.8, accuracy: 0.01)
        XCTAssertEqual(obsDsg[0].controllerTempC ?? 0, 34.2, accuracy: 0.05)
        XCTAssertEqual(obsDsg[0].diagnostics["jk.rawCurrentAmps"], "-15.000")
        XCTAssertEqual(obsDsg[0].diagnostics["jk.variant"], "jk02_24s")
        XCTAssertEqual(obsDsg[0].diagnostics["jk.temp1C"], "26.5")
        XCTAssertEqual(obsDsg[0].diagnostics["jk.temp2C"], "25.8")

        let cell24 = try XCTUnwrap(driver.lastCellInfo)
        XCTAssertEqual(cell24.variant, .jk02_24s)
        XCTAssertEqual(cell24.activeCellCount, 16)
        XCTAssertEqual(cell24.minCellVoltageVolts ?? 0, 3.850, accuracy: 0.001)
        XCTAssertEqual(cell24.maxCellVoltageVolts ?? 0, 3.865, accuracy: 0.001)
        XCTAssertEqual(cell24.minCellIndex, 1)
        XCTAssertEqual(cell24.maxCellIndex, 16)
        XCTAssertEqual(cell24.remainingCapacityAh ?? 0, 23.4, accuracy: 0.001)
        XCTAssertEqual(cell24.nominalCapacityAh ?? 0, 30.0, accuracy: 0.001)
        XCTAssertEqual(cell24.cycleCount, 42)
        XCTAssertEqual(cell24.sohPercent ?? 0, 98.0, accuracy: 0.01)
        XCTAssertEqual(cell24.chargingMOSFETEnabled, true)
        XCTAssertEqual(cell24.dischargingMOSFETEnabled, true)

        // 2. 0x02 24S Charging + Fault + Disconnected T2 (0x8000 -> nil)
        let chgData = try XCTUnwrap(JKBMSProtocol.data(fromHex: v02_24sChargeFaultHex))
        let obsChg = driver.ingestNotification(data: chgData, characteristicUUID: "0000ffe1-0000-1000-8000-00805f9b34fb", timestamp: Date(), uptime: 11.0)
        XCTAssertEqual(obsChg.count, 1)
        XCTAssertEqual(obsChg[0].lineCurrentAmps ?? 0, -12.5, accuracy: 0.001)
        XCTAssertEqual(obsChg[0].powerWatts ?? 0, -771.5, accuracy: 0.01)
        XCTAssertEqual(obsChg[0].diagnostics["jk.rawCurrentAmps"], "12.500")
        XCTAssertNil(obsChg[0].diagnostics["jk.temp2C"])
        XCTAssertEqual(obsChg[0].diagnostics["jk.errors"], "0x00001008")
        XCTAssertEqual(driver.lastCellInfo?.errorsBitmask, 0x1008)
        XCTAssertEqual(driver.lastCellInfo?.activeErrors, ["Cell Undervoltage", "Cell Overvoltage"])
        XCTAssertNil(driver.lastCellInfo?.temp2C)

        // 3. 0x03 Device Info (passcodes never exposed)
        let f03Data = try XCTUnwrap(JKBMSProtocol.data(fromHex: v03_deviceInfoHex))
        let obs03 = driver.ingestNotification(data: f03Data, characteristicUUID: "FFE1", timestamp: Date(), uptime: 12.0)
        XCTAssertEqual(obs03.count, 1)
        XCTAssertEqual(obs03[0].diagnostics["jk.frameType"], "0x03")
        XCTAssertEqual(obs03[0].diagnostics["jk.vendorID"], "JK-B2A24S20P")
        XCTAssertEqual(obs03[0].diagnostics["jk.hwVersion"], "11.XW")
        XCTAssertEqual(obs03[0].diagnostics["jk.swVersion"], "11.26")
        XCTAssertEqual(obs03[0].diagnostics["jk.serialNumber"], "JK240515001")
        XCTAssertFalse(obs03[0].diagnostics.values.contains("1234"))
        XCTAssertEqual(driver.lastDeviceInfo?.uptimeSeconds, 172_800)
        XCTAssertEqual(driver.lastDeviceInfo?.powerOnCount, 15)
        XCTAssertEqual(driver.lastDeviceInfo?.inferredVariant, .jk02_32s)

        // 4. 0x02 32S 28-cell Charging (MOS@144 = 38.5C, errors32@166 = 0, bal = +1.25A, SOC = 64%)
        let f32Data = try XCTUnwrap(JKBMSProtocol.data(fromHex: v02_32sChargeHex))
        let obs32 = driver.ingestNotification(data: f32Data, characteristicUUID: "FFE1", timestamp: Date(), uptime: 13.0)
        XCTAssertEqual(obs32.count, 1)
        XCTAssertEqual(obs32[0].batteryVoltageVolts ?? 0, 101.178, accuracy: 0.001)
        XCTAssertEqual(obs32[0].lineCurrentAmps ?? 0, -20.0, accuracy: 0.001)
        XCTAssertEqual(obs32[0].powerWatts ?? 0, -2023.56, accuracy: 0.01)
        XCTAssertEqual(obs32[0].batteryPercent ?? 0, 64.0, accuracy: 0.01)
        XCTAssertEqual(obs32[0].controllerTempC ?? 0, 38.5, accuracy: 0.05)
        XCTAssertEqual(obs32[0].diagnostics["jk.variant"], "jk02_32s")
        XCTAssertEqual(obs32[0].diagnostics["jk.temp2C"], "-5.5")
        XCTAssertEqual(driver.lastCellInfo?.activeCellCount, 28)
        XCTAssertEqual(driver.lastCellInfo?.balancingCurrentAmps ?? 0, 1.25, accuracy: 0.001)
        XCTAssertEqual(driver.lastCellInfo?.balancingAction, .charging)

        // 5. 0x01 Settings
        let f01Data = try XCTUnwrap(JKBMSProtocol.data(fromHex: v01_settingsHex))
        let obs01 = driver.ingestNotification(data: f01Data, characteristicUUID: "FFE1", timestamp: Date(), uptime: 14.0)
        XCTAssertEqual(obs01.count, 1)
        XCTAssertEqual(obs01[0].diagnostics["jk.frameType"], "0x01")
        XCTAssertEqual(obs01[0].diagnostics["jk.cellCount"], "16")
        XCTAssertEqual(driver.lastSettings?.cellUVPVolts ?? 0, 2.800, accuracy: 0.001)
        XCTAssertEqual(driver.lastSettings?.cellOVPVolts ?? 0, 4.200, accuracy: 0.001)
        XCTAssertEqual(driver.lastSettings?.maxChargeCurrentAmps ?? 0, 20.0, accuracy: 0.001)
        XCTAssertEqual(driver.lastSettings?.maxDischargeCurrentAmps ?? 0, 80.0, accuracy: 0.001)

        // 6. Unrelated characteristic ignored
        XCTAssertTrue(driver.ingestNotification(data: dsgData, characteristicUUID: "FFF1", timestamp: Date(), uptime: 15.0).isEmpty)

        // 7. Bad checksum rejected & increments checksumErrors
        var badBytes = [UInt8](dsgData)
        badBytes[299] ^= 0xFF
        let badObs = driver.ingestNotification(data: Data(badBytes), characteristicUUID: "FFE1", timestamp: Date(), uptime: 16.0)
        XCTAssertTrue(badObs.isEmpty)
        XCTAssertEqual(driver.frameStats.checksumErrors, 1)
    }

    func testAutoDetection32SWithoutPriorDeviceInfoAndResetClearsHints() throws {
        // Feed 32S frame directly with NO prior 0x03/0x01 hint -> structural cross-check detects .jk02_32s
        let driver = JKBMSDriver()
        let f32 = try XCTUnwrap(JKBMSProtocol.data(fromHex: v02_32sChargeHex))
        let obs32 = driver.ingestNotification(data: f32, characteristicUUID: "FFE1", timestamp: Date(), uptime: 1.0)
        XCTAssertEqual(obs32.count, 1)
        XCTAssertEqual(driver.lastCellInfo?.variant, .jk02_32s)
        XCTAssertEqual(driver.lastCellInfo?.activeCellCount, 28)

        // Feed 24S frame even after 32S hint -> structural cross-check handles 24S cleanly
        driver.resetSession()
        XCTAssertNil(driver.lastCellInfo)
        let f24 = try XCTUnwrap(JKBMSProtocol.data(fromHex: v02_24sDischargeHex))
        let obs24 = driver.ingestNotification(data: f24, characteristicUUID: "FFE1", timestamp: Date(), uptime: 2.0)
        XCTAssertEqual(obs24.count, 1)
        XCTAssertEqual(driver.lastCellInfo?.variant, .jk02_24s)
        XCTAssertEqual(driver.lastCellInfo?.activeCellCount, 16)
    }

    func testMTU20ByteFragmentationSplitPreambleGarbageResyncAndTrailingBytes() throws {
        let f24 = try XCTUnwrap(JKBMSProtocol.data(fromHex: v02_24sDischargeHex))
        let f32 = try XCTUnwrap(JKBMSProtocol.data(fromHex: v02_32sChargeHex))

        // Garbage prefix ending right before split preamble (`55 AA | EB 90`), plus 20B trailing echo after f24, plus noise, plus f32
        var stream: [UInt8] = [0x01, 0x02, 0x55, 0xAA, 0x00, 0xFF]
        stream.append(contentsOf: [UInt8](f24))
        stream.append(contentsOf: [0xAA, 0x55, 0x90, 0xEB, 0x96, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x10])
        stream.append(contentsOf: [0x55, 0xAA, 0xEB, 0x90, 0x02]) // False truncated preamble before f32
        stream.append(contentsOf: [UInt8](f32))

        var acc = JKBMSFrameAccumulator()
        var decoded: [Data] = []
        // Feed in 20-byte BLE MTU chunks (also forces split across 55 AA | EB 90)
        var offset = 0
        while offset < stream.count {
            let end = min(offset + 20, stream.count)
            decoded.append(contentsOf: acc.feed(Data(stream[offset..<end])))
            offset = end
        }

        XCTAssertEqual(decoded, [f24, f32])
        XCTAssertEqual(acc.validFrames, 2)
        XCTAssertGreaterThanOrEqual(acc.checksumErrors, 1)

        // Trailing bytes attached to a single parseFrame call (320 bytes total)
        let padded320 = f24 + Data(repeating: 0xAA, count: 20)
        XCTAssertTrue(JKBMSProtocol.verifyResponseChecksum(padded320))
        XCTAssertNotNil(JKBMSProtocol.parseFrame(padded320))
    }

    func testNonZeroStartIndexDataSlicesSafeAcrossAllEntryPoints() throws {
        let req96 = try XCTUnwrap(JKBMSProtocol.data(fromHex: req96Hex))
        let slicedReq = (Data([0xDE, 0xAD]) + req96).dropFirst(2)
        XCTAssertNotEqual(slicedReq.startIndex, 0)
        XCTAssertTrue(JKBMSProtocol.verifyRequestChecksum(slicedReq))
        let guardPolicy = JKBMSCommandGuardPolicy()
        XCTAssertEqual(guardPolicy.validateOutbound(slicedReq, permission: .readOnlyTelemetry), .allowed)

        let f24 = try XCTUnwrap(JKBMSProtocol.data(fromHex: v02_24sDischargeHex))
        let slicedResp = (Data([0xBE, 0xEF, 0x42]) + f24).dropFirst(3)
        XCTAssertNotEqual(slicedResp.startIndex, 0)
        XCTAssertTrue(JKBMSProtocol.verifyResponseChecksum(slicedResp))
        XCTAssertNotNil(JKBMSProtocol.parseFrame(slicedResp))

        var acc = JKBMSFrameAccumulator()
        XCTAssertEqual(acc.feed(slicedResp), [f24])

        let driver = JKBMSDriver()
        let obs = driver.ingestNotification(data: slicedResp, characteristicUUID: "FFE1", timestamp: Date(), uptime: 5.0)
        XCTAssertEqual(obs.count, 1)
        XCTAssertEqual(obs[0].batteryPercent ?? 0, 78.0, accuracy: 0.01)

        let cfgData = try XCTUnwrap(JKBMSConfig(autoConnect: false, protocolVariant: .jk02_32s, pollIntervalMs: 500).encodedData())
        let slicedCfg = (Data([0x11, 0x22]) + cfgData).dropFirst(2)
        XCTAssertNotEqual(slicedCfg.startIndex, 0)
        let decodedCfg = try XCTUnwrap(JKBMSConfig.decode(from: slicedCfg))
        XCTAssertFalse(decodedCfg.autoConnect)
        XCTAssertEqual(decodedCfg.protocolVariant, .jk02_32s)
        XCTAssertEqual(decodedCfg.pollIntervalMs, 500)

        let slicedMfg = (Data([0xDE, 0xAD]) + Data([0x65, 0x0B, 0x01, 0x02])).dropFirst(2)
        XCTAssertNotEqual(slicedMfg.startIndex, 0)
        XCTAssertEqual(JKBMSProtocol.manufacturerCompanyID(from: slicedMfg), 0x0B65)
    }

    func testSentinelClampingAndBoundsSanitization() throws {
        // Construct a 24S 0x02 frame with 0 active cells, out-of-range cell voltage, SOC=255, T1=0x7FFF, T2=-0.1C (0xFFFF), MOS=-90.0C, packV=250V, current=1500A
        var bytes = [UInt8](repeating: 0, count: 300)
        bytes[0] = 0x55; bytes[1] = 0xAA; bytes[2] = 0xEB; bytes[3] = 0x90
        bytes[4] = 0x02; bytes[5] = 0x09
        // Cell 1 = 200 mV (below 500mV), Cell 2 = 6000 mV (above 5500mV)
        bytes[6] = 0xC8; bytes[7] = 0x00
        bytes[8] = 0x70; bytes[9] = 0x17
        // Pack voltage = 250,000 mV (250 V > 200 V -> nil)
        bytes[118] = 0x90; bytes[119] = 0xD0; bytes[120] = 0x03; bytes[121] = 0x00
        // Current = 1,500,000 mA (1500 A > 1000 A -> nil)
        bytes[126] = 0x60; bytes[127] = 0xE3; bytes[128] = 0x16; bytes[129] = 0x00
        // T1 = 0x7FFF -> nil
        bytes[130] = 0xFF; bytes[131] = 0x7F
        // T2 = 0xFFFF (-1 -> -0.1C valid!)
        bytes[132] = 0xFF; bytes[133] = 0xFF
        // MOS = -900 (-90.0C < -50C -> nil)
        let neg900 = UInt16(bitPattern: Int16(-900))
        bytes[134] = UInt8(neg900 & 0xFF); bytes[135] = UInt8(neg900 >> 8)
        // SOC = 255 -> nil
        bytes[141] = 255
        bytes[299] = JKBMSProtocol.computeSum8(Array(bytes[0..<299]))

        let driver = JKBMSDriver()
        let obs = driver.ingestNotification(data: Data(bytes), characteristicUUID: "FFE1", timestamp: Date(), uptime: 1.0)
        XCTAssertEqual(obs.count, 1)
        XCTAssertNil(obs[0].batteryVoltageVolts)
        XCTAssertNil(obs[0].lineCurrentAmps)
        XCTAssertNil(obs[0].powerWatts)
        XCTAssertNil(obs[0].batteryPercent)
        XCTAssertNil(obs[0].controllerTempC)
        XCTAssertNil(obs[0].diagnostics["jk.temp1C"])
        XCTAssertEqual(obs[0].diagnostics["jk.temp2C"], "-0.1")
        XCTAssertEqual(driver.lastCellInfo?.activeCellCount, 0)
        XCTAssertNil(driver.lastCellInfo?.averageCellVoltageVolts)
    }

    func testCommandGuardPolicyFailClosedMatrix() throws {
        let policy = JKBMSCommandGuardPolicy()
        let req96 = try XCTUnwrap(JKBMSProtocol.data(fromHex: req96Hex))
        let req97 = try XCTUnwrap(JKBMSProtocol.data(fromHex: req97Hex))

        // Allowed ONLY under .readOnlyTelemetry
        XCTAssertEqual(policy.validateOutbound(req96, permission: .readOnlyTelemetry), .allowed)
        XCTAssertEqual(policy.validateOutbound(req97, permission: .readOnlyTelemetry), .allowed)
        XCTAssertFalse(policy.validateOutbound(req96, permission: .whitelistedDisplayControl).isAllowed)
        XCTAssertFalse(policy.validateOutbound(req96, permission: .explicitUserPairing).isAllowed)
        XCTAssertFalse(policy.validateOutbound(req97, permission: .whitelistedDisplayControl).isAllowed)
        XCTAssertFalse(policy.validateOutbound(req97, permission: .explicitUserPairing).isAllowed)

        // Rejected under ALL 3 permissions: MOSFET writes (0x1D, 0x1E), balancer (0x1F), OVP write (0x04), bad CRC, non-zero payload, wrong header, wrong length
        let writeChargeSwitch = try XCTUnwrap(JKBMSProtocol.data(fromHex: "AA5590EB1D04010000000000000000000000009C"))
        let writeDischargeSwitch = try XCTUnwrap(JKBMSProtocol.data(fromHex: "AA5590EB1E04000000000000000000000000009C"))
        let writeBalancerSwitch = try XCTUnwrap(JKBMSProtocol.data(fromHex: "AA5590EB1F04010000000000000000000000009E"))
        let writeCellOVP = try XCTUnwrap(JKBMSProtocol.data(fromHex: "AA5590EB040468100000000000000000000000FA"))
        let nonZeroLen96 = try XCTUnwrap(JKBMSProtocol.data(fromHex: "AA5590EB96040100000000000000000000000015"))
        let badCrc96 = try XCTUnwrap(JKBMSProtocol.data(fromHex: "AA5590EB96000000000000000000000000000011"))
        let wrongHeader = try XCTUnwrap(JKBMSProtocol.data(fromHex: "55AAEB9096000000000000000000000000000010"))
        let truncated = Data([0xAA, 0x55, 0x90, 0xEB, 0x96, 0x00])

        let forbidden = [writeChargeSwitch, writeDischargeSwitch, writeBalancerSwitch, writeCellOVP, nonZeroLen96, badCrc96, wrongHeader, truncated]
        for perm in [BLELinkPermission.readOnlyTelemetry, .whitelistedDisplayControl, .explicitUserPairing] {
            for frame in forbidden {
                XCTAssertFalse(policy.validateOutbound(frame, permission: perm).isAllowed)
            }
        }
    }

    func testMatchConfidenceCollisionRejectionAndWhitelist() {
        let driver = JKBMSDriver(config: JKBMSConfig(whitelistedNameKeywords: ["CUSTOMJK"]))
        let boundID = UUID()

        // Unbound generic / unnamed FFE0 -> 0
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: UUID(), name: "BLE-UART", rssi: -50, advertisedServiceUUIDs: ["FFE0"]), boundPeripheralID: nil), 0)
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: UUID(), name: "HC-08", rssi: -50, advertisedServiceUUIDs: ["FFE0"]), boundPeripheralID: nil), 0)
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: UUID(), name: "", rssi: -50, advertisedServiceUUIDs: [JKBMSProtocol.serviceUUIDString]), boundPeripheralID: nil), 0)

        // Cross-vendor excluded names -> 0 even if bound!
        let excludedNames = [
            "FARD-72680", "FD-84530", "YQ-FOC", "YUANQU-01", "YUNQU-02", "ControlDM",
            "ANT-BMS-20S", "ANT-BLE", "DALY-BMS", "DL-BMS-01", "JBD-SP24S",
            "LINGBO-FOC", "LBMC-072", "NINEBOT-GT2", "SEGWAY-P100", "MISCOOTER1234", "M365-PRO"
        ]
        for excluded in excludedNames {
            let p = BLEDiscoveredPeripheral(id: boundID, name: excluded, rssi: -45, advertisedServiceUUIDs: ["FFE0"])
            XCTAssertEqual(driver.matchConfidence(for: p, boundPeripheralID: boundID), 0, "Expected 0 for \(excluded)")
        }

        // Restricted UART 6E400001* -> 0 even if bound and named JK-*
        let nus = BLEDiscoveredPeripheral(id: boundID, name: "JK-B2A24S20P", rssi: -40, advertisedServiceUUIDs: ["6e400001-b5a3-f393-e0a9-e50e24dcca9e"])
        XCTAssertEqual(driver.matchConfidence(for: nus, boundPeripheralID: boundID), 0)

        // Valid whitelisted names
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: UUID(), name: "JK-B2A24S20P", rssi: -45, advertisedServiceUUIDs: ["FFE0"]), boundPeripheralID: nil), 90)
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: UUID(), name: "JIKONG-BMS", rssi: -45, advertisedServiceUUIDs: ["FFE0"]), boundPeripheralID: nil), 90)
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: UUID(), name: "JK_PB2A16S", rssi: -45, advertisedServiceUUIDs: ["FFE0"]), boundPeripheralID: nil), 90)
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: UUID(), name: "JK-BD6A20S10P", rssi: -45, advertisedServiceUUIDs: []), boundPeripheralID: nil), 80)
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: UUID(), name: "MyCustomJK-Pack", rssi: -45, advertisedServiceUUIDs: ["FFE0"]), boundPeripheralID: nil), 90)

        // Valid bound custom-renamed peripheral -> 100
        let customBound = BLEDiscoveredPeripheral(id: boundID, name: "MyBatteryPack", rssi: -45, advertisedServiceUUIDs: ["FFE0"])
        XCTAssertEqual(driver.matchConfidence(for: customBound, boundPeripheralID: boundID), 100)
    }

    func testConfigLossyDecodingClampingAndProfileRoundtrip() throws {
        let messyJSON = #"{"autoConnect":false,"protocolVariant":"unknown_variant","pollIntervalMs":999999,"pollCellInfoOnTimer":false,"whitelistedNameKeywords":["  jk_custom ","","JK_CUSTOM"],"boundPeripheralName":"  MyJK  "}"#
        let decoded = try JSONDecoder().decode(JKBMSConfig.self, from: Data(messyJSON.utf8))
        XCTAssertFalse(decoded.autoConnect)
        XCTAssertEqual(decoded.protocolVariant, .auto)
        XCTAssertEqual(decoded.pollIntervalMs, 10_000)
        XCTAssertFalse(decoded.pollCellInfoOnTimer)
        XCTAssertEqual(decoded.whitelistedNameKeywords, ["JK_CUSTOM"])
        XCTAssertEqual(decoded.boundPeripheralName, "MyJK")

        let lowPoll = try JSONDecoder().decode(JKBMSConfig.self, from: Data(#"{"pollIntervalMs":10}"#.utf8))
        XCTAssertEqual(lowPoll.pollIntervalMs, 250)

        var profile = VehicleProfile(name: "JK Test", batteryPluginID: JKBMSDriver.pluginID)
        profile.pluginConfigs[JKBMSDriver.pluginID] = decoded.encodedData()
        let driver = JKBMSDriver()
        driver.configure(profile: profile)
        XCTAssertEqual(driver.defaultPollIntervalMs, 10_000)
        XCTAssertNil(driver.pollCommand(nowUptime: 1.0))

        // Corrupt config falls back safely
        XCTAssertNil(JKBMSConfig.decode(from: Data()))
        profile.pluginConfigs[JKBMSDriver.pluginID] = Data([0xFF, 0x00])
        driver.configure(profile: profile)
        XCTAssertEqual(driver.defaultPollIntervalMs, 1000)
        XCTAssertTrue(driver.currentConfig.autoConnect)
    }

    func testJKBMSConfigAutoConnectDefaultsTrueAndPersistsFalse() throws {
        let legacyJSON = #"{"protocolVariant":"auto","pollIntervalMs":1000}"#
        let decodedLegacy = try JSONDecoder().decode(JKBMSConfig.self, from: Data(legacyJSON.utf8))
        XCTAssertTrue(decodedLegacy.autoConnect)

        let driver = JKBMSDriver()
        XCTAssertTrue(driver.currentConfig.autoConnect)

        var profile = VehicleProfile(name: "JK AutoConnect False", batteryPluginID: JKBMSDriver.pluginID)
        profile.pluginConfigs[JKBMSDriver.pluginID] = JKBMSConfig(autoConnect: false).encodedData()
        driver.configure(profile: profile)
        XCTAssertFalse(driver.currentConfig.autoConnect)
        XCTAssertFalse(JKBMSConfig.decode(from: profile).autoConnect)
    }

    // MARK: - Synthetic Frame Builders (Clean-Room JK02 Wire Spec)

    private func assertDoubleArrayEqual(
        _ actual: [Double]?,
        _ expected: [Double],
        accuracy: Double = 0.05,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        guard let actual else {
            XCTFail("Expected array \(expected) but got nil", file: file, line: line)
            return
        }
        XCTAssertEqual(actual.count, expected.count, "Array length mismatch: \(actual) vs \(expected)", file: file, line: line)
        for (a, e) in zip(actual, expected) {
            XCTAssertEqual(a, e, accuracy: accuracy, file: file, line: line)
        }
    }

    private static func putUInt16LE(_ buf: inout [UInt8], at offset: Int, _ value: UInt16) {
        buf[offset] = UInt8(value & 0xFF)
        buf[offset + 1] = UInt8((value >> 8) & 0xFF)
    }

    private static func putInt16LE(_ buf: inout [UInt8], at offset: Int, _ value: Int16) {
        putUInt16LE(&buf, at: offset, UInt16(bitPattern: value))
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

    private static func makeDeviceInfoFrame(
        vendorID: String,
        hwVersion: String = "",
        swVersion: String,
        deviceName: String = ""
    ) -> Data {
        var bytes = [UInt8](repeating: 0, count: 300)
        bytes[0] = 0x55; bytes[1] = 0xAA; bytes[2] = 0xEB; bytes[3] = 0x90
        bytes[4] = 0x03; bytes[5] = 0x01
        for (idx, b) in vendorID.utf8.enumerated() where idx < 16 { bytes[6 + idx] = b }
        for (idx, b) in hwVersion.utf8.enumerated() where idx < 8 { bytes[22 + idx] = b }
        for (idx, b) in swVersion.utf8.enumerated() where idx < 8 { bytes[30 + idx] = b }
        for (idx, b) in deviceName.utf8.enumerated() where idx < 16 { bytes[46 + idx] = b }
        bytes[299] = JKBMSProtocol.computeSum8(Array(bytes[0..<299]))
        return Data(bytes)
    }

    private static func makeCellFrame(
        is32S: Bool,
        cellsMv: [UInt16],
        voltageMv: UInt32,
        currentMa: Int32,
        soc: UInt8,
        remainingMah: UInt32 = 37_000,
        designMah: UInt32 = 50_000,
        cycles: UInt32 = 48,
        soh: UInt8 = 97,
        balAction: UInt8 = 1,
        balCurrentMa: Int16 = 800,
        chgMos: UInt8 = 1,
        disMos: UInt8 = 1,
        errorsBitmask: UInt32 = 0,
        tempMask: UInt8 = 0,
        mos1DeciC: Int16 = 310,
        t1DeciC: Int16 = 245,
        t2DeciC: Int16 = 252,
        mos2DeciC: Int16 = 0,
        t3DeciC: Int16 = 0,
        t4DeciC: Int16 = 0
    ) -> Data {
        var bytes = [UInt8](repeating: 0, count: 300)
        bytes[0] = 0x55; bytes[1] = 0xAA; bytes[2] = 0xEB; bytes[3] = 0x90
        bytes[4] = 0x02; bytes[5] = 0x01
        let offset1 = is32S ? 16 : 0
        let offset2 = is32S ? 32 : 0

        var cellMask: UInt32 = 0
        let limit = is32S ? 32 : 24
        for (idx, mv) in cellsMv.enumerated() where idx < limit {
            putUInt16LE(&bytes, at: 6 + idx * 2, mv)
            cellMask |= (UInt32(1) << UInt32(idx))
        }
        putUInt32LE(&bytes, at: 54 + offset1, cellMask)
        if !cellsMv.isEmpty {
            let sum = cellsMv.reduce(0) { $0 + Int($1) }
            putUInt16LE(&bytes, at: 58 + offset1, UInt16(sum / cellsMv.count))
            let delta = (cellsMv.max() ?? 0) &- (cellsMv.min() ?? 0)
            putUInt16LE(&bytes, at: 60 + offset1, delta)
        }

        putUInt32LE(&bytes, at: 118 + offset2, voltageMv)
        putInt32LE(&bytes, at: 126 + offset2, currentMa)

        if is32S {
            putInt16LE(&bytes, at: 144, mos1DeciC)
            putInt16LE(&bytes, at: 162, t1DeciC)
            putInt16LE(&bytes, at: 164, t2DeciC)
            putUInt32LE(&bytes, at: 166, errorsBitmask)
            putInt16LE(&bytes, at: 254, mos2DeciC)
            putInt16LE(&bytes, at: 256, t3DeciC)
            putInt16LE(&bytes, at: 258, t4DeciC)
        } else {
            putInt16LE(&bytes, at: 130, t1DeciC)
            putInt16LE(&bytes, at: 132, t2DeciC)
            putInt16LE(&bytes, at: 134, mos1DeciC)
            putUInt16LE(&bytes, at: 136, UInt16(truncatingIfNeeded: errorsBitmask))
        }

        putInt16LE(&bytes, at: 138 + offset2, balCurrentMa)
        bytes[140 + offset2] = balAction
        bytes[141 + offset2] = soc
        putUInt32LE(&bytes, at: 142 + offset2, remainingMah)
        putUInt32LE(&bytes, at: 146 + offset2, designMah)
        putUInt32LE(&bytes, at: 150 + offset2, cycles)
        bytes[158 + offset2] = soh
        bytes[166 + offset2] = chgMos
        bytes[167 + offset2] = disMos
        bytes[182 + offset2] = tempMask

        bytes[299] = JKBMSProtocol.computeSum8(Array(bytes[0..<299]))
        return Data(bytes)
    }

    private static func makeReadyAckFrame(command: UInt8 = 0xC8) -> Data {
        var ack = [UInt8](repeating: 0, count: 20)
        ack[0] = 0xAA; ack[1] = 0x55; ack[2] = 0x90; ack[3] = 0xEB
        ack[4] = command; ack[5] = 0x01; ack[6] = 0x01
        ack[19] = JKBMSProtocol.computeSum8(Array(ack[0..<19]))
        return Data(ack)
    }

    func testBLEBridgeATNoiseAndReadyAckFilteringWithoutChecksumInflation() throws {
        let devFrame = Self.makeDeviceInfoFrame(vendorID: "JK-B2A20S20P", hwVersion: "10.0", swVersion: "10.08")
        let cellFrame = Self.makeCellFrame(
            is32S: false,
            cellsMv: Array(repeating: 3815, count: 20),
            voltageMv: 76_300,
            currentMa: -24_500,
            soc: 74,
            tempMask: 0b0101,
            mos1DeciC: 345,
            t1DeciC: 268
        )
        let readyAck = Self.makeReadyAckFrame(command: 0xC8)
        let cmdEcho = JKBMSProtocol.queryCellInfo
        let atNoise = Data(JKBMSProtocol.btModuleATNoise)

        // 1. Leading AT\r\n + 0x03 + glued 0xC8 ACK + 0x02 + trailing AT\r\n + command echo, split across 20B BLE chunks
        var streamBytes: [UInt8] = []
        streamBytes.append(contentsOf: [UInt8](atNoise))
        streamBytes.append(contentsOf: [UInt8](atNoise))
        streamBytes.append(contentsOf: [UInt8](devFrame))
        streamBytes.append(contentsOf: [UInt8](readyAck))
        streamBytes.append(contentsOf: [UInt8](cellFrame))
        streamBytes.append(contentsOf: [UInt8](atNoise))
        streamBytes.append(contentsOf: [UInt8](cmdEcho))

        let driver = JKBMSDriver()
        var emitted: [TelemetryObservation] = []
        var offset = 0
        while offset < streamBytes.count {
            let end = min(offset + 20, streamBytes.count)
            emitted.append(contentsOf: driver.ingestNotification(
                data: Data(streamBytes[offset..<end]),
                characteristicUUID: "FFE1",
                timestamp: Date(),
                uptime: 10.0
            ))
            offset = end
        }

        XCTAssertEqual(emitted.count, 2)
        XCTAssertEqual(driver.frameStats.validFrames, 2)
        XCTAssertEqual(driver.frameStats.checksumErrors, 0)
        XCTAssertGreaterThanOrEqual(driver.filteredNoiseCount, 4)
        XCTAssertEqual(emitted[1].batteryPercent ?? 0, 74.0, accuracy: 0.01)
        XCTAssertEqual(emitted[1].batteryVoltageVolts ?? 0, 76.300, accuracy: 0.005)
        XCTAssertEqual(emitted[1].lineCurrentAmps ?? 0, 24.5, accuracy: 0.01)

        // 2. Standalone AT\r\n and 20B 0xC8 ACK injected MID-FRAME between 20B MTU fragments
        var midAcc = JKBMSFrameAccumulator()
        let cellBytes = [UInt8](cellFrame)
        var midDecoded: [Data] = []
        midDecoded.append(contentsOf: midAcc.feed(Data(cellBytes[0..<100])))
        midDecoded.append(contentsOf: midAcc.feed(atNoise))
        midDecoded.append(contentsOf: midAcc.feed(readyAck))
        midDecoded.append(contentsOf: midAcc.feed(Data(cellBytes[100..<300])))
        XCTAssertEqual(midDecoded, [cellFrame])
        XCTAssertEqual(midAcc.validFrames, 1)
        XCTAssertEqual(midAcc.checksumErrors, 0)
        XCTAssertEqual(midAcc.filteredNoiseCount, 2)

        // 3. Split AT\r\n (41 54 | 0D 0A) and short 7-byte 0xC8 ACK followed immediately by 55 AA EB 90
        var splitAcc = JKBMSFrameAccumulator()
        XCTAssertTrue(splitAcc.feed(Data([0x41, 0x54])).isEmpty)
        XCTAssertTrue(splitAcc.feed(Data([0x0D, 0x0A, 0xAA, 0x55, 0x90, 0xEB, 0xC8, 0x01, 0x01])).isEmpty)
        let recovered = splitAcc.feed(cellFrame)
        XCTAssertEqual(recovered, [cellFrame])
        XCTAssertEqual(splitAcc.validFrames, 1)
        XCTAssertEqual(splitAcc.checksumErrors, 0)
    }

    func testTemperatureBitmaskAndSW14ExtraProbesWithSentinelFiltering() throws {
        // 1. SW 15.10 (swMajor >= 14): all 6 probes enabled (MOS1, T1, T2, MOS2, T3, T4)
        let driver15 = JKBMSDriver()
        let dev15 = Self.makeDeviceInfoFrame(vendorID: "JK-PB2A16S20P", hwVersion: "15.A", swVersion: "15.10")
        _ = driver15.ingestNotification(data: dev15, characteristicUUID: "FFE1", timestamp: Date(), uptime: 1.0)
        XCTAssertEqual(driver15.softwareMajorVersion, 15)

        let cell15All = Self.makeCellFrame(
            is32S: true,
            cellsMv: Array(repeating: 3320, count: 16),
            voltageMv: 53_120,
            currentMa: -10_000,
            soc: 85,
            tempMask: 0b0011_1111,
            mos1DeciC: 310,
            t1DeciC: 245,
            t2DeciC: 252,
            mos2DeciC: 378,
            t3DeciC: 264,
            t4DeciC: 271
        )
        let obs15All = driver15.ingestNotification(data: cell15All, characteristicUUID: "FFE1", timestamp: Date(), uptime: 2.0)
        XCTAssertEqual(obs15All.count, 1)
        let reading15 = try XCTUnwrap(driver15.lastCellInfo)
        XCTAssertEqual(reading15.tempSensorBitmask, 0x3F)
        XCTAssertEqual(reading15.mosTempC ?? 0, 37.8, accuracy: 0.05)
        XCTAssertEqual(reading15.mos2TempC ?? 0, 37.8, accuracy: 0.05)
        XCTAssertEqual(reading15.temp1C ?? 0, 24.5, accuracy: 0.05)
        XCTAssertEqual(reading15.temp2C ?? 0, 25.2, accuracy: 0.05)
        XCTAssertEqual(reading15.temp3C ?? 0, 26.4, accuracy: 0.05)
        XCTAssertEqual(reading15.temp4C ?? 0, 27.1, accuracy: 0.05)
        assertDoubleArrayEqual(reading15.cellTemperaturesC, [24.5, 25.2, 26.4, 27.1])
        XCTAssertEqual(obs15All[0].controllerTempC ?? 0, 37.8, accuracy: 0.05)
        XCTAssertEqual(obs15All[0].diagnostics["jk.tempMask"], "0x3F")
        XCTAssertEqual(obs15All[0].diagnostics["jk.temp3C"], "26.4")
        XCTAssertEqual(obs15All[0].diagnostics["jk.temp4C"], "27.1")
        XCTAssertEqual(obs15All[0].diagnostics["jk.mos2TempC"], "37.8")
        XCTAssertEqual(obs15All[0].bmsSummary?.mosfetTempC ?? 0, 37.8, accuracy: 0.05)
        assertDoubleArrayEqual(obs15All[0].bmsSummary?.cellTemperaturesC, [24.5, 25.2, 26.4, 27.1])

        // 2. SW 15.10 with T2 masked off (bit 2 = 0) and MOS2 / T4 returning -2000 disconnected sentinels
        let cell15Sentinel = Self.makeCellFrame(
            is32S: true,
            cellsMv: Array(repeating: 3320, count: 16),
            voltageMv: 53_120,
            currentMa: -5_000,
            soc: 84,
            tempMask: 0b0011_1011,
            mos1DeciC: 310,
            t1DeciC: 245,
            t2DeciC: 252,
            mos2DeciC: -2000,
            t3DeciC: 264,
            t4DeciC: -2000
        )
        let obs15Sentinel = driver15.ingestNotification(data: cell15Sentinel, characteristicUUID: "FFE1", timestamp: Date(), uptime: 3.0)
        XCTAssertEqual(obs15Sentinel.count, 1)
        XCTAssertEqual(driver15.lastCellInfo?.mosTempC ?? 0, 31.0, accuracy: 0.05)
        XCTAssertNil(driver15.lastCellInfo?.mos2TempC)
        XCTAssertEqual(driver15.lastCellInfo?.temp1C ?? 0, 24.5, accuracy: 0.05)
        XCTAssertNil(driver15.lastCellInfo?.temp2C)
        XCTAssertEqual(driver15.lastCellInfo?.temp3C ?? 0, 26.4, accuracy: 0.05)
        XCTAssertNil(driver15.lastCellInfo?.temp4C)
        assertDoubleArrayEqual(obs15Sentinel[0].bmsSummary?.cellTemperaturesC, [24.5, 26.4])

        // 3. SW 11.26 (11 <= swMajor < 14): MOS2 enabled, T3/T4 strictly ignored even if bits 4/5 set
        let driver11 = JKBMSDriver()
        let dev11 = Self.makeDeviceInfoFrame(vendorID: "JK-B2A24S20P", hwVersion: "11.XW", swVersion: "11.26")
        _ = driver11.ingestNotification(data: dev11, characteristicUUID: "FFE1", timestamp: Date(), uptime: 1.0)
        let obs11 = driver11.ingestNotification(data: cell15All, characteristicUUID: "FFE1", timestamp: Date(), uptime: 2.0)
        XCTAssertEqual(obs11.count, 1)
        XCTAssertEqual(driver11.lastCellInfo?.mosTempC ?? 0, 37.8, accuracy: 0.05)
        XCTAssertEqual(driver11.lastCellInfo?.mos2TempC ?? 0, 37.8, accuracy: 0.05)
        XCTAssertEqual(driver11.lastCellInfo?.temp1C ?? 0, 24.5, accuracy: 0.05)
        XCTAssertEqual(driver11.lastCellInfo?.temp2C ?? 0, 25.2, accuracy: 0.05)
        XCTAssertNil(driver11.lastCellInfo?.temp3C)
        XCTAssertNil(driver11.lastCellInfo?.temp4C)
        assertDoubleArrayEqual(obs11[0].bmsSummary?.cellTemperaturesC, [24.5, 25.2])

        // 4. 24S (SW 10.08) with tempMask = 0b0101 (bit 0 = T1, bit 2 = MOS; bit 1 = T2 masked off)
        let driver24 = JKBMSDriver()
        let dev24 = Self.makeDeviceInfoFrame(vendorID: "JK-B2A20S20P", hwVersion: "10.0", swVersion: "10.08")
        _ = driver24.ingestNotification(data: dev24, characteristicUUID: "FFE1", timestamp: Date(), uptime: 1.0)
        let cell24Masked = Self.makeCellFrame(
            is32S: false,
            cellsMv: Array(repeating: 3815, count: 20),
            voltageMv: 76_300,
            currentMa: -8_000,
            soc: 70,
            tempMask: 0b0101,
            mos1DeciC: 345,
            t1DeciC: 268,
            t2DeciC: 279
        )
        let obs24 = driver24.ingestNotification(data: cell24Masked, characteristicUUID: "FFE1", timestamp: Date(), uptime: 2.0)
        XCTAssertEqual(obs24.count, 1)
        XCTAssertEqual(driver24.lastCellInfo?.temp1C ?? 0, 26.8, accuracy: 0.05)
        XCTAssertNil(driver24.lastCellInfo?.temp2C)
        XCTAssertEqual(driver24.lastCellInfo?.mosTempC ?? 0, 34.5, accuracy: 0.05)
        assertDoubleArrayEqual(obs24[0].bmsSummary?.cellTemperaturesC, [26.8])
    }

    func testSmartQuietOnlyRePollingAndMissingDeviceInfoRetry() throws {
        let devFrame = Self.makeDeviceInfoFrame(vendorID: "JK-PB2A16S20P", swVersion: "15.10")
        let cellFrame = try XCTUnwrap(JKBMSProtocol.data(fromHex: v02_32sChargeHex))

        // 1. Pre-stream polling emits 0x96 first, then alternates 0x97 / 0x96 when 0x03 hasn't arrived
        let driver = JKBMSDriver(config: JKBMSConfig(pollIntervalMs: 1000, pollCellInfoOnTimer: true))
        XCTAssertEqual(driver.pollCommand(nowUptime: 1.0), JKBMSProtocol.queryCellInfo)
        XCTAssertEqual(driver.pollCommand(nowUptime: 2.0), JKBMSProtocol.queryDeviceInfo)
        XCTAssertEqual(driver.pollCommand(nowUptime: 3.0), JKBMSProtocol.queryCellInfo)

        // 2. Once 0x03 and 0x02 are actively streaming (~1 Hz), pollCommand stays silent until quiet >= max(pollSec, 3.0)
        _ = driver.ingestNotification(data: devFrame, characteristicUUID: "FFE1", timestamp: Date(), uptime: 10.0)
        _ = driver.ingestNotification(data: cellFrame, characteristicUUID: "FFE1", timestamp: Date(), uptime: 10.0)
        XCTAssertNil(driver.pollCommand(nowUptime: 11.0))
        XCTAssertNil(driver.pollCommand(nowUptime: 12.0))
        _ = driver.ingestNotification(data: cellFrame, characteristicUUID: "FFE1", timestamp: Date(), uptime: 12.5)
        XCTAssertNil(driver.pollCommand(nowUptime: 13.5))
        XCTAssertNil(driver.pollCommand(nowUptime: 15.4))

        // Quiet for 3.0s -> re-emits 0x96, then respects 2.0s cooldown before next 0x96
        XCTAssertEqual(driver.pollCommand(nowUptime: 15.5), JKBMSProtocol.queryCellInfo)
        XCTAssertNil(driver.pollCommand(nowUptime: 16.5))
        XCTAssertEqual(driver.pollCommand(nowUptime: 17.5), JKBMSProtocol.queryCellInfo)

        // 3. Respects configured pollIntervalMs > 3000ms (e.g. 5000ms)
        let slowDriver = JKBMSDriver(config: JKBMSConfig(pollIntervalMs: 5000, pollCellInfoOnTimer: true))
        _ = slowDriver.ingestNotification(data: devFrame, characteristicUUID: "FFE1", timestamp: Date(), uptime: 10.0)
        _ = slowDriver.ingestNotification(data: cellFrame, characteristicUUID: "FFE1", timestamp: Date(), uptime: 10.0)
        XCTAssertNil(slowDriver.pollCommand(nowUptime: 13.0))
        XCTAssertNil(slowDriver.pollCommand(nowUptime: 14.9))
        XCTAssertEqual(slowDriver.pollCommand(nowUptime: 15.0), JKBMSProtocol.queryCellInfo)

        // 4. If 0x02 is streaming before 0x03 arrives, issues bounded 0x97 retries (max 3), then goes silent
        let missingDevDriver = JKBMSDriver(config: JKBMSConfig(pollIntervalMs: 1000, pollCellInfoOnTimer: true))
        _ = missingDevDriver.ingestNotification(data: cellFrame, characteristicUUID: "FFE1", timestamp: Date(), uptime: 10.0)
        XCTAssertEqual(missingDevDriver.pollCommand(nowUptime: 10.5), JKBMSProtocol.queryDeviceInfo)
        XCTAssertNil(missingDevDriver.pollCommand(nowUptime: 11.5))
        _ = missingDevDriver.ingestNotification(data: cellFrame, characteristicUUID: "FFE1", timestamp: Date(), uptime: 12.0)
        XCTAssertEqual(missingDevDriver.pollCommand(nowUptime: 12.5), JKBMSProtocol.queryDeviceInfo)
        _ = missingDevDriver.ingestNotification(data: cellFrame, characteristicUUID: "FFE1", timestamp: Date(), uptime: 14.0)
        XCTAssertEqual(missingDevDriver.pollCommand(nowUptime: 14.5), JKBMSProtocol.queryDeviceInfo)
        _ = missingDevDriver.ingestNotification(data: cellFrame, characteristicUUID: "FFE1", timestamp: Date(), uptime: 16.0)
        // Retries exhausted while stream stays fresh -> nil
        XCTAssertNil(missingDevDriver.pollCommand(nowUptime: 17.0))
        // Stream goes quiet -> re-polls 0x96
        XCTAssertEqual(missingDevDriver.pollCommand(nowUptime: 19.0), JKBMSProtocol.queryCellInfo)

        // 5. resetSession clears polling state; pollCellInfoOnTimer == false stays nil
        driver.resetSession()
        XCTAssertEqual(driver.pollCommand(nowUptime: 1.0), JKBMSProtocol.queryCellInfo)

        let passiveDriver = JKBMSDriver(config: JKBMSConfig(pollIntervalMs: 1000, pollCellInfoOnTimer: false))
        XCTAssertNil(passiveDriver.pollCommand(nowUptime: 1.0))
        XCTAssertNil(passiveDriver.pollCommand(nowUptime: 100.0))
    }

    func testManufacturerIDDiscoveryAndCollisions() {
        let driver = JKBMSDriver()

        // Renamed JK BMS boards matched via 2-byte LE company ID (0x0B65 & 0x4B4A)
        let renamed0B65FFE0 = BLEDiscoveredPeripheral(
            id: UUID(),
            name: "我的72V电池",
            rssi: -52,
            advertisedServiceUUIDs: ["FFE0"],
            manufacturerData: Data([0x65, 0x0B, 0x01, 0x02])
        )
        XCTAssertEqual(driver.matchConfidence(for: renamed0B65FFE0, boundPeripheralID: nil), 90)

        let renamed0B65NoSvc = BLEDiscoveredPeripheral(
            id: UUID(),
            name: "CustomPack",
            rssi: -55,
            advertisedServiceUUIDs: [],
            manufacturerData: Data([0x65, 0x0B])
        )
        XCTAssertEqual(driver.matchConfidence(for: renamed0B65NoSvc, boundPeripheralID: nil), 85)

        let renamed4B4A = BLEDiscoveredPeripheral(
            id: UUID(),
            name: "BatteryPack01",
            rssi: -54,
            advertisedServiceUUIDs: ["FFE0"],
            manufacturerData: Data([0x4A, 0x4B, 0xAA, 0x55])
        )
        XCTAssertEqual(driver.matchConfidence(for: renamed4B4A, boundPeripheralID: nil), 90)

        // Non-zero startIndex slice in manufacturerData
        let slicedMfg = (Data([0xFF, 0xEE]) + Data([0x4A, 0x4B, 0x10])).dropFirst(2)
        let renamedSliced = BLEDiscoveredPeripheral(
            id: UUID(),
            name: "RenamedSlice",
            rssi: -50,
            advertisedServiceUUIDs: [],
            manufacturerData: slicedMfg
        )
        XCTAssertEqual(driver.matchConfidence(for: renamedSliced, boundPeripheralID: nil), 85)

        // Both whitelisted name + verified manufacturer ID -> 95 with FFE0
        let bothMatched = BLEDiscoveredPeripheral(
            id: UUID(),
            name: "JKBMS-Pro",
            rssi: -45,
            advertisedServiceUUIDs: ["FFE0"],
            manufacturerData: Data([0x65, 0x0B])
        )
        XCTAssertEqual(driver.matchConfidence(for: bothMatched, boundPeripheralID: nil), 95)

        // NUS 6E400001* and excluded vendor keywords STILL strictly rejected even with 0x0B65!
        let nusWithMfg = BLEDiscoveredPeripheral(
            id: UUID(),
            name: "RenamedJK",
            rssi: -40,
            advertisedServiceUUIDs: [JKBMSProtocol.excludedNordicNUSServiceUUID],
            manufacturerData: Data([0x65, 0x0B])
        )
        XCTAssertEqual(driver.matchConfidence(for: nusWithMfg, boundPeripheralID: nil), 0)

        let excludedWithMfg = BLEDiscoveredPeripheral(
            id: UUID(),
            name: "FARD-72680",
            rssi: -40,
            advertisedServiceUUIDs: ["FFE0"],
            manufacturerData: Data([0x65, 0x0B])
        )
        XCTAssertEqual(driver.matchConfidence(for: excludedWithMfg, boundPeripheralID: nil), 0)

        // Unrelated company ID / truncated 1-byte manufacturerData -> 0
        let appleMfg = BLEDiscoveredPeripheral(
            id: UUID(),
            name: "BLE-UART",
            rssi: -50,
            advertisedServiceUUIDs: ["FFE0"],
            manufacturerData: Data([0x4C, 0x00, 0x12])
        )
        XCTAssertEqual(driver.matchConfidence(for: appleMfg, boundPeripheralID: nil), 0)

        let shortMfg = BLEDiscoveredPeripheral(
            id: UUID(),
            name: "BLE-UART",
            rssi: -50,
            advertisedServiceUUIDs: ["FFE0"],
            manufacturerData: Data([0x65])
        )
        XCTAssertEqual(driver.matchConfidence(for: shortMfg, boundPeripheralID: nil), 0)
    }

    func testInformationalFaultFilteringAndBMSTelemetrySummary() throws {
        let driver = JKBMSDriver()

        // 1. Device info first -> sets model, firmwareVersion, swMajorVersion
        let devFrame = Self.makeDeviceInfoFrame(vendorID: "JK-PB2A16S20P", hwVersion: "15.A", swVersion: "15.10")
        let devObs = driver.ingestNotification(data: devFrame, characteristicUUID: "FFE1", timestamp: Date(), uptime: 1.0)
        XCTAssertEqual(devObs.count, 1)
        XCTAssertEqual(devObs[0].bmsSummary?.deviceModel, "JK-PB2A16S20P")
        XCTAssertEqual(devObs[0].bmsSummary?.firmwareVersion, "15.10")
        XCTAssertEqual(devObs[0].bmsSummary?.protocolLabel, "极空 JK02 (32S · v15.10)")

        // 2. Informational bits ONLY (bit 4 full charged | bit 19 modify password = 0x00080010)
        let infoOnlyMask: UInt32 = (1 << 4) | (1 << 19)
        let cellInfoOnly = Self.makeCellFrame(
            is32S: true,
            cellsMv: [3320, 3325, 3318, 3322, 3320, 3321, 3319, 3323, 3320, 3322, 3321, 3320, 3324, 3319, 3321, 3322],
            voltageMv: 53_137,
            currentMa: -12_000,
            soc: 100,
            remainingMah: 50_000,
            designMah: 50_000,
            cycles: 25,
            soh: 99,
            balAction: 1,
            chgMos: 1,
            disMos: 1,
            errorsBitmask: infoOnlyMask,
            tempMask: 0b0011_1111,
            mos1DeciC: 305,
            t1DeciC: 240,
            t2DeciC: 245,
            mos2DeciC: 320,
            t3DeciC: 250,
            t4DeciC: 255
        )
        let obsClean = driver.ingestNotification(data: cellInfoOnly, characteristicUUID: "FFE1", timestamp: Date(), uptime: 2.0)
        XCTAssertEqual(obsClean.count, 1)
        // Raw errorsBitmask stays intact in reading & diagnostics!
        XCTAssertEqual(driver.lastCellInfo?.errorsBitmask, infoOnlyMask)
        XCTAssertEqual(obsClean[0].diagnostics["jk.errors"], "0x00080010")
        XCTAssertNil(obsClean[0].diagnostics["jk.faultSummary"])

        let summary = try XCTUnwrap(obsClean[0].bmsSummary)
        XCTAssertEqual(summary.cellCount, 16)
        XCTAssertEqual(summary.cellVoltagesVolts.count, 16)
        XCTAssertEqual(summary.minCellVolts ?? 0, 3.318, accuracy: 0.001)
        XCTAssertEqual(summary.maxCellVolts ?? 0, 3.325, accuracy: 0.001)
        XCTAssertEqual(summary.deltaCellMillivolts, 7)
        XCTAssertEqual(summary.remainingCapacityAh ?? 0, 50.0, accuracy: 0.001)
        XCTAssertEqual(summary.designCapacityAh ?? 0, 50.0, accuracy: 0.001)
        XCTAssertEqual(summary.cycleCount, 25)
        XCTAssertEqual(summary.sohPercent ?? 0, 99.0, accuracy: 0.01)
        assertDoubleArrayEqual(summary.cellTemperaturesC, [24.0, 24.5, 25.0, 25.5])
        XCTAssertEqual(summary.mosfetTempC ?? 0, 32.0, accuracy: 0.05)
        XCTAssertEqual(summary.chargeMosfetOn, true)
        XCTAssertEqual(summary.dischargeMosfetOn, true)
        XCTAssertEqual(summary.balancingActive, true)
        XCTAssertEqual(summary.faultCode, 0)
        XCTAssertNil(summary.faultSummary)
        XCTAssertFalse(summary.hasFault)
        XCTAssertEqual(summary.protocolLabel, "极空 JK02 (32S · v15.10)")
        XCTAssertEqual(summary.deviceModel, "JK-PB2A16S20P")
        XCTAssertEqual(summary.firmwareVersion, "15.10")

        // 3. Mixed informational (bit 4 | bit 19) + critical fault (bit 13 discharge overcurrent)
        let mixedMask: UInt32 = (1 << 4) | (1 << 19) | (1 << 13)
        let cellMixed = Self.makeCellFrame(
            is32S: true,
            cellsMv: Array(repeating: 3320, count: 16),
            voltageMv: 53_120,
            currentMa: -95_000,
            soc: 88,
            balAction: 0,
            chgMos: 1,
            disMos: 0,
            errorsBitmask: mixedMask,
            tempMask: 0b0011,
            mos1DeciC: 450,
            t1DeciC: 310
        )
        let obsFault = driver.ingestNotification(data: cellMixed, characteristicUUID: "FFE1", timestamp: Date(), uptime: 3.0)
        XCTAssertEqual(obsFault.count, 1)
        XCTAssertEqual(obsFault[0].diagnostics["jk.errors"], "0x00082010")
        XCTAssertEqual(obsFault[0].diagnostics["jk.faultSummary"], "放电过流")
        let faultSummary = try XCTUnwrap(obsFault[0].bmsSummary)
        XCTAssertEqual(faultSummary.faultCode, UInt64(1 << 13))
        XCTAssertEqual(faultSummary.faultSummary, "放电过流")
        XCTAssertTrue(faultSummary.hasFault)
        XCTAssertEqual(faultSummary.dischargeMosfetOn, false)
        XCTAssertEqual(faultSummary.balancingActive, false)

        // 4. Direct helper checks for multi-tag and fallback hex formatting
        XCTAssertNil(JKBMSProtocol.formatFaultSummary(1 << 4))
        XCTAssertNil(JKBMSProtocol.formatFaultSummary(1 << 19))
        XCTAssertEqual(
            JKBMSProtocol.formatFaultSummary((1 << 1) | (1 << 7) | (1 << 9)),
            "MOS 过温 / 短路保护 / 电池低温"
        )
        XCTAssertEqual(JKBMSProtocol.formatFaultSummary(1 << 20), "保护状态 0x100000")
    }

    func testInvertCurrentPolarityConfigAndLiveReconfiguration() throws {
        // Legacy JSON without invertCurrentPolarity defaults to false; wrong type falls back to false
        let legacyCfg = try JSONDecoder().decode(JKBMSConfig.self, from: Data(#"{"pollIntervalMs":1000}"#.utf8))
        XCTAssertFalse(legacyCfg.invertCurrentPolarity)
        let badTypeCfg = try JSONDecoder().decode(JKBMSConfig.self, from: Data(#"{"invertCurrentPolarity":"yes"}"#.utf8))
        XCTAssertFalse(badTypeCfg.invertCurrentPolarity)

        // Persist invertCurrentPolarity = true via VehicleProfile.pluginConfigs
        let invertedCfg = JKBMSConfig(invertCurrentPolarity: true)
        var profile = VehicleProfile(name: "JK Inverted", batteryPluginID: JKBMSDriver.pluginID)
        profile.pluginConfigs[JKBMSDriver.pluginID] = invertedCfg.encodedData()
        XCTAssertTrue(JKBMSConfig.decode(from: profile).invertCurrentPolarity)

        // Wire -15.0A (normally +15.0A discharge) becomes -15.0A when inverted
        let dsgData = try XCTUnwrap(JKBMSProtocol.data(fromHex: v02_24sDischargeHex))
        let driver = JKBMSDriver(config: invertedCfg)
        let obsInv = driver.ingestNotification(data: dsgData, characteristicUUID: "FFE1", timestamp: Date(), uptime: 1.0)
        XCTAssertEqual(obsInv.count, 1)
        XCTAssertEqual(obsInv[0].lineCurrentAmps ?? 0, -15.0, accuracy: 0.001)
        XCTAssertEqual(obsInv[0].powerWatts ?? 0, -925.8, accuracy: 0.01)
        XCTAssertEqual(obsInv[0].diagnostics["jk.rawCurrentAmps"], "-15.000")
        XCTAssertEqual(
            obsInv[0].diagnostics["jk.polarityConvention"],
            "lineCurrentAmps:+charge/-discharge(inverted);jk.rawCurrentAmps:+charge/-discharge"
        )

        // Live reconfigure back to invertCurrentPolarity = false immediately updates cached lastCellInfo
        profile.pluginConfigs[JKBMSDriver.pluginID] = JKBMSConfig(invertCurrentPolarity: false).encodedData()
        driver.configure(profile: profile)
        XCTAssertFalse(driver.currentConfig.invertCurrentPolarity)
        XCTAssertEqual(driver.lastCellInfo?.dischargeCurrentAmps ?? 0, 15.0, accuracy: 0.001)
        XCTAssertEqual(driver.lastCellInfo?.dischargePowerWatts ?? 0, 925.8, accuracy: 0.01)
    }

    func testJKBMSParser10000IterationFuzzNeverCrashes() throws {
        var prng = SeededPRNG(seed: 0x4A4B_424D_5330_3032)
        var acc = JKBMSFrameAccumulator()
        let driver = JKBMSDriver()
        let guardPolicy = JKBMSCommandGuardPolicy()
        let real24 = try XCTUnwrap(JKBMSProtocol.data(fromHex: v02_24sDischargeHex))
        let real32 = try XCTUnwrap(JKBMSProtocol.data(fromHex: v02_32sChargeHex))
        let readyAck = Self.makeReadyAckFrame()

        for i in 0..<10_000 {
            let mode = i % 6
            let rawData: Data
            if mode == 0 {
                let bytes = prng.nextBytes(count: prng.nextInt(340) + 2)
                rawData = Data(bytes).dropFirst(prng.nextInt(3))
            } else if mode == 1 {
                var bytes = [UInt8]([0x55, 0xAA, 0xEB, 0x90, UInt8(prng.nextInt(6))])
                bytes.append(contentsOf: prng.nextBytes(count: prng.nextInt(310)))
                rawData = Data(bytes)
            } else if mode == 2 {
                let base = (i % 2 == 0) ? real24 : real32
                let prefixLen = prng.nextInt(base.count + 1)
                var bytes = Array(base.prefix(prefixLen))
                bytes.append(contentsOf: prng.nextBytes(count: prng.nextInt(24)))
                rawData = Data(bytes)
            } else if mode == 3 {
                var combined = [UInt8](real24) + [UInt8](real32)
                if !combined.isEmpty {
                    combined[prng.nextInt(combined.count)] ^= UInt8(1 + prng.nextInt(255))
                }
                let sliceStart = prng.nextInt(min(4, combined.count + 1))
                rawData = Data(combined).dropFirst(sliceStart)
            } else if mode == 4 {
                var body = prng.nextBytes(count: 299)
                body[0] = 0x55; body[1] = 0xAA; body[2] = 0xEB; body[3] = 0x90
                body[4] = UInt8((i % 3) + 1)
                body.append(JKBMSProtocol.computeSum8(body))
                rawData = Data([0x99] + body).dropFirst(1)
            } else {
                // Mix AT\r\n bridge noise, 0xC8 ready ACK, and random trailing/leading fragments
                var noisy: [UInt8] = []
                if i % 2 == 0 { noisy.append(contentsOf: JKBMSProtocol.btModuleATNoise) }
                if i % 3 == 0 { noisy.append(contentsOf: [UInt8](readyAck)) }
                noisy.append(contentsOf: prng.nextBytes(count: prng.nextInt(40)))
                if i % 4 == 0 { noisy.append(contentsOf: JKBMSProtocol.btModuleATNoise) }
                rawData = Data(noisy).dropFirst(min(noisy.count, prng.nextInt(3)))
            }

            _ = JKBMSProtocol.verifyRequestChecksum(rawData)
            _ = JKBMSProtocol.verifyResponseChecksum(rawData)
            _ = JKBMSProtocol.manufacturerCompanyID(from: rawData)
            _ = JKBMSProtocol.parseFrame(
                rawData,
                softwareMajorVersion: (i % 2 == 0) ? 15 : 10,
                invertCurrentPolarity: (i % 3 == 0)
            )
            _ = guardPolicy.validateOutbound(rawData, permission: .readOnlyTelemetry)
            _ = driver.ingestNotification(data: rawData, characteristicUUID: "FFE1", timestamp: Date(), uptime: Double(i) * 0.01)

            let frames = acc.feed(rawData)
            for frame in frames {
                _ = JKBMSProtocol.parseFrame(frame, softwareMajorVersion: 15)
            }
            if i % 500 == 0 {
                acc.reset()
                driver.resetSession()
            }
        }
    }
}
