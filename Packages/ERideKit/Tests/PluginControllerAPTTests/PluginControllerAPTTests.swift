// SPDX-License-Identifier: GPL-3.0-or-later

import ERideDomain
import Foundation
import PluginControllerAPT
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

private enum APTTestFrameBuilder {
    static func buildLegacyFrame(
        head: UInt8 = 0xDF,
        voltageVolts: Double,
        busCurrentAmps: Double,
        rpm: Int,
        mosTempC: Int,
        motorTempC: Int,
        brakeInControl: Bool = false,
        brakeInIO: Bool = false,
        nowError: UInt16 = 0,
        iqAct: Int = 0,
        gear: Int = 2
    ) -> Data {
        var f = [UInt8](repeating: 0, count: 32)
        f[0] = head
        let vRaw = UInt16(max(0, min(65535, Int((voltageVolts * 100.0).rounded()))))
        f[2] = UInt8(vRaw & 0xFF)
        f[3] = UInt8((vRaw >> 8) & 0xFF)
        let aRaw = encodeSM16(Int((busCurrentAmps * 10.0).rounded()))
        f[4] = UInt8(aRaw & 0xFF)
        f[5] = UInt8((aRaw >> 8) & 0xFF)
        let rRaw = encodeSM16(rpm)
        f[6] = UInt8(rRaw & 0xFF)
        f[7] = UInt8((rRaw >> 8) & 0xFF)
        f[8] = UInt8(max(0, min(255, mosTempC + 10)))
        if brakeInControl { f[9] |= 0x08 }
        f[12] = UInt8(max(0, min(255, motorTempC / 2)))
        if brakeInIO { f[17] |= 0x04 }
        f[19] = UInt8(nowError & 0xFF)
        f[20] = UInt8((nowError >> 8) & 0xFF)
        let iqRaw = encodeSM16(iqAct)
        f[21] = UInt8(iqRaw & 0xFF)
        f[22] = UInt8((iqRaw >> 8) & 0xFF)
        f[30] = UInt8(max(0, min(10, gear + 2)))
        return Data(f)
    }

    static func buildA8Payload(
        prefixBytes: [UInt8] = [0x01, 0x02, 0x24, 0x01, 0x1B],
        littleEndian: Bool = false,
        voltageVolts: Double,
        busCurrentAmps: Double,
        rpm: Int,
        mosTempC: Int,
        motorTempC: Int,
        phasePeakAmps: Double,
        throttleVolts: Double = 1.25,
        gear: UInt8 = 2,
        statusBits: UInt16 = 0,
        faultBits: UInt16 = 0,
        portBits: UInt16 = 0,
        iqRefRaw: Int16 = 0,
        iqActRaw: Int16 = 0,
        idRefRaw: Int16 = 0,
        idActRaw: Int16 = 0
    ) -> [UInt8] {
        var payload = prefixBytes
        func put16(_ v: UInt16) {
            if littleEndian {
                payload.append(UInt8(v & 0xFF))
                payload.append(UInt8((v >> 8) & 0xFF))
            } else {
                payload.append(UInt8((v >> 8) & 0xFF))
                payload.append(UInt8(v & 0xFF))
            }
        }
        put16(UInt16(max(0, min(65535, Int((voltageVolts * 10.0).rounded())))))
        put16(UInt16(bitPattern: Int16(max(-32768, min(32767, Int((busCurrentAmps * 10.0).rounded()))))))
        put16(UInt16(bitPattern: Int16(max(-32768, min(32767, rpm)))))
        payload.append(UInt8(max(0, min(255, mosTempC + 55))))
        payload.append(UInt8(max(0, min(255, motorTempC + 55))))
        put16(UInt16(max(0, min(65535, Int((phasePeakAmps * 10.0).rounded())))))
        put16(UInt16(max(0, min(65535, Int((throttleVolts * 100.0).rounded())))))
        payload.append(gear & 0x0F)
        put16(statusBits)
        put16(faultBits)
        put16(portBits)
        put16(UInt16(bitPattern: iqRefRaw))
        put16(UInt16(bitPattern: iqActRaw))
        put16(UInt16(bitPattern: idRefRaw))
        put16(UInt16(bitPattern: idActRaw))
        return payload
    }

    static func buildA8BinaryFrame(
        prefixBytes: [UInt8] = [0x24, 0x01, 0x1B],
        littleEndian: Bool = false,
        voltageVolts: Double,
        busCurrentAmps: Double,
        rpm: Int,
        mosTempC: Int,
        motorTempC: Int,
        phasePeakAmps: Double,
        throttleVolts: Double = 1.25,
        gear: UInt8 = 2,
        statusBits: UInt16 = 0,
        faultBits: UInt16 = 0,
        portBits: UInt16 = 0,
        iqRefRaw: Int16 = 0,
        iqActRaw: Int16 = 0,
        idRefRaw: Int16 = 0,
        idActRaw: Int16 = 0
    ) -> Data {
        let payload = buildA8Payload(
            prefixBytes: prefixBytes,
            littleEndian: littleEndian,
            voltageVolts: voltageVolts,
            busCurrentAmps: busCurrentAmps,
            rpm: rpm,
            mosTempC: mosTempC,
            motorTempC: motorTempC,
            phasePeakAmps: phasePeakAmps,
            throttleVolts: throttleVolts,
            gear: gear,
            statusBits: statusBits,
            faultBits: faultBits,
            portBits: portBits,
            iqRefRaw: iqRefRaw,
            iqActRaw: iqActRaw,
            idRefRaw: idRefRaw,
            idActRaw: idActRaw
        )
        return APTA8Codec.buildBinaryFrame(payload: payload)
    }

    static func buildA8CSVFrame(
        prefixBytes: [UInt8] = [0x24, 0x01],
        littleEndian: Bool = false,
        voltageVolts: Double,
        busCurrentAmps: Double,
        rpm: Int,
        mosTempC: Int,
        motorTempC: Int,
        phasePeakAmps: Double,
        throttleVolts: Double = 1.25,
        gear: UInt8 = 2,
        statusBits: UInt16 = 0,
        faultBits: UInt16 = 0,
        portBits: UInt16 = 0,
        iqRefRaw: Int16 = 0,
        iqActRaw: Int16 = 0,
        idRefRaw: Int16 = 0,
        idActRaw: Int16 = 0,
        appendNewline: Bool = true
    ) -> Data {
        let payload = buildA8Payload(
            prefixBytes: prefixBytes,
            littleEndian: littleEndian,
            voltageVolts: voltageVolts,
            busCurrentAmps: busCurrentAmps,
            rpm: rpm,
            mosTempC: mosTempC,
            motorTempC: motorTempC,
            phasePeakAmps: phasePeakAmps,
            throttleVolts: throttleVolts,
            gear: gear,
            statusBits: statusBits,
            faultBits: faultBits,
            portBits: portBits,
            iqRefRaw: iqRefRaw,
            iqActRaw: iqActRaw,
            idRefRaw: idRefRaw,
            idActRaw: idActRaw
        )
        let tokens = payload.map { String(format: "%02X", $0) }
        let line = APTA8Codec.buildCSVFrame(fields: tokens) + (appendNewline ? "\r\n" : "")
        return Data(line.utf8)
    }

    private static func encodeSM16(_ value: Int) -> UInt16 {
        let mag = UInt16(min(0x7FFF, abs(value)))
        return value < 0 ? (0x8000 | mag) : mag
    }
}

final class PluginControllerAPTTests: XCTestCase {
    func testProtocolConstantsSubstitutionTablesAndReadOnlyCommands() {
        XCTAssertEqual(APTProtocol.a8SumR.count, 256)
        XCTAssertEqual(APTProtocol.a8SumT.count, 256)
        XCTAssertEqual(APTProtocol.cmdRealtimeV5, Data([0xFD, 0x48, 0x55]))
        XCTAssertEqual(APTProtocol.cmdRealtimeV6, Data([0xFD, 0x48, 0x60]))
        XCTAssertEqual(APTProtocol.cmdRealtimeAusi, Data([0xFD, 0x48, 0x56]))
        XCTAssertEqual(APTProtocol.a8InitPacket, Data([0xA8, 0x02, 0x01, 0x22, 0x0A, 0x2A, 0x95, 0x8A]))
        XCTAssertEqual(APTProtocol.a8RealtimePacket, Data([0xA8, 0x02, 0x01, 0x24, 0x01, 0x1B, 0x8C, 0x95]))
        XCTAssertEqual(APTProtocol.a8InitFrameString, "A8,02,01,22,0A,2A,59,A6")
        XCTAssertEqual(APTProtocol.a8InitDelayMs, 120)
        XCTAssertEqual(APTProtocol.a8PollIntervalMs, 80)
        XCTAssertEqual(APTProtocol.preferredNotifyUUIDs.last, APTProtocol.ffe2CharacteristicUUIDString)
        XCTAssertEqual(APTProtocol.allowedReadOnlyCommands.count, 5)
    }

    func testLegacyWarmupSignMagnitudeReverseSpeedAndTierSwitching() throws {
        let driver = APTControllerDriver(
            config: APTVehicleConfig(protocolMode: .legacy, gearRatio: 1.0, speedCalibrationFactor: 1.0),
            circumferenceMeters: 1.42
        )

        XCTAssertEqual(driver.initialHandshakeCommands(), [APTProtocol.cmdRealtimeV5])

        // Initial poll stays on V5; after 1.2s without locked frame switches to V6 (FD4860)
        let poll0 = try XCTUnwrap(driver.pollCommand(speedKmh: nil, powerWatts: nil, nowUptime: 10.0))
        XCTAssertEqual(poll0.command, APTProtocol.cmdRealtimeV5)
        XCTAssertEqual(poll0.suggestedIntervalMs, 100)

        let sampleLegacy = APTTestFrameBuilder.buildLegacyFrame(
            head: 0xDF,
            voltageVolts: 72.45,
            busCurrentAmps: -18.5,
            rpm: -400,
            mosTempC: 42,
            motorTempC: 64,
            brakeInControl: true,
            nowError: 0x0010,
            iqAct: -120,
            gear: 3
        )

        // Two warmup frames (< 3) must NOT emit telemetry or prematurely lock tier,
        // and extend the active tier timer from 10.5s by binaryTierWindowSeconds (1.80s)
        let twoWarmup = driver.ingestNotification(
            data: sampleLegacy + sampleLegacy,
            characteristicUUID: "FFE1",
            timestamp: Date(),
            uptime: 10.5
        )
        XCTAssertTrue(twoWarmup.isEmpty)

        // At 12.0s (1.5s after warmup at 10.5s < 1.80s), warmup keepalive holds V5
        let holdV5 = try XCTUnwrap(driver.pollCommand(speedKmh: nil, powerWatts: nil, nowUptime: 12.0))
        XCTAssertEqual(holdV5.command, APTProtocol.cmdRealtimeV5)
        XCTAssertEqual(holdV5.suggestedIntervalMs, 100)

        // Past 1.80s of silence after last warmup (10.5 + 1.85 = 12.35s) -> advances to FD4860 (120ms) and resets warmup count
        let pollSwitch = try XCTUnwrap(driver.pollCommand(speedKmh: nil, powerWatts: nil, nowUptime: 12.35))
        XCTAssertEqual(pollSwitch.command, APTProtocol.cmdRealtimeV6)
        XCTAssertEqual(pollSwitch.suggestedIntervalMs, 120)

        // Feed garbage + 3 warmup frames -> still discarded
        let warmupBurst = Data([0x01, 0x02, 0xDF, 0xFF, 0xFF]) + sampleLegacy + sampleLegacy + sampleLegacy
        let warmObs = driver.ingestNotification(
            data: warmupBurst,
            characteristicUUID: "FFE1",
            timestamp: Date(),
            uptime: 12.5
        )
        XCTAssertTrue(warmObs.isEmpty)

        // 4th valid frame emits full live observation and locks V6 tier
        let liveObs = driver.ingestNotification(
            data: sampleLegacy,
            characteristicUUID: "FFE1",
            timestamp: Date(),
            uptime: 12.6
        )
        XCTAssertEqual(liveObs.count, 1)
        let obs = liveObs[0]
        XCTAssertEqual(obs.origin.domain, .controller)
        XCTAssertEqual(obs.origin.pluginID, APTControllerDriver.pluginID)
        XCTAssertEqual(obs.busVoltageVolts ?? 0, 72.45, accuracy: 0.02)
        XCTAssertEqual(obs.batteryVoltageVolts ?? 0, 72.45, accuracy: 0.02)
        XCTAssertEqual(obs.lineCurrentAmps ?? 0, -18.5, accuracy: 0.05)
        XCTAssertEqual(obs.powerWatts ?? 0, 72.45 * -18.5, accuracy: 2.0)
        XCTAssertEqual(obs.motorRPM, 400)
        XCTAssertEqual(obs.speedKmh ?? 0, 400.0 * 1.42 * 60.0 / 1000.0, accuracy: 0.02)
        XCTAssertEqual(obs.controllerTempC ?? 0, 42.0, accuracy: 0.01)
        XCTAssertEqual(obs.motorTempC ?? 0, 64.0, accuracy: 0.01)
        XCTAssertEqual(obs.phaseCurrentAmps ?? 0, 120.0, accuracy: 0.1)
        XCTAssertEqual(obs.controllerGear, 3)
        XCTAssertEqual(obs.controllerFaultFlags, 0x0010)
        XCTAssertEqual(obs.powerEvidence?.tier, .ignitionSwitched)
        XCTAssertEqual(obs.powerEvidence?.state, .on)
        XCTAssertEqual(obs.diagnostics["apt.variant"], APTProtocolVariant.legacyV6.rawValue)
        XCTAssertEqual(obs.diagnostics["apt.brake"], "1")
        XCTAssertEqual(obs.diagnostics["apt.rawRpm"], "-400")
        let legacySummary = try XCTUnwrap(obs.controllerSummary)
        XCTAssertEqual(legacySummary.protocolLabel, APTProtocolVariant.legacyV6.displayLabel)
        XCTAssertEqual(legacySummary.brakeActive, true)
        XCTAssertNil(legacySummary.throttleDisplayText)
        XCTAssertEqual(legacySummary.faultSummary, "故障码 0x0010")
        XCTAssertTrue(legacySummary.hasFault)
        XCTAssertGreaterThanOrEqual(legacySummary.validFrames ?? 0, 4)
        XCTAssertEqual(legacySummary.checksumErrors, 0)
        XCTAssertFalse((legacySummary.rawFrameHex ?? "").isEmpty)
        XCTAssertEqual(driver.detectedProtocolVariant, .legacyV6)

        // Once locked, poll stays on FD4860 even far past 1.2s
        let lockedPoll = try XCTUnwrap(driver.pollCommand(speedKmh: 34.0, powerWatts: -1340.0, nowUptime: 25.0))
        XCTAssertEqual(lockedPoll.command, APTProtocol.cmdRealtimeV6)

        // Parameter-table headers 0xF2 / 0xF0 must never decode as realtime
        let paramF2 = APTTestFrameBuilder.buildLegacyFrame(head: 0xF2, voltageVolts: 72.0, busCurrentAmps: 10.0, rpm: 300, mosTempC: 40, motorTempC: 55)
        let paramF0 = APTTestFrameBuilder.buildLegacyFrame(head: 0xF0, voltageVolts: 72.0, busCurrentAmps: 10.0, rpm: 300, mosTempC: 40, motorTempC: 55)
        var acc = APTLegacyFrameAccumulator()
        XCTAssertTrue(acc.feed(paramF2 + paramF0).frames.isEmpty)

        // Misaligned stream with embedded 0xF2 recovers cleanly with 2-frame boundary confirmation
        let goodDF = APTTestFrameBuilder.buildLegacyFrame(head: 0xDF, voltageVolts: 72.0, busCurrentAmps: 24.2, rpm: 300, mosTempC: 40, motorTempC: 55)
        let misaligned = Data(goodDF.dropFirst(4)) + goodDF + goodDF
        let resynced = acc.feed(misaligned)
        XCTAssertEqual(resynced.frames.count, 2)
        XCTAssertTrue(resynced.frames.allSatisfy { $0.first == 0xDF })

        // Negative raw legacy gear (f[30] == 0 -> -2, f[30] == 1 -> -1) sanitizes to nil (never renders "-2档")
        let zeroGearByteFrame = APTTestFrameBuilder.buildLegacyFrame(
            voltageVolts: 72.0,
            busCurrentAmps: 5.0,
            rpm: 120,
            mosTempC: 35,
            motorTempC: 42,
            gear: -2
        )
        let parsedZeroGear = try XCTUnwrap(APTLegacyCodec.parseRealtimeFrame(zeroGearByteFrame))
        XCTAssertNil(parsedZeroGear.gear)
    }

    func testA8BinaryChunkedEmbeddedMagicAndParkedTieBreak() throws {
        let driver = APTControllerDriver(
            config: APTVehicleConfig(protocolMode: .a8),
            circumferenceMeters: 1.42
        )
        XCTAssertEqual(driver.initialHandshakeCommands(), [APTProtocol.a8InitPacket])
        XCTAssertEqual(driver.defaultPollIntervalMs, APTProtocol.a8InitDelayMs)
        let firstPoll = try XCTUnwrap(driver.pollCommand(speedKmh: nil, powerWatts: nil, nowUptime: 10.0))
        XCTAssertEqual(firstPoll.command, APTProtocol.a8RealtimePacket)
        XCTAssertEqual(firstPoll.suggestedIntervalMs, APTProtocol.a8PollIntervalMs)

        // Binary A8 24 01 1B frame with embedded 0xA8 byte (42.4V = 0x01A8) split across 20B BLE chunks
        let binFrame = APTTestFrameBuilder.buildA8BinaryFrame(
            prefixBytes: [0x24, 0x01, 0x1B],
            littleEndian: false,
            voltageVolts: 42.4,
            busCurrentAmps: 25.0,
            rpm: 500,
            mosTempC: 41,
            motorTempC: 56,
            phasePeakAmps: 68.5,
            throttleVolts: 1.85,
            gear: 3,
            statusBits: (1 << 4),
            faultBits: (1 << 2) | 0xF000 // upper bits masked off -> 0x0004
        )
        let part1 = driver.ingestNotification(data: binFrame.prefix(20), characteristicUUID: "FFE1", timestamp: Date(), uptime: 10.0)
        XCTAssertTrue(part1.isEmpty)

        let part2 = driver.ingestNotification(data: binFrame.dropFirst(20), characteristicUUID: "FFE1", timestamp: Date(), uptime: 10.05)
        XCTAssertEqual(part2.count, 1)
        let obs = part2[0]
        XCTAssertEqual(obs.busVoltageVolts ?? 0, 42.4, accuracy: 0.05)
        XCTAssertEqual(obs.lineCurrentAmps ?? 0, 25.0, accuracy: 0.05)
        XCTAssertEqual(obs.powerWatts ?? 0, 42.4 * 25.0, accuracy: 1.0)
        XCTAssertEqual(obs.motorRPM, 500)
        XCTAssertEqual(obs.speedKmh ?? 0, 500.0 * 1.42 * 60.0 / 1000.0, accuracy: 0.02)
        XCTAssertEqual(obs.phaseCurrentAmps ?? 0, 68.5, accuracy: 0.05)
        XCTAssertEqual(obs.controllerTempC ?? 0, 41.0, accuracy: 0.01)
        XCTAssertEqual(obs.motorTempC ?? 0, 56.0, accuracy: 0.01)
        XCTAssertEqual(obs.controllerGear, 3)
        XCTAssertEqual(obs.controllerFaultFlags, 0x0004)
        XCTAssertEqual(obs.diagnostics["apt.variant"], APTProtocolVariant.a8Binary.rawValue)
        XCTAssertEqual(obs.diagnostics["apt.brake"], "1")
        XCTAssertEqual(obs.diagnostics["apt.throttleVolts"], "1.85")
        let a8Summary = try XCTUnwrap(obs.controllerSummary)
        XCTAssertEqual(a8Summary.protocolLabel, APTProtocolVariant.a8Binary.displayLabel)
        XCTAssertEqual(a8Summary.brakeActive, true)
        XCTAssertEqual(a8Summary.throttleDisplayText, "1.85 V")
        XCTAssertEqual(a8Summary.faultSummary, "故障码 0x0004")
        XCTAssertTrue(a8Summary.hasFault)
        XCTAssertEqual(a8Summary.validFrames, 1)
        XCTAssertEqual(a8Summary.checksumErrors, 0)
        XCTAssertFalse((a8Summary.rawFrameHex ?? "").isEmpty)

        // Parked 77.0V (0x0302) / 0A / 0RPM tie-break: withholds 2 frames, resolves BE on 3rd
        let parkedBE = APTTestFrameBuilder.buildA8BinaryFrame(
            prefixBytes: [0x24, 0x01, 0x1B],
            littleEndian: false,
            voltageVolts: 77.0,
            busCurrentAmps: 0.0,
            rpm: 0,
            mosTempC: 28,
            motorTempC: 30,
            phasePeakAmps: 0.0,
            throttleVolts: 0.0
        )
        let parkedDriver = APTControllerDriver(config: APTVehicleConfig(protocolMode: .a8), circumferenceMeters: 1.42)
        XCTAssertTrue(parkedDriver.ingestNotification(data: parkedBE, characteristicUUID: "FFE1", timestamp: Date(), uptime: 20.0).isEmpty)
        XCTAssertTrue(parkedDriver.ingestNotification(data: parkedBE, characteristicUUID: "FFE1", timestamp: Date(), uptime: 20.08).isEmpty)
        let thirdObs = parkedDriver.ingestNotification(data: parkedBE, characteristicUUID: "FFE1", timestamp: Date(), uptime: 20.16)
        XCTAssertEqual(thirdObs.count, 1)
        XCTAssertEqual(thirdObs[0].busVoltageVolts ?? 0, 77.0, accuracy: 0.05)
        XCTAssertEqual(thirdObs[0].speedKmh ?? -1, 0.0, accuracy: 0.01)
    }

    func testA8CSVFallbackByteSplitInvarianceAndAmbiguityProtection() throws {
        // 1. BE off=6 frame with phasePeak=0 falls back to |iqActRaw|/10
        let beOff6 = APTTestFrameBuilder.buildA8CSVFrame(
            prefixBytes: [0x01, 0x02, 0x24, 0x01, 0x00, 0x00],
            littleEndian: false,
            voltageVolts: 76.8,
            busCurrentAmps: 52.0,
            rpm: 600,
            mosTempC: 48,
            motorTempC: 72,
            phasePeakAmps: 0.0,
            throttleVolts: 2.15,
            gear: 3,
            statusBits: (1 << 4),
            faultBits: (1 << 2),
            iqRefRaw: 900,
            iqActRaw: -855,
            idRefRaw: -120,
            idActRaw: -115,
            appendNewline: true
        )
        let beDriver = APTControllerDriver(config: APTVehicleConfig(protocolMode: .a8), circumferenceMeters: 1.42)
        let beObs = beDriver.ingestNotification(data: beOff6, characteristicUUID: "FF01", timestamp: Date(), uptime: 5.0)
        XCTAssertEqual(beObs.count, 1)
        XCTAssertEqual(beObs[0].busVoltageVolts ?? 0, 76.8, accuracy: 0.05)
        XCTAssertEqual(beObs[0].phaseCurrentAmps ?? 0, 85.5, accuracy: 0.05)
        XCTAssertEqual(beObs[0].diagnostics["apt.variant"], APTProtocolVariant.a8CSV.rawValue)

        // 2. Concatenated LE CSV frames without newline split into 20B chunks
        let le1 = APTTestFrameBuilder.buildA8CSVFrame(
            prefixBytes: [0x24, 0x01],
            littleEndian: true,
            voltageVolts: 76.2,
            busCurrentAmps: 28.0,
            rpm: 480,
            mosTempC: 46,
            motorTempC: 68,
            phasePeakAmps: 75.0,
            throttleVolts: 1.95,
            gear: 2,
            appendNewline: false
        )
        let le2 = APTTestFrameBuilder.buildA8CSVFrame(
            prefixBytes: [0x24, 0x01],
            littleEndian: true,
            voltageVolts: 75.5,
            busCurrentAmps: -12.0,
            rpm: -250,
            mosTempC: 49,
            motorTempC: 73,
            phasePeakAmps: 112.5,
            throttleVolts: 0.85,
            gear: 1,
            portBits: (1 << 5),
            appendNewline: true
        )
        let combined = [UInt8](le1) + [UInt8](le2)
        let leDriver = APTControllerDriver(config: APTVehicleConfig(protocolMode: .a8), circumferenceMeters: 1.42)
        var allObs: [TelemetryObservation] = []
        var offset = 0
        while offset < combined.count {
            let end = min(offset + 20, combined.count)
            allObs.append(contentsOf: leDriver.ingestNotification(
                data: Data(combined[offset..<end]),
                characteristicUUID: "FFF1",
                timestamp: Date(),
                uptime: 6.0
            ))
            offset = end
        }
        XCTAssertEqual(allObs.count, 2)
        XCTAssertEqual(allObs[1].busVoltageVolts ?? 0, 75.5, accuracy: 0.05)
        XCTAssertEqual(allObs[1].lineCurrentAmps ?? 0, -12.0, accuracy: 0.05)
        XCTAssertEqual(allObs[1].motorRPM, 250)
        XCTAssertEqual(allObs[1].phaseCurrentAmps ?? 0, 112.5, accuracy: 0.05)
        XCTAssertEqual(allObs[1].diagnostics["apt.brake"], "1")

        // 3. Exhaustive byte-split invariance for literal `,A8,` inside payload & truncated comma prefix
        let literalA8 = APTTestFrameBuilder.buildA8CSVFrame(
            prefixBytes: [0x24, 0x01],
            littleEndian: false,
            voltageVolts: 42.4,
            busCurrentAmps: 15.0,
            rpm: 300,
            mosTempC: 35,
            motorTempC: 45,
            phasePeakAmps: 42.4,
            appendNewline: true
        )
        let truncatedThenReal = Data("A8,24,01,02,FF,".utf8) + literalA8
        for stream in [literalA8, truncatedThenReal] {
            var baseAcc = APTA8FrameAccumulator()
            let baseline = baseAcc.feed(stream).frames
            XCTAssertEqual(baseline.count, 1)
            let rawBytes = [UInt8](stream)
            for splitAt in 1..<rawBytes.count {
                var acc = APTA8FrameAccumulator()
                let r1 = acc.feed(Data(rawBytes[0..<splitAt]))
                let r2 = acc.feed(Data(rawBytes[splitAt..<rawBytes.count]))
                XCTAssertEqual(r1.frames + r2.frames, baseline, "Diverged at byte split \(splitAt)")
            }
        }

        // 4. LE 77V/1A/5RPM/peak=0/thrV=0 must never misdecode as BE 51.5V/256A/1280RPM
        let leEdge = APTTestFrameBuilder.buildA8CSVFrame(
            prefixBytes: [0x24, 0x01],
            littleEndian: true,
            voltageVolts: 77.0,
            busCurrentAmps: 1.0,
            rpm: 5,
            mosTempC: 30,
            motorTempC: 35,
            phasePeakAmps: 0.0,
            throttleVolts: 0.0,
            appendNewline: true
        )
        let parsedEdge = try XCTUnwrap(APTA8Codec.parseCSVFrame(String(decoding: leEdge, as: UTF8.self)))
        if let sample = APTA8Codec.parseRealtimePayload(parsedEdge.payload) {
            XCTAssertTrue(sample.isLittleEndian)
            XCTAssertEqual(sample.voltageVolts, 77.0, accuracy: 0.05)
            XCTAssertEqual(sample.busCurrentAmps, 1.0, accuracy: 0.05)
            XCTAssertEqual(sample.rawRpm, 5)
        }
        // 5. Malformed newline-less stream with hundreds of A8 headers stays bounded and recovers trailing valid frame
        var malformedTail = Data()
        for _ in 0..<200 {
            malformedTail.append(contentsOf: "A8,01,02".utf8)
        }
        malformedTail.append(contentsOf: literalA8)
        var boundedAcc = APTA8FrameAccumulator()
        let boundedRes = boundedAcc.feed(malformedTail)
        XCTAssertEqual(boundedRes.frames.count, 1)
    }

    func testAutoModeProbesAllVariantsWrapsToA8AndAcceptsLateSplitA8() throws {
        // 1. Un-squeezed probe rotation: A8 (2.4s window, init retry at 1.4s with 120ms quiet window)
        //    -> V5 (1.8s) -> V6 (1.8s) -> AUSI (1.8s) -> wraps to A8 init (7.8s total < 8.3s write-mode flip)
        let driver = APTControllerDriver(config: APTVehicleConfig(protocolMode: .auto), circumferenceMeters: 1.50)
        XCTAssertEqual(APTControllerDriver.autoA8WindowSeconds, 2.4, accuracy: 0.001)
        XCTAssertEqual(APTControllerDriver.a8InitRetrySeconds, 1.4, accuracy: 0.001)
        XCTAssertEqual(APTControllerDriver.binaryTierWindowSeconds, 1.8, accuracy: 0.001)
        XCTAssertEqual(driver.initialHandshakeCommands(), [APTProtocol.a8InitPacket])
        XCTAssertEqual(driver.defaultPollIntervalMs, APTProtocol.a8InitDelayMs)
        XCTAssertTrue(driver.linkProfile.requiresUnfilteredForegroundScan)
        XCTAssertEqual(driver.minimumWriteModeProbeSeconds, 8.3, accuracy: 0.001)
        XCTAssertEqual(driver.extraHandshakeGraceSeconds, 16.6, accuracy: 0.001)
        XCTAssertTrue(driver.supportsWriteModeAutoFlip)
        XCTAssertEqual(driver.linkProfile.silentWriteFlipTimeoutSeconds, 8.3, accuracy: 0.001)

        let firstPoll = try XCTUnwrap(driver.pollCommand(speedKmh: nil, powerWatts: nil, nowUptime: 10.0))
        XCTAssertEqual(firstPoll.command, APTProtocol.a8RealtimePacket)
        XCTAssertEqual(firstPoll.suggestedIntervalMs, APTProtocol.a8PollIntervalMs)

        // Short CSV TX echo containing `24 01` MUST NOT refresh tierStartedUptime or starve init retry / tier rotation
        let csvEcho = Data("A8,02,01,24,01,1B,8C,95\r\n".utf8)
        XCTAssertTrue(driver.ingestNotification(data: csvEcho, characteristicUUID: "FFE1", timestamp: Date(), uptime: 10.80).isEmpty)
        let retryInit = try XCTUnwrap(driver.pollCommand(speedKmh: nil, powerWatts: nil, nowUptime: 11.45))
        XCTAssertEqual(retryInit.command, APTProtocol.a8InitPacket)
        XCTAssertEqual(retryInit.suggestedIntervalMs, APTProtocol.a8InitDelayMs)
        XCTAssertTrue(driver.ingestNotification(data: csvEcho, characteristicUUID: "FFE1", timestamp: Date(), uptime: 12.00).isEmpty)
        let postRetryPoll = try XCTUnwrap(driver.pollCommand(speedKmh: nil, powerWatts: nil, nowUptime: 12.10))
        XCTAssertEqual(postRetryPoll.command, APTProtocol.a8RealtimePacket)
        XCTAssertEqual(postRetryPoll.suggestedIntervalMs, APTProtocol.a8PollIntervalMs)

        // Past 2.4s (despite repeated CSV echoes!) -> switches to Legacy V5 (FD4855)
        let v5 = try XCTUnwrap(driver.pollCommand(speedKmh: nil, powerWatts: nil, nowUptime: 12.45))
        XCTAssertEqual(v5.command, APTProtocol.cmdRealtimeV5)
        XCTAssertEqual(v5.suggestedIntervalMs, 100)

        // Past +1.8s -> switches to Legacy V6 (FD4860)
        let v6 = try XCTUnwrap(driver.pollCommand(speedKmh: nil, powerWatts: nil, nowUptime: 14.30))
        XCTAssertEqual(v6.command, APTProtocol.cmdRealtimeV6)
        XCTAssertEqual(v6.suggestedIntervalMs, 120)

        // Past +1.8s -> switches to APT AUSI (FD4856)
        let ausi = try XCTUnwrap(driver.pollCommand(speedKmh: nil, powerWatts: nil, nowUptime: 16.15))
        XCTAssertEqual(ausi.command, APTProtocol.cmdRealtimeAusi)
        XCTAssertEqual(ausi.suggestedIntervalMs, 100)

        // Past +1.8s -> wraps back to A8 init with 120ms quiet window
        let wrapA8 = try XCTUnwrap(driver.pollCommand(speedKmh: nil, powerWatts: nil, nowUptime: 18.00))
        XCTAssertEqual(wrapA8.command, APTProtocol.a8InitPacket)
        XCTAssertEqual(wrapA8.suggestedIntervalMs, APTProtocol.a8InitDelayMs)
        let postWrapPoll = try XCTUnwrap(driver.pollCommand(speedKmh: nil, powerWatts: nil, nowUptime: 18.12))
        XCTAssertEqual(postWrapPoll.command, APTProtocol.a8RealtimePacket)
        XCTAssertEqual(postWrapPoll.suggestedIntervalMs, APTProtocol.a8PollIntervalMs)

        // 2. Late split A8 arriving after switching into Legacy V5 still locks A8 cleanly
        let lateDriver = APTControllerDriver(config: APTVehicleConfig(protocolMode: .auto), circumferenceMeters: 1.50)
        _ = lateDriver.pollCommand(speedKmh: nil, powerWatts: nil, nowUptime: 10.0)
        let splitA8 = APTTestFrameBuilder.buildA8BinaryFrame(
            prefixBytes: [0x24, 0x01, 0x1B],
            voltageVolts: 72.0,
            busCurrentAmps: 3.0,
            rpm: 400,
            mosTempC: 30,
            motorTempC: 40,
            phasePeakAmps: 8.0
        )
        XCTAssertTrue(lateDriver.ingestNotification(data: splitA8.prefix(12), characteristicUUID: "FFE1", timestamp: Date(), uptime: 12.3).isEmpty)
        XCTAssertEqual(lateDriver.pollCommand(speedKmh: nil, powerWatts: nil, nowUptime: 12.45)?.command, APTProtocol.cmdRealtimeV5)
        let lateObs = lateDriver.ingestNotification(data: splitA8.dropFirst(12), characteristicUUID: "FFE1", timestamp: Date(), uptime: 12.5)
        XCTAssertEqual(lateObs.count, 1)
        XCTAssertEqual(lateObs[0].speedKmh ?? 0, 36.0, accuracy: 0.02)
        XCTAssertEqual(lateDriver.detectedProtocolVariant, .a8Binary)
        XCTAssertEqual(lateDriver.pollCommand(speedKmh: 36.0, powerWatts: 216.0, nowUptime: 20.0)?.command, APTProtocol.a8RealtimePacket)
    }

    func testNonZeroStartIndexDataSlicesSafeAcrossAllEntryPoints() throws {
        let legacyFrame = APTTestFrameBuilder.buildLegacyFrame(
            voltageVolts: 72.0,
            busCurrentAmps: 10.0,
            rpm: 300,
            mosTempC: 35,
            motorTempC: 45
        )
        let slicedLegacy = (Data([0xDE, 0xAD]) + legacyFrame).dropFirst(2)
        XCTAssertNotEqual(slicedLegacy.startIndex, 0)
        XCTAssertTrue(APTLegacyCodec.isPlausibleRealtimeFrame(slicedLegacy))
        XCTAssertNotNil(APTLegacyCodec.parseRealtimeFrame(slicedLegacy))

        var legAcc = APTLegacyFrameAccumulator()
        XCTAssertEqual(legAcc.feed(slicedLegacy).frames.count, 1)

        let a8Frame = APTTestFrameBuilder.buildA8BinaryFrame(
            prefixBytes: [0x24, 0x01, 0x1B],
            voltageVolts: 72.5,
            busCurrentAmps: 15.0,
            rpm: 450,
            mosTempC: 38,
            motorTempC: 50,
            phasePeakAmps: 32.0
        )
        let slicedA8 = (Data([0xBE, 0xEF, 0x01]) + a8Frame).dropFirst(3)
        XCTAssertNotEqual(slicedA8.startIndex, 0)
        let parsedA8 = try XCTUnwrap(APTA8Codec.parseBinaryFrame(slicedA8))
        let slicedPayload = (Data([0x11, 0x22]) + Data(parsedA8.payload)).dropFirst(2)
        XCTAssertNotEqual(slicedPayload.startIndex, 0)
        XCTAssertNotNil(APTA8Codec.parseRealtimePayload(slicedPayload))

        var a8Acc = APTA8FrameAccumulator()
        XCTAssertEqual(a8Acc.feed(slicedA8).frames.count, 1)

        let driver = APTControllerDriver(config: APTVehicleConfig(protocolMode: .a8))
        let obs = driver.ingestNotification(data: slicedA8, characteristicUUID: "FFE1", timestamp: Date(), uptime: 2.0)
        XCTAssertEqual(obs.count, 1)
        XCTAssertEqual(obs[0].motorRPM, 450)

        let policy = APTCommandGuardPolicy()
        let slicedCmd = (Data([0x99, 0x88]) + APTProtocol.a8RealtimePacket).dropFirst(2)
        XCTAssertNotEqual(slicedCmd.startIndex, 0)
        XCTAssertEqual(policy.validateOutbound(slicedCmd, permission: .readOnlyTelemetry), .allowed)

        let cfgData = try XCTUnwrap(APTVehicleConfig(autoConnect: false, protocolMode: .ausi, gearRatio: 2.5).encodedData())
        let slicedCfg = (Data([0xAA, 0xBB]) + cfgData).dropFirst(2)
        XCTAssertNotEqual(slicedCfg.startIndex, 0)
        let decodedCfg = try XCTUnwrap(APTVehicleConfig.decode(from: slicedCfg))
        XCTAssertFalse(decodedCfg.autoConnect)
        XCTAssertEqual(decodedCfg.protocolMode, .ausi)
        XCTAssertEqual(decodedCfg.gearRatio, 2.5, accuracy: 0.001)
    }

    func testSentinelAndOverflowSanitization() throws {
        // Legacy: 0xFFFF voltage / 0xFF temp / out-of-range gear rejected
        var badLegacy = [UInt8](repeating: 0xFF, count: 32)
        badLegacy[0] = 0xDF
        XCTAssertFalse(APTLegacyCodec.isPlausibleRealtimeFrame(badLegacy))
        XCTAssertNil(APTLegacyCodec.parseRealtimeFrame(badLegacy))

        // Legacy: 0xFFFF nowError -> nil faultFlags; 0xFFFF iqAct (-32767) -> nil phaseCurrentAmps
        let sentinelErrorLegacy = APTTestFrameBuilder.buildLegacyFrame(
            voltageVolts: 72.0,
            busCurrentAmps: 12.0,
            rpm: 200,
            mosTempC: 35,
            motorTempC: 44,
            nowError: 0xFFFF,
            iqAct: 32_767
        )
        let parsedLegacy = try XCTUnwrap(APTLegacyCodec.parseRealtimeFrame(sentinelErrorLegacy))
        XCTAssertNil(parsedLegacy.faultFlags)
        XCTAssertNil(parsedLegacy.phaseCurrentAmps)

        // A8: short payload (<12B) safely returns nil
        XCTAssertNil(APTA8Codec.parseRealtimePayload([0x24, 0x01, 0x02, 0xBC, 0x00, 0x64, 0x01, 0x90]))

        // A8: 0xFF mosTemp or 0xFF motorTemp sentinel rejected (both 3B and 5B prefixes; never mis-locks onto header bytes!)
        var a8Payload = APTTestFrameBuilder.buildA8Payload(
            prefixBytes: [0x24, 0x01, 0x1B],
            voltageVolts: 72.0,
            busCurrentAmps: 10.0,
            rpm: 200,
            mosTempC: 30,
            motorTempC: 40,
            phasePeakAmps: 25.0
        )
        a8Payload[3 + 7] = 0xFF // motorTemp sentinel
        XCTAssertNil(APTA8Codec.parseRealtimePayload(a8Payload))
        XCTAssertEqual(APTA8Codec.resolveRealtimePayload(a8Payload), .unparseable)

        var a8FiveBytePrefix = APTTestFrameBuilder.buildA8Payload(
            prefixBytes: [0x01, 0x02, 0x24, 0x01, 0x1B],
            voltageVolts: 72.0,
            busCurrentAmps: 10.0,
            rpm: 200,
            mosTempC: 30,
            motorTempC: 40,
            phasePeakAmps: 25.0
        )
        a8FiveBytePrefix[5 + 7] = 0xFF
        XCTAssertNil(APTA8Codec.parseRealtimePayload(a8FiveBytePrefix))
        XCTAssertEqual(APTA8Codec.resolveRealtimePayload(a8FiveBytePrefix), .unparseable)

        // A8: Int16.min iqActRaw does not crash or leak 3276.8A
        let a8MinIq = APTTestFrameBuilder.buildA8Payload(
            prefixBytes: [0x24, 0x01, 0x1B],
            voltageVolts: 72.0,
            busCurrentAmps: 0.0,
            rpm: 100,
            mosTempC: 30,
            motorTempC: 40,
            phasePeakAmps: 0.0,
            iqActRaw: Int16.min
        )
        let sampleMinIq = try XCTUnwrap(APTA8Codec.parseRealtimePayload(a8MinIq))
        XCTAssertEqual(sampleMinIq.phaseCurrentAmps ?? -1, 0.0, accuracy: 0.001)

        // Speed math rejects NaN / Infinity / zero parameters
        XCTAssertNil(APTProtocol.computeSpeedKmh(rawRpm: 500, circumferenceMeters: .nan))
        XCTAssertNil(APTProtocol.computeSpeedKmh(rawRpm: 500, circumferenceMeters: 1.42, gearRatio: .infinity))
        XCTAssertNil(APTProtocol.computeSpeedKmh(rawRpm: 500, circumferenceMeters: 1.42, speedCalibrationFactor: 0))
    }

    func testCommandGuardPolicyFailClosedMatrix() {
        let policy = APTCommandGuardPolicy()
        let allowed = [
            APTProtocol.cmdRealtimeV5,
            APTProtocol.cmdRealtimeV6,
            APTProtocol.cmdRealtimeAusi,
            APTProtocol.a8InitPacket,
            APTProtocol.a8RealtimePacket
        ]

        for cmd in allowed {
            XCTAssertEqual(policy.validateOutbound(cmd, permission: .readOnlyTelemetry), .allowed)
            XCTAssertFalse(policy.validateOutbound(cmd, permission: .whitelistedDisplayControl).isAllowed)
            XCTAssertFalse(policy.validateOutbound(cmd, permission: .explicitUserPairing).isAllowed)
        }

        // Construct valid-checksum A8 parameter write (0x25) -> MUST be rejected!
        let validChecksumWriteA8 = APTA8Codec.buildBinaryFrame(payload: [0x02, 0x01, 0x25, 0x01, 0x00])
        let forbidden: [Data] = [
            Data(),
            Data([0xFD, 0x48, 0x57]), // unknown legacy opcode
            Data([0xFD, 0x48, 0x55, 0x00]), // extra trailing byte
            Data([0xFD, 0x48]), // truncated
            Data([0xA8, 0x02, 0x01, 0x24, 0x01, 0x1B, 0x8C, 0x94]), // bad checksum
            validChecksumWriteA8,
            Data([0xAA, 0x55, 0x03, 0x21, 0x00, 0x23]), // Lingbo write
            Data([0x5A, 0x55, 0x00, 0x00, 0x00, 0x00]) // OTA / arbitrary payload
        ]

        for perm in [BLELinkPermission.readOnlyTelemetry, .whitelistedDisplayControl, .explicitUserPairing] {
            for cmd in forbidden {
                XCTAssertFalse(
                    policy.validateOutbound(cmd, permission: perm).isAllowed,
                    "Expected \(APTProtocol.hexString(of: cmd)) to be rejected under \(perm)"
                )
            }
        }
    }

    func testMatchConfidenceCollisionRejectionWordBoundariesAndBoundUUID() {
        let driver = APTControllerDriver(config: APTVehicleConfig(whitelistedNameKeywords: ["CUSTOMAPT"]))
        let boundID = UUID()

        // Unbound generic FFE0 / FF00 / FFF0 devices -> 0
        for genericName in ["", "BT05", "HM-10", "BLE-Module", "USB Adapter A8", "AdapterPro"] {
            let p = BLEDiscoveredPeripheral(id: UUID(), name: genericName, rssi: -55, advertisedServiceUUIDs: ["FFE0"])
            XCTAssertEqual(driver.matchConfidence(for: p, boundPeripheralID: nil), 0, "Expected 0 for \(genericName)")
        }

        // Excluded vendor/BMS/LED/Apple names -> 0 EVEN WHEN BOUND
        for excludedName in [
            "Ninebot-GT2", "Segway-E300P", "FarDriver-72360", "YuanQuFOC680", "CONTROLDM359",
            "LingBo_72182", "LBMC72182", "SUNIU-72100", "速牛_F120", "HW_72150A",
            "VITMC-7280", "BLE_VIT_01", "YANXIN-FOC", "雁鑫7280", "BST-72200", "SPD-72100",
            "ANT@BLE24AAUB", "ANT-BMS-16S", "JK-B2A24S", "JBD-SP24", "DALY-BMS", "DL-48V",
            "XIAOHA-BLE", "LANBAO-BMS", "LUXING-24S", "TIANPOWER-BMS", "YANYANG-BMS",
            "LEDDMX-00-126D", "AirPods Pro", "Apple Watch"
        ] {
            let p = BLEDiscoveredPeripheral(id: boundID, name: excludedName, rssi: -45, advertisedServiceUUIDs: ["FFE0"])
            XCTAssertEqual(driver.matchConfidence(for: p, boundPeripheralID: boundID), 0, "Expected 0 for excluded \(excludedName)")
        }

        // Standalone AUSI (separate controller family) must NOT match APT unbound, while APT-AUSI MUST match APT!
        for standaloneAusi in ["AUSI", "AUSI-7280", "AUSI_01", "AUSIBLE"] {
            let p = BLEDiscoveredPeripheral(id: UUID(), name: standaloneAusi, rssi: -48, advertisedServiceUUIDs: ["FFE0"])
            XCTAssertEqual(driver.matchConfidence(for: p, boundPeripheralID: nil), 0, "Expected 0 for standalone \(standaloneAusi)")
            XCTAssertNil(APTControllerDriver.explicitProtocolMode(forDeviceName: standaloneAusi))
        }
        for aptAusi in ["APT-AUSI", "APT-AUSI-01", "APT_AUSI", "aptAUSI_01"] {
            let withSvc = BLEDiscoveredPeripheral(id: UUID(), name: aptAusi, rssi: -48, advertisedServiceUUIDs: ["FFE0"])
            let withoutSvc = BLEDiscoveredPeripheral(id: UUID(), name: aptAusi, rssi: -48, advertisedServiceUUIDs: [])
            XCTAssertEqual(driver.matchConfidence(for: withSvc, boundPeripheralID: nil), 90, "Expected 90 for \(aptAusi)")
            XCTAssertEqual(driver.matchConfidence(for: withoutSvc, boundPeripheralID: nil), 80, "Expected 80 for \(aptAusi)")
            XCTAssertEqual(APTControllerDriver.explicitProtocolMode(forDeviceName: aptAusi), .ausi)
        }

        // Excluded localName -> 0 even when bound
        let excludedLocal = BLEDiscoveredPeripheral(
            id: boundID,
            name: "CustomAlias",
            rssi: -45,
            advertisedServiceUUIDs: ["FFE0"],
            localName: "JK-B2A24S20P"
        )
        XCTAssertEqual(driver.matchConfidence(for: excludedLocal, boundPeripheralID: boundID), 0)

        // Restricted UART 6E400001* -> 0 even when named APT-F750 and bound
        for nusUUID in [
            APTProtocol.excludedNordicNUSServiceUUID,
            APTProtocol.excludedNinebotNUSServiceUUID,
            "6e400001-dead-beef-cafe-000000000001"
        ] {
            let nus = BLEDiscoveredPeripheral(id: boundID, name: "APT-F750", rssi: -40, advertisedServiceUUIDs: [nusUUID])
            XCTAssertEqual(driver.matchConfidence(for: nus, boundPeripheralID: boundID), 0)
        }

        // Real APT / APT-F retail names
        for aptName in ["APT-F400", "APT-F750", "APTF400", "APTA8-F400", "APTNeoPolo", "AP-T400", "aptAUSI_01", "ANPEI_72", "安沛7280"] {
            let withSvc = BLEDiscoveredPeripheral(id: UUID(), name: aptName, rssi: -50, advertisedServiceUUIDs: ["FFE0"])
            let withoutSvc = BLEDiscoveredPeripheral(id: UUID(), name: aptName, rssi: -50, advertisedServiceUUIDs: [])
            XCTAssertEqual(driver.matchConfidence(for: withSvc, boundPeripheralID: nil), 90, "Expected 90 for \(aptName)")
            XCTAssertEqual(driver.matchConfidence(for: withoutSvc, boundPeripheralID: nil), 80, "Expected 80 for \(aptName)")
        }

        // Custom whitelisted keyword
        let custom = BLEDiscoveredPeripheral(id: UUID(), name: "MyCustomAPT-01", rssi: -50, advertisedServiceUUIDs: ["FF00"])
        XCTAssertEqual(driver.matchConfidence(for: custom, boundPeripheralID: nil), 90)

        // Explicit variant hints
        XCTAssertNil(APTControllerDriver.explicitProtocolMode(forDeviceName: "APT-F400"))
        XCTAssertNil(APTControllerDriver.explicitProtocolMode(forDeviceName: "APT-F750"))
        XCTAssertEqual(APTControllerDriver.explicitProtocolMode(forDeviceName: "APTA8-F400"), .a8)
        XCTAssertEqual(APTControllerDriver.explicitProtocolMode(forDeviceName: "APTNeoPolo"), .a8)
        XCTAssertEqual(APTControllerDriver.explicitProtocolMode(forDeviceName: "aptAUSI_01"), .ausi)

        // Bound renamed peripheral -> 100
        let customBound = BLEDiscoveredPeripheral(id: boundID, name: "MyScooterCtrl", rssi: -48, advertisedServiceUUIDs: ["FFE0"])
        XCTAssertEqual(driver.matchConfidence(for: customBound, boundPeripheralID: boundID), 100)
    }

    func testAlwaysPoweredMotionEvidenceCharacteristicPresetsAndLossyConfig() throws {
        // 1. Lossy JSON decoding clamps out-of-range fields and falls back on unknown enums
        let messyJSON = #"{"autoConnect":false,"protocolMode":"unknown_mode","characteristicPreset":"bad_preset","isAlwaysPowered":true,"gearRatio":99.0,"speedCalibrationFactor":2.5,"whitelistedNameKeywords":["  aptf ","","aptf"]}"#
        let decoded = try JSONDecoder().decode(APTVehicleConfig.self, from: Data(messyJSON.utf8))
        XCTAssertFalse(decoded.autoConnect)
        XCTAssertEqual(decoded.protocolMode, .auto)
        XCTAssertEqual(decoded.characteristicPreset, .auto)
        XCTAssertTrue(decoded.isAlwaysPowered)
        XCTAssertEqual(decoded.gearRatio, 20.0, accuracy: 0.001)
        XCTAssertEqual(decoded.speedCalibrationFactor, 1.30, accuracy: 0.001)
        XCTAssertEqual(decoded.whitelistedNameKeywords, ["APTF"])

        // 2. Characteristic presets map cleanly and auto prioritizes FFE0 > FF00 > FFF0 > FE400001
        XCTAssertEqual(Array(APTCharacteristicPreset.auto.serviceUUIDs.prefix(4)), [
            APTProtocol.ffe0ServiceUUIDString,
            APTProtocol.ff00ServiceUUIDString,
            APTProtocol.fff0ServiceUUIDString,
            APTProtocol.fe40ServiceUUIDString
        ])
        XCTAssertEqual(APTCharacteristicPreset.auto.notifyCharacteristicUUIDs, [
            APTProtocol.ffe1CharacteristicUUIDString,
            APTProtocol.ff01CharacteristicUUIDString,
            APTProtocol.fff1CharacteristicUUIDString,
            APTProtocol.fe40NotifyCharacteristicUUIDString,
            APTProtocol.ffe2CharacteristicUUIDString
        ])
        XCTAssertEqual(APTCharacteristicPreset.ffe0SharedFFE1.writeCharacteristicUUIDs, [APTProtocol.ffe1CharacteristicUUIDString])
        XCTAssertEqual(APTCharacteristicPreset.ffe0SplitFFE2.writeCharacteristicUUIDs, [APTProtocol.ffe2CharacteristicUUIDString])
        XCTAssertEqual(APTCharacteristicPreset.fff0SplitFFF2.writeCharacteristicUUIDs, [APTProtocol.fff2CharacteristicUUIDString])

        // 3. Always-powered motionDerived .off vs .on + configure hot-reload
        let cfg = APTVehicleConfig(autoConnect: false, protocolMode: .a8, characteristicPreset: .ffe0SharedFFE1, isAlwaysPowered: true)
        var profile = VehicleProfile(name: "APT Test", controllerPluginID: APTControllerDriver.pluginID)
        profile.pluginConfigs[APTControllerDriver.pluginID] = cfg.encodedData()

        let driver = APTControllerDriver()
        driver.configure(profile: profile)
        XCTAssertFalse(driver.autoConnectEnabled)
        XCTAssertTrue(driver.linkProfile.isAlwaysPowered)
        XCTAssertTrue(driver.linkProfile.requiresUnfilteredForegroundScan)
        XCTAssertEqual(driver.linkProfile.writeCharacteristicUUIDs, [APTProtocol.ffe1CharacteristicUUIDString])

        // Unrelated characteristic UUID is ignored
        let activeA8 = APTTestFrameBuilder.buildA8BinaryFrame(
            prefixBytes: [0x24, 0x01, 0x1B],
            voltageVolts: 72.0,
            busCurrentAmps: 10.0,
            rpm: 300,
            mosTempC: 35,
            motorTempC: 42,
            phasePeakAmps: 25.0
        )
        XCTAssertTrue(driver.ingestNotification(data: activeA8, characteristicUUID: "2A00", timestamp: Date(), uptime: 1.0).isEmpty)
        XCTAssertTrue(driver.ingestNotification(data: activeA8, characteristicUUID: "6E400003-B5A3-F393-E0A9-E50E24DCCA9E", timestamp: Date(), uptime: 1.0).isEmpty)

        // Active frame locks A8 layout and emits .motionDerived / .on
        let activeObs = driver.ingestNotification(data: activeA8, characteristicUUID: "FFE1", timestamp: Date(), uptime: 2.0)
        XCTAssertEqual(activeObs.count, 1)
        XCTAssertEqual(activeObs[0].powerEvidence?.tier, .motionDerived)
        XCTAssertEqual(activeObs[0].powerEvidence?.state, .on)

        // Stationary 0 RPM / 0 W frame emits .motionDerived / .off
        let idleA8 = APTTestFrameBuilder.buildA8BinaryFrame(
            prefixBytes: [0x24, 0x01, 0x1B],
            voltageVolts: 72.0,
            busCurrentAmps: 0.0,
            rpm: 0,
            mosTempC: 30,
            motorTempC: 32,
            phasePeakAmps: 0.0
        )
        let idleObs = driver.ingestNotification(data: idleA8, characteristicUUID: "FFE1", timestamp: Date(), uptime: 2.1)
        XCTAssertEqual(idleObs.count, 1)
        XCTAssertEqual(idleObs[0].powerEvidence?.tier, .motionDerived)
        XCTAssertEqual(idleObs[0].powerEvidence?.state, .off)

        // Hot-reload calibration recomputes cached latestTelemetry.speedKmh without resetting session
        _ = driver.ingestNotification(data: activeA8, characteristicUUID: "FFE1", timestamp: Date(), uptime: 2.2)
        var updatedProfile = profile
        updatedProfile.calibration.circumferenceMeters = 1.60
        driver.configure(profile: updatedProfile)
        XCTAssertEqual(driver.lastTelemetry?.speedKmh ?? 0, 300.0 * 1.60 * 60.0 / 1000.0, accuracy: 0.02)
    }

    func testAUSIModeFallbackWarmupKeepaliveAndResetSession() {
        let driver = APTControllerDriver(config: APTVehicleConfig(protocolMode: .ausi))
        XCTAssertEqual(driver.initialHandshakeCommands(), [APTProtocol.cmdRealtimeAusi])

        // Warmup frames arriving near tier boundary keep AUSI active instead of rotating to V5
        let dfFrame = APTTestFrameBuilder.buildLegacyFrame(
            voltageVolts: 72.0,
            busCurrentAmps: 10.0,
            rpm: 280,
            mosTempC: 35,
            motorTempC: 44
        )
        _ = driver.pollCommand(speedKmh: nil, powerWatts: nil, nowUptime: 10.0)
        // Frame 1 arrives at 11.6s (refreshes tierStartedUptime = 11.6s)
        XCTAssertTrue(driver.ingestNotification(data: dfFrame, characteristicUUID: "FFE1", timestamp: Date(), uptime: 11.6).isEmpty)
        // At 12.2s (2.2s after 10.0s > 1.8s, but only 0.6s after 11.6s), AUSI must still be polled!
        let stillAusi = driver.pollCommand(speedKmh: nil, powerWatts: nil, nowUptime: 12.2)
        XCTAssertEqual(stillAusi?.command, APTProtocol.cmdRealtimeAusi)

        // Complete remaining 2 warmup frames + 4th active frame -> locks .ausi
        XCTAssertTrue(driver.ingestNotification(data: dfFrame, characteristicUUID: "FFE1", timestamp: Date(), uptime: 12.3).isEmpty)
        XCTAssertTrue(driver.ingestNotification(data: dfFrame, characteristicUUID: "FFE1", timestamp: Date(), uptime: 12.5).isEmpty)
        let lockedObs = driver.ingestNotification(data: dfFrame, characteristicUUID: "FFE1", timestamp: Date(), uptime: 12.7)
        XCTAssertEqual(lockedObs.count, 1)
        XCTAssertEqual(driver.detectedProtocolVariant, .ausi)

        // resetSession clears locked state, variant, and telemetry
        driver.resetSession()
        XCTAssertNil(driver.detectedProtocolVariant)
        XCTAssertNil(driver.lastTelemetry)

        // With no responses after reset, AUSI rotates -> V5 -> V6 -> AUSI (1.80s per tier)
        let p0 = driver.pollCommand(speedKmh: nil, powerWatts: nil, nowUptime: 20.0)
        XCTAssertEqual(p0?.command, APTProtocol.cmdRealtimeAusi)
        let p1 = driver.pollCommand(speedKmh: nil, powerWatts: nil, nowUptime: 21.85)
        XCTAssertEqual(p1?.command, APTProtocol.cmdRealtimeV5)
        let p2 = driver.pollCommand(speedKmh: nil, powerWatts: nil, nowUptime: 23.70)
        XCTAssertEqual(p2?.command, APTProtocol.cmdRealtimeV6)
        let p3 = driver.pollCommand(speedKmh: nil, powerWatts: nil, nowUptime: 25.55)
        XCTAssertEqual(p3?.command, APTProtocol.cmdRealtimeAusi)
    }

    func testDualCharacteristicNoiseInterleavingAndNotifyUUIDLock() {
        // 1. A8 split 20B frame on FFE1 survives interleaved FFF1 auxiliary noise and locks onto FFE1
        let a8Driver = APTControllerDriver(config: APTVehicleConfig(protocolMode: .auto), circumferenceMeters: 1.42)
        XCTAssertNil(a8Driver.lockedNotifyCharacteristicUUID)

        let ffe1Frame = APTTestFrameBuilder.buildA8BinaryFrame(
            prefixBytes: [0x24, 0x01, 0x1B],
            voltageVolts: 73.2,
            busCurrentAmps: 19.5,
            rpm: 460,
            mosTempC: 39,
            motorTempC: 51,
            phasePeakAmps: 52.0
        )
        let bogusFFF1Frame = APTTestFrameBuilder.buildA8BinaryFrame(
            prefixBytes: [0x24, 0x01, 0x1B],
            voltageVolts: 48.0,
            busCurrentAmps: 5.0,
            rpm: 120,
            mosTempC: 25,
            motorTempC: 28,
            phasePeakAmps: 12.0
        )

        XCTAssertTrue(a8Driver.ingestNotification(data: ffe1Frame.prefix(20), characteristicUUID: "FFE1", timestamp: Date(), uptime: 1.0).isEmpty)
        XCTAssertNil(a8Driver.lockedNotifyCharacteristicUUID)
        // Interleave auxiliary FFF1 traffic including 0xA8 magic bytes right between FFE1's split chunks
        XCTAssertTrue(a8Driver.ingestNotification(data: Data([0xA8, 0x55, 0xAA, 0x01, 0x02, 0x03]), characteristicUUID: "FFF1", timestamp: Date(), uptime: 1.01).isEmpty)
        XCTAssertTrue(a8Driver.ingestNotification(data: Data([0xFF, 0x00, 0xA8, 0x24, 0x01]), characteristicUUID: "0000fff1-0000-1000-8000-00805f9b34fb", timestamp: Date(), uptime: 1.02).isEmpty)
        // Complete FFE1 frame using full lowercase 128-bit UUID (normalizes identically to "FFE1")
        let decodedA8 = a8Driver.ingestNotification(
            data: ffe1Frame.dropFirst(20),
            characteristicUUID: "0000ffe1-0000-1000-8000-00805f9b34fb",
            timestamp: Date(),
            uptime: 1.03
        )
        XCTAssertEqual(decodedA8.count, 1)
        XCTAssertEqual(decodedA8[0].busVoltageVolts ?? 0, 73.2, accuracy: 0.05)
        XCTAssertEqual(decodedA8[0].motorRPM, 460)
        XCTAssertEqual(a8Driver.lockedNotifyCharacteristicUUID, APTProtocol.ffe1CharacteristicUUIDString)

        // Post-lock: even valid A8 frames on FFF1 or empty UUID are ignored
        XCTAssertTrue(a8Driver.ingestNotification(data: bogusFFF1Frame, characteristicUUID: "FFF1", timestamp: Date(), uptime: 1.10).isEmpty)
        XCTAssertTrue(a8Driver.ingestNotification(data: bogusFFF1Frame, characteristicUUID: "", timestamp: Date(), uptime: 1.11).isEmpty)
        XCTAssertEqual(a8Driver.lastTelemetry?.busVoltageVolts ?? 0, 73.2, accuracy: 0.05)

        // resetSession clears lockedNotifyCharacteristicUUID
        a8Driver.resetSession()
        XCTAssertNil(a8Driver.lockedNotifyCharacteristicUUID)

        // 2. Legacy 32B split frames + 3-frame warmup on FFE1 survive interleaved FFF1 garbage, lock FFE1, and clear on mode switch
        let legacyDriver = APTControllerDriver(config: APTVehicleConfig(protocolMode: .legacy), circumferenceMeters: 1.42)
        let dfFrame = APTTestFrameBuilder.buildLegacyFrame(
            voltageVolts: 71.8,
            busCurrentAmps: 14.0,
            rpm: 310,
            mosTempC: 37,
            motorTempC: 49,
            gear: 2
        )
        let bogusDF = APTTestFrameBuilder.buildLegacyFrame(
            voltageVolts: 50.0,
            busCurrentAmps: 2.0,
            rpm: 80,
            mosTempC: 24,
            motorTempC: 26,
            gear: 1
        )
        for idx in 0..<3 {
            let t = 5.0 + Double(idx) * 0.1
            XCTAssertTrue(legacyDriver.ingestNotification(data: dfFrame.prefix(20), characteristicUUID: "FFE1", timestamp: Date(), uptime: t).isEmpty)
            XCTAssertTrue(legacyDriver.ingestNotification(data: Data([0xDF, 0x11, 0x22, 0x33, 0x44, 0x55]), characteristicUUID: "FFF1", timestamp: Date(), uptime: t + 0.01).isEmpty)
            XCTAssertTrue(legacyDriver.ingestNotification(data: dfFrame.dropFirst(20), characteristicUUID: "FFE1", timestamp: Date(), uptime: t + 0.02).isEmpty)
            XCTAssertNil(legacyDriver.lockedNotifyCharacteristicUUID)
        }
        XCTAssertTrue(legacyDriver.ingestNotification(data: dfFrame.prefix(20), characteristicUUID: "FFE1", timestamp: Date(), uptime: 5.4).isEmpty)
        XCTAssertTrue(legacyDriver.ingestNotification(data: Data([0x99, 0x88, 0xDF, 0x77]), characteristicUUID: "FFF1", timestamp: Date(), uptime: 5.41).isEmpty)
        let liveLegacy = legacyDriver.ingestNotification(data: dfFrame.dropFirst(20), characteristicUUID: "FFE1", timestamp: Date(), uptime: 5.42)
        XCTAssertEqual(liveLegacy.count, 1)
        XCTAssertEqual(liveLegacy[0].busVoltageVolts ?? 0, 71.8, accuracy: 0.05)
        XCTAssertEqual(legacyDriver.lockedNotifyCharacteristicUUID, APTProtocol.ffe1CharacteristicUUIDString)

        // Post-lock FFF1 0xDF frames are ignored
        XCTAssertTrue(legacyDriver.ingestNotification(data: bogusDF, characteristicUUID: "FFF1", timestamp: Date(), uptime: 5.5).isEmpty)
        XCTAssertEqual(legacyDriver.lastTelemetry?.busVoltageVolts ?? 0, 71.8, accuracy: 0.05)

        // Mode switch via configure(profile:) clears lockedNotifyCharacteristicUUID
        var a8Profile = VehicleProfile(name: "Mode Switch", controllerPluginID: APTControllerDriver.pluginID)
        a8Profile.pluginConfigs[APTControllerDriver.pluginID] = APTVehicleConfig(protocolMode: .a8).encodedData()
        legacyDriver.configure(profile: a8Profile)
        XCTAssertNil(legacyDriver.lockedNotifyCharacteristicUUID)

        // 3. Empty characteristicUUID decodes telemetry without locking lockedNotifyCharacteristicUUID
        let emptyUUIDDriver = APTControllerDriver(config: APTVehicleConfig(protocolMode: .a8))
        let emptyObs = emptyUUIDDriver.ingestNotification(data: ffe1Frame, characteristicUUID: "", timestamp: Date(), uptime: 2.0)
        XCTAssertEqual(emptyObs.count, 1)
        XCTAssertNil(emptyUUIDDriver.lockedNotifyCharacteristicUUID)
        let namedObs = emptyUUIDDriver.ingestNotification(data: ffe1Frame, characteristicUUID: "0000FFE1", timestamp: Date(), uptime: 2.1)
        XCTAssertEqual(namedObs.count, 1)
        XCTAssertEqual(emptyUUIDDriver.lockedNotifyCharacteristicUUID, APTProtocol.ffe1CharacteristicUUIDString)

        // 4. Parked A8 3-frame tie-break on FFE1 survives interleaved unparseable A8 traffic on FFF1
        let parkedDualDriver = APTControllerDriver(config: APTVehicleConfig(protocolMode: .a8), circumferenceMeters: 1.42)
        let parkedFrame = APTTestFrameBuilder.buildA8BinaryFrame(
            prefixBytes: [0x24, 0x01, 0x1B],
            littleEndian: false,
            voltageVolts: 77.0,
            busCurrentAmps: 0.0,
            rpm: 0,
            mosTempC: 28,
            motorTempC: 30,
            phasePeakAmps: 0.0,
            throttleVolts: 0.0
        )
        let sentinelA8OnFFF1 = APTA8Codec.buildBinaryFrame(payload: [0x24, 0x01, 0x1B] + [UInt8](repeating: 0xFF, count: 27))
        XCTAssertTrue(parkedDualDriver.ingestNotification(data: parkedFrame, characteristicUUID: "FFE1", timestamp: Date(), uptime: 3.0).isEmpty)
        XCTAssertTrue(parkedDualDriver.ingestNotification(data: sentinelA8OnFFF1, characteristicUUID: "FFF1", timestamp: Date(), uptime: 3.02).isEmpty)
        XCTAssertTrue(parkedDualDriver.ingestNotification(data: parkedFrame, characteristicUUID: "FFE1", timestamp: Date(), uptime: 3.08).isEmpty)
        XCTAssertTrue(parkedDualDriver.ingestNotification(data: sentinelA8OnFFF1, characteristicUUID: "FFF1", timestamp: Date(), uptime: 3.10).isEmpty)
        let parkedResolved = parkedDualDriver.ingestNotification(data: parkedFrame, characteristicUUID: "FFE1", timestamp: Date(), uptime: 3.16)
        XCTAssertEqual(parkedResolved.count, 1)
        XCTAssertEqual(parkedResolved[0].busVoltageVolts ?? 0, 77.0, accuracy: 0.05)
        XCTAssertEqual(parkedDualDriver.lockedNotifyCharacteristicUUID, APTProtocol.ffe1CharacteristicUUIDString)

        // 5. Explicit characteristicPreset rejects unrelated notify UUIDs and hot-swap clears notify lock
        let presetDriver = APTControllerDriver(
            config: APTVehicleConfig(protocolMode: .a8, characteristicPreset: .ffe0SplitFFE2),
            circumferenceMeters: 1.42
        )
        XCTAssertTrue(presetDriver.ingestNotification(data: bogusFFF1Frame, characteristicUUID: "FFF1", timestamp: Date(), uptime: 4.0).isEmpty)
        XCTAssertNil(presetDriver.lockedNotifyCharacteristicUUID)
        let ffe1Locked = presetDriver.ingestNotification(data: ffe1Frame, characteristicUUID: "FFE1", timestamp: Date(), uptime: 4.1)
        XCTAssertEqual(ffe1Locked.count, 1)
        XCTAssertEqual(presetDriver.lockedNotifyCharacteristicUUID, APTProtocol.ffe1CharacteristicUUIDString)

        var fff0Profile = VehicleProfile(name: "Preset Switch", controllerPluginID: APTControllerDriver.pluginID)
        fff0Profile.pluginConfigs[APTControllerDriver.pluginID] = APTVehicleConfig(
            protocolMode: .a8,
            characteristicPreset: .fff0SplitFFF2
        ).encodedData()
        presetDriver.configure(profile: fff0Profile)
        XCTAssertNil(presetDriver.lockedNotifyCharacteristicUUID)
        XCTAssertTrue(presetDriver.ingestNotification(data: ffe1Frame, characteristicUUID: "FFE1", timestamp: Date(), uptime: 4.2).isEmpty)
        let fff1Decoded = presetDriver.ingestNotification(data: bogusFFF1Frame, characteristicUUID: "FFF1", timestamp: Date(), uptime: 4.3)
        XCTAssertEqual(fff1Decoded.count, 1)
        XCTAssertEqual(fff1Decoded[0].busVoltageVolts ?? 0, 48.0, accuracy: 0.05)
        XCTAssertEqual(presetDriver.lockedNotifyCharacteristicUUID, APTProtocol.fff1CharacteristicUUIDString)
    }

    func testReversedFFE2NotifyAndUnfilteredForegroundDiscovery() {
        for mode in APTProtocolMode.allCases {
            let modeDriver = APTControllerDriver(config: APTVehicleConfig(protocolMode: mode))
            XCTAssertTrue(modeDriver.linkProfile.requiresUnfilteredForegroundScan, "Expected unfiltered foreground scan for mode \(mode)")
        }

        let driver = APTControllerDriver(config: APTVehicleConfig(protocolMode: .auto), circumferenceMeters: 1.42)
        XCTAssertTrue(driver.linkProfile.notifyCharacteristicUUIDs.contains(APTProtocol.ffe2CharacteristicUUIDString))
        XCTAssertEqual(driver.linkProfile.notifyCharacteristicUUIDs.last, APTProtocol.ffe2CharacteristicUUIDString)

        // Reversed board: FFE1 echoes TX while FFE2 delivers split A8 telemetry
        let ffe2Telemetry = APTTestFrameBuilder.buildA8BinaryFrame(
            prefixBytes: [0x24, 0x01, 0x1B],
            voltageVolts: 75.4,
            busCurrentAmps: 22.0,
            rpm: 520,
            mosTempC: 40,
            motorTempC: 53,
            phasePeakAmps: 60.0
        )
        XCTAssertTrue(driver.ingestNotification(data: APTProtocol.a8RealtimePacket, characteristicUUID: "FFE1", timestamp: Date(), uptime: 1.0).isEmpty)
        XCTAssertNil(driver.lockedNotifyCharacteristicUUID)

        XCTAssertTrue(driver.ingestNotification(data: ffe2Telemetry.prefix(20), characteristicUUID: "FFE2", timestamp: Date(), uptime: 1.05).isEmpty)
        XCTAssertTrue(driver.ingestNotification(data: APTProtocol.a8RealtimePacket, characteristicUUID: "FFE1", timestamp: Date(), uptime: 1.06).isEmpty)
        let ffe2Obs = driver.ingestNotification(data: ffe2Telemetry.dropFirst(20), characteristicUUID: "FFE2", timestamp: Date(), uptime: 1.07)
        XCTAssertEqual(ffe2Obs.count, 1)
        XCTAssertEqual(ffe2Obs[0].busVoltageVolts ?? 0, 75.4, accuracy: 0.05)
        XCTAssertEqual(ffe2Obs[0].motorRPM, 520)
        XCTAssertEqual(driver.detectedProtocolVariant, .a8Binary)
        XCTAssertEqual(driver.lockedNotifyCharacteristicUUID, APTProtocol.ffe2CharacteristicUUIDString)

        // Locked onto FFE2: subsequent FFE1 telemetry is ignored, full-UUID FFE2 continues decoding
        let otherFrame = APTTestFrameBuilder.buildA8BinaryFrame(
            prefixBytes: [0x24, 0x01, 0x1B],
            voltageVolts: 60.0,
            busCurrentAmps: 8.0,
            rpm: 200,
            mosTempC: 31,
            motorTempC: 34,
            phasePeakAmps: 18.0
        )
        XCTAssertTrue(driver.ingestNotification(data: otherFrame, characteristicUUID: "FFE1", timestamp: Date(), uptime: 1.15).isEmpty)
        XCTAssertEqual(driver.lastTelemetry?.busVoltageVolts ?? 0, 75.4, accuracy: 0.05)

        let ffe2Followup = driver.ingestNotification(
            data: otherFrame,
            characteristicUUID: APTProtocol.ffe2CharacteristicUUIDString,
            timestamp: Date(),
            uptime: 1.20
        )
        XCTAssertEqual(ffe2Followup.count, 1)
        XCTAssertEqual(ffe2Followup[0].busVoltageVolts ?? 0, 60.0, accuracy: 0.05)

        // Name-only ADV discovery (empty advertisedServiceUUIDs) matches APT-F400 while rejecting generic/excluded/audio names
        let nameOnlyAPT = BLEDiscoveredPeripheral(id: UUID(), name: "APT-F400", rssi: -52, advertisedServiceUUIDs: [])
        XCTAssertEqual(driver.matchConfidence(for: nameOnlyAPT, boundPeripheralID: nil), 80)
        for nonAPT in ["", "BT05", "USB Adapter A8", "Sony WH-1000XM5 aptX", "Helmet APTX-HD", "Ninebot-GT2", "JK-B2A24S"] {
            let p = BLEDiscoveredPeripheral(id: UUID(), name: nonAPT, rssi: -45, advertisedServiceUUIDs: [])
            XCTAssertEqual(driver.matchConfidence(for: p, boundPeripheralID: nil), 0, "Expected 0 for \(nonAPT)")
        }
    }

    func testAPTParser10000IterationFuzzNeverCrashes() {
        var prng = SeededPRNG(seed: 0x4150_5446_2026_0001)
        var legacyAcc = APTLegacyFrameAccumulator()
        var a8Acc = APTA8FrameAccumulator()
        let driver = APTControllerDriver(config: APTVehicleConfig(protocolMode: .auto))
        let policy = APTCommandGuardPolicy()
        let realLegacy = APTTestFrameBuilder.buildLegacyFrame(
            voltageVolts: 72.0,
            busCurrentAmps: 15.0,
            rpm: 350,
            mosTempC: 38,
            motorTempC: 48
        )
        let realA8 = APTTestFrameBuilder.buildA8BinaryFrame(
            prefixBytes: [0x24, 0x01, 0x1B],
            voltageVolts: 72.5,
            busCurrentAmps: 18.0,
            rpm: 420,
            mosTempC: 39,
            motorTempC: 52,
            phasePeakAmps: 45.0
        )

        let fuzzNotifyUUIDs = ["FFE1", "FFF1", "FFE2", ""]

        for i in 0..<10_000 {
            let mode = i % 6
            let rawData: Data
            if mode == 0 {
                let bytes = prng.nextBytes(count: prng.nextInt(48) + 2)
                rawData = Data(bytes).dropFirst(prng.nextInt(3))
            } else if mode == 1 {
                // Mutated 0xDF legacy frame with slice
                var bytes = [UInt8](realLegacy)
                bytes[prng.nextInt(bytes.count)] ^= UInt8(1 + prng.nextInt(255))
                rawData = Data([0xAA] + bytes).dropFirst(1)
            } else if mode == 2 {
                // Valid SUM_R/SUM_T binary A8 frame over random payload
                let payloadLen = 6 + prng.nextInt(34)
                var payload = prng.nextBytes(count: payloadLen)
                if payloadLen >= 5 && prng.nextInt(2) == 0 {
                    payload[0] = 0x24
                    payload[1] = 0x01
                    payload[2] = 0x1B
                }
                rawData = APTA8Codec.buildBinaryFrame(payload: payload)
            } else if mode == 3 {
                // Truncated / corrupted real binary A8 frame
                let prefixLen = prng.nextInt(realA8.count + 1)
                var bytes = Array(realA8.prefix(prefixLen))
                bytes.append(contentsOf: prng.nextBytes(count: prng.nextInt(16)))
                rawData = Data([0x55] + bytes).dropFirst(1)
            } else if mode == 4 {
                // Mutated CSV A8 line
                let payload = prng.nextBytes(count: 4 + prng.nextInt(30))
                let line = APTA8Codec.buildCSVFrame(
                    fields: payload.map { String(format: "%02X", $0) },
                    useSubstitutionTable: (i % 2 == 0)
                ) + (prng.nextInt(2) == 0 ? "\r\n" : "")
                rawData = Data(line.utf8)
            } else {
                // Concatenated legacy + A8 + garbage slice
                var combined = [UInt8](realLegacy) + prng.nextBytes(count: prng.nextInt(8)) + [UInt8](realA8)
                if !combined.isEmpty {
                    combined[prng.nextInt(combined.count)] ^= UInt8(1 + prng.nextInt(255))
                }
                rawData = Data(combined).dropFirst(prng.nextInt(min(4, combined.count + 1)))
            }

            _ = APTLegacyCodec.isPlausibleRealtimeFrame(rawData)
            _ = APTLegacyCodec.parseRealtimeFrame(rawData)
            _ = APTA8Codec.parseBinaryFrame(rawData)
            _ = APTA8Codec.parseRealtimePayload(rawData)
            _ = policy.validateOutbound(rawData, permission: .readOnlyTelemetry)
            _ = legacyAcc.feed(rawData)
            _ = a8Acc.feed(rawData)
            _ = driver.ingestNotification(
                data: rawData,
                characteristicUUID: fuzzNotifyUUIDs[i % fuzzNotifyUUIDs.count],
                timestamp: Date(),
                uptime: Double(i) * 0.01
            )

            if i % 500 == 0 {
                legacyAcc.reset()
                a8Acc.reset()
                driver.resetSession()
            }
        }
    }

    func testFoundationGraceProbeWindowsWriteModeFlipAndPacedHandshakeFrames() {
        // 1. Per-mode extraHandshakeGraceSeconds, minimumWriteModeProbeSeconds, supportsWriteModeAutoFlip,
        //    and silentWriteFlipTimeoutSeconds (always after one full probe pass in that mode)
        let autoDriver = APTControllerDriver(config: APTVehicleConfig(protocolMode: .auto))
        let a8Driver = APTControllerDriver(config: APTVehicleConfig(protocolMode: .a8))
        let legacyDriver = APTControllerDriver(config: APTVehicleConfig(protocolMode: .legacy))
        let ausiDriver = APTControllerDriver(config: APTVehicleConfig(protocolMode: .ausi))

        let expectedAutoProbe = APTControllerDriver.autoA8WindowSeconds
            + (3.0 * APTControllerDriver.binaryTierWindowSeconds)
            + 0.5
        XCTAssertEqual(autoDriver.minimumWriteModeProbeSeconds, expectedAutoProbe, accuracy: 0.001)
        XCTAssertEqual(autoDriver.extraHandshakeGraceSeconds, 2.0 * expectedAutoProbe, accuracy: 0.001)
        XCTAssertTrue(autoDriver.supportsWriteModeAutoFlip)
        XCTAssertGreaterThanOrEqual(autoDriver.linkProfile.silentWriteFlipTimeoutSeconds, autoDriver.minimumWriteModeProbeSeconds)

        XCTAssertEqual(a8Driver.minimumWriteModeProbeSeconds, 0, accuracy: 0.001)
        XCTAssertEqual(a8Driver.extraHandshakeGraceSeconds, 2.5, accuracy: 0.001)
        XCTAssertTrue(a8Driver.supportsWriteModeAutoFlip)
        XCTAssertGreaterThan(a8Driver.linkProfile.silentWriteFlipTimeoutSeconds, APTControllerDriver.autoA8WindowSeconds)

        XCTAssertEqual(legacyDriver.minimumWriteModeProbeSeconds, 0, accuracy: 0.001)
        XCTAssertEqual(legacyDriver.extraHandshakeGraceSeconds, 3.5, accuracy: 0.001)
        XCTAssertTrue(legacyDriver.supportsWriteModeAutoFlip)
        XCTAssertGreaterThan(legacyDriver.linkProfile.silentWriteFlipTimeoutSeconds, 2.0 * APTControllerDriver.binaryTierWindowSeconds)

        XCTAssertEqual(ausiDriver.minimumWriteModeProbeSeconds, 0, accuracy: 0.001)
        XCTAssertEqual(ausiDriver.extraHandshakeGraceSeconds, 4.5, accuracy: 0.001)
        XCTAssertTrue(ausiDriver.supportsWriteModeAutoFlip)
        XCTAssertGreaterThan(ausiDriver.linkProfile.silentWriteFlipTimeoutSeconds, 3.0 * APTControllerDriver.binaryTierWindowSeconds)

        // 2. Paced initialHandshakeFrames()
        let expectedA8Burst = [
            ControllerOutboundFrame(data: APTProtocol.a8InitPacket, delayAfterMs: APTProtocol.a8InitDelayMs),
            ControllerOutboundFrame(data: APTProtocol.a8RealtimePacket, delayAfterMs: 0)
        ]
        XCTAssertEqual(autoDriver.initialHandshakeFrames(), expectedA8Burst)
        XCTAssertEqual(a8Driver.initialHandshakeFrames(), expectedA8Burst)
        XCTAssertEqual(legacyDriver.initialHandshakeFrames(), [
            ControllerOutboundFrame(data: APTProtocol.cmdRealtimeV5, delayAfterMs: 0)
        ])
        XCTAssertEqual(ausiDriver.initialHandshakeFrames(), [
            ControllerOutboundFrame(data: APTProtocol.cmdRealtimeAusi, delayAfterMs: 0)
        ])

        // 3. nextPollPlan emits diagnostic messages on A8 init retry, tier rotation, and wrap-around
        let plan0 = autoDriver.nextPollPlan(
            speedKmh: nil,
            powerWatts: nil,
            nowUptime: 10.0,
            connectedAtUptime: 10.0,
            lastRealtimeUptime: nil,
            lastWriteUptime: 10.0
        )
        XCTAssertEqual(plan0.frames, [ControllerOutboundFrame(data: APTProtocol.a8RealtimePacket, delayAfterMs: 0)])
        XCTAssertEqual(plan0.nextPollIntervalMs, APTProtocol.a8PollIntervalMs)
        XCTAssertNil(plan0.diagnosticMessage)

        let retryPlan = autoDriver.nextPollPlan(
            speedKmh: nil,
            powerWatts: nil,
            nowUptime: 11.45,
            connectedAtUptime: 10.0,
            lastRealtimeUptime: nil,
            lastWriteUptime: 11.35
        )
        XCTAssertEqual(retryPlan.frames, expectedA8Burst)
        XCTAssertEqual(retryPlan.nextPollIntervalMs, APTProtocol.a8PollIntervalMs)
        XCTAssertNotNil(retryPlan.diagnosticMessage)

        let toV5Plan = autoDriver.nextPollPlan(
            speedKmh: nil,
            powerWatts: nil,
            nowUptime: 12.45,
            connectedAtUptime: 10.0,
            lastRealtimeUptime: nil,
            lastWriteUptime: 12.35
        )
        XCTAssertEqual(toV5Plan.frames, [ControllerOutboundFrame(data: APTProtocol.cmdRealtimeV5, delayAfterMs: 0)])
        XCTAssertEqual(toV5Plan.nextPollIntervalMs, APTProtocol.legacyV5PollIntervalMs)
        XCTAssertNotNil(toV5Plan.diagnosticMessage)

        let toV6Plan = autoDriver.nextPollPlan(
            speedKmh: nil,
            powerWatts: nil,
            nowUptime: 14.30,
            connectedAtUptime: 10.0,
            lastRealtimeUptime: nil,
            lastWriteUptime: 14.20
        )
        XCTAssertEqual(toV6Plan.frames, [ControllerOutboundFrame(data: APTProtocol.cmdRealtimeV6, delayAfterMs: 0)])
        XCTAssertEqual(toV6Plan.nextPollIntervalMs, APTProtocol.legacyV6PollIntervalMs)
        XCTAssertNotNil(toV6Plan.diagnosticMessage)

        let toAusiPlan = autoDriver.nextPollPlan(
            speedKmh: nil,
            powerWatts: nil,
            nowUptime: 16.15,
            connectedAtUptime: 10.0,
            lastRealtimeUptime: nil,
            lastWriteUptime: 16.05
        )
        XCTAssertEqual(toAusiPlan.frames, [ControllerOutboundFrame(data: APTProtocol.cmdRealtimeAusi, delayAfterMs: 0)])
        XCTAssertEqual(toAusiPlan.nextPollIntervalMs, APTProtocol.ausiPollIntervalMs)
        XCTAssertNotNil(toAusiPlan.diagnosticMessage)

        // 4. onWriteModeFlipped resets .auto cleanly back to A8 first, refreshes tierStartedUptime & a8InitRetried
        let flippedAutoFrames = autoDriver.onWriteModeFlipped(uptime: 18.30)
        XCTAssertEqual(flippedAutoFrames, expectedA8Burst)

        // Immediately after flip (0.2s elapsed): normal A8 realtime poll (not rotated to V5 and not retried yet)
        let afterFlipPoll = autoDriver.nextPollPlan(
            speedKmh: nil,
            powerWatts: nil,
            nowUptime: 18.50,
            connectedAtUptime: 10.0,
            lastRealtimeUptime: nil,
            lastWriteUptime: 18.42
        )
        XCTAssertEqual(afterFlipPoll.frames, [ControllerOutboundFrame(data: APTProtocol.a8RealtimePacket, delayAfterMs: 0)])
        XCTAssertNil(afterFlipPoll.diagnosticMessage)

        // At +1.45s after flip (19.75s): A8 init retry triggers again cleanly in the new write mode
        let afterFlipRetry = autoDriver.nextPollPlan(
            speedKmh: nil,
            powerWatts: nil,
            nowUptime: 19.75,
            connectedAtUptime: 10.0,
            lastRealtimeUptime: nil,
            lastWriteUptime: 19.65
        )
        XCTAssertEqual(afterFlipRetry.frames, expectedA8Burst)
        XCTAssertNotNil(afterFlipRetry.diagnosticMessage)

        // At +2.45s after flip (20.75s): rotates to V5 in the new write mode, then V6 -> AUSI -> wraps back to A8 with diagnostic
        let afterFlipV5 = autoDriver.nextPollPlan(
            speedKmh: nil,
            powerWatts: nil,
            nowUptime: 20.75,
            connectedAtUptime: 10.0,
            lastRealtimeUptime: nil,
            lastWriteUptime: 20.65
        )
        XCTAssertEqual(afterFlipV5.frames, [ControllerOutboundFrame(data: APTProtocol.cmdRealtimeV5, delayAfterMs: 0)])
        XCTAssertNotNil(afterFlipV5.diagnosticMessage)

        let afterFlipV6 = autoDriver.nextPollPlan(
            speedKmh: nil,
            powerWatts: nil,
            nowUptime: 22.60,
            connectedAtUptime: 10.0,
            lastRealtimeUptime: nil,
            lastWriteUptime: 22.50
        )
        XCTAssertEqual(afterFlipV6.frames, [ControllerOutboundFrame(data: APTProtocol.cmdRealtimeV6, delayAfterMs: 0)])
        XCTAssertNotNil(afterFlipV6.diagnosticMessage)

        let afterFlipAusi = autoDriver.nextPollPlan(
            speedKmh: nil,
            powerWatts: nil,
            nowUptime: 24.45,
            connectedAtUptime: 10.0,
            lastRealtimeUptime: nil,
            lastWriteUptime: 24.35
        )
        XCTAssertEqual(afterFlipAusi.frames, [ControllerOutboundFrame(data: APTProtocol.cmdRealtimeAusi, delayAfterMs: 0)])
        XCTAssertNotNil(afterFlipAusi.diagnosticMessage)

        let afterFlipWrap = autoDriver.nextPollPlan(
            speedKmh: nil,
            powerWatts: nil,
            nowUptime: 26.30,
            connectedAtUptime: 10.0,
            lastRealtimeUptime: nil,
            lastWriteUptime: 26.20
        )
        XCTAssertEqual(afterFlipWrap.frames, expectedA8Burst)
        XCTAssertEqual(afterFlipWrap.nextPollIntervalMs, APTProtocol.a8PollIntervalMs)
        XCTAssertNotNil(afterFlipWrap.diagnosticMessage)

        // Legacy mode onWriteModeFlipped resets from V6 back to V5
        _ = legacyDriver.pollCommand(speedKmh: nil, powerWatts: nil, nowUptime: 10.0)
        XCTAssertEqual(legacyDriver.pollCommand(speedKmh: nil, powerWatts: nil, nowUptime: 11.85)?.command, APTProtocol.cmdRealtimeV6)
        let flippedLegacyFrames = legacyDriver.onWriteModeFlipped(uptime: 14.0)
        XCTAssertEqual(flippedLegacyFrames, [ControllerOutboundFrame(data: APTProtocol.cmdRealtimeV5, delayAfterMs: 0)])

        // AUSI mode onWriteModeFlipped resets from V5 back to AUSI
        _ = ausiDriver.pollCommand(speedKmh: nil, powerWatts: nil, nowUptime: 10.0)
        XCTAssertEqual(ausiDriver.pollCommand(speedKmh: nil, powerWatts: nil, nowUptime: 11.85)?.command, APTProtocol.cmdRealtimeV5)
        let flippedAusiFrames = ausiDriver.onWriteModeFlipped(uptime: 15.0)
        XCTAssertEqual(flippedAusiFrames, [ControllerOutboundFrame(data: APTProtocol.cmdRealtimeAusi, delayAfterMs: 0)])
    }

    func testMultiChannelGATTProfileRandomMACAndFallbackNotifyAcceptance() {
        let autoDriver = APTControllerDriver(config: APTVehicleConfig(protocolMode: .auto, characteristicPreset: .auto))
        let profile = autoDriver.linkProfile
        XCTAssertTrue(profile.usesRandomAddressPerBoot)
        XCTAssertTrue(profile.allowGenericEndpointFallback)
        XCTAssertFalse(profile.additionalChannels.isEmpty)

        // Verify exact service priority order across additionalChannels:
        // FFE0 -> FF00 -> FFF0 -> FE400001 -> FF01 -> FFE5
        var seenServiceOrder: [String] = []
        for channel in profile.additionalChannels {
            XCTAssertFalse(channel.serviceUUID.isEmpty)
            XCTAssertFalse(channel.writeCharacteristicUUID.isEmpty)
            XCTAssertFalse(channel.notifyCharacteristicUUID.isEmpty)
            if seenServiceOrder.last != channel.serviceUUID {
                seenServiceOrder.append(channel.serviceUUID)
            }
        }
        XCTAssertEqual(seenServiceOrder, [
            APTProtocol.ffe0ServiceUUIDString,
            APTProtocol.ff00ServiceUUIDString,
            APTProtocol.fff0ServiceUUIDString,
            APTProtocol.fe40ServiceUUIDString,
            APTProtocol.ff01ServiceUUIDString,
            APTProtocol.ffe5ServiceUUIDString
        ])

        // Verify explicit presets keep empty additionalChannels and usesRandomAddressPerBoot == true
        for preset in APTCharacteristicPreset.allCases where preset != .auto {
            let presetDriver = APTControllerDriver(config: APTVehicleConfig(characteristicPreset: preset))
            XCTAssertTrue(presetDriver.linkProfile.additionalChannels.isEmpty, "Expected empty additionalChannels for \(preset)")
            XCTAssertTrue(presetDriver.linkProfile.usesRandomAddressPerBoot, "Expected usesRandomAddressPerBoot for \(preset)")
        }

        // Verify fallback channel notify UUID (e.g. FFE4 on FFE5 service) is accepted in .auto preset
        let a8Frame = APTTestFrameBuilder.buildA8BinaryFrame(
            prefixBytes: [0x24, 0x01, 0x1B],
            voltageVolts: 72.8,
            busCurrentAmps: 14.0,
            rpm: 360,
            mosTempC: 37,
            motorTempC: 46,
            phasePeakAmps: 30.0
        )
        let ffe4Obs = autoDriver.ingestNotification(data: a8Frame, characteristicUUID: "FFE4", timestamp: Date(), uptime: 3.0)
        XCTAssertEqual(ffe4Obs.count, 1)
        XCTAssertEqual(autoDriver.lockedNotifyCharacteristicUUID, APTProtocol.ffe4CharacteristicUUIDString)
    }

    func testCapabilitiesCalibrationSpecLiveRecomputeAndSessionReconnect() throws {
        let driver = APTControllerDriver(config: APTVehicleConfig(protocolMode: .a8))

        // 1. Capabilities contract
        let caps = driver.capabilities
        XCTAssertFalse(caps.supportsAutoParamSync)
        XCTAssertFalse(caps.usesPolePairsForSpeed)
        XCTAssertTrue(caps.usesWheelGeometryForSpeed)
        XCTAssertTrue(caps.supportsSpeedCalibrationFactor)
        XCTAssertEqual(caps.passwordPolicy, .none)
        XCTAssertTrue(caps.usesRandomAddressPerBoot)
        XCTAssertFalse(caps.supportsAdaptivePolling)
        XCTAssertTrue(caps.supportsProtocolModeSelection)

        // 2. recomputeDerivedObservationIfPossible returns nil before any telemetry arrives
        XCTAssertNil(driver.recomputeDerivedObservationIfPossible(timestamp: Date(), uptime: 1.0))

        // 3. configure(profile:secret:) reads CalibrationSpec circumference, gearRatio, speedCalibrationFactor
        var baseProfile = VehicleProfile(name: "APT Cal", controllerPluginID: APTControllerDriver.pluginID)
        baseProfile.pluginConfigs[APTControllerDriver.pluginID] = APTVehicleConfig(protocolMode: .a8).encodedData()
        baseProfile.calibration.circumferenceMeters = 1.50
        baseProfile.calibration.gearRatio = 2.0
        baseProfile.calibration.speedCalibrationFactor = 1.10
        driver.configure(profile: baseProfile, secret: nil)

        let a8Frame = APTTestFrameBuilder.buildA8BinaryFrame(
            prefixBytes: [0x24, 0x01, 0x1B],
            voltageVolts: 72.0,
            busCurrentAmps: 18.0,
            rpm: 500,
            mosTempC: 36,
            motorTempC: 48,
            phasePeakAmps: 40.0,
            throttleVolts: 2.10,
            gear: 2
        )
        let liveObs = driver.ingestNotification(data: a8Frame, characteristicUUID: "FFE1", timestamp: Date(), uptime: 5.0)
        XCTAssertEqual(liveObs.count, 1)
        // wheelRpm = 500 / 2.0 = 250; kmh = 250 * 1.50 * 0.06 * 1.10 = 24.75
        XCTAssertEqual(liveObs[0].speedKmh ?? 0, 24.75, accuracy: 0.02)

        // 4. Live calibration edits MUST NOT request reconnect and MUST recompute without compounding
        var sliderProfile1 = baseProfile
        sliderProfile1.calibration.speedCalibrationFactor = 1.20
        XCTAssertFalse(driver.requiresSessionReconnect(from: baseProfile, oldSecret: nil, to: sliderProfile1, newSecret: nil))
        driver.configure(profile: sliderProfile1, secret: nil)
        let recomputed1 = try XCTUnwrap(driver.recomputeDerivedObservationIfPossible(timestamp: Date(), uptime: 6.0))
        // 250 * 1.50 * 0.06 * 1.20 = 27.00 (not 24.75 * 1.20!)
        XCTAssertEqual(recomputed1.speedKmh ?? 0, 27.0, accuracy: 0.02)
        XCTAssertEqual(recomputed1.observedUptime, 6.0, accuracy: 0.001)
        XCTAssertEqual(recomputed1.controllerSummary?.protocolLabel, APTProtocolVariant.a8Binary.displayLabel)

        var sliderProfile2 = sliderProfile1
        sliderProfile2.calibration.circumferenceMeters = 1.60
        sliderProfile2.calibration.gearRatio = 1.0
        sliderProfile2.calibration.speedCalibrationFactor = 1.0
        XCTAssertFalse(driver.requiresSessionReconnect(from: sliderProfile1, oldSecret: nil, to: sliderProfile2, newSecret: nil))
        driver.configure(profile: sliderProfile2, secret: nil)
        let recomputed2 = try XCTUnwrap(driver.recomputeDerivedObservationIfPossible(timestamp: Date(), uptime: 7.0))
        // 500 * 1.60 * 0.06 * 1.0 = 48.00
        XCTAssertEqual(recomputed2.speedKmh ?? 0, 48.0, accuracy: 0.02)

        // 5. Explicit APTVehicleConfig gearRatio / speedCalibrationFactor override respected when CalibrationSpec is default
        var legacyOverrideProfile = VehicleProfile(name: "APT Legacy Config", controllerPluginID: APTControllerDriver.pluginID)
        legacyOverrideProfile.calibration.circumferenceMeters = 1.50
        legacyOverrideProfile.pluginConfigs[APTControllerDriver.pluginID] = APTVehicleConfig(
            protocolMode: .a8,
            gearRatio: 2.5,
            speedCalibrationFactor: 0.90
        ).encodedData()
        driver.configure(profile: legacyOverrideProfile, secret: nil)
        let recomputedOverride = try XCTUnwrap(driver.recomputeDerivedObservationIfPossible(timestamp: Date(), uptime: 8.0))
        // (500 / 2.5) * 1.50 * 0.06 * 0.90 = 16.20
        XCTAssertEqual(recomputedOverride.speedKmh ?? 0, 16.20, accuracy: 0.02)

        // 6. requiresSessionReconnect returns true on protocolMode or characteristicPreset changes
        var modeChangedProfile = baseProfile
        modeChangedProfile.pluginConfigs[APTControllerDriver.pluginID] = APTVehicleConfig(protocolMode: .legacy).encodedData()
        XCTAssertTrue(driver.requiresSessionReconnect(from: baseProfile, oldSecret: nil, to: modeChangedProfile, newSecret: nil))

        var presetChangedProfile = baseProfile
        presetChangedProfile.pluginConfigs[APTControllerDriver.pluginID] = APTVehicleConfig(
            protocolMode: .a8,
            characteristicPreset: .ffe0SplitFFE2
        ).encodedData()
        XCTAssertTrue(driver.requiresSessionReconnect(from: baseProfile, oldSecret: nil, to: presetChangedProfile, newSecret: nil))

        // 7. resetSession clears cached telemetry so disconnected readings are never resurrected
        driver.resetSession()
        XCTAssertNil(driver.recomputeDerivedObservationIfPossible(timestamp: Date(), uptime: 9.0))
    }

    func testControllerTelemetrySummaryAndChecksumErrorTracking() throws {
        // 1. Binary A8: corrupted checksum frame followed by valid frame increments checksumErrors
        let binDriver = APTControllerDriver(config: APTVehicleConfig(protocolMode: .a8), circumferenceMeters: 1.42)
        let validA8 = APTTestFrameBuilder.buildA8BinaryFrame(
            prefixBytes: [0x24, 0x01, 0x1B],
            voltageVolts: 74.0,
            busCurrentAmps: 15.0,
            rpm: 320,
            mosTempC: 36,
            motorTempC: 45,
            phasePeakAmps: 38.0,
            throttleVolts: 2.10,
            gear: 2,
            statusBits: 0,
            faultBits: 0
        )
        var badA8Bytes = [UInt8](validA8)
        badA8Bytes[badA8Bytes.count - 1] ^= 0xFF
        let badA8 = Data(badA8Bytes)

        let obsList = binDriver.ingestNotification(
            data: badA8 + validA8,
            characteristicUUID: "FFE1",
            timestamp: Date(),
            uptime: 2.0
        )
        XCTAssertEqual(obsList.count, 1)
        let okSummary = try XCTUnwrap(obsList[0].controllerSummary)
        XCTAssertEqual(okSummary.protocolLabel, APTProtocolVariant.a8Binary.displayLabel)
        XCTAssertEqual(okSummary.brakeActive, false)
        XCTAssertEqual(okSummary.throttleDisplayText, "2.10 V")
        XCTAssertNil(okSummary.faultSummary)
        XCTAssertFalse(okSummary.hasFault)
        XCTAssertEqual(okSummary.validFrames, 1)
        XCTAssertGreaterThanOrEqual(okSummary.checksumErrors ?? 0, 1)
        XCTAssertEqual(binDriver.checksumErrorCount, okSummary.checksumErrors)
        XCTAssertFalse((okSummary.rawFrameHex ?? "").isEmpty)

        // Faulted follow-up frame updates faultSummary & brakeActive
        let faultedA8 = APTTestFrameBuilder.buildA8BinaryFrame(
            prefixBytes: [0x24, 0x01, 0x1B],
            voltageVolts: 73.5,
            busCurrentAmps: 0.0,
            rpm: 0,
            mosTempC: 40,
            motorTempC: 50,
            phasePeakAmps: 0.0,
            throttleVolts: 0.80,
            gear: 1,
            statusBits: (1 << 4),
            faultBits: 0x0025
        )
        let faultObs = binDriver.ingestNotification(
            data: faultedA8,
            characteristicUUID: "FFE1",
            timestamp: Date(),
            uptime: 2.1
        )
        XCTAssertEqual(faultObs.count, 1)
        let faultSummary = try XCTUnwrap(faultObs[0].controllerSummary)
        XCTAssertEqual(faultSummary.brakeActive, true)
        XCTAssertEqual(faultSummary.throttleDisplayText, "0.80 V")
        XCTAssertEqual(faultSummary.faultSummary, "故障码 0x0025")
        XCTAssertTrue(faultSummary.hasFault)
        XCTAssertEqual(faultSummary.validFrames, 2)

        // 2. CSV A8: bad checksum CSV line followed by valid CSV line records checksum error & CSV label
        let csvDriver = APTControllerDriver(config: APTVehicleConfig(protocolMode: .a8), circumferenceMeters: 1.42)
        let validCSV = APTTestFrameBuilder.buildA8CSVFrame(
            prefixBytes: [0x24, 0x01],
            voltageVolts: 72.0,
            busCurrentAmps: 12.0,
            rpm: 260,
            mosTempC: 35,
            motorTempC: 44,
            phasePeakAmps: 28.0,
            throttleVolts: 1.65,
            appendNewline: true
        )
        let badCSV = Data("A8,24,01,02,D0,00,78,01,04,5A,63,01,18,00,A5,00,00\r\n".utf8)
        let csvObs = csvDriver.ingestNotification(
            data: badCSV + validCSV,
            characteristicUUID: "FF01",
            timestamp: Date(),
            uptime: 3.0
        )
        XCTAssertEqual(csvObs.count, 1)
        let csvSummary = try XCTUnwrap(csvObs[0].controllerSummary)
        XCTAssertEqual(csvSummary.protocolLabel, APTProtocolVariant.a8CSV.displayLabel)
        XCTAssertEqual(csvSummary.throttleDisplayText, "1.65 V")
        XCTAssertEqual(csvSummary.validFrames, 1)
        XCTAssertGreaterThanOrEqual(csvSummary.checksumErrors ?? 0, 1)
    }
}
