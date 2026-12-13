// SPDX-License-Identifier: GPL-3.0-or-later

import ERideDomain
import Foundation
import PluginBatteryTianPowerBMS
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

final class PluginBatteryTianPowerBMSTests: XCTestCase {
    // MARK: - Frame Builders (Pure [UInt8])

    private static func putUInt16BE(_ buf: inout [UInt8], at offset: Int, _ value: UInt16) {
        buf[offset] = UInt8((value >> 8) & 0xFF)
        buf[offset + 1] = UInt8(value & 0xFF)
    }

    private static func putInt16BE(_ buf: inout [UInt8], at offset: Int, _ value: Int16) {
        putUInt16BE(&buf, at: offset, UInt16(bitPattern: value))
    }

    private static func putUInt32BE(_ buf: inout [UInt8], at offset: Int, _ value: UInt32) {
        buf[offset] = UInt8((value >> 24) & 0xFF)
        buf[offset + 1] = UInt8((value >> 16) & 0xFF)
        buf[offset + 2] = UInt8((value >> 8) & 0xFF)
        buf[offset + 3] = UInt8(value & 0xFF)
    }

    private static func makeStatusFrame(
        lengthByte: UInt8 = 0x14,
        soc: UInt16,
        voltageCentiV: UInt16,
        ambientDeciC: Int16,
        mosfetDeciC: Int16,
        currentCentiA: Int16
    ) -> Data {
        var bytes = [UInt8](repeating: 0, count: 20)
        bytes[0] = 0x55
        bytes[1] = lengthByte
        bytes[2] = 0x83
        putUInt16BE(&bytes, at: 3, soc)
        putUInt16BE(&bytes, at: 5, voltageCentiV)
        putInt16BE(&bytes, at: 9, ambientDeciC)
        putInt16BE(&bytes, at: 11, mosfetDeciC)
        putInt16BE(&bytes, at: 13, currentCentiA)
        bytes[19] = 0xAA
        return Data(bytes)
    }

    private static func makeCapacityFrame(
        lengthByte: UInt8 = 0x14,
        cellCount: UInt8,
        designCentiAh: UInt16,
        remainingCentiAh: UInt16,
        cycles: UInt16,
        faultHi: UInt32 = 0,
        faultLo: UInt32 = 0
    ) -> Data {
        var bytes = [UInt8](repeating: 0, count: 20)
        bytes[0] = 0x55
        bytes[1] = lengthByte
        bytes[2] = 0x84
        bytes[3] = cellCount
        putUInt16BE(&bytes, at: 5, designCentiAh)
        putUInt16BE(&bytes, at: 7, remainingCentiAh)
        putUInt16BE(&bytes, at: 9, cycles)
        putUInt32BE(&bytes, at: 11, faultHi)
        putUInt32BE(&bytes, at: 15, faultLo)
        bytes[19] = 0xAA
        return Data(bytes)
    }

    // MARK: - Tests

    func testCommandsLinkProfileHandshakeAndPollCadence() throws {
        let req83 = try XCTUnwrap(TianPowerBMSProtocol.data(fromHex: "550483AA"))
        let req84 = try XCTUnwrap(TianPowerBMSProtocol.data(fromHex: "550484AA"))

        XCTAssertEqual(TianPowerBMSProtocol.statusCommand, req83)
        XCTAssertEqual(TianPowerBMSProtocol.capacityCommand, req84)
        XCTAssertEqual(TianPowerBMSProtocol.buildReadRequest(command: .status), req83)
        XCTAssertEqual(TianPowerBMSProtocol.buildReadRequest(command: .capacity), req84)
        XCTAssertTrue(TianPowerBMSProtocol.verifyReadRequest(req83))
        XCTAssertTrue(TianPowerBMSProtocol.verifyReadRequest(req84))

        let driver = TianPowerBMSDriver()
        XCTAssertEqual(driver.pluginID, "battery.tianpower_bms")
        XCTAssertEqual(TianPowerBMSDriver.settingsDescriptor.pluginID, "battery.tianpower_bms")
        XCTAssertEqual(TianPowerBMSDriver.settingsDescriptor.slotKind, .batteryAndRange)
        XCTAssertEqual(TianPowerBMSDriver.settingsDescriptor.displayName, "TianPower / 天邦达智能 BMS")
        XCTAssertTrue(TianPowerBMSDriver.settingsDescriptor.supportsBLEScanning)
        XCTAssertFalse(TianPowerBMSDriver.settingsDescriptor.supportsDedicatedSettingsSheet)
        XCTAssertFalse(driver.passiveAdvertisementOnly)
        XCTAssertEqual(driver.defaultPollIntervalMs, 2000)

        let profile = driver.linkProfile
        XCTAssertEqual(profile.slotID, .batteryBMS)
        XCTAssertEqual(profile.pluginID, "battery.tianpower_bms")
        XCTAssertEqual(profile.serviceUUIDs, [TianPowerBMSProtocol.serviceUUIDString])
        XCTAssertEqual(profile.notifyCharacteristicUUIDs, [TianPowerBMSProtocol.notifyCharacteristicUUIDString])
        XCTAssertEqual(profile.writeCharacteristicUUIDs, [TianPowerBMSProtocol.writeCharacteristicUUIDString])
        XCTAssertTrue(profile.excludedServiceUUIDs.contains(TianPowerBMSProtocol.excludedNordicNUSServiceUUID))
        XCTAssertTrue(profile.excludedServiceUUIDs.contains(TianPowerBMSProtocol.excludedNinebotNUSServiceUUID))
        XCTAssertTrue(driver.notifyCharacteristicMatches("FF01"))
        XCTAssertTrue(driver.notifyCharacteristicMatches("0000ff01-0000-1000-8000-00805f9b34fb"))
        XCTAssertFalse(driver.notifyCharacteristicMatches("FF02"))
        XCTAssertNil(driver.ingestAdvertisement(BLEDiscoveredPeripheral(id: UUID(), name: "TP_1234", rssi: -55), uptime: 1.0))

        // Handshake sends [0x83, 0x84]
        XCTAssertEqual(driver.initialHandshakeCommands(), [req83, req84])
        XCTAssertEqual(driver.pollCommand(nowUptime: 1.0), req83)

        // Default cadence = 3: cycles 1 & 2 query 0x83 only, cycle 3 queries [0x83, 0x84]
        XCTAssertEqual(driver.pollCommands(nowUptime: 2.0), [req83])
        XCTAssertEqual(driver.pollCommands(nowUptime: 4.0), [req83])
        XCTAssertEqual(driver.pollCommands(nowUptime: 6.0), [req83, req84])
        XCTAssertEqual(driver.pollCommands(nowUptime: 8.0), [req83])
        XCTAssertEqual(driver.pollCommands(nowUptime: 10.0), [req83])
        XCTAssertEqual(driver.pollCommands(nowUptime: 12.0), [req83, req84])

        // Reset restores cadence counter
        XCTAssertEqual(driver.pollCommands(nowUptime: 14.0), [req83])
        driver.resetSession()
        XCTAssertEqual(driver.pollCommands(nowUptime: 16.0), [req83])
        XCTAssertEqual(driver.pollCommands(nowUptime: 18.0), [req83])
        XCTAssertEqual(driver.pollCommands(nowUptime: 20.0), [req83, req84])

        // Cadence = 1 queries both [0x83, 0x84] every cycle
        var vp = VehicleProfile(name: "TP Cadence 1", batteryPluginID: TianPowerBMSDriver.pluginID)
        vp.pluginConfigs[TianPowerBMSDriver.pluginID] = TianPowerBMSConfig(capacityPollEveryNCycles: 1).encodedData()
        driver.configure(profile: vp)
        XCTAssertEqual(driver.pollCommands(nowUptime: 22.0), [req83, req84])
        XCTAssertEqual(driver.pollCommands(nowUptime: 24.0), [req83, req84])
    }

    func testStatusAndCapacityDecodingPolarityInversionFaultMaskAndBMSSummary() throws {
        let driver = TianPowerBMSDriver()
        driver.onSessionConnected(deviceName: "TP_53V16S", activeServiceUUID: "FF00")

        // 1. Discharging 0x83 frame: wire -12.00A -> ERideKit +12.00A, +640.8W
        let f83Discharge = Self.makeStatusFrame(
            lengthByte: 0x00,
            soc: 92,
            voltageCentiV: 5340,
            ambientDeciC: 240,
            mosfetDeciC: 315,
            currentCentiA: -1200
        )
        let obs83 = driver.ingestNotification(data: f83Discharge, characteristicUUID: "FF01", timestamp: Date(), uptime: 10.0)
        XCTAssertEqual(obs83.count, 1)
        XCTAssertEqual(obs83[0].origin.domain, .batteryBMS)
        XCTAssertEqual(obs83[0].origin.pluginID, "battery.tianpower_bms")
        XCTAssertNil(obs83[0].powerEvidence)
        XCTAssertEqual(obs83[0].batteryPercent ?? -1, 92.0, accuracy: 0.01)
        XCTAssertEqual(obs83[0].batteryVoltageVolts ?? 0, 53.40, accuracy: 0.01)
        XCTAssertEqual(obs83[0].lineCurrentAmps ?? 0, 12.0, accuracy: 0.01)
        XCTAssertEqual(obs83[0].powerWatts ?? 0, 53.40 * 12.0, accuracy: 0.1)
        XCTAssertEqual(obs83[0].controllerTempC ?? 0, 31.5, accuracy: 0.1)
        XCTAssertEqual(obs83[0].diagnostics["tianpower.frameType"], "0x83")
        XCTAssertEqual(obs83[0].diagnostics["tianpower.rawCurrentAmps"], "-12.00")
        XCTAssertEqual(obs83[0].diagnostics["tianpower.ambientTempC"], "24.0")
        XCTAssertEqual(obs83[0].diagnostics["tianpower.mosfetTempC"], "31.5")

        let summary83 = try XCTUnwrap(obs83[0].bmsSummary)
        XCTAssertEqual(summary83.protocolLabel, "天邦达 TianPower")
        XCTAssertEqual(summary83.deviceModel, "TP_53V16S")
        XCTAssertEqual(summary83.cellTemperaturesC, [24.0])
        XCTAssertEqual(summary83.mosfetTempC ?? 0, 31.5, accuracy: 0.1)
        XCTAssertEqual(summary83.faultCode, 0)
        XCTAssertFalse(summary83.hasFault)

        // 2. Clean 0x84 frame with masked-out status bits ONLY (0x8000_0003_0000_0000 -> faultCode == 0)
        let f84StatusBitsOnly = Self.makeCapacityFrame(
            cellCount: 16,
            designCentiAh: 5000,
            remainingCentiAh: 4625,
            cycles: 87,
            faultHi: 0x8000_0003,
            faultLo: 0x0000_0000
        )
        let obs84Clean = driver.ingestNotification(
            data: f84StatusBitsOnly,
            characteristicUUID: "0000ff01-0000-1000-8000-00805f9b34fb",
            timestamp: Date(),
            uptime: 11.0
        )
        XCTAssertEqual(obs84Clean.count, 1)
        // Retains cached 0x83 values on merged observation
        XCTAssertEqual(obs84Clean[0].batteryPercent ?? -1, 92.0, accuracy: 0.01)
        XCTAssertEqual(obs84Clean[0].batteryVoltageVolts ?? 0, 53.40, accuracy: 0.01)
        XCTAssertEqual(obs84Clean[0].lineCurrentAmps ?? 0, 12.0, accuracy: 0.01)
        XCTAssertEqual(obs84Clean[0].diagnostics["tianpower.frameType"], "0x84")
        XCTAssertEqual(obs84Clean[0].diagnostics["tianpower.cellCount"], "16")
        XCTAssertEqual(obs84Clean[0].diagnostics["tianpower.designAh"], "50.00")
        XCTAssertEqual(obs84Clean[0].diagnostics["tianpower.remainingAh"], "46.25")
        XCTAssertEqual(obs84Clean[0].diagnostics["tianpower.cycles"], "87")
        XCTAssertEqual(obs84Clean[0].diagnostics["tianpower.faultCode"], "0x0000000000000000")
        XCTAssertNil(obs84Clean[0].diagnostics["tianpower.faultSummary"])

        let summary84Clean = try XCTUnwrap(obs84Clean[0].bmsSummary)
        XCTAssertEqual(summary84Clean.cellCount, 16)
        XCTAssertEqual(summary84Clean.designCapacityAh ?? 0, 50.0, accuracy: 0.01)
        XCTAssertEqual(summary84Clean.remainingCapacityAh ?? 0, 46.25, accuracy: 0.01)
        XCTAssertEqual(summary84Clean.cycleCount, 87)
        XCTAssertEqual(summary84Clean.faultCode, 0)
        XCTAssertNil(summary84Clean.faultSummary)
        XCTAssertFalse(summary84Clean.hasFault)
        XCTAssertEqual(summary84Clean.cellTemperaturesC, [24.0])
        XCTAssertEqual(summary84Clean.mosfetTempC ?? 0, 31.5, accuracy: 0.1)

        // 3. Fault mask test: hi = 0x8000_0007, lo = 0x0000_0015 -> masked 0x0000_0004_0000_0015
        let f84Fault = Self.makeCapacityFrame(
            cellCount: 16,
            designCentiAh: 5000,
            remainingCentiAh: 4500,
            cycles: 88,
            faultHi: 0x8000_0007,
            faultLo: 0x0000_0015
        )
        let obs84Fault = driver.ingestNotification(data: f84Fault, characteristicUUID: "FF01", timestamp: Date(), uptime: 12.0)
        XCTAssertEqual(obs84Fault.count, 1)
        let expectedFault: UInt64 = 0x0000_0004_0000_0015
        XCTAssertEqual(obs84Fault[0].bmsSummary?.faultCode, expectedFault)
        XCTAssertEqual(obs84Fault[0].bmsSummary?.faultSummary, "天邦达告警 0x400000015")
        XCTAssertEqual(obs84Fault[0].bmsSummary?.hasFault, true)
        XCTAssertEqual(obs84Fault[0].diagnostics["tianpower.faultCode"], "0x0000000400000015")
        XCTAssertEqual(obs84Fault[0].diagnostics["tianpower.faultSummary"], "天邦达告警 0x400000015")

        // Subsequent clean 0x84 clears the fault
        let obs84Recovered = driver.ingestNotification(data: f84StatusBitsOnly, characteristicUUID: "FF01", timestamp: Date(), uptime: 13.0)
        XCTAssertEqual(obs84Recovered[0].bmsSummary?.faultCode, 0)
        XCTAssertNil(obs84Recovered[0].bmsSummary?.faultSummary)
        XCTAssertEqual(obs84Recovered[0].bmsSummary?.hasFault, false)
        XCTAssertNil(obs84Recovered[0].diagnostics["tianpower.faultSummary"])

        // 4. Charging 0x83 frame: wire +8.50A -> ERideKit -8.50A, negative discharge power; negative winter temp
        let f83Charge = Self.makeStatusFrame(
            soc: 65,
            voltageCentiV: 5420,
            ambientDeciC: -105,
            mosfetDeciC: 185,
            currentCentiA: 850
        )
        let obsCharge = driver.ingestNotification(data: f83Charge, characteristicUUID: "FF01", timestamp: Date(), uptime: 14.0)
        XCTAssertEqual(obsCharge[0].lineCurrentAmps ?? 0, -8.50, accuracy: 0.01)
        XCTAssertEqual(obsCharge[0].powerWatts ?? 0, -(54.20 * 8.50), accuracy: 0.1)
        XCTAssertEqual(obsCharge[0].bmsSummary?.cellTemperaturesC ?? [], [-10.5])

        // 5. invertCurrentPolarity flips sign on both cached state and newly ingested frames
        var profile = VehicleProfile(name: "TP Inverted", batteryPluginID: TianPowerBMSDriver.pluginID)
        profile.pluginConfigs[TianPowerBMSDriver.pluginID] = TianPowerBMSConfig(invertCurrentPolarity: true).encodedData()
        driver.configure(profile: profile)
        XCTAssertEqual(driver.lastStatusReading?.dischargeCurrentAmps ?? 0, 8.50, accuracy: 0.01)

        let obsInverted = driver.ingestNotification(data: f83Discharge, characteristicUUID: "FF01", timestamp: Date(), uptime: 15.0)
        XCTAssertEqual(obsInverted[0].lineCurrentAmps ?? 0, -12.0, accuracy: 0.01)
        XCTAssertEqual(obsInverted[0].powerWatts ?? 0, -(53.40 * 12.0), accuracy: 0.1)

        // Unrelated characteristic UUID ignored
        XCTAssertTrue(driver.ingestNotification(data: f83Discharge, characteristicUUID: "FF02", timestamp: Date(), uptime: 16.0).isEmpty)

        // Reset clears cached state
        driver.resetSession()
        XCTAssertNil(driver.lastStatusReading)
        XCTAssertNil(driver.lastCapacityReading)
    }

    func testSentinelAndOutOfRangeSanitization() {
        // 0x83 all sentinels / out of bounds
        let bad83 = Self.makeStatusFrame(
            soc: 0xFFFF,
            voltageCentiV: 0xFFFF,
            ambientDeciC: Int16.min,
            mosfetDeciC: Int16.max,
            currentCentiA: Int16.min
        )
        if case .status(let st) = TianPowerBMSProtocol.parseFrame(bad83) {
            XCTAssertNil(st.socPercent)
            XCTAssertNil(st.packVoltageVolts)
            XCTAssertNil(st.ambientTempC)
            XCTAssertNil(st.mosfetTempC)
            XCTAssertNil(st.rawCurrentAmps)
            XCTAssertNil(st.dischargeCurrentAmps)
            XCTAssertNil(st.dischargePowerWatts)
        } else {
            XCTFail("Expected decoded 0x83 status reading")
        }

        // 0x83 boundary rejections (soc = 101, voltage = 0.49V & 200.01V, temps = -45.1C & 130.1C, current = Int16.max)
        let oob83 = Self.makeStatusFrame(
            soc: 101,
            voltageCentiV: 49,
            ambientDeciC: -451,
            mosfetDeciC: 1301,
            currentCentiA: Int16.max
        )
        if case .status(let st) = TianPowerBMSProtocol.parseFrame(oob83) {
            XCTAssertNil(st.socPercent)
            XCTAssertNil(st.packVoltageVolts)
            XCTAssertNil(st.ambientTempC)
            XCTAssertNil(st.mosfetTempC)
            XCTAssertNil(st.rawCurrentAmps)
        } else {
            XCTFail("Expected decoded 0x83 status reading")
        }

        let highVolt83 = Self.makeStatusFrame(
            soc: 0,
            voltageCentiV: 20001,
            ambientDeciC: -450,
            mosfetDeciC: 1300,
            currentCentiA: 0
        )
        if case .status(let st) = TianPowerBMSProtocol.parseFrame(highVolt83) {
            XCTAssertEqual(st.socPercent, 0.0)
            XCTAssertNil(st.packVoltageVolts)
            XCTAssertEqual(st.ambientTempC, -45.0)
            XCTAssertEqual(st.mosfetTempC, 130.0)
            XCTAssertEqual(st.rawCurrentAmps, 0.0)
            XCTAssertEqual(st.dischargeCurrentAmps, 0.0)
            XCTAssertEqual(st.dischargeCurrentAmps?.sign, .plus)
        } else {
            XCTFail("Expected decoded 0x83 status reading")
        }

        // 0x84 sentinels & out-of-range cell count
        let bad84 = Self.makeCapacityFrame(
            cellCount: 33,
            designCentiAh: 0xFFFF,
            remainingCentiAh: 0xFFFF,
            cycles: 0xFFFF,
            faultHi: 0,
            faultLo: 0
        )
        if case .capacity(let cap) = TianPowerBMSProtocol.parseFrame(bad84) {
            XCTAssertNil(cap.cellCount)
            XCTAssertNil(cap.designCapacityAh)
            XCTAssertNil(cap.remainingCapacityAh)
            XCTAssertNil(cap.cycleCount)
            XCTAssertEqual(cap.faultCode, 0)
        } else {
            XCTFail("Expected decoded 0x84 capacity reading")
        }

        let zeroCell84 = Self.makeCapacityFrame(
            cellCount: 0,
            designCentiAh: 3000,
            remainingCentiAh: 0,
            cycles: 0
        )
        if case .capacity(let cap) = TianPowerBMSProtocol.parseFrame(zeroCell84) {
            XCTAssertNil(cap.cellCount)
            XCTAssertEqual(cap.designCapacityAh, 30.0)
            XCTAssertEqual(cap.remainingCapacityAh, 0.0)
            XCTAssertEqual(cap.cycleCount, 0)
        } else {
            XCTFail("Expected decoded 0x84 capacity reading")
        }

        // Invalid framing / unknown opcode rejected by parseFrame
        var badTail = [UInt8](bad83)
        badTail[19] = 0x55
        XCTAssertNil(TianPowerBMSProtocol.parseFrame(Data(badTail)))

        var unknownCmd = [UInt8](bad83)
        unknownCmd[2] = 0x85
        XCTAssertNil(TianPowerBMSProtocol.parseFrame(Data(unknownCmd)))
    }

    func testFragmentationConcatenationEchoAndNoiseResync() {
        let f83 = Self.makeStatusFrame(
            soc: 81,
            voltageCentiV: 7560,
            ambientDeciC: 255,
            mosfetDeciC: 330,
            currentCentiA: -2050
        )
        let f84 = Self.makeCapacityFrame(
            cellCount: 20,
            designCentiAh: 4500,
            remainingCentiAh: 3645,
            cycles: 32,
            faultHi: 0,
            faultLo: 0x0000_0002
        )

        var stream: [UInt8] = [
            0x00, 0xFF, 0x12,
            0x55, 0x14, 0x99, 0x00, // bogus 0x55 with unknown cmd 0x99
            0x55, 0x14, 0x83, 0x01  // truncated bogus 0x83 prefix before echo/frame
        ]
        stream.append(contentsOf: TianPowerBMSProtocol.statusCommandBytes)   // echoed 55 04 83 AA
        stream.append(contentsOf: [UInt8](f83))                               // real 0x83
        stream.append(contentsOf: TianPowerBMSProtocol.capacityCommandBytes) // echoed 55 04 84 AA
        stream.append(contentsOf: [UInt8](f84))                               // real 0x84
        stream.append(contentsOf: [0xDE, 0xAD])                               // trailing noise

        // Feed in small fragmented 7-byte BLE chunks
        var acc = TianPowerBMSFrameAccumulator()
        var extracted: [Data] = []
        var offset = 0
        while offset < stream.count {
            let end = min(offset + 7, stream.count)
            extracted.append(contentsOf: acc.feed(Data(stream[offset..<end])))
            offset = end
        }
        XCTAssertEqual(extracted, [f83, f84])
        XCTAssertEqual(acc.validFrames, 2)
        XCTAssertEqual(acc.frameErrors, 1)
        XCTAssertGreaterThan(acc.droppedBytes, 0)

        // Feed byte-by-byte into driver and verify merged observation
        let driver = TianPowerBMSDriver()
        var observations: [TelemetryObservation] = []
        let combined = [UInt8](f83) + [UInt8](f84)
        for byte in combined {
            observations.append(contentsOf: driver.ingestNotification(
                data: Data([byte]),
                characteristicUUID: "FF01",
                timestamp: Date(),
                uptime: 5.0
            ))
        }
        XCTAssertEqual(observations.count, 2)
        XCTAssertEqual(observations[0].batteryPercent ?? 0, 81.0, accuracy: 0.01)
        XCTAssertEqual(observations[0].batteryVoltageVolts ?? 0, 75.60, accuracy: 0.01)
        XCTAssertEqual(observations[0].lineCurrentAmps ?? 0, 20.50, accuracy: 0.01)
        XCTAssertEqual(observations[1].bmsSummary?.cellCount, 20)
        XCTAssertEqual(observations[1].bmsSummary?.remainingCapacityAh ?? 0, 36.45, accuracy: 0.01)
        XCTAssertEqual(observations[1].bmsSummary?.faultCode, 0x0000_0002)
        XCTAssertEqual(observations[1].batteryPercent ?? 0, 81.0, accuracy: 0.01)

        // Concatenated 40B chunk emits both frames in one call
        let driverBatch = TianPowerBMSDriver()
        let batchObs = driverBatch.ingestNotification(
            data: Data(combined),
            characteristicUUID: "FF01",
            timestamp: Date(),
            uptime: 6.0
        )
        XCTAssertEqual(batchObs.count, 2)
        XCTAssertEqual(driverBatch.frameStats.validFrames, 2)
        XCTAssertEqual(driverBatch.frameStats.frameErrors, 0)
    }

    func testNonZeroStartIndexDataSlicesSafeAcrossAllAPIs() throws {
        let req83 = TianPowerBMSProtocol.statusCommand
        let slicedReq83 = (Data([0xAA, 0xBB]) + req83).dropFirst(2)
        XCTAssertNotEqual(slicedReq83.startIndex, 0)
        XCTAssertTrue(TianPowerBMSProtocol.verifyReadRequest(slicedReq83))

        let req84 = TianPowerBMSProtocol.capacityCommand
        let slicedReq84 = (Data([0x11, 0x22, 0x33]) + req84).dropFirst(3)
        XCTAssertNotEqual(slicedReq84.startIndex, 0)
        XCTAssertTrue(TianPowerBMSProtocol.verifyReadRequest(slicedReq84))

        let policy = TianPowerBMSCommandGuardPolicy()
        XCTAssertEqual(policy.validateOutbound(slicedReq83, permission: .readOnlyTelemetry), .allowed)
        XCTAssertEqual(policy.validateOutbound(slicedReq84, permission: .readOnlyTelemetry), .allowed)

        let f83 = Self.makeStatusFrame(
            soc: 77,
            voltageCentiV: 6210,
            ambientDeciC: 230,
            mosfetDeciC: 295,
            currentCentiA: -1540
        )
        let slicedF83 = (Data([0xDE, 0xAD]) + f83).dropFirst(2)
        XCTAssertNotEqual(slicedF83.startIndex, 0)
        XCTAssertTrue(TianPowerBMSProtocol.verifyResponseFraming(slicedF83))
        XCTAssertNotNil(TianPowerBMSProtocol.parseFrame(slicedF83))

        let f84 = Self.makeCapacityFrame(
            cellCount: 17,
            designCentiAh: 4000,
            remainingCentiAh: 3080,
            cycles: 45,
            faultHi: 0,
            faultLo: 0
        )
        let slicedF84 = (Data([0xBE, 0xEF, 0x42]) + f84).dropFirst(3)
        XCTAssertNotEqual(slicedF84.startIndex, 0)
        XCTAssertTrue(TianPowerBMSProtocol.verifyResponseFraming(slicedF84))
        XCTAssertNotNil(TianPowerBMSProtocol.parseFrame(slicedF84))

        var acc = TianPowerBMSFrameAccumulator()
        XCTAssertEqual(acc.feed(slicedF83), [f83])
        XCTAssertEqual(acc.feed(slicedF84), [f84])

        let driver = TianPowerBMSDriver()
        let obs83 = driver.ingestNotification(data: slicedF83, characteristicUUID: "FF01", timestamp: Date(), uptime: 1.0)
        XCTAssertEqual(obs83.count, 1)
        XCTAssertEqual(obs83[0].batteryPercent ?? 0, 77.0, accuracy: 0.01)
        let obs84 = driver.ingestNotification(data: slicedF84, characteristicUUID: "FF01", timestamp: Date(), uptime: 2.0)
        XCTAssertEqual(obs84.count, 1)
        XCTAssertEqual(obs84[0].bmsSummary?.cellCount, 17)

        let cfgData = try XCTUnwrap(TianPowerBMSConfig(
            autoConnect: false,
            pollIntervalMs: 1500,
            capacityPollEveryNCycles: 5,
            invertCurrentPolarity: true,
            whitelistedNameKeywords: ["MYTP"],
            boundPeripheralName: "TP_999"
        ).encodedData())
        let slicedCfg = (Data([0x99, 0x88]) + cfgData).dropFirst(2)
        XCTAssertNotEqual(slicedCfg.startIndex, 0)
        let decodedCfg = try XCTUnwrap(TianPowerBMSConfig.decode(from: slicedCfg))
        XCTAssertFalse(decodedCfg.autoConnect)
        XCTAssertEqual(decodedCfg.pollIntervalMs, 1500)
        XCTAssertEqual(decodedCfg.capacityPollEveryNCycles, 5)
        XCTAssertTrue(decodedCfg.invertCurrentPolarity)
        XCTAssertEqual(decodedCfg.whitelistedNameKeywords, ["MYTP"])
        XCTAssertEqual(decodedCfg.boundPeripheralName, "TP_999")
    }

    func testCommandGuardPolicyFailClosedMatrix() throws {
        let policy = TianPowerBMSCommandGuardPolicy()
        let allowed = [
            TianPowerBMSProtocol.statusCommand,
            TianPowerBMSProtocol.capacityCommand
        ]

        for req in allowed {
            XCTAssertEqual(policy.validateOutbound(req, permission: .readOnlyTelemetry), .allowed)
            XCTAssertFalse(policy.validateOutbound(req, permission: .whitelistedDisplayControl).isAllowed)
            XCTAssertFalse(policy.validateOutbound(req, permission: .explicitUserPairing).isAllowed)
        }

        let forbiddenHexes = [
            "550481AA", // non-whitelisted opcode 0x81
            "550482AA", // non-whitelisted opcode 0x82
            "550485AA", // non-whitelisted opcode 0x85
            "550486AA", // non-whitelisted opcode 0x86
            "550490AA", // write/other opcode
            "5504D9AA", // MOSFET control style opcode
            "550400AA", // zero opcode
            "5504FFAA", // 0xFF opcode
            "550583AA", // wrong length byte
            "AA0483AA", // wrong start byte
            "55048355", // wrong end byte
            "550483",   // truncated 3B
            "550483AA00", // overlong 5B
            "DDA50300FFFD77" // JBD command on shared FF00 service
        ]
        var forbidden = try forbiddenHexes.map { try XCTUnwrap(TianPowerBMSProtocol.data(fromHex: $0)) }
        forbidden.append(Data())
        forbidden.append(Self.makeStatusFrame(soc: 80, voltageCentiV: 5200, ambientDeciC: 250, mosfetDeciC: 300, currentCentiA: 0))

        for perm in [BLELinkPermission.readOnlyTelemetry, .whitelistedDisplayControl, .explicitUserPairing] {
            for frame in forbidden {
                XCTAssertFalse(policy.validateOutbound(frame, permission: perm).isAllowed)
            }
        }
    }

    func testMatchConfidenceCollisionRejectionAndMACSafety() {
        let driver = TianPowerBMSDriver(config: TianPowerBMSConfig(whitelistedNameKeywords: ["CUSTOMTP"]))
        let boundID = UUID()

        // Ensure excludedNameKeywords does NOT contain bare "LB" or "FD" (hex MAC safety)
        XCTAssertFalse(driver.linkProfile.excludedNameKeywords.contains("LB"))
        XCTAssertFalse(driver.linkProfile.excludedNameKeywords.contains("FD"))

        // Unbound generic FF00 peripherals MUST return 0
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: UUID(), name: "BLE-UART", rssi: -50, advertisedServiceUUIDs: ["FF00"]), boundPeripheralID: nil), 0)
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: UUID(), name: "SmartBMS", rssi: -50, advertisedServiceUUIDs: ["FF00"]), boundPeripheralID: nil), 0)
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: UUID(), name: "", rssi: -50, advertisedServiceUUIDs: [TianPowerBMSProtocol.serviceUUIDString]), boundPeripheralID: nil), 0)
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: UUID(), name: "HTTP_BMS", rssi: -50, advertisedServiceUUIDs: ["FF00"]), boundPeripheralID: nil), 0)

        // FFE0 / FFF0 without FF00 -> 0 even for TP_* or bound
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: boundID, name: "TP_123456", rssi: -45, advertisedServiceUUIDs: ["FFE0"]), boundPeripheralID: boundID), 0)
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: boundID, name: "TP_123456", rssi: -45, advertisedServiceUUIDs: ["FFF0"]), boundPeripheralID: boundID), 0)

        // Restricted 6E400001* (Nordic / Ninebot NUS) -> 0 even when bound and named TP_*
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: boundID, name: "TP_123456", rssi: -40, advertisedServiceUUIDs: [TianPowerBMSProtocol.excludedNordicNUSServiceUUID]), boundPeripheralID: boundID), 0)
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: boundID, name: "TP_123456", rssi: -40, advertisedServiceUUIDs: [TianPowerBMSProtocol.excludedNinebotNUSServiceUUID]), boundPeripheralID: boundID), 0)

        // Cross-vendor excluded names -> 0 even on FF00 and even when bound
        let excludedNames = [
            "JBD-SP17S", "XIAOXIANG-BMS",
            "JK-B2A8S20P", "JIKONG", "JK_BMS",
            "ANT-BMS", "ANT_20S", "ANTBMS", "ANT",
            "DL-40D63C3223A2", "DL_16S", "DLBMS", "DALY", "DALYBMS",
            "LB", "LB-72182", "LB72182", "LB_01", "LINGBO", "LBMC-072", "X260", "凌博控制器",
            "FARD-72680", "FARDRIVER", "FD-84530", "FD_01", "FD", "YQ-FOC", "YUANQU", "YUNQU", "ControlDM",
            "APT-72400", "APT_FOC", "APTF-01",
            "NINEBOT-GT2", "NB-123", "NB_01", "SEGWAY-P100", "MISCOOTER", "M365-PRO",
            "OPENCAN-01", "SLCAN-BRIDGE", "GVRET"
        ]
        for excluded in excludedNames {
            let p = BLEDiscoveredPeripheral(id: boundID, name: excluded, rssi: -45, advertisedServiceUUIDs: ["FF00"])
            XCTAssertEqual(driver.matchConfidence(for: p, boundPeripheralID: boundID), 0, "Expected 0 for \(excluded)")
        }

        // Valid TianPower names including MAC containing hex "FD" -> 90 on FF00, 80 without FF00
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: UUID(), name: "TP_40D6FD3223A2", rssi: -45, advertisedServiceUUIDs: ["FF00"]), boundPeripheralID: nil), 90)
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: UUID(), name: "TP_16S100A", rssi: -45, advertisedServiceUUIDs: [TianPowerBMSProtocol.serviceUUIDString]), boundPeripheralID: nil), 90)
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: UUID(), name: "TIANPWR-BMS-01", rssi: -45, advertisedServiceUUIDs: ["FF00"]), boundPeripheralID: nil), 90)
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: UUID(), name: "MY_TIANPWR", rssi: -45, advertisedServiceUUIDs: []), boundPeripheralID: nil), 80)
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: UUID(), name: "", rssi: -45, advertisedServiceUUIDs: ["FF00"], localName: "TP_LOCAL01"), boundPeripheralID: nil), 90)
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: UUID(), name: "MyCustomTPPack", rssi: -45, advertisedServiceUUIDs: ["FF00"]), boundPeripheralID: nil), 90)

        // Bound custom-named peripheral on FF00 -> 100
        let customBound = BLEDiscoveredPeripheral(id: boundID, name: "MyBatteryPack", rssi: -45, advertisedServiceUUIDs: ["FF00"])
        XCTAssertEqual(driver.matchConfidence(for: customBound, boundPeripheralID: boundID), 100)
    }

    func testConfigLossyDecodingClampingAndProfileRoundtrip() throws {
        let messyJSON = #"{"autoConnect":false,"pollIntervalMs":999999,"capacityPollEveryNCycles":99,"invertCurrentPolarity":true,"whitelistedNameKeywords":["  tp_custom ","","TP_CUSTOM"],"boundPeripheralName":"  TP_MyPack  "}"#
        let decoded = try JSONDecoder().decode(TianPowerBMSConfig.self, from: Data(messyJSON.utf8))
        XCTAssertFalse(decoded.autoConnect)
        XCTAssertEqual(decoded.pollIntervalMs, 10_000)
        XCTAssertEqual(decoded.capacityPollEveryNCycles, 10)
        XCTAssertTrue(decoded.invertCurrentPolarity)
        XCTAssertEqual(decoded.whitelistedNameKeywords, ["TP_CUSTOM"])
        XCTAssertEqual(decoded.boundPeripheralName, "TP_MyPack")

        let lowBounds = try JSONDecoder().decode(TianPowerBMSConfig.self, from: Data(#"{"pollIntervalMs":10,"capacityPollEveryNCycles":0}"#.utf8))
        XCTAssertEqual(lowBounds.pollIntervalMs, 250)
        XCTAssertEqual(lowBounds.capacityPollEveryNCycles, 1)
        XCTAssertTrue(lowBounds.autoConnect)

        // Legacy/empty JSON defaults
        let emptyJSON = try JSONDecoder().decode(TianPowerBMSConfig.self, from: Data("{}".utf8))
        XCTAssertTrue(emptyJSON.autoConnect)
        XCTAssertEqual(emptyJSON.pollIntervalMs, 2000)
        XCTAssertEqual(emptyJSON.capacityPollEveryNCycles, 3)
        XCTAssertFalse(emptyJSON.invertCurrentPolarity)
        XCTAssertEqual(emptyJSON.whitelistedNameKeywords, [])
        XCTAssertNil(emptyJSON.boundPeripheralName)

        // Profile roundtrip & corrupt fallback
        var profile = VehicleProfile(name: "TP Test", batteryPluginID: TianPowerBMSDriver.pluginID)
        profile.pluginConfigs[TianPowerBMSDriver.pluginID] = decoded.encodedData()
        let driver = TianPowerBMSDriver()
        driver.configure(profile: profile)
        XCTAssertEqual(driver.defaultPollIntervalMs, 10_000)
        XCTAssertEqual(driver.currentConfig.capacityPollEveryNCycles, 10)
        XCTAssertFalse(driver.currentConfig.autoConnect)
        XCTAssertTrue(driver.currentConfig.invertCurrentPolarity)

        XCTAssertNil(TianPowerBMSConfig.decode(from: Data()))
        profile.pluginConfigs[TianPowerBMSDriver.pluginID] = Data([0xFF, 0x00])
        driver.configure(profile: profile)
        XCTAssertEqual(driver.defaultPollIntervalMs, 2000)
        XCTAssertEqual(driver.currentConfig.capacityPollEveryNCycles, 3)
        XCTAssertTrue(driver.currentConfig.autoConnect)
    }

    func testTianPowerParser10000IterationFuzzNeverCrashes() {
        var prng = SeededPRNG(seed: 0x5449_414E_5057_5201)
        var acc = TianPowerBMSFrameAccumulator()
        let driver = TianPowerBMSDriver()
        let guardPolicy = TianPowerBMSCommandGuardPolicy()
        let real83 = Self.makeStatusFrame(
            soc: 88,
            voltageCentiV: 5420,
            ambientDeciC: 245,
            mosfetDeciC: 310,
            currentCentiA: -1450
        )
        let real84 = Self.makeCapacityFrame(
            cellCount: 16,
            designCentiAh: 5000,
            remainingCentiAh: 4400,
            cycles: 64,
            faultHi: 0x8000_0003,
            faultLo: 0x0000_0000
        )

        for i in 0..<10_000 {
            let mode = i % 5
            let rawData: Data
            if mode == 0 {
                // Pure random bytes sliced at non-zero startIndex
                let bytes = prng.nextBytes(count: prng.nextInt(128) + 2)
                rawData = Data(bytes).dropFirst(prng.nextInt(3))
            } else if mode == 1 {
                // Random 0x55 header with 0x83/0x84 or random opcode and arbitrary length
                let cmd: UInt8 = (i % 3 == 0) ? 0x83 : ((i % 3 == 1) ? 0x84 : UInt8(prng.nextInt(256)))
                var bytes: [UInt8] = [0x55, UInt8(prng.nextInt(256)), cmd]
                bytes.append(contentsOf: prng.nextBytes(count: prng.nextInt(40)))
                rawData = Data(bytes)
            } else if mode == 2 {
                // Truncated valid frame with trailing noise
                let base = (i % 2 == 0) ? real83 : real84
                let prefixLen = prng.nextInt(base.count + 1)
                var bytes = Array([UInt8](base).prefix(prefixLen))
                bytes.append(contentsOf: prng.nextBytes(count: prng.nextInt(24)))
                rawData = Data(bytes)
            } else if mode == 3 {
                // Mutated concatenated 0x83 + 0x84 frames sliced at non-zero startIndex
                var combined = [UInt8](real83) + [UInt8](real84)
                if !combined.isEmpty {
                    combined[prng.nextInt(combined.count)] ^= UInt8(1 + prng.nextInt(255))
                }
                let sliceStart = prng.nextInt(min(4, combined.count + 1))
                rawData = Data(combined).dropFirst(sliceStart)
            } else {
                // Structurally valid 20B frame [0x55, .., 0x83|0x84, .., 0xAA] with fuzzed payload
                var frame = prng.nextBytes(count: 20)
                frame[0] = 0x55
                frame[2] = (i % 2 == 0) ? 0x83 : 0x84
                frame[19] = 0xAA
                rawData = Data([0x77] + frame).dropFirst(1)
            }

            _ = TianPowerBMSProtocol.verifyReadRequest(rawData)
            _ = TianPowerBMSProtocol.verifyResponseFraming(rawData)
            _ = TianPowerBMSProtocol.parseFrame(rawData)
            _ = guardPolicy.validateOutbound(rawData, permission: .readOnlyTelemetry)

            let obsList = driver.ingestNotification(
                data: rawData,
                characteristicUUID: "FF01",
                timestamp: Date(),
                uptime: Double(i) * 0.01
            )
            for obs in obsList {
                if let soc = obs.batteryPercent {
                    XCTAssertTrue(soc.isFinite && (0.0...100.0).contains(soc))
                }
                if let v = obs.batteryVoltageVolts {
                    XCTAssertTrue(v.isFinite && (0.5...200.0).contains(v))
                }
                if let curr = obs.lineCurrentAmps {
                    XCTAssertTrue(curr.isFinite)
                }
                if let pwr = obs.powerWatts {
                    XCTAssertTrue(pwr.isFinite)
                }
                if let t = obs.controllerTempC {
                    XCTAssertTrue(t.isFinite && (-45.0...130.0).contains(t))
                }
                if let summary = obs.bmsSummary {
                    if let n = summary.cellCount {
                        XCTAssertTrue((1...32).contains(n))
                    }
                    XCTAssertEqual(summary.faultCode & ~TianPowerBMSProtocol.faultCodeMask, 0)
                }
            }

            let frames = acc.feed(rawData)
            for frame in frames {
                _ = TianPowerBMSProtocol.parseFrame(frame)
            }
            if i % 500 == 0 {
                acc.reset()
                driver.resetSession()
            }
        }
    }
}
