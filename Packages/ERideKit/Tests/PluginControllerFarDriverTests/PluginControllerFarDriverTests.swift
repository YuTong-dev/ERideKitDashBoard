// SPDX-License-Identifier: GPL-3.0-or-later

import ERideDomain
import Foundation
import PluginControllerFarDriver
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

final class PluginControllerFarDriverTests: XCTestCase {
    // Verified clean-room FarDriver 0xAA + CRC16 hex vectors
    private let vE2Hex = "AA 80 25 10 00 00 40 00 C4 09 64 00 C8 00 9B 5E"
    private let vE2FaultHex = "AA 87 29 10 11 80 00 00 00 00 00 00 00 00 31 DA"
    private let vE8PosHex = "AA 81 D5 02 B0 04 29 00 00 00 32 00 64 00 D6 3E"
    private let vE8RegenHex = "AA 88 E4 02 B0 04 AE FF 00 00 00 00 00 00 14 85"
    private let vEEHex = "AA 82 00 00 00 00 00 01 00 00 04 00 88 04 B3 19"
    private let vD6Hex = "AA B3 00 00 00 00 00 00 00 00 00 00 2D 00 9B 0B"
    private let vF4Hex = "AA B5 3C 00 00 55 00 00 00 00 00 00 00 00 1C 9E"
    private let v12Hex = "AA 86 64 00 F4 01 14 59 A0 0F B8 0B D0 02 FF 5F"
    private let vA0Hex = "AA A1 88 00 4E 44 37 32 33 36 30 00 00 00 AF FC"
    private let vD0Hex = "AA AF 00 00 00 07 46 0C 2A 78 88 13 00 00 BA 88"

    private let vE8SentHex = "AA 81 FF FF 34 12 FF 7F 00 00 00 00 00 00 F0 A2"
    private let vF4SentHex = "AA B5 FF FF 00 FF 00 00 00 00 00 00 00 00 AE 6B"
    private let vEESentHex = "AA 82 00 00 00 00 FF FF FF FF FF FF 00 00 85 1E"
    private let vBadCRCHex = "AA 81 D5 02 B0 04 29 00 00 00 32 00 64 00 D6 3F"

    private let wSysCmd5Hex = "AA C6 A0 A0 88 05 04 CC"
    private let wPoleHex = "AA 46 14 14 10 00 C9 07"
    private let wPwdHex = "AA 13 EC 10 12 34 FF 00"
    private let rKeepaliveHex = "AA 13 EC 07 01 F1 A2 5D"
    private let rOfficialKeepaliveHex = "AA 13 EC 07 09 5F 18 E7"

    // MARK: - Test Frame Builders

    private func makeNewFrame(byte1: UInt8, payload12: [UInt8]) -> Data {
        let padded = Array(payload12.prefix(12)) + [UInt8](repeating: 0, count: max(0, 12 - payload12.count))
        var bytes: [UInt8] = [0xAA, byte1] + padded
        let crc = FarDriverProtocol.computeCRC16(bytes)
        bytes.append(crc.a)
        bytes.append(crc.b)
        return Data(bytes)
    }

    private func makeNewFrame(address: UInt8, payload12: [UInt8]) -> Data {
        let idx = FarDriverProtocol.flashReadAddr.firstIndex(of: address) ?? 0
        let byte1 = 0x80 | UInt8(idx & 0x3F)
        return makeNewFrame(byte1: byte1, payload12: payload12)
    }

    private func makeLegacyFrame(index: UInt8, fill: (inout [UInt8]) -> Void) -> Data {
        var bytes = [UInt8](repeating: 0, count: 16)
        bytes[0] = 0xAA
        bytes[1] = index & 0x7F
        fill(&bytes)
        let sum = FarDriverProtocol.computeLegacySum16(Array(bytes[0..<14]))
        bytes[14] = UInt8((sum >> 8) & 0xFF)
        bytes[15] = UInt8(sum & 0xFF)
        return Data(bytes)
    }

    // MARK: - Core New Format & CRC-16 Tests

    func testCRC16TablesAndKnownVectors() throws {
        XCTAssertEqual(FarDriverProtocol.crcTableHi.count, 256)
        XCTAssertEqual(FarDriverProtocol.crcTableLo.count, 256)
        XCTAssertEqual(FarDriverProtocol.flashReadAddr.count, 55)

        let sys5 = try XCTUnwrap(FarDriverProtocol.data(fromHex: wSysCmd5Hex))
        XCTAssertTrue(FarDriverProtocol.verifyCRC16(sys5))

        let sysF = try XCTUnwrap(FarDriverProtocol.data(fromHex: "AA C6 A0 A0 88 0F 84 CB"))
        XCTAssertTrue(FarDriverProtocol.verifyCRC16(sysF))

        let sys8 = try XCTUnwrap(FarDriverProtocol.data(fromHex: "AA C6 A0 A0 88 08 C5 09"))
        XCTAssertTrue(FarDriverProtocol.verifyCRC16(sys8))

        let badCRC = try XCTUnwrap(FarDriverProtocol.data(fromHex: vBadCRCHex))
        XCTAssertFalse(FarDriverProtocol.verifyCRC16(badCRC))
        XCTAssertNil(FarDriverProtocol.parseFrame(badCRC))

        let officialKeepalive = try XCTUnwrap(FarDriverProtocol.data(fromHex: rOfficialKeepaliveHex))
        XCTAssertEqual(FarDriverProtocol.readOnlyKeepaliveFrame, officialKeepalive)
    }

    func testDecodeTelemetryBucketsE2E8EED6F4AndBrakeMask() throws {
        let driver = FarDriverControllerDriver(
            config: FarDriverVehicleConfig(polePairsOverride: 20, gearRatioOverride: 1.0),
            circumferenceMeters: 1.416
        )

        // 1. 0xE2: MeasureSpeed=2500 -> RPM=500, speedKmh=42.48, gear=2, fault=0
        let e2Data = try XCTUnwrap(FarDriverProtocol.data(fromHex: vE2Hex))
        let obsE2 = driver.ingestNotification(data: e2Data, characteristicUUID: "FFE1", timestamp: Date(), uptime: 10.0)
        XCTAssertEqual(obsE2.count, 1)
        XCTAssertEqual(obsE2[0].origin.domain, .controller)
        XCTAssertEqual(obsE2[0].origin.pluginID, "controller.fardriver")
        XCTAssertEqual(obsE2[0].motorRPM, 500)
        XCTAssertEqual(obsE2[0].speedKmh ?? 0, 42.48, accuracy: 0.01)
        XCTAssertEqual(obsE2[0].controllerGear, 2)
        XCTAssertEqual(obsE2[0].controllerFaultFlags, 0)
        XCTAssertEqual(obsE2[0].diagnostics["fardriver.brake"], "0")
        XCTAssertEqual(obsE2[0].controllerSummary?.protocolLabel, "新格式(CRC16)")
        XCTAssertEqual(obsE2[0].controllerSummary?.brakeActive, false)
        XCTAssertEqual(obsE2[0].controllerSummary?.hasFault, false)
        XCTAssertEqual(obsE2[0].controllerSummary?.validFrames, 1)

        // 2. 0xE2 fault + brake bit 7 masked off controllerFaultFlags
        let e2FaultData = try XCTUnwrap(FarDriverProtocol.data(fromHex: vE2FaultHex))
        let obsFault = driver.ingestNotification(data: e2FaultData, characteristicUUID: "FFE1", timestamp: Date(), uptime: 10.1)
        XCTAssertEqual(obsFault.count, 1)
        XCTAssertEqual(obsFault[0].controllerGear, 3)
        XCTAssertEqual(obsFault[0].controllerFaultFlags, 0x0011)
        XCTAssertEqual(obsFault[0].diagnostics["fardriver.brake"], "1")
        XCTAssertEqual(obsFault[0].controllerSummary?.brakeActive, true)
        XCTAssertEqual(obsFault[0].controllerSummary?.hasFault, true)
        XCTAssertEqual(obsFault[0].controllerSummary?.faultSummary, "故障码 0x0011")

        // 3. 0xE8 positive current: 72.5V, +10.25A, 743.125W
        let e8PosData = try XCTUnwrap(FarDriverProtocol.data(fromHex: vE8PosHex))
        let obsE8Pos = driver.ingestNotification(data: e8PosData, characteristicUUID: "FFEC", timestamp: Date(), uptime: 10.2)
        XCTAssertEqual(obsE8Pos.count, 1)
        XCTAssertEqual(obsE8Pos[0].busVoltageVolts ?? 0, 72.5, accuracy: 0.01)
        XCTAssertEqual(obsE8Pos[0].batteryVoltageVolts ?? 0, 72.5, accuracy: 0.01)
        XCTAssertEqual(obsE8Pos[0].lineCurrentAmps ?? 0, 10.25, accuracy: 0.01)
        XCTAssertEqual(obsE8Pos[0].powerWatts ?? 0, 743.125, accuracy: 0.01)
        XCTAssertEqual(obsE8Pos[0].diagnostics["fardriver.throttleDepth"], "100")
        XCTAssertEqual(obsE8Pos[0].controllerSummary?.throttleDisplayText, "100%")

        // 4. 0xE8 regen current: 74.0V, -20.5A, -1517.0W
        let e8RegenData = try XCTUnwrap(FarDriverProtocol.data(fromHex: vE8RegenHex))
        let obsE8Regen = driver.ingestNotification(data: e8RegenData, characteristicUUID: "FFE1", timestamp: Date(), uptime: 10.3)
        XCTAssertEqual(obsE8Regen.count, 1)
        XCTAssertEqual(obsE8Regen[0].busVoltageVolts ?? 0, 74.0, accuracy: 0.01)
        XCTAssertEqual(obsE8Regen[0].lineCurrentAmps ?? 0, -20.5, accuracy: 0.01)
        XCTAssertEqual(obsE8Regen[0].powerWatts ?? 0, -1517.0, accuracy: 0.01)

        // 5. 0xEE big-endian 24-bit phase currents: PhaseA=31.25A, PhaseC=62.5A -> max 62.5A
        let eeData = try XCTUnwrap(FarDriverProtocol.data(fromHex: vEEHex))
        let obsEE = driver.ingestNotification(data: eeData, characteristicUUID: "FFE1", timestamp: Date(), uptime: 10.4)
        XCTAssertEqual(obsEE.count, 1)
        XCTAssertEqual(obsEE[0].phaseCurrentAmps ?? 0, 62.5, accuracy: 0.01)
        // Rolling coherence: previous E8 fields remain intact!
        XCTAssertEqual(obsEE[0].busVoltageVolts ?? 0, 74.0, accuracy: 0.01)
        XCTAssertEqual(obsEE[0].lineCurrentAmps ?? 0, -20.5, accuracy: 0.01)
        XCTAssertEqual(obsEE[0].controllerGear, 3)

        // 6. 0xD6 controller MosTemp = 45 C
        let d6Data = try XCTUnwrap(FarDriverProtocol.data(fromHex: vD6Hex))
        let obsD6 = driver.ingestNotification(data: d6Data, characteristicUUID: "FFE1", timestamp: Date(), uptime: 10.5)
        XCTAssertEqual(obsD6.count, 1)
        XCTAssertEqual(obsD6[0].controllerTempC ?? 0, 45.0, accuracy: 0.01)

        // 7. 0xF4 motor temp = 60 C, batt_cap = 85%
        let f4Data = try XCTUnwrap(FarDriverProtocol.data(fromHex: vF4Hex))
        let obsF4 = driver.ingestNotification(data: f4Data, characteristicUUID: "FFE1", timestamp: Date(), uptime: 10.6)
        XCTAssertEqual(obsF4.count, 1)
        XCTAssertEqual(obsF4[0].motorTempC ?? 0, 60.0, accuracy: 0.01)
        XCTAssertEqual(obsF4[0].batteryPercent ?? 0, 85.0, accuracy: 0.01)

        // 8. Fallback pass-through notify characteristics (FF01 / FFF1) accepted
        let obsFF01 = driver.ingestNotification(data: e2Data, characteristicUUID: "FF01", timestamp: Date(), uptime: 10.7)
        XCTAssertEqual(obsFF01.count, 1)
        let obsFFF1 = driver.ingestNotification(data: e2Data, characteristicUUID: "FFF1", timestamp: Date(), uptime: 10.8)
        XCTAssertEqual(obsFFF1.count, 1)

        // 9. Unrelated characteristic UUIDs ignored
        let ignoredBatteryService = driver.ingestNotification(data: e2Data, characteristicUUID: "2A19", timestamp: Date(), uptime: 10.9)
        XCTAssertTrue(ignoredBatteryService.isEmpty)
        let ignoredNUS = driver.ingestNotification(
            data: e2Data,
            characteristicUUID: "6E400003-B5A3-F393-E0A9-E50E24DCCA9E",
            timestamp: Date(),
            uptime: 11.0
        )
        XCTAssertTrue(ignoredNUS.isEmpty)
    }

    func testF4ZeroSocTreatedAsUnavailableNil() throws {
        let driver = FarDriverControllerDriver()
        let f4Valid = try XCTUnwrap(FarDriverProtocol.data(fromHex: vF4Hex))
        let obs1 = driver.ingestNotification(data: f4Valid, characteristicUUID: "FFE1", timestamp: Date(), uptime: 1.0)
        XCTAssertEqual(obs1.count, 1)
        XCTAssertEqual(obs1[0].batteryPercent ?? -1, 85.0, accuracy: 0.01)

        // 0xF4 with motorTemp = 48 C (0x0030) and rawSoc = 0 -> must clear batteryPercent to nil, never emit 0%!
        let f4ZeroSoc = makeNewFrame(address: 0xF4, payload12: [0x30, 0x00, 0x00, 0x00])
        let obs2 = driver.ingestNotification(data: f4ZeroSoc, characteristicUUID: "FFE1", timestamp: Date(), uptime: 1.5)
        XCTAssertEqual(obs2.count, 1)
        XCTAssertEqual(obs2[0].motorTempC ?? -1, 48.0, accuracy: 0.01)
        XCTAssertNil(obs2[0].batteryPercent)
    }

    // MARK: - Legacy Sum-16 Big-Endian Format Tests

    func testLegacySum16BigEndianFramesAllIndicesAndAutoDetect() throws {
        final class Collector: @unchecked Sendable {
            private let lock = NSLock()
            private var items: [AutoSyncedVehicleParams] = []
            func append(_ item: AutoSyncedVehicleParams) { lock.withLock { items.append(item) } }
            func snapshot() -> [AutoSyncedVehicleParams] { lock.withLock { items } }
        }

        let driver = FarDriverControllerDriver(
            config: FarDriverVehicleConfig(polePairsOverride: 20, gearRatioOverride: 1.0),
            circumferenceMeters: 1.416
        )
        let collector = Collector()
        driver.onAutoParamsDiscovered = { collector.append($0) }

        // Index 0: gear=2 (f[4] & 0x03 == 1 -> gear 2), rawRpm=2500 (0x09C4 BE at f[6..7]), fault=0x0105 + brake=true (f[8]=0x05, f[9]=0x81)
        let legacy0 = makeLegacyFrame(index: 0) { f in
            f[4] = 0x01
            f[6] = 0x09
            f[7] = 0xC4
            f[8] = 0x05
            f[9] = 0x81
        }
        XCTAssertTrue(FarDriverProtocol.verifyLegacySum16(legacy0))
        XCTAssertEqual(FarDriverProtocol.detectValidFormat(legacy0), .legacySum16)
        let parsed0 = try XCTUnwrap(FarDriverProtocol.parseFrame(legacy0))
        XCTAssertEqual(parsed0.frame.format, .legacySum16)

        // Slice safety on Legacy Sum-16 frame
        let slicedLegacy0 = (Data([0xAA, 0xFF, 0x55]) + legacy0).dropFirst(3)
        XCTAssertEqual(slicedLegacy0.startIndex, 3)
        let obs0 = driver.ingestNotification(data: slicedLegacy0, characteristicUUID: "FFE1", timestamp: Date(), uptime: 2.0)
        XCTAssertEqual(obs0.count, 1)
        XCTAssertEqual(obs0[0].motorRPM, 500)
        XCTAssertEqual(obs0[0].speedKmh ?? 0, 42.48, accuracy: 0.01)
        XCTAssertEqual(obs0[0].controllerGear, 2)
        XCTAssertEqual(obs0[0].controllerFaultFlags, 0x0105)
        XCTAssertEqual(obs0[0].controllerSummary?.protocolLabel, "旧格式(Sum16)")
        XCTAssertEqual(obs0[0].controllerSummary?.brakeActive, true)
        XCTAssertEqual(obs0[0].controllerSummary?.faultSummary, "故障码 0x0105")
        XCTAssertEqual(driver.detectedFormat, .legacySum16)

        // Index 1: voltage=72.5V (725 = 0x02D5 BE at f[2..3]), current=-20.5A (-82 = 0xFFAE BE at f[4..5])
        let legacy1 = makeLegacyFrame(index: 1) { f in
            f[2] = 0x02
            f[3] = 0xD5
            f[4] = 0xFF
            f[5] = 0xAE
        }
        let obs1 = driver.ingestNotification(data: legacy1, characteristicUUID: "FFE1", timestamp: Date(), uptime: 2.1)
        XCTAssertEqual(obs1.count, 1)
        XCTAssertEqual(obs1[0].busVoltageVolts ?? 0, 72.5, accuracy: 0.01)
        XCTAssertEqual(obs1[0].lineCurrentAmps ?? 0, -20.5, accuracy: 0.01)
        XCTAssertEqual(obs1[0].powerWatts ?? 0, -1486.25, accuracy: 0.05)

        // Index 2: phaseA = raw 0x000100 (31.25A at f[2..4]), phaseC = raw 0x000400 (62.5A at f[9..11])
        let legacy2 = makeLegacyFrame(index: 2) { f in
            f[2] = 0x00; f[3] = 0x01; f[4] = 0x00
            f[9] = 0x00; f[10] = 0x04; f[11] = 0x00
        }
        let obs2 = driver.ingestNotification(data: legacy2, characteristicUUID: "FFE1", timestamp: Date(), uptime: 2.2)
        XCTAssertEqual(obs2.count, 1)
        XCTAssertEqual(obs2[0].phaseCurrentAmps ?? 0, 62.5, accuracy: 0.01)

        // Index 4: MOS temp = -8 C (Int8 bitPattern 0xF8 at f[4])
        let legacy4 = makeLegacyFrame(index: 4) { f in
            f[4] = UInt8(bitPattern: Int8(-8))
        }
        let obs4 = driver.ingestNotification(data: legacy4, characteristicUUID: "FFE1", timestamp: Date(), uptime: 2.3)
        XCTAssertEqual(obs4.count, 1)
        XCTAssertEqual(obs4[0].controllerTempC ?? 999, -8.0, accuracy: 0.01)

        // Index 8: polePairs = 24 at f[10] (config-only, emits AutoSyncedVehicleParams, no bare TelemetryObservation)
        let legacy8 = makeLegacyFrame(index: 8) { f in
            f[10] = 24
        }
        let obs8 = driver.ingestNotification(data: legacy8, characteristicUUID: "FFE1", timestamp: Date(), uptime: 2.4)
        XCTAssertTrue(obs8.isEmpty)
        XCTAssertEqual(collector.snapshot().last?.polePairs, 24)

        // Index 13: motor temp = 52 C at f[2], firmware = 28 at f[10] ("FW 28")
        let legacy13 = makeLegacyFrame(index: 13) { f in
            f[2] = 52
            f[10] = 28
        }
        let obs13 = driver.ingestNotification(data: legacy13, characteristicUUID: "FFE1", timestamp: Date(), uptime: 2.5)
        XCTAssertEqual(obs13.count, 1)
        XCTAssertEqual(obs13[0].motorTempC ?? -1, 52.0, accuracy: 0.01)
        XCTAssertEqual(obs13[0].controllerSummary?.firmwareVersion, "FW 28")
        XCTAssertEqual(collector.snapshot().last?.firmwareVersion, "FW 28")

        // Index 10: SOC = 76% at f[10] (must preserve motorTempC from index 13!)
        let legacy10Valid = makeLegacyFrame(index: 10) { f in
            f[10] = 76
        }
        let obs10a = driver.ingestNotification(data: legacy10Valid, characteristicUUID: "FFE1", timestamp: Date(), uptime: 2.6)
        XCTAssertEqual(obs10a.count, 1)
        XCTAssertEqual(obs10a[0].batteryPercent ?? -1, 76.0, accuracy: 0.01)
        XCTAssertEqual(obs10a[0].motorTempC ?? -1, 52.0, accuracy: 0.01)

        // Index 10: SOC = 0 -> clears batteryPercent to nil while preserving motorTempC!
        let legacy10Zero = makeLegacyFrame(index: 10) { f in
            f[10] = 0
        }
        let obs10b = driver.ingestNotification(data: legacy10Zero, characteristicUUID: "FFE1", timestamp: Date(), uptime: 2.7)
        XCTAssertEqual(obs10b.count, 1)
        XCTAssertNil(obs10b[0].batteryPercent)
        XCTAssertEqual(obs10b[0].motorTempC ?? -1, 52.0, accuracy: 0.01)

        // Corrupted legacy sum rejected
        var corrupted = [UInt8](legacy1)
        corrupted[15] ^= 0x01
        XCTAssertFalse(FarDriverProtocol.verifyLegacySum16(corrupted))
        XCTAssertNil(FarDriverProtocol.parseFrame(Data(corrupted)))
    }

    // MARK: - Hub vs Mid-Drive RPM, Speed Calibration Factor & Recompute

    func testHubVsMidDriveRPMAndSpeedCalibrationFactorAndLiveRecompute() throws {
        // 1. Direct static helpers: Hub (polePairs >= 16) vs Mid-drive (polePairs < 16)
        XCTAssertEqual(FarDriverProtocol.computeMotorRPM(measureSpeedRaw: 2500, polePairs: 20), 500)
        XCTAssertEqual(
            FarDriverProtocol.computeSpeedKmh(
                measureSpeedRaw: 2500,
                polePairs: 20,
                gearRatio: 1.0,
                circumferenceMeters: 1.416,
                speedCalibrationFactor: 1.10
            ) ?? 0,
            46.728,
            accuracy: 0.01
        )

        // Mid-drive (polePairs = 5 < 16): rawRpm 2400 is mechanical RPM; gearRatio 4.0 -> wheelRpm 600; circ 1.50m -> 54.0 km/h
        XCTAssertEqual(FarDriverProtocol.computeMotorRPM(measureSpeedRaw: 2400, polePairs: 5), 2400)
        XCTAssertEqual(
            FarDriverProtocol.computeSpeedKmh(
                measureSpeedRaw: 2400,
                polePairs: 5,
                gearRatio: 4.0,
                circumferenceMeters: 1.50,
                speedCalibrationFactor: 1.0
            ) ?? 0,
            54.0,
            accuracy: 0.01
        )
        XCTAssertEqual(
            FarDriverProtocol.computeSpeedKmh(
                measureSpeedRaw: 2400,
                polePairs: 5,
                gearRatio: 4.0,
                circumferenceMeters: 1.50,
                speedCalibrationFactor: 0.90
            ) ?? 0,
            48.6,
            accuracy: 0.01
        )

        // 2. End-to-end driver configure(profile:secret:) + recomputeDerivedObservationIfPossible
        let driver = FarDriverControllerDriver()
        XCTAssertNil(driver.recomputeDerivedObservationIfPossible(timestamp: Date(), uptime: 1.0))

        let profile = VehicleProfile(
            name: "Mid-Drive Test",
            controllerPluginID: FarDriverControllerDriver.pluginID,
            calibration: CalibrationSpec(
                circumferenceMeters: 1.50,
                speedCalibrationFactor: 1.0,
                manualOverridePolePairs: true,
                manualOverrideGearRatio: true,
                polePairs: 5,
                gearRatio: 4.0
            )
        )
        driver.configure(profile: profile, secret: nil)

        // 0xE2 frame with measureSpeedRaw = 2400 (0x0960 LE at p[6..7])
        let e2Mid = makeNewFrame(address: 0xE2, payload12: [0x25, 0x00, 0x00, 0x00, 0x00, 0x00, 0x60, 0x09, 0x00, 0x00, 0x00, 0x00])
        let obs1 = driver.ingestNotification(data: e2Mid, characteristicUUID: "FFE1", timestamp: Date(), uptime: 5.0)
        XCTAssertEqual(obs1.count, 1)
        XCTAssertEqual(obs1[0].motorRPM, 2400)
        XCTAssertEqual(obs1[0].speedKmh ?? 0, 54.0, accuracy: 0.01)

        // Live calibration slider adjustment (+5%) must NOT require reconnect and must immediately recompute
        var updatedProfile = profile
        updatedProfile.calibration.speedCalibrationFactor = 1.05
        XCTAssertFalse(driver.requiresSessionReconnect(from: profile, oldSecret: nil, to: updatedProfile, newSecret: nil))
        driver.configure(profile: updatedProfile, secret: nil)

        let recomputed = try XCTUnwrap(driver.recomputeDerivedObservationIfPossible(timestamp: Date(), uptime: 5.1))
        XCTAssertEqual(recomputed.motorRPM, 2400)
        XCTAssertEqual(recomputed.speedKmh ?? 0, 56.7, accuracy: 0.01)
        XCTAssertEqual(recomputed.controllerSummary?.protocolLabel, "新格式(CRC16)")

        // Reset clears live state so recomputeDerivedObservationIfPossible returns nil
        driver.resetSession()
        XCTAssertNil(driver.recomputeDerivedObservationIfPossible(timestamp: Date(), uptime: 6.0))
    }

    func testHeaderFlagsAndIdFiltering() throws {
        // flags == 0 with valid CRC16 accepted (`byte1 = 0x00`, id=0 -> 0xE2)
        var bytes0: [UInt8] = [0xAA, 0x00, 0x25, 0x10, 0x00, 0x00, 0x40, 0x00, 0xC4, 0x09, 0x64, 0x00, 0xC8, 0x00]
        let crc0 = FarDriverProtocol.computeCRC16(bytes0)
        bytes0.append(crc0.a)
        bytes0.append(crc0.b)
        let parsed0 = try XCTUnwrap(FarDriverProtocol.parseFrame(Data(bytes0)))
        XCTAssertEqual(parsed0.frame.format, .newCRC16)

        // flags == 1 rejected (`byte1 = 0x40`)
        var bytes1: [UInt8] = [0xAA, 0x40, 0x25, 0x10, 0x00, 0x00, 0x40, 0x00, 0xC4, 0x09, 0x64, 0x00, 0xC8, 0x00]
        let crc1 = FarDriverProtocol.computeCRC16(bytes1)
        bytes1.append(crc1.a)
        bytes1.append(crc1.b)
        XCTAssertNil(FarDriverProtocol.parseFrame(Data(bytes1)))

        // flags == 3 rejected (`byte1 = 0xC0`)
        var bytes3: [UInt8] = [0xAA, 0xC0, 0x25, 0x10, 0x00, 0x00, 0x40, 0x00, 0xC4, 0x09, 0x64, 0x00, 0xC8, 0x00]
        let crc3 = FarDriverProtocol.computeCRC16(bytes3)
        bytes3.append(crc3.a)
        bytes3.append(crc3.b)
        XCTAssertNil(FarDriverProtocol.parseFrame(Data(bytes3)))

        // id == 0x37 rejected (`byte1 = 0xB7`)
        var bytes37: [UInt8] = [0xAA, 0xB7, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]
        let crc37 = FarDriverProtocol.computeCRC16(bytes37)
        bytes37.append(crc37.a)
        bytes37.append(crc37.b)
        XCTAssertNil(FarDriverProtocol.parseFrame(Data(bytes37)))
    }

    // MARK: - Auto-Sync Registers (0x12, 0x18, 0x82, 0xA0, 0xD0) & requestReSyncAutoParams

    func testAutoParamSyncCapabilityAndNoBareConfigObservation() throws {
        final class Collector: @unchecked Sendable {
            private let lock = NSLock()
            private var items: [AutoSyncedVehicleParams] = []
            func append(_ item: AutoSyncedVehicleParams) {
                lock.withLock { items.append(item) }
            }
            func snapshot() -> [AutoSyncedVehicleParams] {
                lock.withLock { items }
            }
        }

        let driver = FarDriverControllerDriver()
        let collector = Collector()
        driver.onAutoParamsDiscovered = { params in
            collector.append(params)
        }

        // Calling requestReSyncAutoParams before any params arrive latches for next arrival
        driver.requestReSyncAutoParams()
        XCTAssertTrue(collector.snapshot().isEmpty)

        // Config-only buckets before any live telemetry must NOT emit bare TelemetryObservations
        let f12 = try XCTUnwrap(FarDriverProtocol.data(fromHex: v12Hex))
        let fA0 = try XCTUnwrap(FarDriverProtocol.data(fromHex: vA0Hex))
        let fD0 = try XCTUnwrap(FarDriverProtocol.data(fromHex: vD0Hex))
        // 0x18: maxLineCurrent = 120.0A (480 = 0x01E0 at p[2..3]), ratedBatteryCapacity = 45Ah (0x002D at p[8..9])
        let f18 = makeNewFrame(address: 0x18, payload12: [0x00, 0x00, 0xE0, 0x01, 0x00, 0x00, 0x00, 0x00, 0x2D, 0x00, 0x00, 0x00])
        // 0x82: firmwareVersion = "FW 36" (p[9] = 36 = 0x24)
        let f82 = makeNewFrame(address: 0x82, payload12: [0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x24, 0x00, 0x00])

        XCTAssertTrue(driver.ingestNotification(data: f12, characteristicUUID: "FFE1", timestamp: Date(), uptime: 1.0).isEmpty)
        XCTAssertTrue(driver.ingestNotification(data: fA0, characteristicUUID: "FFE1", timestamp: Date(), uptime: 1.1).isEmpty)
        XCTAssertTrue(driver.ingestNotification(data: fD0, characteristicUUID: "FFE1", timestamp: Date(), uptime: 1.2).isEmpty)
        XCTAssertTrue(driver.ingestNotification(data: f18, characteristicUUID: "FFE1", timestamp: Date(), uptime: 1.25).isEmpty)
        XCTAssertTrue(driver.ingestNotification(data: f82, characteristicUUID: "FFE1", timestamp: Date(), uptime: 1.28).isEmpty)

        // Duplicate 0xA0 must be debounced (no extra callback)
        XCTAssertTrue(driver.ingestNotification(data: fA0, characteristicUUID: "FFE1", timestamp: Date(), uptime: 1.3).isEmpty)

        let captured = collector.snapshot()
        XCTAssertEqual(captured.count, 5)
        let finalParams = try XCTUnwrap(captured.last)
        XCTAssertEqual(finalParams.pluginID, "controller.fardriver")
        XCTAssertEqual(finalParams.polePairs, 20)
        XCTAssertEqual(finalParams.ratedVoltageVolts ?? 0, 72.0, accuracy: 0.01)
        XCTAssertEqual(finalParams.maxLineCurrentAmps ?? 0, 120.0, accuracy: 0.01)
        XCTAssertEqual(finalParams.ratedBatteryCapacityAh ?? 0, 45.0, accuracy: 0.01)
        XCTAssertEqual(finalParams.firmwareVersion, "FW 36")
        XCTAssertEqual(finalParams.controllerModelName, "ND72360")
        XCTAssertEqual(finalParams.tireSpecText, "120/70-12")
        XCTAssertEqual(finalParams.wheelDiameterInches ?? 0, 472.8 / 25.4, accuracy: 0.01)
        XCTAssertEqual(finalParams.suggestedCircumferenceMeters ?? 0, Double.pi * 0.4728, accuracy: 0.001)
        XCTAssertEqual(finalParams.gearRatio ?? 0, 1.0, accuracy: 0.001)

        // Live observation now carries full ControllerTelemetrySummary identity & autoSyncedSummary
        let e2Data = try XCTUnwrap(FarDriverProtocol.data(fromHex: vE2Hex))
        let obs = driver.ingestNotification(data: e2Data, characteristicUUID: "FFE1", timestamp: Date(), uptime: 1.4)
        XCTAssertEqual(obs.count, 1)
        XCTAssertEqual(obs[0].controllerSummary?.controllerModel, "ND72360")
        XCTAssertEqual(obs[0].controllerSummary?.firmwareVersion, "FW 36")
        XCTAssertTrue(obs[0].controllerSummary?.autoSyncedSummary?.contains("120/70-12") == true)
        XCTAssertTrue(obs[0].controllerSummary?.autoSyncedSummary?.contains("72V") == true)

        // requestReSyncAutoParams() immediately re-emits cached params
        driver.requestReSyncAutoParams()
        let afterReSync = collector.snapshot()
        XCTAssertEqual(afterReSync.count, 6)
        XCTAssertEqual(afterReSync.last, finalParams)

        // Reset session clears deduplication so re-feeding re-emits
        driver.resetSession()
        _ = driver.ingestNotification(data: fA0, characteristicUUID: "FFE1", timestamp: Date(), uptime: 2.0)
        let afterReset = collector.snapshot()
        XCTAssertEqual(afterReset.count, 7)
        XCTAssertEqual(afterReset.last?.controllerModelName, "ND72360")
    }

    func testMidDriveD0RateRatioAutoSync() throws {
        final class Collector: @unchecked Sendable {
            private let lock = NSLock()
            private var items: [AutoSyncedVehicleParams] = []
            func append(_ item: AutoSyncedVehicleParams) { lock.withLock { items.append(item) } }
            func snapshot() -> [AutoSyncedVehicleParams] { lock.withLock { items } }
        }

        let driver = FarDriverControllerDriver()
        let collector = Collector()
        driver.onAutoParamsDiscovered = { collector.append($0) }

        // 0x12 with polePairs = 5 (< 16 -> mid-drive), ratedVoltage = 72.0V
        let f12Mid = makeNewFrame(address: 0x12, payload12: [0, 0, 0, 0, 5, 0, 0, 0, 0, 0, 0xD0, 0x02])
        // 0xD0 with tire 110/70-12 and rateRatio = 4500 (0x1194 LE -> gearRatio = 4.5 for mid-drive)
        let fD0Mid = makeNewFrame(address: 0xD0, payload12: [0, 0, 0, 0, 70, 12, 0, 110, 0x94, 0x11, 0, 0])

        XCTAssertTrue(driver.ingestNotification(data: f12Mid, characteristicUUID: "FFE1", timestamp: Date(), uptime: 1.0).isEmpty)
        XCTAssertTrue(driver.ingestNotification(data: fD0Mid, characteristicUUID: "FFE1", timestamp: Date(), uptime: 1.1).isEmpty)

        let last = try XCTUnwrap(collector.snapshot().last)
        XCTAssertEqual(last.polePairs, 5)
        XCTAssertEqual(last.tireSpecText, "110/70-12")
        XCTAssertEqual(last.gearRatio ?? 0, 4.5, accuracy: 0.001)
    }

    func testModelNameConcatenatesNonNulA0WithA6AndClearsSuffixOnNulA0() throws {
        final class Collector: @unchecked Sendable {
            private let lock = NSLock()
            private var items: [AutoSyncedVehicleParams] = []
            func append(_ item: AutoSyncedVehicleParams) { lock.withLock { items.append(item) } }
            func snapshot() -> [AutoSyncedVehicleParams] { lock.withLock { items } }
        }

        // flashReadAddr[33] == 0xA0 -> byte1 = 0x80 | 33 = 0xA1
        // flashReadAddr[34] == 0xA6 -> byte1 = 0x80 | 34 = 0xA2
        let nonNulA0 = makeNewFrame(
            byte1: 0xA1,
            payload12: [0x88, 0x00] + Array("ND72680B12".utf8)
        )
        let suffixA6 = makeNewFrame(
            byte1: 0xA2,
            payload12: Array("34".utf8) + [UInt8](repeating: 0x00, count: 10)
        )
        let nulTerminatedA0 = try XCTUnwrap(FarDriverProtocol.data(fromHex: vA0Hex)) // "ND72360\0\0\0"

        let driver = FarDriverControllerDriver()
        let collector = Collector()
        driver.onAutoParamsDiscovered = { collector.append($0) }

        XCTAssertTrue(driver.ingestNotification(data: nonNulA0, characteristicUUID: "FFE1", timestamp: Date(), uptime: 1.0).isEmpty)
        XCTAssertTrue(driver.ingestNotification(data: suffixA6, characteristicUUID: "FFE1", timestamp: Date(), uptime: 1.1).isEmpty)
        XCTAssertTrue(driver.ingestNotification(data: nulTerminatedA0, characteristicUUID: "FFE1", timestamp: Date(), uptime: 1.2).isEmpty)

        let captured = collector.snapshot()
        XCTAssertEqual(captured.map(\.controllerModelName), ["ND72680B12", "ND72680B1234", "ND72360"])
    }

    // MARK: - On-Demand Keepalive Timing & AT+VERSION Diagnostics

    func testOnDemandReadOnlyKeepaliveTimingInPassiveMode() {
        let driver = FarDriverControllerDriver() // sendStatusKeepalive == false (default passive)

        // 1. Before 2.2s initial silence window -> silent (no frames)
        let planEarly = driver.nextPollPlan(
            speedKmh: nil,
            powerWatts: nil,
            nowUptime: 11.5,
            connectedAtUptime: 10.0,
            lastRealtimeUptime: nil,
            lastWriteUptime: nil
        )
        XCTAssertTrue(planEarly.frames.isEmpty)

        // 2. At >= 2.2s with no realtime frame yet -> emits official read-only keepalive AA 13 EC 07 09 5F 18 E7
        let planInitialSilence = driver.nextPollPlan(
            speedKmh: nil,
            powerWatts: nil,
            nowUptime: 12.2,
            connectedAtUptime: 10.0,
            lastRealtimeUptime: nil,
            lastWriteUptime: nil
        )
        XCTAssertEqual(planInitialSilence.frames.map(\.data), [FarDriverProtocol.readOnlyKeepaliveFrame])

        // 3. Throttled within 1.2s min gap after last write
        let planThrottled = driver.nextPollPlan(
            speedKmh: nil,
            powerWatts: nil,
            nowUptime: 13.0,
            connectedAtUptime: 10.0,
            lastRealtimeUptime: nil,
            lastWriteUptime: 12.2
        )
        XCTAssertTrue(planThrottled.frames.isEmpty)

        // 4. Allowed again once >= 1.2s gap elapsed
        let planAfterGap = driver.nextPollPlan(
            speedKmh: nil,
            powerWatts: nil,
            nowUptime: 13.4,
            connectedAtUptime: 10.0,
            lastRealtimeUptime: nil,
            lastWriteUptime: 12.2
        )
        XCTAssertEqual(planAfterGap.frames.map(\.data), [FarDriverProtocol.readOnlyKeepaliveFrame])

        // 5. While streaming normally (< 1.8s since last realtime) -> silent
        let planStreaming = driver.nextPollPlan(
            speedKmh: 35.0,
            powerWatts: 900.0,
            nowUptime: 21.5,
            connectedAtUptime: 10.0,
            lastRealtimeUptime: 20.0,
            lastWriteUptime: nil
        )
        XCTAssertTrue(planStreaming.frames.isEmpty)

        // 6. Stream stalled >= 1.8s -> emits read-only keepalive
        let planStalled = driver.nextPollPlan(
            speedKmh: 35.0,
            powerWatts: 900.0,
            nowUptime: 21.8,
            connectedAtUptime: 10.0,
            lastRealtimeUptime: 20.0,
            lastWriteUptime: 13.4
        )
        XCTAssertEqual(planStalled.frames.map(\.data), [FarDriverProtocol.readOnlyKeepaliveFrame])

        // 7. Stream stalled but throttled by < 1.2s min gap
        let planStallThrottled = driver.nextPollPlan(
            speedKmh: 35.0,
            powerWatts: 900.0,
            nowUptime: 22.5,
            connectedAtUptime: 10.0,
            lastRealtimeUptime: 20.0,
            lastWriteUptime: 21.8
        )
        XCTAssertTrue(planStallThrottled.frames.isEmpty)

        // 8. Driver's own commandGuard allows the emitted read-only keepalive under .readOnlyTelemetry
        XCTAssertEqual(
            driver.commandGuard.validateOutbound(FarDriverProtocol.readOnlyKeepaliveFrame, permission: .readOnlyTelemetry),
            .allowed
        )
    }

    func testATVersionDetectionAndDiagnosticRecovery() throws {
        let driver = FarDriverControllerDriver()

        // Non-zero startIndex Data slice carrying "AT+VERSION\r\n"
        let atBytes = Data([0xDE, 0xAD]) + Data("AT+VERSION\r\n".utf8)
        let atSlice = atBytes.dropFirst(2)
        XCTAssertEqual(atSlice.startIndex, 2)
        XCTAssertTrue(FarDriverProtocol.isATVersionProbeReply(atSlice))

        let obsAT = driver.ingestNotification(data: atSlice, characteristicUUID: "FFE1", timestamp: Date(), uptime: 3.0)
        XCTAssertEqual(obsAT.count, 1)
        // Must be diagnostic-only: zero realtime telemetry and nil powerEvidence
        XCTAssertNil(obsAT[0].speedKmh)
        XCTAssertNil(obsAT[0].motorRPM)
        XCTAssertNil(obsAT[0].busVoltageVolts)
        XCTAssertNil(obsAT[0].powerWatts)
        XCTAssertNil(obsAT[0].powerEvidence)
        XCTAssertEqual(obsAT[0].diagnostics["fardriver.atVersion"], "1")
        XCTAssertEqual(obsAT[0].diagnostics["fardriver.diagnostic"], FarDriverControllerDriver.atVersionDiagnosticMessage)
        XCTAssertEqual(obsAT[0].controllerSummary?.hasFault, true)
        XCTAssertEqual(obsAT[0].controllerSummary?.faultSummary, FarDriverControllerDriver.atVersionDiagnosticMessage)
        XCTAssertEqual(driver.lastDiagnosticMessage, FarDriverControllerDriver.atVersionDiagnosticMessage)

        // nextPollPlan consumes diagnosticMessage once
        let plan1 = driver.nextPollPlan(
            speedKmh: nil,
            powerWatts: nil,
            nowUptime: 3.5,
            connectedAtUptime: 3.0,
            lastRealtimeUptime: nil,
            lastWriteUptime: nil
        )
        XCTAssertEqual(plan1.diagnosticMessage, FarDriverControllerDriver.atVersionDiagnosticMessage)
        let plan2 = driver.nextPollPlan(
            speedKmh: nil,
            powerWatts: nil,
            nowUptime: 4.0,
            connectedAtUptime: 3.0,
            lastRealtimeUptime: nil,
            lastWriteUptime: nil
        )
        XCTAssertNil(plan2.diagnosticMessage)

        // Subsequent valid binary frame clears AT+VERSION fault flag
        let e2Data = try XCTUnwrap(FarDriverProtocol.data(fromHex: vE2Hex))
        let obsLive = driver.ingestNotification(data: e2Data, characteristicUUID: "FFE1", timestamp: Date(), uptime: 4.5)
        XCTAssertEqual(obsLive.count, 1)
        XCTAssertEqual(obsLive[0].controllerSummary?.hasFault, false)
        XCTAssertNil(obsLive[0].controllerSummary?.faultSummary)
    }

    // MARK: - Capabilities & Fallback GATT Channels

    func testCapabilitiesAndFallbackChannelsProfile() {
        let driver = FarDriverControllerDriver()
        let caps = driver.capabilities
        XCTAssertTrue(caps.supportsAutoParamSync)
        XCTAssertTrue(caps.usesPolePairsForSpeed)
        XCTAssertTrue(caps.usesWheelGeometryForSpeed)
        XCTAssertTrue(caps.supportsSpeedCalibrationFactor)
        XCTAssertEqual(caps.passwordPolicy, .none)
        XCTAssertTrue(caps.usesRandomAddressPerBoot)

        let profile = driver.linkProfile
        XCTAssertTrue(profile.usesRandomAddressPerBoot)
        let candidateServices = Set(profile.allCandidateServiceUUIDs)
        XCTAssertTrue(candidateServices.contains(FarDriverProtocol.serviceUUIDString))
        XCTAssertTrue(candidateServices.contains(FarDriverProtocol.ff00ServiceUUIDString))
        XCTAssertTrue(candidateServices.contains(FarDriverProtocol.fff0ServiceUUIDString))
        XCTAssertTrue(candidateServices.contains(FarDriverProtocol.ff01ServiceUUIDString))
        XCTAssertTrue(candidateServices.contains(FarDriverProtocol.ffb0ServiceUUIDString))
        XCTAssertTrue(candidateServices.contains(FarDriverProtocol.ffd0ServiceUUIDString))
    }

    // MARK: - Resync, Sentinels, Non-Zero Slices, Guard, MatchConfidence, Fuzz

    func testMTUFragmentationAndGarbageResync() throws {
        let e8Data = try XCTUnwrap(FarDriverProtocol.data(fromHex: vE8PosHex))
        let eeData = try XCTUnwrap(FarDriverProtocol.data(fromHex: vEEHex))
        let legacy1 = makeLegacyFrame(index: 1) { f in
            f[2] = 0x02; f[3] = 0xD0
            f[4] = 0x00; f[5] = 0x40
        }

        // Prefix garbage including false 0xAA 0x11 header + split 7B/9B + noise + 0xEE + Legacy frame
        var stream: [UInt8] = [0x00, 0xFF, 0xAA, 0x11]
        stream.append(contentsOf: [UInt8](e8Data))
        stream.append(contentsOf: [0x99, 0xAA, 0xFF, 0x55])
        stream.append(contentsOf: [UInt8](eeData))
        stream.append(contentsOf: [0x77, 0x88])
        stream.append(contentsOf: [UInt8](legacy1))

        var acc = FarDriverFrameAccumulator()
        var decoded: [Data] = []
        var offset = 0
        while offset < stream.count {
            let end = min(offset + 7, stream.count)
            decoded.append(contentsOf: acc.feed(Data(stream[offset..<end])))
            offset = end
        }

        XCTAssertEqual(decoded, [e8Data, eeData, legacy1])
        XCTAssertEqual(acc.validFrames, 3)
        XCTAssertGreaterThanOrEqual(acc.checksumErrors, 1)
    }

    func testSentinelSanitizationAndRollingClear() throws {
        let driver = FarDriverControllerDriver(
            config: FarDriverVehicleConfig(polePairsOverride: 20, gearRatioOverride: 1.0),
            circumferenceMeters: 1.416
        )

        // Seed valid E2 + E8 + EE + F4 first
        _ = driver.ingestNotification(data: try XCTUnwrap(FarDriverProtocol.data(fromHex: vE2Hex)), characteristicUUID: "FFE1", timestamp: Date(), uptime: 1.0)
        _ = driver.ingestNotification(data: try XCTUnwrap(FarDriverProtocol.data(fromHex: vE8PosHex)), characteristicUUID: "FFE1", timestamp: Date(), uptime: 1.1)
        _ = driver.ingestNotification(data: try XCTUnwrap(FarDriverProtocol.data(fromHex: vEEHex)), characteristicUUID: "FFE1", timestamp: Date(), uptime: 1.2)
        _ = driver.ingestNotification(data: try XCTUnwrap(FarDriverProtocol.data(fromHex: vF4Hex)), characteristicUUID: "FFE1", timestamp: Date(), uptime: 1.3)

        // Now feed sentinel E8 -> clears voltage/current/power to nil without erasing speed/RPM
        let obsE8Sent = driver.ingestNotification(data: try XCTUnwrap(FarDriverProtocol.data(fromHex: vE8SentHex)), characteristicUUID: "FFE1", timestamp: Date(), uptime: 1.4)
        XCTAssertEqual(obsE8Sent.count, 1)
        XCTAssertNil(obsE8Sent[0].busVoltageVolts)
        XCTAssertNil(obsE8Sent[0].batteryVoltageVolts)
        XCTAssertNil(obsE8Sent[0].lineCurrentAmps)
        XCTAssertNil(obsE8Sent[0].powerWatts)
        XCTAssertEqual(obsE8Sent[0].motorRPM, 500)

        // Sentinel EE -> clears phaseCurrentAmps to nil
        let obsEESent = driver.ingestNotification(data: try XCTUnwrap(FarDriverProtocol.data(fromHex: vEESentHex)), characteristicUUID: "FFE1", timestamp: Date(), uptime: 1.5)
        XCTAssertEqual(obsEESent.count, 1)
        XCTAssertNil(obsEESent[0].phaseCurrentAmps)

        // Sentinel F4 -> clears motorTempC and batteryPercent to nil
        let obsF4Sent = driver.ingestNotification(data: try XCTUnwrap(FarDriverProtocol.data(fromHex: vF4SentHex)), characteristicUUID: "FFE1", timestamp: Date(), uptime: 1.6)
        XCTAssertEqual(obsF4Sent.count, 1)
        XCTAssertNil(obsF4Sent[0].motorTempC)
        XCTAssertNil(obsF4Sent[0].batteryPercent)

        // Negative MeasureSpeed (0xFFFE) -> nil speed/RPM
        var negSpeedBytes: [UInt8] = [0xAA, 0x80, 0x25, 0x10, 0x00, 0x00, 0x40, 0x00, 0xFE, 0xFF, 0x00, 0x00, 0x00, 0x00]
        let negCrc = FarDriverProtocol.computeCRC16(negSpeedBytes)
        negSpeedBytes.append(negCrc.a)
        negSpeedBytes.append(negCrc.b)
        let obsNeg = driver.ingestNotification(data: Data(negSpeedBytes), characteristicUUID: "FFE1", timestamp: Date(), uptime: 1.7)
        XCTAssertEqual(obsNeg.count, 1)
        XCTAssertNil(obsNeg[0].motorRPM)
        XCTAssertNil(obsNeg[0].speedKmh)

        // Sentinel D6 (0xFFFF) -> nil controllerTempC
        var d6SentBytes: [UInt8] = [0xAA, 0xB3, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0xFF, 0xFF]
        let d6Crc = FarDriverProtocol.computeCRC16(d6SentBytes)
        d6SentBytes.append(d6Crc.a)
        d6SentBytes.append(d6Crc.b)
        let obsD6Sent = driver.ingestNotification(data: Data(d6SentBytes), characteristicUUID: "FFE1", timestamp: Date(), uptime: 1.8)
        XCTAssertEqual(obsD6Sent.count, 1)
        XCTAssertNil(obsD6Sent[0].controllerTempC)
    }

    func testNonZeroStartIndexDataSlicesSafeAcrossAllEntryPoints() throws {
        let e2 = try XCTUnwrap(FarDriverProtocol.data(fromHex: vE2Hex))
        let slicedE2 = (Data([0xDE, 0xAD]) + e2).dropFirst(2)
        XCTAssertNotEqual(slicedE2.startIndex, 0)
        XCTAssertTrue(FarDriverProtocol.verifyCRC16(slicedE2))
        XCTAssertEqual(FarDriverProtocol.detectValidFormat(slicedE2), .newCRC16)
        XCTAssertNotNil(FarDriverProtocol.parseFrame(slicedE2))

        let legacy0 = makeLegacyFrame(index: 0) { f in
            f[4] = 0x02; f[6] = 0x09; f[7] = 0xC4
        }
        let slicedLegacy = (Data([0xBE, 0xEF]) + legacy0).dropFirst(2)
        XCTAssertNotEqual(slicedLegacy.startIndex, 0)
        XCTAssertTrue(FarDriverProtocol.verifyLegacySum16(slicedLegacy))
        XCTAssertEqual(FarDriverProtocol.detectValidFormat(slicedLegacy), .legacySum16)
        XCTAssertNotNil(FarDriverProtocol.parseFrame(slicedLegacy))

        var acc = FarDriverFrameAccumulator()
        XCTAssertEqual(acc.feed(slicedE2), [e2])
        XCTAssertEqual(acc.feed(slicedLegacy), [legacy0])

        let driver = FarDriverControllerDriver()
        let obs = driver.ingestNotification(data: slicedE2, characteristicUUID: "FFE1", timestamp: Date(), uptime: 3.0)
        XCTAssertEqual(obs.count, 1)
        XCTAssertEqual(obs[0].motorRPM, 500)

        let keepalive = try XCTUnwrap(FarDriverProtocol.data(fromHex: rKeepaliveHex))
        let slicedKeepalive = (Data([0x12, 0x34, 0x56]) + keepalive).dropFirst(3)
        XCTAssertNotEqual(slicedKeepalive.startIndex, 0)
        let activeGuard = FarDriverCommandGuardPolicy(allowKeepalive: true)
        XCTAssertEqual(activeGuard.validateOutbound(slicedKeepalive, permission: .readOnlyTelemetry), .allowed)

        let officialKeepalive = try XCTUnwrap(FarDriverProtocol.data(fromHex: rOfficialKeepaliveHex))
        let slicedOfficial = (Data([0xAA, 0xBB]) + officialKeepalive).dropFirst(2)
        XCTAssertEqual(activeGuard.validateOutbound(slicedOfficial, permission: .readOnlyTelemetry), .allowed)

        let cfgData = try XCTUnwrap(FarDriverVehicleConfig(autoConnect: false, pollIntervalMs: 300).encodedData())
        let slicedCfg = (Data([0xAA, 0xBB]) + cfgData).dropFirst(2)
        XCTAssertNotEqual(slicedCfg.startIndex, 0)
        let decodedCfg = try XCTUnwrap(FarDriverVehicleConfig.decode(from: slicedCfg))
        XCTAssertFalse(decodedCfg.autoConnect)
        XCTAssertEqual(decodedCfg.pollIntervalMs, 300)
    }

    func testCommandGuardPolicyFailClosedMatrix() throws {
        let keepalive = try XCTUnwrap(FarDriverProtocol.data(fromHex: rKeepaliveHex))
        let officialKeepalive = try XCTUnwrap(FarDriverProtocol.data(fromHex: rOfficialKeepaliveHex))
        let sysCmd5 = try XCTUnwrap(FarDriverProtocol.data(fromHex: wSysCmd5Hex))
        let wPole = try XCTUnwrap(FarDriverProtocol.data(fromHex: wPoleHex))
        let wPwd = try XCTUnwrap(FarDriverProtocol.data(fromHex: wPwdHex))
        let otaCmd = Data([0x5A, 0x55, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00])
        let badChecksumKeepalive = Data([0xAA, 0x13, 0xEC, 0x07, 0x01, 0xF1, 0xA2, 0x5E])

        // 1. Passive guard (default allowKeepalive == false) rejects everything under all permissions
        let passiveGuard = FarDriverCommandGuardPolicy()
        for perm in [BLELinkPermission.readOnlyTelemetry, .whitelistedDisplayControl, .explicitUserPairing] {
            XCTAssertFalse(passiveGuard.validateOutbound(keepalive, permission: perm).isAllowed)
            XCTAssertFalse(passiveGuard.validateOutbound(officialKeepalive, permission: perm).isAllowed)
            XCTAssertFalse(passiveGuard.validateOutbound(sysCmd5, permission: perm).isAllowed)
            XCTAssertFalse(passiveGuard.validateOutbound(wPole, permission: perm).isAllowed)
            XCTAssertFalse(passiveGuard.validateOutbound(wPwd, permission: perm).isAllowed)
            XCTAssertFalse(passiveGuard.validateOutbound(otaCmd, permission: perm).isAllowed)
        }

        // 2. Keepalive-enabled guard allows ONLY valid 8-byte AA 13 EC 07 keepalive under .readOnlyTelemetry
        let keepaliveGuard = FarDriverCommandGuardPolicy(allowKeepalive: true)
        XCTAssertEqual(keepaliveGuard.validateOutbound(keepalive, permission: .readOnlyTelemetry), .allowed)
        XCTAssertEqual(keepaliveGuard.validateOutbound(officialKeepalive, permission: .readOnlyTelemetry), .allowed)
        XCTAssertFalse(keepaliveGuard.validateOutbound(keepalive, permission: .whitelistedDisplayControl).isAllowed)
        XCTAssertFalse(keepaliveGuard.validateOutbound(keepalive, permission: .explicitUserPairing).isAllowed)
        XCTAssertFalse(keepaliveGuard.validateOutbound(officialKeepalive, permission: .whitelistedDisplayControl).isAllowed)
        XCTAssertFalse(keepaliveGuard.validateOutbound(officialKeepalive, permission: .explicitUserPairing).isAllowed)

        // All writes / flags=1/3 / password change / OTA / bad checksum / wrong length rejected under ALL permissions
        for perm in [BLELinkPermission.readOnlyTelemetry, .whitelistedDisplayControl, .explicitUserPairing] {
            XCTAssertFalse(keepaliveGuard.validateOutbound(sysCmd5, permission: perm).isAllowed)
            XCTAssertFalse(keepaliveGuard.validateOutbound(wPole, permission: perm).isAllowed)
            XCTAssertFalse(keepaliveGuard.validateOutbound(wPwd, permission: perm).isAllowed)
            XCTAssertFalse(keepaliveGuard.validateOutbound(otaCmd, permission: perm).isAllowed)
            XCTAssertFalse(keepaliveGuard.validateOutbound(badChecksumKeepalive, permission: perm).isAllowed)
            XCTAssertFalse(keepaliveGuard.validateOutbound(Data([0xAA, 0x13, 0xEC, 0x07]), permission: perm).isAllowed)
        }
    }

    func testMatchConfidenceCollisionRejectionAndWhitelist() {
        let driver = FarDriverControllerDriver(
            config: FarDriverVehicleConfig(whitelistedNameKeywords: ["CUSTOMFD"])
        )
        let boundID = UUID()

        // Unbound generic / unnamed FFE0 / FF00 / FFF0 -> 0
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: UUID(), name: "BT05", rssi: -50, advertisedServiceUUIDs: ["FFE0"]), boundPeripheralID: nil), 0)
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: UUID(), name: "", rssi: -50, advertisedServiceUUIDs: [FarDriverProtocol.serviceUUIDString]), boundPeripheralID: nil), 0)
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: UUID(), name: "BLE-Module", rssi: -50, advertisedServiceUUIDs: ["FF00", "FFF0"]), boundPeripheralID: nil), 0)

        // Excluded BMS / competitor controllers / LED devices -> 0 even when bound!
        let excludedNames = [
            "JK-B2A24S", "JIKONG-BMS", "ANT-BMS-16S", "ANT24S", "DALY-BMS", "DL-48V", "JBD-SP24",
            "Xiaoha-BMS", "Lanbao-01", "BLUEBABE-24S", "Luxing-BMS", "TianPower-24S", "TIANPWR-16S",
            "Yanyang-BMS", "YYBMS-20S", "彦阳BMS",
            "Ninebot-Scooter", "Segway-GT2", "MIScooter4200", "Lingbo-FOC", "LBMC72182", "凌博电控",
            "SUNIU-72", "速牛控制器", "HW_FOC_01", "Hobbywing-ESC", "好盈电控", "SPD-100",
            "VITMC1024", "BLE_VIT02", "YANXIN-72", "雁鑫电控", "BST-7260", "蓝石控制器",
            "AUSI-72", "玉铖控制器", "APT-96600", "ANPEI-01", "HBB-01", "LEDDMX-01"
        ]
        for excludedName in excludedNames {
            let p = BLEDiscoveredPeripheral(id: boundID, name: excludedName, rssi: -45, advertisedServiceUUIDs: ["FFE0"])
            XCTAssertEqual(driver.matchConfidence(for: p, boundPeripheralID: boundID), 0, "Expected 0 for excluded \(excludedName)")
        }

        // Restricted UART 6E400001* -> 0 even when bound and named Fardriver
        let nus = BLEDiscoveredPeripheral(id: boundID, name: "Fardriver-ND72360", rssi: -40, advertisedServiceUUIDs: ["6e400001-b5a3-f393-e0a9-e50e24dcca9e"])
        XCTAssertEqual(driver.matchConfidence(for: nus, boundPeripheralID: boundID), 0)

        // Valid whitelisted names across primary & fallback services
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: UUID(), name: "Fardriver-72360", rssi: -45, advertisedServiceUUIDs: ["FFE0"]), boundPeripheralID: nil), 90)
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: UUID(), name: "FD-84530", rssi: -45, advertisedServiceUUIDs: ["FFE0"]), boundPeripheralID: nil), 90)
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: UUID(), name: "ND72680", rssi: -45, advertisedServiceUUIDs: ["FF00"]), boundPeripheralID: nil), 90)
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: UUID(), name: "YQ-BLE", rssi: -45, advertisedServiceUUIDs: []), boundPeripheralID: nil), 80)
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: UUID(), name: "MyCustomFD-01", rssi: -45, advertisedServiceUUIDs: ["FFE0"]), boundPeripheralID: nil), 90)

        // Bound custom-renamed peripheral -> 100
        let customBound = BLEDiscoveredPeripheral(id: boundID, name: "MyScooterController", rssi: -45, advertisedServiceUUIDs: ["FFE0"])
        XCTAssertEqual(driver.matchConfidence(for: customBound, boundPeripheralID: boundID), 100)
    }

    func testAlwaysPoweredKeepaliveAndLossyConfigLifecycle() throws {
        // 1. Default config is passive (sendStatusKeepalive == false), with write UUIDs available for on-demand keepalive
        let passiveDriver = FarDriverControllerDriver()
        XCTAssertTrue(passiveDriver.autoConnectEnabled)
        XCTAssertTrue(passiveDriver.initialHandshakeCommands().isEmpty)
        XCTAssertNil(passiveDriver.pollCommand(speedKmh: 0, powerWatts: 0, nowUptime: 1.0))
        XCTAssertTrue(passiveDriver.linkProfile.writeCharacteristicUUIDs.contains(FarDriverProtocol.writeCharacteristicUUIDString))
        XCTAssertTrue(passiveDriver.linkProfile.writeCharacteristicUUIDs.contains(FarDriverProtocol.ffecCharacteristicUUIDString))
        XCTAssertTrue(passiveDriver.linkProfile.writeCharacteristicUUIDs.contains(FarDriverProtocol.ffe2CharacteristicUUIDString))

        // 2. Lossy JSON decoding with missing/out-of-range/NaN-safe clamping
        let messyJSON = #"{"autoConnect":false,"sendStatusKeepalive":true,"isAlwaysPowered":true,"pollIntervalMs":99999,"polePairsOverride":200,"wheelDiameterInchesOverride":2.0,"gearRatioOverride":99.0,"whitelistedNameKeywords":["  custom1 ","","custom1"]}"#
        let decoded = try JSONDecoder().decode(FarDriverVehicleConfig.self, from: Data(messyJSON.utf8))
        XCTAssertFalse(decoded.autoConnect)
        XCTAssertTrue(decoded.sendStatusKeepalive)
        XCTAssertTrue(decoded.isAlwaysPowered)
        XCTAssertEqual(decoded.pollIntervalMs, 2000)
        XCTAssertEqual(decoded.polePairsOverride, 64)
        XCTAssertEqual(decoded.wheelDiameterInchesOverride, 4.0)
        XCTAssertEqual(decoded.gearRatioOverride, 20.0)
        XCTAssertEqual(decoded.whitelistedNameKeywords, ["CUSTOM1"])

        // 3. Always-powered motionDerived .off vs .on + keepalive active
        let cfg = FarDriverVehicleConfig(
            autoConnect: false,
            isAlwaysPowered: true,
            sendStatusKeepalive: true,
            pollIntervalMs: 300
        )
        var profile = VehicleProfile(name: "FarDriver Test", controllerPluginID: FarDriverControllerDriver.pluginID)
        profile.pluginConfigs[FarDriverControllerDriver.pluginID] = cfg.encodedData()

        let activeDriver = FarDriverControllerDriver()
        activeDriver.configure(profile: profile)
        XCTAssertFalse(activeDriver.autoConnectEnabled)
        XCTAssertEqual(activeDriver.initialHandshakeCommands(), [FarDriverProtocol.statusKeepaliveFrame])
        XCTAssertEqual(activeDriver.pollCommand(speedKmh: 0, powerWatts: 0, nowUptime: 5.0)?.command, FarDriverProtocol.statusKeepaliveFrame)
        XCTAssertEqual(activeDriver.pollCommand(speedKmh: 0, powerWatts: 0, nowUptime: 5.0)?.suggestedIntervalMs, 300)
        let activePlan = activeDriver.nextPollPlan(
            speedKmh: 0,
            powerWatts: 0,
            nowUptime: 5.0,
            connectedAtUptime: 4.5,
            lastRealtimeUptime: 4.9,
            lastWriteUptime: 4.8
        )
        XCTAssertEqual(activePlan.frames.map(\.data), [FarDriverProtocol.statusKeepaliveFrame])
        XCTAssertEqual(activePlan.nextPollIntervalMs, 300)

        // Stationary 0 RPM frame -> .motionDerived .off
        var idleBytes: [UInt8] = [0xAA, 0x80, 0x25, 0x10, 0x00, 0x00, 0x40, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00]
        let idleCrc = FarDriverProtocol.computeCRC16(idleBytes)
        idleBytes.append(idleCrc.a)
        idleBytes.append(idleCrc.b)
        let idleObs = activeDriver.ingestNotification(data: Data(idleBytes), characteristicUUID: "FFE1", timestamp: Date(), uptime: 10.0)
        XCTAssertEqual(idleObs.count, 1)
        XCTAssertEqual(idleObs[0].powerEvidence?.tier, .motionDerived)
        XCTAssertEqual(idleObs[0].powerEvidence?.state, .off)

        // Active motion frame -> .motionDerived .on
        let e2 = try XCTUnwrap(FarDriverProtocol.data(fromHex: vE2Hex))
        let activeObs = activeDriver.ingestNotification(data: e2, characteristicUUID: "FFE1", timestamp: Date(), uptime: 11.0)
        XCTAssertEqual(activeObs.count, 1)
        XCTAssertEqual(activeObs[0].powerEvidence?.tier, .motionDerived)
        XCTAssertEqual(activeObs[0].powerEvidence?.state, .on)

        activeDriver.resetSession()
        XCTAssertEqual(activeDriver.frameStats.validFrames, 2)
    }

    func testFarDriverParser10000IterationFuzzNeverCrashes() throws {
        var prng = SeededPRNG(seed: 0x4641_5244_5249_5634)
        var acc = FarDriverFrameAccumulator()
        let driver = FarDriverControllerDriver()
        let passiveGuard = FarDriverCommandGuardPolicy(allowKeepalive: false)
        let activeGuard = FarDriverCommandGuardPolicy(allowKeepalive: true)
        let realE2 = try XCTUnwrap(FarDriverProtocol.data(fromHex: vE2Hex))

        for i in 0..<10_000 {
            let mode = i % 6
            let rawData: Data
            if mode == 0 {
                let bytes = prng.nextBytes(count: prng.nextInt(40) + 2)
                rawData = Data(bytes).dropFirst(prng.nextInt(3))
            } else if mode == 1 {
                var bytes = [UInt8]([0xAA, UInt8(prng.nextInt(256))])
                bytes.append(contentsOf: prng.nextBytes(count: prng.nextInt(24)))
                rawData = Data(bytes)
            } else if mode == 2 {
                let prefixLen = prng.nextInt(realE2.count + 1)
                var bytes = Array(realE2.prefix(prefixLen))
                bytes.append(contentsOf: prng.nextBytes(count: prng.nextInt(12)))
                rawData = Data(bytes)
            } else if mode == 3 {
                var combined = [UInt8](realE2) + [UInt8](realE2)
                if !combined.isEmpty {
                    combined[prng.nextInt(combined.count)] ^= UInt8(1 + prng.nextInt(255))
                }
                let sliceStart = prng.nextInt(min(4, combined.count + 1))
                rawData = Data(combined).dropFirst(sliceStart)
            } else if mode == 4 {
                var body = prng.nextBytes(count: 14)
                body[0] = 0xAA
                body[1] = UInt8(prng.nextInt(256))
                let crc = FarDriverProtocol.computeCRC16(body)
                body.append(crc.a)
                body.append(crc.b)
                rawData = Data([0x99] + body).dropFirst(1)
            } else {
                // Legacy Sum-16 BE frame or AT+VERSION probe
                if i % 12 == 5 {
                    rawData = (Data([0x11]) + Data("AT+VERSION\r\n".utf8)).dropFirst(1)
                } else {
                    var body = prng.nextBytes(count: 14)
                    body[0] = 0xAA
                    body[1] = UInt8(prng.nextInt(0x37))
                    let sum = FarDriverProtocol.computeLegacySum16(body)
                    body.append(UInt8((sum >> 8) & 0xFF))
                    body.append(UInt8(sum & 0xFF))
                    rawData = Data([0x77, 0x88] + body).dropFirst(2)
                }
            }

            _ = FarDriverProtocol.verifyCRC16(rawData)
            _ = FarDriverProtocol.verifyLegacySum16(rawData)
            _ = FarDriverProtocol.detectValidFormat(rawData)
            _ = FarDriverProtocol.parseFrame(rawData)
            _ = passiveGuard.validateOutbound(rawData, permission: .readOnlyTelemetry)
            _ = activeGuard.validateOutbound(rawData, permission: .readOnlyTelemetry)
            _ = driver.ingestNotification(data: rawData, characteristicUUID: "FFE1", timestamp: Date(), uptime: Double(i) * 0.01)

            let frames = acc.feed(rawData)
            for frame in frames {
                _ = FarDriverProtocol.parseFrame(frame)
            }
            if i % 500 == 0 {
                acc.reset()
                driver.resetSession()
            }
        }
    }
}
