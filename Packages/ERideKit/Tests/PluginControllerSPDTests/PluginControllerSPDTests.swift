// SPDX-License-Identifier: GPL-3.0-or-later

import ERideDomain
import Foundation
import PluginControllerSPD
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

private final class LockedAutoParamCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [AutoSyncedVehicleParams] = []

    func append(_ item: AutoSyncedVehicleParams) {
        lock.withLock { items.append(item) }
    }

    func snapshot() -> [AutoSyncedVehicleParams] {
        lock.withLock { items }
    }
}

final class PluginControllerSPDTests: XCTestCase {
    // Mathematically verified SPD 0A 55 + CRC-16/MODBUS hex vectors
    private let coreForwardHex = "0A 55 10 01 0D 01 52 03 30 00 D5 02 FF 00 A8 02 2A 00 2E A0"
    private let coreRegenHex = "0A 55 10 01 0D 01 58 02 23 00 E6 02 47 FF 90 01 26 00 77 D3"
    private let coreZeroSpeedHighRPMHex = "0A 55 10 01 0D 01 5C FE 00 00 58 02 64 00 C8 00 1E 00 83 F5"
    private let faultTempHex = "0A 55 10 01 07 07 41 00 15 00 02 00 41 59"
    private let statusGearBrakeOnHex = "0A 55 10 01 07 0C 11 00 03 00 48 00 C4 E1"
    private let statusGearBrakeOffHex = "0A 55 10 01 07 0C 01 00 01 00 00 00 F1 C9"
    private let mileageHex = "0A 55 10 01 05 0A 7B 00 D7 11 4E 8B"
    private let infoModel12Hex = "0A 55 10 06 0D 01 48 57 31 32 33 34 35 36 37 38 39 30 BA 22"
    private let infoSoftVersionHex = "0A 55 10 06 07 04 56 31 2E 32 2E 33 DA B4"

    private let writeCmd03Hex = "0A 55 01 03 02 01 00 B9 D4"
    private let writeCmd08Hex = "0A 55 01 08 02 01 05 7B F3"
    private let passwordCmd0BHex = "0A 55 01 0B 04 31 32 33 34 41 6F"
    private let otaCmd0FHex = "0A 55 01 0F 02 AA 55 05 8B"

    // MARK: - Helpers

    private func buildRealtimeReply(featureID: UInt8, words: [UInt16]) -> Data {
        var body: [UInt8] = [
            SPDProtocol.replyDirection,
            SPDProtocol.cmdReadRealtime,
            UInt8((1 + words.count * 2) & 0xFF),
            featureID
        ]
        for word in words {
            body.append(UInt8(word & 0xFF))
            body.append(UInt8((word >> 8) & 0xFF))
        }
        return SPDProtocol.buildFrame(body: body)
    }

    private func buildCoreReply(
        rpm: Int,
        speedKmh: Int,
        voltageVolts: Double,
        busCurrentAmps: Double,
        phaseCurrentAmps: Double,
        mosTempC: Int
    ) -> Data {
        let rpmU = UInt16(bitPattern: Int16(max(-32768, min(32767, rpm))))
        let spdU = UInt16(max(0, min(65535, speedKmh)))
        let voltU = UInt16(max(0, min(65535, Int((voltageVolts * 10.0).rounded()))))
        let busU = UInt16(bitPattern: Int16(max(-32768, min(32767, Int((busCurrentAmps * 10.0).rounded())))))
        let phaseU = UInt16(max(0, min(65535, Int((phaseCurrentAmps * 10.0).rounded()))))
        let mosU = UInt16(bitPattern: Int16(max(-32768, min(32767, mosTempC))))
        return buildRealtimeReply(featureID: 0x01, words: [rpmU, spdU, voltU, busU, phaseU, mosU])
    }

    private func buildInfoReply(featureID: UInt8, asciiText: String) -> Data {
        let ascii = Array(asciiText.utf8)
        var body: [UInt8] = [
            SPDProtocol.replyDirection,
            SPDProtocol.cmdReadInfo,
            UInt8((1 + ascii.count) & 0xFF),
            featureID
        ]
        body.append(contentsOf: ascii)
        return SPDProtocol.buildFrame(body: body)
    }

    private func makeSlice(_ data: Data, prefix: [UInt8] = [0xDE, 0xAD, 0xBE]) -> Data {
        (Data(prefix) + data).dropFirst(prefix.count)
    }

    // MARK: - 1. CRC-16/MODBUS & Read-Only Command Vectors

    func testCRC16ModbusAndReadOnlyCommandVectors() throws {
        XCTAssertEqual(SPDProtocol.buildFrame(body: [0x01, 0x01, 0x02, 0x01, 0x06]), SPDProtocol.cmdRealtimeCore)
        XCTAssertEqual(SPDProtocol.buildFrame(body: [0x01, 0x01, 0x02, 0x07, 0x03]), SPDProtocol.cmdRealtimeFaultTemp)
        XCTAssertEqual(SPDProtocol.buildFrame(body: [0x01, 0x01, 0x02, 0x0A, 0x02]), SPDProtocol.cmdRealtimeMileage)
        XCTAssertEqual(SPDProtocol.buildFrame(body: [0x01, 0x01, 0x02, 0x0C, 0x03]), SPDProtocol.cmdRealtimeStatusGear)
        XCTAssertEqual(SPDProtocol.buildFrame(body: [0x01, 0x06, 0x0C, 0x01]), SPDProtocol.cmdInfoModel)
        XCTAssertEqual(SPDProtocol.buildFrame(body: [0x01, 0x06, 0x08, 0x04]), SPDProtocol.cmdInfoSoftVersion)

        XCTAssertEqual(SPDProtocol.crc16Modbus([], offset: 0, length: 0), 0xFFFF)
        XCTAssertEqual(SPDProtocol.crc16Modbus([0x01, 0x02], offset: 5, length: 2), 0xFFFF)

        let coreData = try XCTUnwrap(SPDProtocol.data(fromHex: coreForwardHex))
        XCTAssertTrue(SPDProtocol.isValidReplyFrame(coreData))
        XCTAssertNotNil(SPDProtocol.parseReplyFrame(coreData))

        // Flip last CRC byte -> must fail CRC validation
        var badBytes = [UInt8](coreData)
        badBytes[badBytes.count - 1] ^= 0x01
        XCTAssertFalse(SPDProtocol.isValidReplyFrame(badBytes))
        XCTAssertNil(SPDProtocol.parseReplyFrame(Data(badBytes)))
    }

    // MARK: - 2. Real-Frame Decoding (Core, Fault/Temp, Status/Gear, Mileage, Info)

    func testDecodeCoreFaultStatusMileageAndDeviceInfoFrames() throws {
        let driver = SPDControllerDriver()
        let collector = LockedAutoParamCollector()
        driver.onAutoParamsDiscovered = { params in
            collector.append(params)
        }

        // Info replies before live telemetry must update model/fw and fire AutoParamSync without emitting bare observations
        let modelData = try XCTUnwrap(SPDProtocol.data(fromHex: infoModel12Hex))
        let fwData = try XCTUnwrap(SPDProtocol.data(fromHex: infoSoftVersionHex))
        XCTAssertTrue(driver.ingestNotification(data: modelData, characteristicUUID: "F1F2", timestamp: Date(), uptime: 1.0).isEmpty)
        XCTAssertTrue(driver.ingestNotification(data: fwData, characteristicUUID: "F1F2", timestamp: Date(), uptime: 1.1).isEmpty)
        // Duplicate info frame must be debounced
        XCTAssertTrue(driver.ingestNotification(data: fwData, characteristicUUID: "F1F2", timestamp: Date(), uptime: 1.2).isEmpty)

        let discovered = collector.snapshot()
        XCTAssertEqual(discovered.count, 2)
        XCTAssertEqual(discovered.last?.controllerModelName, "HW1-2345678-90")
        XCTAssertEqual(discovered.last?.firmwareVersion, "V1.2.3")

        // Core forward realtime frame
        let coreData = try XCTUnwrap(SPDProtocol.data(fromHex: coreForwardHex))
        let obsCore = driver.ingestNotification(data: coreData, characteristicUUID: "F1F2", timestamp: Date(), uptime: 2.0)
        XCTAssertEqual(obsCore.count, 1)
        XCTAssertEqual(obsCore[0].origin.domain, .controller)
        XCTAssertEqual(obsCore[0].origin.pluginID, "controller.spd")
        XCTAssertEqual(obsCore[0].motorRPM, 850)
        XCTAssertEqual(obsCore[0].speedKmh ?? -1, 48.0, accuracy: 0.01)
        XCTAssertEqual(obsCore[0].busVoltageVolts ?? -1, 72.5, accuracy: 0.01)
        XCTAssertEqual(obsCore[0].batteryVoltageVolts ?? -1, 72.5, accuracy: 0.01)
        XCTAssertEqual(obsCore[0].lineCurrentAmps ?? -1, 25.5, accuracy: 0.01)
        XCTAssertEqual(obsCore[0].phaseCurrentAmps ?? -1, 68.0, accuracy: 0.01)
        XCTAssertEqual(obsCore[0].powerWatts ?? -1, 1848.75, accuracy: 0.01)
        XCTAssertEqual(obsCore[0].controllerTempC ?? -1, 42.0, accuracy: 0.01)
        XCTAssertEqual(obsCore[0].powerEvidence?.state, .on)
        XCTAssertEqual(obsCore[0].powerEvidence?.tier, .ignitionSwitched)
        XCTAssertEqual(obsCore[0].controllerSummary?.protocolLabel, "SPD (0A55)")
        XCTAssertEqual(obsCore[0].controllerSummary?.controllerModel, "HW1-2345678-90")
        XCTAssertEqual(obsCore[0].controllerSummary?.firmwareVersion, "V1.2.3")
        XCTAssertEqual(obsCore[0].controllerSummary?.hasFault, false)
        XCTAssertEqual(obsCore[0].controllerSummary?.rawFrameHex, coreForwardHex)
        XCTAssertEqual(obsCore[0].controllerSummary?.validFrames, 4)
        XCTAssertEqual(obsCore[0].controllerSummary?.checksumErrors, 0)

        // Core regen realtime frame
        let regenData = try XCTUnwrap(SPDProtocol.data(fromHex: coreRegenHex))
        let obsRegen = driver.ingestNotification(data: regenData, characteristicUUID: "F1F2", timestamp: Date(), uptime: 2.1)
        XCTAssertEqual(obsRegen.count, 1)
        XCTAssertEqual(obsRegen[0].busVoltageVolts ?? 0, 74.2, accuracy: 0.01)
        XCTAssertEqual(obsRegen[0].lineCurrentAmps ?? 0, -18.5, accuracy: 0.01)
        XCTAssertEqual(obsRegen[0].powerWatts ?? 0, -1372.7, accuracy: 0.05)

        // Fault & motor temp (32-bit fault bitmap 0x00020015 + 65C motor temp)
        let faultData = try XCTUnwrap(SPDProtocol.data(fromHex: faultTempHex))
        let obsFault = driver.ingestNotification(data: faultData, characteristicUUID: "F1F2", timestamp: Date(), uptime: 2.2)
        XCTAssertEqual(obsFault.count, 1)
        XCTAssertEqual(obsFault[0].motorTempC ?? -1, 65.0, accuracy: 0.01)
        XCTAssertEqual(obsFault[0].controllerFaultFlags, 0x0002_0015)
        XCTAssertEqual(obsFault[0].controllerSummary?.hasFault, true)
        XCTAssertEqual(obsFault[0].controllerSummary?.faultSummary, "SPD 故障告警 (0x00020015)")
        // Rolling coherence preserves prior core voltage/speed
        XCTAssertEqual(obsFault[0].busVoltageVolts ?? 0, 74.2, accuracy: 0.01)

        // Status & gear (EBS brake bit 4 set, gear 3, throttle 72%)
        let brakeOnData = try XCTUnwrap(SPDProtocol.data(fromHex: statusGearBrakeOnHex))
        let obsBrakeOn = driver.ingestNotification(data: brakeOnData, characteristicUUID: "F1F2", timestamp: Date(), uptime: 2.3)
        XCTAssertEqual(obsBrakeOn.count, 1)
        XCTAssertEqual(obsBrakeOn[0].controllerGear, 3)
        XCTAssertEqual(obsBrakeOn[0].controllerSummary?.brakeActive, true)
        XCTAssertEqual(obsBrakeOn[0].controllerSummary?.throttleDisplayText, "72%")

        // Status & gear (EBS brake bit 4 clear, gear 1, throttle 0%)
        let brakeOffData = try XCTUnwrap(SPDProtocol.data(fromHex: statusGearBrakeOffHex))
        let obsBrakeOff = driver.ingestNotification(data: brakeOffData, characteristicUUID: "F1F2", timestamp: Date(), uptime: 2.4)
        XCTAssertEqual(obsBrakeOff.count, 1)
        XCTAssertEqual(obsBrakeOff[0].controllerGear, 1)
        XCTAssertEqual(obsBrakeOff[0].controllerSummary?.brakeActive, false)
        XCTAssertEqual(obsBrakeOff[0].controllerSummary?.throttleDisplayText, "0%")

        // Mileage frame counts as valid frame without emitting synthetic telemetry
        let mileageData = try XCTUnwrap(SPDProtocol.data(fromHex: mileageHex))
        let beforeMileageValid = driver.frameStats.validFrames
        XCTAssertTrue(driver.ingestNotification(data: mileageData, characteristicUUID: "F1F2", timestamp: Date(), uptime: 2.5).isEmpty)
        XCTAssertEqual(driver.frameStats.validFrames, beforeMileageValid + 1)

        // Control/error notices (0x05, 0xA5, 0x0C) are ignored cleanly
        for noticeCmd: UInt8 in [SPDProtocol.cmdError05, SPDProtocol.cmdErrorA5, SPDProtocol.cmdPasswordDeleteNotice] {
            let notice = SPDProtocol.buildFrame(body: [SPDProtocol.replyDirection, noticeCmd, 0x02, 0x01, 0x00])
            XCTAssertTrue(driver.ingestNotification(data: notice, characteristicUUID: "F1F2", timestamp: Date(), uptime: 2.6).isEmpty)
        }

        // Nordic UART notify characteristic is defensively rejected
        XCTAssertTrue(driver.ingestNotification(data: coreData, characteristicUUID: "6E400003-B5A3-F393-E0A9-E50E24DCCA9E", timestamp: Date(), uptime: 2.7).isEmpty)

        // requestReSyncAutoParams re-emits cached model/fw
        driver.requestReSyncAutoParams()
        XCTAssertEqual(collector.snapshot().count, 3)
    }

    // MARK: - 3. Model Formatting Edge Cases

    func testModelFormattingEdgeCases() {
        XCTAssertEqual(SPDProtocol.formatControllerModel(Array("HW1234567890".utf8)), "HW1-2345678-90")
        XCTAssertEqual(SPDProtocol.formatControllerModel(Array("HW123456789".utf8)), "HW1-2345678-9")
        XCTAssertEqual(SPDProtocol.formatControllerModel(Array("HW1-2345678-90".utf8)), "HW1-2345678-90")
        XCTAssertEqual(SPDProtocol.formatControllerModel(Array("HW12345678  ".utf8)), "HW12345678")
        XCTAssertEqual(SPDProtocol.formatControllerModel(Array("SPD900\0EXTRA".utf8)), "SPD900")
        XCTAssertNil(SPDProtocol.formatControllerModel(Array("HW".utf8)))
        XCTAssertNil(SPDProtocol.formatControllerModel([0x00, 0x41, 0x42, 0x43]))
    }

    // MARK: - 4. Physical Bounds & Sentinel Sanitization

    func testPhysicalBoundsAndSentinelSanitization() {
        // Out-of-bounds voltage (< 10V and > 320V / 0xFFFF)
        XCTAssertNil(SPDProtocol.parseReplyFrame(buildCoreReply(rpm: 500, speedKmh: 30, voltageVolts: 9.5, busCurrentAmps: 10, phaseCurrentAmps: 20, mosTempC: 35)))
        XCTAssertNil(SPDProtocol.parseReplyFrame(buildCoreReply(rpm: 500, speedKmh: 30, voltageVolts: 350.0, busCurrentAmps: 10, phaseCurrentAmps: 20, mosTempC: 35)))
        XCTAssertNil(SPDProtocol.parseReplyFrame(buildRealtimeReply(featureID: 0x01, words: [500, 30, 0xFFFF, 100, 200, 35])))

        // Out-of-bounds bus current, RPM, speed, MOS temp, Int16.min
        XCTAssertNil(SPDProtocol.parseReplyFrame(buildCoreReply(rpm: 500, speedKmh: 30, voltageVolts: 72.0, busCurrentAmps: 1600.0, phaseCurrentAmps: 20, mosTempC: 35)))
        XCTAssertNil(SPDProtocol.parseReplyFrame(buildCoreReply(rpm: 26_000, speedKmh: 30, voltageVolts: 72.0, busCurrentAmps: 10, phaseCurrentAmps: 20, mosTempC: 35)))
        XCTAssertNil(SPDProtocol.parseReplyFrame(buildCoreReply(rpm: -32768, speedKmh: 30, voltageVolts: 72.0, busCurrentAmps: 10, phaseCurrentAmps: 20, mosTempC: 35)))
        XCTAssertNil(SPDProtocol.parseReplyFrame(buildCoreReply(rpm: 500, speedKmh: 305, voltageVolts: 72.0, busCurrentAmps: 10, phaseCurrentAmps: 20, mosTempC: 35)))
        XCTAssertNil(SPDProtocol.parseReplyFrame(buildCoreReply(rpm: 500, speedKmh: 30, voltageVolts: 72.0, busCurrentAmps: 10, phaseCurrentAmps: 20, mosTempC: 230)))
        XCTAssertNil(SPDProtocol.parseReplyFrame(buildCoreReply(rpm: 500, speedKmh: 30, voltageVolts: 72.0, busCurrentAmps: 10, phaseCurrentAmps: 20, mosTempC: -60)))

        // Phase current sentinel 0xFFFF (6553.5A > 3200A) is sanitized to nil without discarding valid core fields
        let phaseSentinel = buildRealtimeReply(featureID: 0x01, words: [600, 40, 720, 150, 0xFFFF, 40])
        if case .realtimeCore(let core)? = SPDProtocol.parseReplyFrame(phaseSentinel)?.packet {
            XCTAssertNil(core.phaseCurrentAmps)
            XCTAssertEqual(core.controllerSpeedKmh, 40)
            XCTAssertEqual(core.busVoltageVolts, 72.0, accuracy: 0.01)
        } else {
            XCTFail("Expected core frame with nil phase current")
        }

        // Fault/temp sentinel motor temp (Int16.min = 0x8000) sanitized to nil, fault bits preserved
        let tempSentinel = buildRealtimeReply(featureID: 0x07, words: [0x8000, 0x0004, 0x0001])
        if case .realtimeFaultTemp(let reading)? = SPDProtocol.parseReplyFrame(tempSentinel)?.packet {
            XCTAssertNil(reading.motorTempC)
            XCTAssertEqual(reading.faultFlags, 0x0001_0004)
        } else {
            XCTFail("Expected fault/temp frame")
        }

        // Status/gear sentinel gear & throttle (0xFFFF) sanitized to nil, brake bit preserved
        let statusSentinel = buildRealtimeReply(featureID: 0x0C, words: [0x0010, 0xFFFF, 0xFFFF])
        if case .realtimeStatusGear(let reading)? = SPDProtocol.parseReplyFrame(statusSentinel)?.packet {
            XCTAssertTrue(reading.brakeActive)
            XCTAssertNil(reading.gear)
            XCTAssertNil(reading.throttlePercent)
        } else {
            XCTFail("Expected status/gear frame")
        }
    }

    // MARK: - 5. Hybrid Native-vs-RPM Speed Logic & Non-Compounding Recompute

    func testHybridSpeedCalculationAndNonCompoundingRecompute() throws {
        // Default: uses native controller speed * speedCalibrationFactor
        let calDefault = CalibrationSpec(
            circumferenceMeters: 1.42,
            speedCalibrationFactor: 1.05,
            manualOverrideCircumference: false,
            manualOverrideGearRatio: false,
            gearRatio: 1.0
        )
        let native = SPDProtocol.computeSpeed(rawRPM: 850, controllerSpeedKmh: 48, calibration: calDefault)
        XCTAssertEqual(native.motorRPM, 850)
        XCTAssertEqual(native.speedKmh, 50.4, accuracy: 0.001)

        // Stationary low-RPM (< 60) with native speed == 0 stays 0.0
        let lowRPM = SPDProtocol.computeSpeed(rawRPM: -59, controllerSpeedKmh: 0, calibration: calDefault)
        XCTAssertEqual(lowRPM.motorRPM, 59)
        XCTAssertEqual(lowRPM.speedKmh, 0.0, accuracy: 0.001)

        // Fallback when ctrlSpeedKmh == 0 && abs(rawRPM) >= 60 (mid-drive or unconfigured speed table)
        let fallbackRPM = SPDProtocol.computeSpeed(rawRPM: -420, controllerSpeedKmh: 0, calibration: calDefault)
        let expectedFallback = (420.0 * 1.42 * 60.0 / 1000.0) * 1.05
        XCTAssertEqual(fallbackRPM.motorRPM, 420)
        XCTAssertEqual(fallbackRPM.speedKmh, expectedFallback, accuracy: 0.01)

        // Fallback when manualOverrideCircumference == true
        var calManualCirc = calDefault
        calManualCirc.manualOverrideCircumference = true
        let manualCircSpeed = SPDProtocol.computeSpeed(rawRPM: 500, controllerSpeedKmh: 48, calibration: calManualCirc)
        let expectedManualCirc = (500.0 * 1.42 * 60.0 / 1000.0) * 1.05
        XCTAssertEqual(manualCircSpeed.speedKmh, expectedManualCirc, accuracy: 0.01)

        // Fallback when manualOverrideGearRatio == true
        var calManualGear = calDefault
        calManualGear.manualOverrideGearRatio = true
        calManualGear.gearRatio = 4.0
        let manualGearSpeed = SPDProtocol.computeSpeed(rawRPM: 2000, controllerSpeedKmh: 48, calibration: calManualGear)
        let expectedManualGear = ((2000.0 / 4.0) * 1.42 * 60.0 / 1000.0) * 1.05
        XCTAssertEqual(manualGearSpeed.speedKmh, expectedManualGear, accuracy: 0.01)

        // Int.min does not overflow/trap
        let minIntSpeed = SPDProtocol.computeSpeed(rawRPM: Int.min, controllerSpeedKmh: 20, calibration: calDefault)
        XCTAssertEqual(minIntSpeed.motorRPM, 25_000)
        XCTAssertTrue(minIntSpeed.speedKmh.isFinite)

        // Driver integration: zero-speed high-RPM frame & non-compounding recompute across repeated calibration edits
        let driver = SPDControllerDriver()
        var profile = VehicleProfile.template(
            name: "SPD Test",
            controllerPluginID: SPDControllerDriver.pluginID,
            calibration: CalibrationSpec(circumferenceMeters: 1.50, speedCalibrationFactor: 1.0)
        )
        driver.configure(profile: profile, secret: nil)

        // Before live telemetry, recompute returns nil
        XCTAssertNil(driver.recomputeDerivedObservationIfPossible(timestamp: Date(), uptime: 1.0))

        let coreData = try XCTUnwrap(SPDProtocol.data(fromHex: coreForwardHex))
        let obs1 = driver.ingestNotification(data: coreData, characteristicUUID: "F1F2", timestamp: Date(), uptime: 2.0)
        XCTAssertEqual(obs1.first?.speedKmh ?? 0, 48.0, accuracy: 0.01)

        // Edit speedCalibrationFactor multiple times -> must NEVER compound
        profile.calibration.speedCalibrationFactor = 1.10
        driver.configure(profile: profile, secret: nil)
        let recomputed1 = try XCTUnwrap(driver.recomputeDerivedObservationIfPossible(timestamp: Date(), uptime: 2.1))
        XCTAssertEqual(recomputed1.speedKmh ?? 0, 52.8, accuracy: 0.01)

        profile.calibration.speedCalibrationFactor = 0.90
        driver.configure(profile: profile, secret: nil)
        let recomputed2 = try XCTUnwrap(driver.recomputeDerivedObservationIfPossible(timestamp: Date(), uptime: 2.2))
        XCTAssertEqual(recomputed2.speedKmh ?? 0, 43.2, accuracy: 0.01)

        profile.calibration.speedCalibrationFactor = 1.00
        driver.configure(profile: profile, secret: nil)
        let recomputed3 = try XCTUnwrap(driver.recomputeDerivedObservationIfPossible(timestamp: Date(), uptime: 2.3))
        XCTAssertEqual(recomputed3.speedKmh ?? 0, 48.0, accuracy: 0.01)

        // Feed zero-speed high-RPM frame (-420 RPM, ctrlSpeed=0) -> RPM fallback kicks in automatically
        let zeroSpdData = try XCTUnwrap(SPDProtocol.data(fromHex: coreZeroSpeedHighRPMHex))
        let obsFallback = driver.ingestNotification(data: zeroSpdData, characteristicUUID: "F1F2", timestamp: Date(), uptime: 2.4)
        XCTAssertEqual(obsFallback.first?.motorRPM, 420)
        XCTAssertEqual(obsFallback.first?.speedKmh ?? 0, 420.0 * 1.50 * 60.0 / 1000.0, accuracy: 0.01)

        // resetSession clears live telemetry so recompute returns nil (never resurrects stale readings)
        driver.resetSession()
        XCTAssertNil(driver.recomputeDerivedObservationIfPossible(timestamp: Date(), uptime: 3.0))
    }

    // MARK: - 6. Handshake, Weighted Poll Rotation & Adaptive Cadence

    func testWeightedPollRotationAdaptiveCadenceAndHandshake() {
        let driver = SPDControllerDriver()

        let handshake = driver.initialHandshakeFrames()
        XCTAssertEqual(handshake.count, 3)
        XCTAssertEqual(handshake[0].data, SPDProtocol.cmdInfoModel)
        XCTAssertEqual(handshake[0].delayAfterMs, 120)
        XCTAssertEqual(handshake[1].data, SPDProtocol.cmdInfoSoftVersion)
        XCTAssertEqual(handshake[1].delayAfterMs, 120)
        XCTAssertEqual(handshake[2].data, SPDProtocol.cmdRealtimeCore)
        XCTAssertEqual(handshake[2].delayAfterMs, 0)

        // Wait 250ms after connect before starting poll loop
        let tooEarly = driver.nextPollPlan(
            speedKmh: 20.0,
            powerWatts: 500.0,
            nowUptime: 10.20,
            connectedAtUptime: 10.00,
            lastRealtimeUptime: nil,
            lastWriteUptime: nil
        )
        XCTAssertTrue(tooEarly.frames.isEmpty)

        // Weighted poll rotation at moving speed (>= 3 km/h) -> 100ms cadence
        let expectedRotation: [Data] = [
            SPDProtocol.cmdRealtimeCore,
            SPDProtocol.cmdRealtimeStatusGear,
            SPDProtocol.cmdRealtimeCore,
            SPDProtocol.cmdRealtimeFaultTemp,
            SPDProtocol.cmdRealtimeCore
        ]
        var now: TimeInterval = 10.30
        var lastWrite: TimeInterval?
        for expected in expectedRotation {
            let plan = driver.nextPollPlan(
                speedKmh: 25.0,
                powerWatts: 600.0,
                nowUptime: now,
                connectedAtUptime: 10.00,
                lastRealtimeUptime: now - 0.05,
                lastWriteUptime: lastWrite
            )
            XCTAssertEqual(plan.frames.count, 1)
            XCTAssertEqual(plan.frames[0].data, expected)
            XCTAssertEqual(plan.nextPollIntervalMs, 100)
            lastWrite = now
            // Verify 100ms rate gate blocks at +0.05s
            let gated = driver.nextPollPlan(
                speedKmh: 25.0,
                powerWatts: 600.0,
                nowUptime: now + 0.05,
                connectedAtUptime: 10.00,
                lastRealtimeUptime: now,
                lastWriteUptime: lastWrite
            )
            XCTAssertTrue(gated.frames.isEmpty)
            now += 0.10
        }

        // Stationary idle (< 3 km/h after receiving realtime) -> 250ms cadence
        let idleGated = driver.nextPollPlan(
            speedKmh: 1.5,
            powerWatts: 0.0,
            nowUptime: (lastWrite ?? 11.0) + 0.15,
            connectedAtUptime: 10.00,
            lastRealtimeUptime: lastWrite,
            lastWriteUptime: lastWrite
        )
        XCTAssertTrue(idleGated.frames.isEmpty)

        let idleReady = driver.nextPollPlan(
            speedKmh: 0.0,
            powerWatts: 0.0,
            nowUptime: (lastWrite ?? 11.0) + 0.25,
            connectedAtUptime: 10.00,
            lastRealtimeUptime: lastWrite,
            lastWriteUptime: lastWrite
        )
        XCTAssertEqual(idleReady.frames.count, 1)
        XCTAssertEqual(idleReady.frames[0].data, SPDProtocol.cmdRealtimeStatusGear)
        XCTAssertEqual(idleReady.nextPollIntervalMs, 250)
    }

    // MARK: - 7. onWriteModeFlipped Recovery

    func testOnWriteModeFlippedResetsAccumulatorAndCursor() throws {
        let driver = SPDControllerDriver()
        XCTAssertTrue(driver.supportsWriteModeAutoFlip)
        XCTAssertEqual(driver.extraHandshakeGraceSeconds, 2.0, accuracy: 0.001)

        // Advance cursor once so next would be cmdRealtimeStatusGear
        let firstPoll = driver.nextPollPlan(
            speedKmh: 20.0,
            powerWatts: nil,
            nowUptime: 10.50,
            connectedAtUptime: 10.00,
            lastRealtimeUptime: nil,
            lastWriteUptime: nil
        )
        XCTAssertEqual(firstPoll.frames.first?.data, SPDProtocol.cmdRealtimeCore)

        // Feed truncated garbage header into accumulator
        _ = driver.ingestNotification(data: Data([0x0A, 0x55, 0x10, 0x01, 0x0D]), characteristicUUID: "F1F2", timestamp: Date(), uptime: 10.60)

        // Trigger write-mode flip recovery
        let replay = driver.onWriteModeFlipped(uptime: 11.0)
        XCTAssertEqual(replay, driver.initialHandshakeFrames())

        // Cursor must be back at index 0 (cmdRealtimeCore)
        let afterFlipPoll = driver.nextPollPlan(
            speedKmh: 20.0,
            powerWatts: nil,
            nowUptime: 11.50,
            connectedAtUptime: 10.00,
            lastRealtimeUptime: nil,
            lastWriteUptime: 11.30
        )
        XCTAssertEqual(afterFlipPoll.frames.first?.data, SPDProtocol.cmdRealtimeCore)

        // Accumulator must cleanly decode next valid frame without prior partial-byte corruption
        let coreData = try XCTUnwrap(SPDProtocol.data(fromHex: coreForwardHex))
        let obs = driver.ingestNotification(data: coreData, characteristicUUID: "F1F2", timestamp: Date(), uptime: 11.60)
        XCTAssertEqual(obs.count, 1)
        XCTAssertEqual(obs[0].motorRPM, 850)
        XCTAssertEqual(driver.frameStats.checksumErrors, 0)
    }

    // MARK: - 8. Accumulator Splits, Coalescing, Embedded Sync & Overflow

    func testAccumulatorMTUSplitsCoalescedEmbeddedSyncAndOverflow() throws {
        let coreData = try XCTUnwrap(SPDProtocol.data(fromHex: coreForwardHex))
        let faultData = try XCTUnwrap(SPDProtocol.data(fromHex: faultTempHex))
        let statusData = try XCTUnwrap(SPDProtocol.data(fromHex: statusGearBrakeOnHex))

        // 1-byte MTU split
        var acc1 = SPDFrameAccumulator()
        var decoded1: [[UInt8]] = []
        for byte in [UInt8](coreData) {
            let res = acc1.feed(Data([byte]))
            decoded1.append(contentsOf: res.frames)
        }
        XCTAssertEqual(decoded1.count, 1)
        XCTAssertEqual(decoded1[0], [UInt8](coreData))
        XCTAssertEqual(acc1.validFrames, 1)
        XCTAssertEqual(acc1.checksumErrors, 0)

        // Coalesced 3-frame burst + noisy prefix + bad CRC frame + trailing valid frame
        var badFrame = [UInt8](faultData)
        badFrame[badFrame.count - 1] ^= 0xFF
        var combined = Data([0xFF, 0x00, 0x0A, 0x99])
        combined.append(Data(badFrame))
        combined.append(coreData)
        combined.append(faultData)
        combined.append(statusData)

        var acc2 = SPDFrameAccumulator()
        let res2 = acc2.feed(combined)
        XCTAssertEqual(res2.frames.count, 3)
        XCTAssertEqual(acc2.validFrames, 3)
        XCTAssertGreaterThanOrEqual(acc2.checksumErrors, 1)

        // Embedded 0A 55 inside payload (e.g. RPM word = 0x550A = 21770) must not break framing
        let embeddedSyncFrame = buildRealtimeReply(featureID: 0x01, words: [0x550A, 45, 720, 120, 300, 35])
        var acc3 = SPDFrameAccumulator()
        let res3 = acc3.feed(embeddedSyncFrame)
        XCTAssertEqual(res3.frames.count, 1)
        XCTAssertEqual(res3.frames[0], [UInt8](embeddedSyncFrame))

        // Overflow > 1024B bounded cleanly and resyncs on trailing valid frame
        var acc4 = SPDFrameAccumulator(maxBufferBytes: 1024)
        var overflowChunk = Data(repeating: 0xEE, count: 1400)
        overflowChunk.append(coreData)
        let res4 = acc4.feed(overflowChunk)
        XCTAssertEqual(res4.frames.count, 1)
        XCTAssertEqual(res4.frames[0], [UInt8](coreData))
        XCTAssertGreaterThan(res4.droppedBytes, 1000)
    }

    // MARK: - 9. Non-Zero startIndex Data.dropFirst(...) Slice Safety

    func testNonZeroStartIndexDataSliceSafety() throws {
        let coreData = try XCTUnwrap(SPDProtocol.data(fromHex: coreForwardHex))
        let slicedCore = makeSlice(coreData)
        XCTAssertGreaterThan(slicedCore.startIndex, 0)

        XCTAssertTrue(SPDProtocol.isValidReplyFrame(slicedCore))
        XCTAssertNotNil(SPDProtocol.parseReplyFrame(slicedCore))
        XCTAssertEqual(SPDProtocol.crc16Modbus(makeSlice(Data([0x01, 0x01, 0x02, 0x01, 0x06]))), 0x6E38)

        var acc = SPDFrameAccumulator()
        let accRes = acc.feed(slicedCore)
        XCTAssertEqual(accRes.frames.count, 1)

        let driver = SPDControllerDriver()
        let obs = driver.ingestNotification(data: slicedCore, characteristicUUID: "F1F2", timestamp: Date(), uptime: 5.0)
        XCTAssertEqual(obs.count, 1)
        XCTAssertEqual(obs[0].motorRPM, 850)

        let guardPolicy = SPDCommandGuardPolicy()
        let slicedCmd = makeSlice(SPDProtocol.cmdRealtimeCore)
        XCTAssertGreaterThan(slicedCmd.startIndex, 0)
        XCTAssertEqual(guardPolicy.validateOutbound(slicedCmd, permission: .readOnlyTelemetry), .allowed)

        let cfgData = try XCTUnwrap(SPDVehicleConfig(autoConnect: false, isAlwaysPowered: true).encodedData())
        let slicedCfg = makeSlice(cfgData)
        XCTAssertGreaterThan(slicedCfg.startIndex, 0)
        let decodedCfg = try XCTUnwrap(SPDVehicleConfig.decode(from: slicedCfg))
        XCTAssertEqual(decodedCfg.autoConnect, false)
        XCTAssertEqual(decodedCfg.isAlwaysPowered, true)
    }

    // MARK: - 10. CommandGuardPolicy Fail-Closed Matrix

    func testCommandGuardPolicyRejectionMatrix() throws {
        let policy = SPDCommandGuardPolicy()
        let allowedCommands: [Data] = [
            SPDProtocol.cmdRealtimeCore,
            SPDProtocol.cmdRealtimeFaultTemp,
            SPDProtocol.cmdRealtimeMileage,
            SPDProtocol.cmdRealtimeStatusGear,
            SPDProtocol.cmdInfoModel,
            SPDProtocol.cmdInfoSoftVersion
        ]

        // Every whitelisted read-only command allowed ONLY under .readOnlyTelemetry
        for cmd in allowedCommands {
            XCTAssertEqual(policy.validateOutbound(cmd, permission: .readOnlyTelemetry), .allowed)
            XCTAssertFalse(policy.validateOutbound(cmd, permission: .whitelistedDisplayControl).isAllowed)
            XCTAssertFalse(policy.validateOutbound(cmd, permission: .explicitUserPairing).isAllowed)
        }

        // Write (0x03 / 0x08), password (0x0B), OTA (0x0F) with valid CRCs MUST be rejected
        for forbiddenHex in [writeCmd03Hex, writeCmd08Hex, passwordCmd0BHex, otaCmd0FHex] {
            let frame = try XCTUnwrap(SPDProtocol.data(fromHex: forbiddenHex))
            XCTAssertFalse(policy.validateOutbound(frame, permission: .readOnlyTelemetry).isAllowed)
        }

        // Wrong direction (reply 0x10) rejected
        let replyFrame = try XCTUnwrap(SPDProtocol.data(fromHex: coreForwardHex))
        XCTAssertFalse(policy.validateOutbound(replyFrame, permission: .readOnlyTelemetry).isAllowed)

        // Bad CRC rejected
        var badCRC = [UInt8](SPDProtocol.cmdRealtimeCore)
        badCRC[badCRC.count - 1] ^= 0x80
        XCTAssertFalse(policy.validateOutbound(Data(badCRC), permission: .readOnlyTelemetry).isAllowed)

        // Bad header, empty, truncated, oversized rejected
        XCTAssertFalse(policy.validateOutbound(Data(), permission: .readOnlyTelemetry).isAllowed)
        XCTAssertFalse(policy.validateOutbound(Data([0xAA, 0x55, 0x01, 0x01, 0x02, 0x01, 0x06, 0x38, 0x6E]), permission: .readOnlyTelemetry).isAllowed)
        XCTAssertFalse(policy.validateOutbound(Data([0x0A, 0x55, 0x01, 0x01, 0x02, 0x01, 0x06]), permission: .readOnlyTelemetry).isAllowed)

        // Unsupported 0x01 / 0x06 sub-commands even with valid CRC rejected
        let unknownRT = SPDProtocol.buildFrame(body: [0x01, 0x01, 0x02, 0x01, 0x09])
        let unknownInfo = SPDProtocol.buildFrame(body: [0x01, 0x06, 0x08, 0x09])
        XCTAssertFalse(policy.validateOutbound(unknownRT, permission: .readOnlyTelemetry).isAllowed)
        XCTAssertFalse(policy.validateOutbound(unknownInfo, permission: .readOnlyTelemetry).isAllowed)
    }

    // MARK: - 11. matchConfidence & Cross-Vendor Collision Matrix

    func testMatchConfidenceAndCrossVendorCollisionMatrix() {
        let driver = SPDControllerDriver()
        let boundID = UUID()

        // Bound peripheral -> 100
        let bound = BLEDiscoveredPeripheral(id: boundID, name: "HW_8899", rssi: -55, advertisedServiceUUIDs: ["F1F0"])
        XCTAssertEqual(driver.matchConfidence(for: bound, boundPeripheralID: boundID), 100)

        // F1F0 + matching SPD/Hobbywing name -> 95
        for spdName in ["HW_1234", "HW-FOC", "SPD-72100", "SPD_80A", "Hobbywing", "好盈控制器", "My SPD Ctrl", "SPD72100", "HW_FD01LB"] {
            let p = BLEDiscoveredPeripheral(id: UUID(), name: spdName, rssi: -60, advertisedServiceUUIDs: ["F1F0"])
            XCTAssertEqual(driver.matchConfidence(for: p, boundPeripheralID: nil), 95, "Expected 95 for \(spdName)")
        }

        // F1F0 alone (unnamed) -> 85
        let f1f0Only = BLEDiscoveredPeripheral(id: UUID(), name: "", rssi: -60, advertisedServiceUUIDs: [SPDProtocol.primaryServiceUUIDString])
        XCTAssertEqual(driver.matchConfidence(for: f1f0Only, boundPeripheralID: nil), 85)

        // Name alone on FFE0 -> 85
        let nameOnly = BLEDiscoveredPeripheral(id: UUID(), name: "HW_2026", rssi: -60, advertisedServiceUUIDs: ["FFE0"])
        XCTAssertEqual(driver.matchConfidence(for: nameOnly, boundPeripheralID: nil), 85)

        // Generic unnamed or unrelated FFE0 / FFF0 / FF00 -> MUST be 0
        for svc in ["FFE0", "FFF0", "FF00"] {
            let unnamed = BLEDiscoveredPeripheral(id: UUID(), name: "", rssi: -55, advertisedServiceUUIDs: [svc])
            XCTAssertEqual(driver.matchConfidence(for: unnamed, boundPeripheralID: nil), 0)
            let generic = BLEDiscoveredPeripheral(id: UUID(), name: "BT-05", rssi: -55, advertisedServiceUUIDs: [svc])
            XCTAssertEqual(driver.matchConfidence(for: generic, boundPeripheralID: nil), 0)
        }

        // Non-word-boundary substrings containing SPD-like letters -> 0
        for nonMatch in ["DISPLAY-01", "HOSPITAL-BLE", "MYSPD", "SPEEDOMETER"] {
            let p = BLEDiscoveredPeripheral(id: UUID(), name: nonMatch, rssi: -55, advertisedServiceUUIDs: ["FFE0"])
            XCTAssertEqual(driver.matchConfidence(for: p, boundPeripheralID: nil), 0, "Expected 0 for \(nonMatch)")
        }

        // Restricted Nordic / Ninebot NUS 6E400001* -> MUST be 0 even with HW_ name or bound ID
        let nusBound = BLEDiscoveredPeripheral(
            id: boundID,
            name: "HW_FAKE",
            rssi: -50,
            advertisedServiceUUIDs: [SPDProtocol.excludedNordicNUSServiceUUID, "F1F0"]
        )
        XCTAssertEqual(driver.matchConfidence(for: nusBound, boundPeripheralID: boundID), 0)

        // All other 7 controllers, 9 BMS, vehicle heads, Huawei/Honor/Apple -> MUST be 0 even if advertising F1F0
        let excludedNames = [
            "Ninebot-F90", "Segway-GT2", "Zeeho-AE8", "Yadea-G5", "M365-Pro", "OpenCAN-1",
            "Lingbo-FOC", "LBMC_072182", "凌博控制器",
            "FarDriver-ND72360", "FARD_01", "Yuanqu-72", "ControlDM-1",
            "APT-F80", "Anpei-01", "安沛电控",
            "Yanxin-01", "雁鑫FOC", "VITMC_88", "BLE_VIT_02",
            "SUNIU_72V", "速牛控制器",
            "AUSI-96", "APT-AUSI",
            "BST-72500", "BST_FOC", "BlueStone", "蓝石控制器",
            "ANT-BMS-24S", "ANT@1234", "ANTBLE_01",
            "DALY-BMS", "DL-24S100A", "DLBMS",
            "JBD-SP24S", "XiaoXiangBMS",
            "JK-BD6A20S", "JIKONG-BMS",
            "Lanbao-BMS", "BLUEBABE-01", "Luxing-BMS", "TianPower-BMS", "TIANPWR-01", "TPBMS-01",
            "Xiaoha-BLE", "Yanyang-BMS", "YY-BMS", "YY_24S", "YYBMS-01", "彦阳BMS",
            "HUAWEI Watch GT", "HONOR Band 9", "Apple Watch", "AirPods Pro", "HBB-01", "LEDDMX-02"
        ]
        for excluded in excludedNames {
            let p = BLEDiscoveredPeripheral(id: UUID(), name: excluded, rssi: -55, advertisedServiceUUIDs: ["F1F0"])
            XCTAssertEqual(driver.matchConfidence(for: p, boundPeripheralID: nil), 0, "Excluded device must score 0: \(excluded)")
        }
    }

    // MARK: - 12. BLELinkProfile, Capabilities, Always-Powered & Config

    func testBLELinkProfileCapabilitiesAlwaysPoweredAndConfig() throws {
        let cfg = SPDVehicleConfig(
            autoConnect: false,
            isAlwaysPowered: true,
            whitelistedNameKeywords: [" custom_spd ", "CUSTOM_SPD"],
            boundPeripheralName: " HW_1234 "
        )
        XCTAssertEqual(cfg.whitelistedNameKeywords, ["CUSTOM_SPD"])
        XCTAssertEqual(cfg.boundPeripheralName, "HW_1234")

        let driver = SPDControllerDriver(config: cfg)
        XCTAssertEqual(driver.autoConnectEnabled, false)

        let caps = driver.capabilities
        XCTAssertEqual(caps.supportsAutoParamSync, false)
        XCTAssertEqual(caps.usesPolePairsForSpeed, false)
        XCTAssertEqual(caps.usesWheelGeometryForSpeed, true)
        XCTAssertEqual(caps.supportsSpeedCalibrationFactor, true)
        XCTAssertEqual(caps.passwordPolicy, .none)
        XCTAssertEqual(caps.usesRandomAddressPerBoot, true)

        let link = driver.linkProfile
        XCTAssertEqual(link.slotID, .controller)
        XCTAssertEqual(link.pluginID, "controller.spd")
        XCTAssertEqual(link.serviceUUIDs, [SPDProtocol.primaryServiceUUIDString])
        XCTAssertEqual(link.notifyCharacteristicUUIDs, [SPDProtocol.notifyF1F2UUIDString])
        XCTAssertEqual(link.writeCharacteristicUUIDs, [SPDProtocol.writeF1F1UUIDString])
        XCTAssertEqual(link.usesRandomAddressPerBoot, true)
        XCTAssertEqual(link.isAlwaysPowered, true)
        XCTAssertTrue(link.excludedServiceUUIDs.contains(SPDProtocol.excludedNordicNUSServiceUUID))
        XCTAssertEqual(link.additionalChannels.count, 5)
        XCTAssertEqual(link.additionalChannels[0], BLEGATTChannel(
            serviceUUID: SPDProtocol.primaryServiceUUIDString,
            writeCharacteristicUUID: SPDProtocol.notifyF1F2UUIDString,
            notifyCharacteristicUUID: SPDProtocol.writeF1F1UUIDString
        ))
        XCTAssertEqual(link.additionalChannels[1], BLEGATTChannel(
            serviceUUID: SPDProtocol.ffe0ServiceUUIDString,
            writeCharacteristicUUID: SPDProtocol.ffe2CharacteristicUUIDString,
            notifyCharacteristicUUID: SPDProtocol.ffe1CharacteristicUUIDString
        ))
        XCTAssertEqual(link.additionalChannels[2], BLEGATTChannel(
            serviceUUID: SPDProtocol.ffe0ServiceUUIDString,
            writeCharacteristicUUID: SPDProtocol.ffe1CharacteristicUUIDString,
            notifyCharacteristicUUID: SPDProtocol.ffe1CharacteristicUUIDString
        ))
        XCTAssertEqual(link.additionalChannels[3], BLEGATTChannel(
            serviceUUID: SPDProtocol.fff0ServiceUUIDString,
            writeCharacteristicUUID: SPDProtocol.fff2CharacteristicUUIDString,
            notifyCharacteristicUUID: SPDProtocol.fff1CharacteristicUUIDString
        ))
        XCTAssertEqual(link.additionalChannels[4], BLEGATTChannel(
            serviceUUID: SPDProtocol.ff00ServiceUUIDString,
            writeCharacteristicUUID: SPDProtocol.ff02CharacteristicUUIDString,
            notifyCharacteristicUUID: SPDProtocol.ff01CharacteristicUUIDString
        ))

        // Always-powered idle vs motion PowerEvidence
        let idleFrame = buildCoreReply(rpm: 0, speedKmh: 0, voltageVolts: 72.0, busCurrentAmps: 0.1, phaseCurrentAmps: 0, mosTempC: 28)
        let obsIdle = driver.ingestNotification(data: idleFrame, characteristicUUID: "F1F2", timestamp: Date(), uptime: 1.0)
        XCTAssertEqual(obsIdle.first?.powerEvidence?.tier, .motionDerived)
        XCTAssertEqual(obsIdle.first?.powerEvidence?.state, .off)

        let movingFrame = try XCTUnwrap(SPDProtocol.data(fromHex: coreForwardHex))
        let obsMoving = driver.ingestNotification(data: movingFrame, characteristicUUID: "F1F2", timestamp: Date(), uptime: 1.1)
        XCTAssertEqual(obsMoving.first?.powerEvidence?.tier, .motionDerived)
        XCTAssertEqual(obsMoving.first?.powerEvidence?.state, .on)

        // Lossy JSON decoding tolerates wrong field types without throwing
        let corruptJSON = Data(#"{"autoConnect":"oops","isAlwaysPowered":true,"whitelistedNameKeywords":123}"#.utf8)
        let lossy = try XCTUnwrap(SPDVehicleConfig.decode(from: corruptJSON))
        XCTAssertEqual(lossy.autoConnect, true)
        XCTAssertEqual(lossy.isAlwaysPowered, true)
        XCTAssertEqual(lossy.whitelistedNameKeywords, [])
    }

    // MARK: - 13. Deterministic 10,000-Iteration Fuzz Test

    func testDeterministic10000IterationFuzz() {
        var rng = SeededPRNG(seed: 0x50D0_2026_F1F0_0A55)
        let driver = SPDControllerDriver()
        let policy = SPDCommandGuardPolicy()
        var acc = SPDFrameAccumulator(maxBufferBytes: 1024)

        let seedFrames: [[UInt8]] = [
            [UInt8](buildCoreReply(rpm: 900, speedKmh: 45, voltageVolts: 72.0, busCurrentAmps: 20.0, phaseCurrentAmps: 50.0, mosTempC: 40)),
            [UInt8](buildRealtimeReply(featureID: 0x07, words: [55, 0x0001, 0x0000])),
            [UInt8](buildRealtimeReply(featureID: 0x0C, words: [0x0010, 2, 50])),
            [UInt8](buildInfoReply(featureID: 0x01, asciiText: "HW1234567890")),
            [UInt8](buildInfoReply(featureID: 0x04, asciiText: "V2.0.1"))
        ]
        let allowedSet = Set(
            (SPDProtocol.allowedRealtimeReadCommands + SPDProtocol.allowedInfoReadCommands).map { Data($0) }
        )

        for iteration in 0..<10_000 {
            let mode = rng.nextInt(5)
            var bytes: [UInt8]
            switch mode {
            case 0:
                bytes = rng.nextBytes(count: rng.nextInt(64))
            case 1:
                // Mutated valid reply frame
                var sample = seedFrames[rng.nextInt(seedFrames.count)]
                if !sample.isEmpty {
                    let pos = rng.nextInt(sample.count)
                    sample[pos] ^= UInt8(truncatingIfNeeded: rng.nextUInt64() | 1)
                }
                bytes = sample
            case 2:
                // Random valid-CRC 0A 55 reply with random cmd/len/payload
                let payloadLen = 1 + rng.nextInt(24)
                var body: [UInt8] = [
                    SPDProtocol.replyDirection,
                    UInt8(rng.nextInt(256)),
                    UInt8(payloadLen)
                ]
                body.append(contentsOf: rng.nextBytes(count: payloadLen))
                bytes = [UInt8](SPDProtocol.buildFrame(body: body))
            case 3:
                // Valid-CRC outbound frame probe for CommandGuardPolicy
                let payloadLen = 1 + rng.nextInt(8)
                var body: [UInt8] = [
                    SPDProtocol.requestDirection,
                    UInt8(rng.nextInt(256)),
                    UInt8(payloadLen)
                ]
                body.append(contentsOf: rng.nextBytes(count: payloadLen))
                bytes = [UInt8](SPDProtocol.buildFrame(body: body))
            default:
                // Coalesced noise + valid frame + truncated tail
                bytes = rng.nextBytes(count: rng.nextInt(12))
                bytes.append(contentsOf: seedFrames[rng.nextInt(seedFrames.count)])
                bytes.append(contentsOf: rng.nextBytes(count: rng.nextInt(8)))
            }

            let rawData = Data(bytes)
            let chunk: Data = (iteration % 3 == 0) ? makeSlice(rawData, prefix: [0xAB, 0xCD]) : rawData

            _ = SPDProtocol.parseReplyFrame(chunk)
            _ = acc.feed(chunk)

            let observations = driver.ingestNotification(
                data: chunk,
                characteristicUUID: "F1F2",
                timestamp: Date(timeIntervalSince1970: Double(iteration)),
                uptime: Double(iteration) * 0.05
            )
            for obs in observations {
                if let speed = obs.speedKmh {
                    XCTAssertTrue(speed.isFinite && speed >= 0 && speed <= 350.0)
                }
                if let volts = obs.busVoltageVolts {
                    XCTAssertTrue(volts.isFinite && volts >= 10.0 && volts <= 320.0)
                }
                if let amps = obs.lineCurrentAmps {
                    XCTAssertTrue(amps.isFinite && abs(amps) <= 1500.0)
                }
                if let power = obs.powerWatts {
                    XCTAssertTrue(power.isFinite)
                }
            }

            let guardResult = policy.validateOutbound(chunk, permission: .readOnlyTelemetry)
            if guardResult.isAllowed {
                XCTAssertTrue(allowedSet.contains(Data([UInt8](chunk))))
            }

            if iteration % 1000 == 999 {
                driver.resetSession()
                acc.reset()
            }
        }
    }
}
