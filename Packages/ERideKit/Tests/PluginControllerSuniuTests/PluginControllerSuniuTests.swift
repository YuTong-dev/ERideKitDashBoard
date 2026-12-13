// SPDX-License-Identifier: GPL-3.0-or-later

import ERideDomain
import Foundation
import PluginControllerSuniu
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

private enum SuniuTestFrameBuilder {
    static func buildConnectAck(payload: [UInt8] = [0x01]) -> Data {
        SuniuProtocol.buildFrame(cmd: SuniuProtocol.replyCmdConnect, data: payload) ?? Data()
    }

    static func buildFaultReply(b1: UInt8 = 0, b2: UInt8 = 0, b3: UInt8 = 0, b4: UInt8 = 0) -> Data {
        SuniuProtocol.buildFrame(
            cmd: SuniuProtocol.replyCmdData,
            data: [SuniuProtocol.subFaults, b1, b2, b3, b4]
        ) ?? Data()
    }

    static func buildFuncGearReply(gearIndex: UInt8, extraFlags: UInt8 = 0) -> Data {
        let p: UInt8 = (gearIndex & 0x07) | (extraFlags & 0xF8)
        return SuniuProtocol.buildFrame(
            cmd: SuniuProtocol.replyCmdData,
            data: [SuniuProtocol.subFuncGear, 0x00, p, 0x00, 0x00]
        ) ?? Data()
    }

    static func buildRunRealtimeReply(
        voltageVolts: Double,
        busCurrentAmps: Double,
        phaseCurrentAmps: Double = 35.0,
        mosTempC: Double,
        motorTempC: Double,
        rpm: Int,
        throttlePercent: Double = 25.0
    ) -> Data {
        var payload: [UInt8] = [SuniuProtocol.subRunRealtime]
        func appendS16BE(_ val: Int) {
            let clamped = max(-32768, min(32767, val))
            let signed = Int16(clamped)
            let bits = UInt16(bitPattern: signed)
            payload.append(UInt8((bits >> 8) & 0xFF))
            payload.append(UInt8(bits & 0xFF))
        }
        appendS16BE(Int((voltageVolts * 10.0).rounded()))
        appendS16BE(Int((busCurrentAmps * 10.0).rounded()))
        appendS16BE(Int((phaseCurrentAmps * 10.0).rounded()))
        appendS16BE(Int((mosTempC * 10.0).rounded()))
        appendS16BE(Int((motorTempC * 10.0).rounded()))
        appendS16BE(rpm)
        appendS16BE(Int((throttlePercent * 10.0).rounded()))
        return SuniuProtocol.buildFrame(cmd: SuniuProtocol.replyCmdData, data: payload) ?? Data()
    }
}

final class PluginControllerSuniuTests: XCTestCase {

    // MARK: - 1. Wire Framing, Exact Read-Only Commands & XOR Validation

    func testExactReadOnlyCommandWireBytesAndXORValidation() throws {
        XCTAssertEqual(SuniuProtocol.cmdConnect, Data([0x28, 0x01, 0xD0, 0xD1, 0x29]))
        XCTAssertEqual(SuniuProtocol.cmdFaults, Data([0x28, 0x02, 0xD3, 0xF0, 0x21, 0x29]))
        XCTAssertEqual(SuniuProtocol.cmdFuncGear, Data([0x28, 0x02, 0xD3, 0xF1, 0x20, 0x29]))
        XCTAssertEqual(SuniuProtocol.cmdRunRealtime, Data([0x28, 0x02, 0xD3, 0xF3, 0x22, 0x29]))

        XCTAssertEqual(SuniuProtocol.buildFrame(cmd: 0xD0), SuniuProtocol.cmdConnect)
        XCTAssertEqual(SuniuProtocol.buildFrame(cmd: 0xD3, data: [0xF0]), SuniuProtocol.cmdFaults)
        XCTAssertEqual(SuniuProtocol.buildFrame(cmd: 0xD3, data: [0xF1]), SuniuProtocol.cmdFuncGear)
        XCTAssertEqual(SuniuProtocol.buildFrame(cmd: 0xD3, data: [0xF3]), SuniuProtocol.cmdRunRealtime)

        for cmd in [SuniuProtocol.cmdConnect, SuniuProtocol.cmdFaults, SuniuProtocol.cmdFuncGear, SuniuProtocol.cmdRunRealtime] {
            XCTAssertTrue(SuniuProtocol.isValidFrame(cmd))
        }

        // Max valid len = 64 (cmd + 63 data bytes) -> succeeds; 64 data bytes (len=65) -> nil
        let maxData = [UInt8](repeating: 0x5A, count: 63)
        let maxFrame = try XCTUnwrap(SuniuProtocol.buildFrame(cmd: 0x93, data: maxData))
        XCTAssertEqual(maxFrame.count, 68)
        XCTAssertTrue(SuniuProtocol.isValidFrame(maxFrame))
        XCTAssertNil(SuniuProtocol.buildFrame(cmd: 0x93, data: [UInt8](repeating: 0x5A, count: 64)))

        // Invalid framing checks
        XCTAssertFalse(SuniuProtocol.isValidFrame([0x27, 0x01, 0xD0, 0xD1, 0x29])) // bad head
        XCTAssertFalse(SuniuProtocol.isValidFrame([0x28, 0x01, 0xD0, 0xD1, 0x2A])) // bad tail
        XCTAssertFalse(SuniuProtocol.isValidFrame([0x28, 0x01, 0xD0, 0xD0, 0x29])) // bad XOR
        XCTAssertFalse(SuniuProtocol.isValidFrame([0x28, 0x00, 0x00, 0x29]))       // len == 0
        XCTAssertFalse(SuniuProtocol.isValidFrame([0x28, 0x02, 0xD3, 0xF0, 0x21])) // truncated
    }

    // MARK: - 2. Decoders (0x90, F0, F1, F3), Caching & MTU Resync

    func testDecodeConnectAckFaultsGearRealtimeAndChunkedMerging() throws {
        let driver = SuniuControllerDriver(
            config: SuniuVehicleConfig(),
            circumferenceMeters: 1.50,
            gearRatio: 1.0,
            speedCalibrationFactor: 1.0
        )
        let now = Date(timeIntervalSince1970: 1_700_000_000)

        // 0x90 Connect ACK counts as valid diagnostic frame but MUST NOT emit live telemetry
        let ack = SuniuTestFrameBuilder.buildConnectAck()
        let ackObs = driver.ingestNotification(
            data: ack,
            characteristicUUID: SuniuProtocol.ff01CharacteristicUUIDString,
            timestamp: now,
            uptime: 10.0
        )
        XCTAssertTrue(ackObs.isEmpty)
        XCTAssertEqual(driver.frameStats.validFrames, 1)
        XCTAssertEqual(driver.frameStats.checksumErrors, 0)
        XCTAssertNil(driver.recomputeDerivedObservationIfPossible(timestamp: now, uptime: 10.05))

        // Build F0 (fault + high-level brake 0x40), F1 (gear index 2 -> 3), F3 (with embedded 0x28 and 0x29 bytes!)
        // +4.0A phase = 40 = 0x0028 (embedded head), +4.1C MOS = 41 = 0x0029 (embedded tail), -4.0A regen, -600 rpm
        let f0 = SuniuTestFrameBuilder.buildFaultReply(b1: 0x02, b2: 0x40, b3: 0x01, b4: 0x00)
        let f1 = SuniuTestFrameBuilder.buildFuncGearReply(gearIndex: 2, extraFlags: 0x10) // (2 & 7) + 1 = 3
        let f3 = SuniuTestFrameBuilder.buildRunRealtimeReply(
            voltageVolts: 76.5,
            busCurrentAmps: -4.0,
            phaseCurrentAmps: 4.0,
            mosTempC: 4.1,
            motorTempC: 52.3,
            rpm: -600
        )
        let badXorFrame = Data([0x28, 0x02, 0x93, 0xF0, 0x00, 0x29])

        var wireBytes: [UInt8] = [0x28, 0xFF, 0x00] // spurious 0x28 noise with invalid len
        wireBytes.append(contentsOf: [UInt8](badXorFrame))
        wireBytes.append(contentsOf: [UInt8](f0))
        wireBytes.append(contentsOf: [UInt8](f1))
        wireBytes.append(contentsOf: [UInt8](f3))

        var emitted: [TelemetryObservation] = []
        var offset = 0
        while offset < wireBytes.count {
            let end = min(wireBytes.count, offset + 9)
            let chunk = Data(wireBytes[offset..<end])
            let chunkObs = driver.ingestNotification(
                data: chunk,
                characteristicUUID: SuniuProtocol.ff01CharacteristicUUIDString,
                timestamp: now,
                uptime: 10.5
            )
            emitted.append(contentsOf: chunkObs)
            offset = end
        }

        XCTAssertEqual(emitted.count, 1)
        let obs = try XCTUnwrap(emitted.first)
        XCTAssertEqual(obs.origin.domain, .controller)
        XCTAssertEqual(obs.origin.pluginID, SuniuControllerDriver.pluginID)
        XCTAssertEqual(obs.origin.displayLabel, "速牛控制器")
        XCTAssertEqual(try XCTUnwrap(obs.busVoltageVolts), 76.5, accuracy: 0.05)
        XCTAssertEqual(try XCTUnwrap(obs.batteryVoltageVolts), 76.5, accuracy: 0.05)
        XCTAssertEqual(try XCTUnwrap(obs.lineCurrentAmps), -4.0, accuracy: 0.05)
        XCTAssertEqual(try XCTUnwrap(obs.powerWatts), -306.0, accuracy: 0.5)
        XCTAssertEqual(try XCTUnwrap(obs.phaseCurrentAmps), 4.0, accuracy: 0.05)
        XCTAssertEqual(try XCTUnwrap(obs.controllerTempC), 4.1, accuracy: 0.05)
        XCTAssertEqual(try XCTUnwrap(obs.motorTempC), 52.3, accuracy: 0.05)
        XCTAssertEqual(obs.motorRPM, 600)
        XCTAssertEqual(try XCTUnwrap(obs.speedKmh), 54.0, accuracy: 0.02)
        XCTAssertEqual(obs.controllerGear, 3)

        // Expected fault bitmap: (0x02) | (0x40 << 3) | (0x01 << 11) | 0 = 0x0002 | 0x0200 | 0x0800 = 0x0A02
        XCTAssertEqual(obs.controllerFaultFlags, 0x0A02)
        XCTAssertEqual(obs.powerEvidence?.state, .on)
        XCTAssertEqual(obs.powerEvidence?.tier, .ignitionSwitched)

        let summary = try XCTUnwrap(obs.controllerSummary)
        XCTAssertEqual(summary.protocolLabel, "速牛 (28..29)")
        XCTAssertEqual(summary.brakeActive, true)
        XCTAssertEqual(summary.hasFault, true)
        XCTAssertEqual(summary.faultSummary, "故障码 0x0A02")
        XCTAssertEqual(summary.validFrames, 4) // 0x90 + F0 + F1 + F3
        XCTAssertEqual(summary.checksumErrors, 1) // badXorFrame
        XCTAssertFalse((summary.rawFrameHex ?? "").isEmpty)
    }

    func testFaultLowBrakeBitAndClearFaultSummary() {
        // Low-level brake bit (data[4] & 0x02 -> bit 14 = 0x4000)
        let brakeLowFrame = SuniuTestFrameBuilder.buildFaultReply(b1: 0x00, b2: 0x00, b3: 0x00, b4: 0x02)
        guard case .faults(let reading) = SuniuProtocol.decodeFrame(brakeLowFrame) else {
            return XCTFail("Expected faults reading")
        }
        XCTAssertTrue(reading.brakeActive)
        XCTAssertEqual(reading.faultFlags, 0x4000)
        XCTAssertEqual(reading.faultSummary, "故障码 0x4000")

        // Clear fault frame
        let clearFrame = SuniuTestFrameBuilder.buildFaultReply(b1: 0x00, b2: 0x00, b3: 0x00, b4: 0x00)
        guard case .faults(let clearReading) = SuniuProtocol.decodeFrame(clearFrame) else {
            return XCTFail("Expected clear faults reading")
        }
        XCTAssertFalse(clearReading.brakeActive)
        XCTAssertEqual(clearReading.faultFlags, 0)
        XCTAssertNil(clearReading.faultSummary)
    }

    func testGearMappingAcrossAllEightLevels() {
        for rawGear: UInt8 in 0...7 {
            let frame = SuniuTestFrameBuilder.buildFuncGearReply(gearIndex: rawGear, extraFlags: 0xA8)
            guard case .funcGear(let decoded) = SuniuProtocol.decodeFrame(frame) else {
                XCTFail("Expected funcGear for index \(rawGear)")
                continue
            }
            XCTAssertEqual(decoded.gear, Int(rawGear) + 1)
        }
    }

    func testPlausibilityBoundsAndSentinelRejection() throws {
        // Out-of-bounds voltage (low & high)
        XCTAssertNil(SuniuProtocol.decodeFrame(SuniuTestFrameBuilder.buildRunRealtimeReply(
            voltageVolts: 9.5, busCurrentAmps: 10.0, mosTempC: 30.0, motorTempC: 40.0, rpm: 300
        )))
        XCTAssertNil(SuniuProtocol.decodeFrame(SuniuTestFrameBuilder.buildRunRealtimeReply(
            voltageVolts: 325.0, busCurrentAmps: 10.0, mosTempC: 30.0, motorTempC: 40.0, rpm: 300
        )))

        // Out-of-bounds bus current & RPM & temps
        XCTAssertNil(SuniuProtocol.decodeFrame(SuniuTestFrameBuilder.buildRunRealtimeReply(
            voltageVolts: 72.0, busCurrentAmps: 1505.0, mosTempC: 30.0, motorTempC: 40.0, rpm: 300
        )))
        XCTAssertNil(SuniuProtocol.decodeFrame(SuniuTestFrameBuilder.buildRunRealtimeReply(
            voltageVolts: 72.0, busCurrentAmps: 10.0, mosTempC: 30.0, motorTempC: 40.0, rpm: 15_001
        )))
        XCTAssertNil(SuniuProtocol.decodeFrame(SuniuTestFrameBuilder.buildRunRealtimeReply(
            voltageVolts: 72.0, busCurrentAmps: 10.0, mosTempC: 221.0, motorTempC: 40.0, rpm: 300
        )))
        XCTAssertNil(SuniuProtocol.decodeFrame(SuniuTestFrameBuilder.buildRunRealtimeReply(
            voltageVolts: 72.0, busCurrentAmps: 10.0, mosTempC: 30.0, motorTempC: 261.0, rpm: 300
        )))

        // Int16.min sentinel payload for voltage/rpm -> cleanly rejected without overflow
        let sentinelPayload: [UInt8] = [
            SuniuProtocol.subRunRealtime,
            0x80, 0x00, 0x80, 0x00, 0x80, 0x00, 0x80, 0x00, 0x80, 0x00, 0x80, 0x00, 0x80, 0x00
        ]
        let sentinelFrame = try XCTUnwrap(SuniuProtocol.buildFrame(cmd: SuniuProtocol.replyCmdData, data: sentinelPayload))
        XCTAssertNil(SuniuProtocol.decodeFrame(sentinelFrame))

        // Out-of-range phase current (> 3200A -> 3250.0A = 32500) yields nil phaseCurrentAmps without dropping frame
        let highPhaseFrame = SuniuTestFrameBuilder.buildRunRealtimeReply(
            voltageVolts: 72.0,
            busCurrentAmps: 15.0,
            phaseCurrentAmps: 3250.0,
            mosTempC: 35.0,
            motorTempC: 45.0,
            rpm: 500
        )
        guard case .runRealtime(let reading) = SuniuProtocol.decodeFrame(highPhaseFrame) else {
            return XCTFail("Expected valid realtime frame with sanitized nil phase current")
        }
        XCTAssertNil(reading.phaseCurrentAmps)
        XCTAssertEqual(reading.busVoltageVolts, 72.0, accuracy: 0.05)

        // Short F3 payload (< 15 bytes) -> rejected
        let shortF3 = try XCTUnwrap(SuniuProtocol.buildFrame(
            cmd: SuniuProtocol.replyCmdData,
            data: [SuniuProtocol.subRunRealtime, 0x02, 0xD0, 0x00, 0x10]
        ))
        XCTAssertNil(SuniuProtocol.decodeFrame(shortF3))
    }

    // MARK: - 3. Concurrent Multi-Schedule Pacing, Idle Cadence & Write-Mode Flip

    func testStartupBurstConcurrentMultiSchedulePacingAndIdleCadence() {
        let driver = SuniuControllerDriver()
        XCTAssertEqual(driver.defaultPollIntervalMs, 50)
        XCTAssertEqual(driver.extraHandshakeGraceSeconds, 2.5, accuracy: 0.001)
        XCTAssertTrue(driver.supportsWriteModeAutoFlip)

        // Initial handshake burst: [cmdConnect (25ms), cmdRunRealtime (25ms), cmdFaults (0ms)]
        let handshake = driver.initialHandshakeFrames()
        XCTAssertEqual(handshake.count, 3)
        XCTAssertEqual(handshake[0], ControllerOutboundFrame(data: SuniuProtocol.cmdConnect, delayAfterMs: 25))
        XCTAssertEqual(handshake[1], ControllerOutboundFrame(data: SuniuProtocol.cmdRunRealtime, delayAfterMs: 25))
        XCTAssertEqual(handshake[2], ControllerOutboundFrame(data: SuniuProtocol.cmdFaults, delayAfterMs: 0))

        // t = 10.05 (connectedAt 10.00): nothing due yet
        let p0 = driver.nextPollPlan(
            speedKmh: nil, powerWatts: nil, nowUptime: 10.05,
            connectedAtUptime: 10.0, lastRealtimeUptime: nil, lastWriteUptime: 10.0
        )
        XCTAssertTrue(p0.frames.isEmpty)

        // t = 10.10: runRealtime (0.08s) is due alone
        let p1 = driver.nextPollPlan(
            speedKmh: nil, powerWatts: nil, nowUptime: 10.10,
            connectedAtUptime: 10.0, lastRealtimeUptime: nil, lastWriteUptime: 10.0
        )
        XCTAssertEqual(p1.frames, [ControllerOutboundFrame(data: SuniuProtocol.cmdRunRealtime, delayAfterMs: 0)])

        // t = 10.13: funcGear (0.12s, alternates starting with F1) is due alone
        let p2 = driver.nextPollPlan(
            speedKmh: nil, powerWatts: nil, nowUptime: 10.13,
            connectedAtUptime: 10.0, lastRealtimeUptime: nil, lastWriteUptime: 10.10
        )
        XCTAssertEqual(p2.frames, [ControllerOutboundFrame(data: SuniuProtocol.cmdFuncGear, delayAfterMs: 0)])

        // t = 10.31: all 3 schedules due concurrently -> paced batch with 20ms inter-frame delay!
        let p3 = driver.nextPollPlan(
            speedKmh: nil, powerWatts: nil, nowUptime: 10.31,
            connectedAtUptime: 10.0, lastRealtimeUptime: nil, lastWriteUptime: 10.13
        )
        XCTAssertEqual(p3.frames, [
            ControllerOutboundFrame(data: SuniuProtocol.cmdConnect, delayAfterMs: 20),
            ControllerOutboundFrame(data: SuniuProtocol.cmdRunRealtime, delayAfterMs: 20),
            ControllerOutboundFrame(data: SuniuProtocol.cmdFaults, delayAfterMs: 0)
        ])

        // Idle low-speed cadence (< 3 km/h once live): runRealtime throttles to 0.24s
        // At 10.45 (0.14s since 10.31): runRealtime NOT due; only funcGear (0.12s) is due
        let pIdleSkip = driver.nextPollPlan(
            speedKmh: 0.0, powerWatts: 0.0, nowUptime: 10.45,
            connectedAtUptime: 10.0, lastRealtimeUptime: 10.35, lastWriteUptime: 10.31
        )
        XCTAssertEqual(pIdleSkip.frames, [ControllerOutboundFrame(data: SuniuProtocol.cmdFuncGear, delayAfterMs: 0)])

        // At 10.55 (0.24s since 10.31): runRealtime IS due under idle cadence
        let pIdleDue = driver.nextPollPlan(
            speedKmh: 1.5, powerWatts: 0.0, nowUptime: 10.55,
            connectedAtUptime: 10.0, lastRealtimeUptime: 10.35, lastWriteUptime: 10.45
        )
        XCTAssertEqual(pIdleDue.frames, [ControllerOutboundFrame(data: SuniuProtocol.cmdRunRealtime, delayAfterMs: 0)])

        // Active cadence (>= 3 km/h): runRealtime fires again after 0.08s (at 10.63)
        let pActive = driver.nextPollPlan(
            speedKmh: 18.0, powerWatts: 600.0, nowUptime: 10.63,
            connectedAtUptime: 10.0, lastRealtimeUptime: 10.56, lastWriteUptime: 10.55
        )
        XCTAssertEqual(pActive.frames, [
            ControllerOutboundFrame(data: SuniuProtocol.cmdConnect, delayAfterMs: 20),
            ControllerOutboundFrame(data: SuniuProtocol.cmdRunRealtime, delayAfterMs: 20),
            ControllerOutboundFrame(data: SuniuProtocol.cmdFaults, delayAfterMs: 0)
        ])
    }

    func testOnWriteModeFlippedResetsStateTimersAndReturnsHandshake() {
        let driver = SuniuControllerDriver(circumferenceMeters: 1.50)
        let now = Date()

        // Seed partial stream, cached state, and timers
        _ = driver.ingestNotification(
            data: SuniuTestFrameBuilder.buildFuncGearReply(gearIndex: 3),
            characteristicUUID: SuniuProtocol.ff01CharacteristicUUIDString,
            timestamp: now,
            uptime: 20.0
        )
        _ = driver.ingestNotification(
            data: Data([0x28, 0x10, 0x93, 0xF3]), // incomplete partial fragment
            characteristicUUID: SuniuProtocol.ff01CharacteristicUUIDString,
            timestamp: now,
            uptime: 20.1
        )
        XCTAssertEqual(driver.lastGear, 4)

        let replay = driver.onWriteModeFlipped(uptime: 25.0)
        XCTAssertEqual(replay, driver.initialHandshakeFrames())
        XCTAssertNil(driver.lastGear)
        XCTAssertEqual(driver.lastFaultFlags, 0)
        XCTAssertFalse(driver.lastBrakeActive)
        XCTAssertEqual(driver.frameStats.validFrames, 0)

        // Timers seeded at flip uptime 25.0 -> 25.05 emits nothing; 25.13 emits F1 (baseNextIsFuncGear reset to true)
        let soon = driver.nextPollPlan(
            speedKmh: nil, powerWatts: nil, nowUptime: 25.05,
            connectedAtUptime: 20.0, lastRealtimeUptime: nil, lastWriteUptime: 25.0
        )
        XCTAssertTrue(soon.frames.isEmpty)

        let later = driver.nextPollPlan(
            speedKmh: nil, powerWatts: nil, nowUptime: 25.13,
            connectedAtUptime: 20.0, lastRealtimeUptime: nil, lastWriteUptime: 25.0
        )
        XCTAssertEqual(later.frames, [
            ControllerOutboundFrame(data: SuniuProtocol.cmdRunRealtime, delayAfterMs: 20),
            ControllerOutboundFrame(data: SuniuProtocol.cmdFuncGear, delayAfterMs: 0)
        ])
    }

    // MARK: - 4. Calibration Recomputation, Always-Powered Evidence & Config

    func testCalibrationRecomputationNonCompoundingAndResetClearsSession() throws {
        let driver = SuniuControllerDriver()
        let baseProfile = VehicleProfile(
            name: "Suniu Bike",
            controllerPluginID: SuniuControllerDriver.pluginID,
            calibration: CalibrationSpec(
                circumferenceMeters: 1.50,
                speedCalibrationFactor: 1.0,
                gearRatio: 1.0
            )
        )
        driver.configure(profile: baseProfile, secret: nil)

        let now = Date()
        let f3 = SuniuTestFrameBuilder.buildRunRealtimeReply(
            voltageVolts: 72.0,
            busCurrentAmps: 20.0,
            phaseCurrentAmps: 45.0,
            mosTempC: 38.5,
            motorTempC: 55.0,
            rpm: 600
        )
        let initialObs = try XCTUnwrap(driver.ingestNotification(
            data: f3,
            characteristicUUID: SuniuProtocol.ff01CharacteristicUUIDString,
            timestamp: now,
            uptime: 30.0
        ).first)
        XCTAssertEqual(try XCTUnwrap(initialObs.speedKmh), 54.0, accuracy: 0.02)

        // Update gearRatio = 2.0 and speedCalibrationFactor = 1.1 -> 54.0 / 2.0 * 1.1 = 29.7 km/h
        var updatedProfile = baseProfile
        updatedProfile.calibration.gearRatio = 2.0
        updatedProfile.calibration.speedCalibrationFactor = 1.1
        driver.configure(profile: updatedProfile, secret: nil)

        for i in 0..<5 {
            let recomputed = try XCTUnwrap(driver.recomputeDerivedObservationIfPossible(
                timestamp: now,
                uptime: 30.5 + Double(i) * 0.1
            ))
            XCTAssertEqual(try XCTUnwrap(recomputed.speedKmh), 29.7, accuracy: 0.02)
            XCTAssertEqual(recomputed.motorRPM, 600)
        }

        // Disconnect / resetSession MUST clear cached realtime so calibration edits never resurrect stale observations
        driver.resetSession()
        XCTAssertNil(driver.recomputeDerivedObservationIfPossible(timestamp: now, uptime: 32.0))

        // requiresSessionReconnect: false on calibration-only change, true on isAlwaysPowered or pluginID change
        XCTAssertFalse(driver.requiresSessionReconnect(
            from: baseProfile, oldSecret: nil, to: updatedProfile, newSecret: nil
        ))

        var alwaysOnProfile = baseProfile
        alwaysOnProfile.pluginConfigs[SuniuControllerDriver.pluginID] = SuniuVehicleConfig(isAlwaysPowered: true).encodedData()
        XCTAssertTrue(driver.requiresSessionReconnect(
            from: baseProfile, oldSecret: nil, to: alwaysOnProfile, newSecret: nil
        ))

        var switchedPluginProfile = baseProfile
        switchedPluginProfile.controllerPluginID = "controller.lingbo"
        XCTAssertTrue(driver.requiresSessionReconnect(
            from: baseProfile, oldSecret: nil, to: switchedPluginProfile, newSecret: nil
        ))
    }

    func testAlwaysPoweredPowerEvidenceAndCapabilitiesAndLinkProfile() throws {
        let cfg = SuniuVehicleConfig(autoConnect: false, isAlwaysPowered: true)
        var profile = VehicleProfile(
            name: "Always-On Suniu",
            controllerPluginID: SuniuControllerDriver.pluginID,
            calibration: CalibrationSpec(circumferenceMeters: 1.50)
        )
        profile.pluginConfigs[SuniuControllerDriver.pluginID] = cfg.encodedData()

        let driver = SuniuControllerDriver()
        driver.configure(profile: profile)

        XCTAssertFalse(driver.autoConnectEnabled)
        XCTAssertEqual(driver.capabilities, ControllerCapabilityProfile(
            supportsAutoParamSync: false,
            usesPolePairsForSpeed: false,
            usesWheelGeometryForSpeed: true,
            supportsSpeedCalibrationFactor: true,
            passwordPolicy: .none,
            usesRandomAddressPerBoot: true,
            supportsAdaptivePolling: false,
            supportsProtocolModeSelection: false
        ))

        let lp = driver.linkProfile
        XCTAssertEqual(lp.slotID, .controller)
        XCTAssertEqual(lp.pluginID, "controller.suniu")
        XCTAssertEqual(lp.serviceUUIDs, [SuniuProtocol.primaryServiceUUIDString])
        XCTAssertEqual(lp.notifyCharacteristicUUIDs, [SuniuProtocol.ff01CharacteristicUUIDString])
        XCTAssertEqual(lp.writeCharacteristicUUIDs, [
            SuniuProtocol.ff02CharacteristicUUIDString,
            SuniuProtocol.ff01CharacteristicUUIDString
        ])
        XCTAssertEqual(lp.additionalChannels.count, 4)
        XCTAssertTrue(lp.usesRandomAddressPerBoot)
        XCTAssertTrue(lp.isAlwaysPowered)
        XCTAssertTrue(lp.excludedServiceUUIDs.contains(SuniuProtocol.excludedNordicNUSServiceUUID))
        XCTAssertTrue(lp.excludedServiceUUIDs.contains(SuniuProtocol.excludedNinebotNUSServiceUUID))
        XCTAssertFalse(lp.allCandidateServiceUUIDs.contains { $0.uppercased().hasPrefix("6E400001") })

        // Always-powered idle -> motionDerived .off
        let idleFrame = SuniuTestFrameBuilder.buildRunRealtimeReply(
            voltageVolts: 72.0, busCurrentAmps: 0.0, mosTempC: 28.0, motorTempC: 30.0, rpm: 0
        )
        let idleObs = try XCTUnwrap(driver.ingestNotification(
            data: idleFrame,
            characteristicUUID: SuniuProtocol.ff01CharacteristicUUIDString,
            timestamp: Date(),
            uptime: 40.0
        ).first)
        XCTAssertEqual(idleObs.powerEvidence?.tier, .motionDerived)
        XCTAssertEqual(idleObs.powerEvidence?.state, .off)

        // Always-powered moving -> motionDerived .on
        let movingFrame = SuniuTestFrameBuilder.buildRunRealtimeReply(
            voltageVolts: 72.0, busCurrentAmps: 10.0, mosTempC: 32.0, motorTempC: 36.0, rpm: 400
        )
        let movingObs = try XCTUnwrap(driver.ingestNotification(
            data: movingFrame,
            characteristicUUID: SuniuProtocol.ff01CharacteristicUUIDString,
            timestamp: Date(),
            uptime: 41.0
        ).first)
        XCTAssertEqual(movingObs.powerEvidence?.tier, .motionDerived)
        XCTAssertEqual(movingObs.powerEvidence?.state, .on)
    }

    // MARK: - 5. Non-Zero startIndex Data Slice Safety

    func testNonZeroStartIndexDataSlicesAcrossAllEntryPoints() throws {
        let guardPolicy = SuniuCommandGuardPolicy()
        let allowedSlice = (Data([0xAA, 0xBB]) + SuniuProtocol.cmdRunRealtime).dropFirst(2)
        XCTAssertGreaterThan(allowedSlice.startIndex, 0)
        XCTAssertTrue(SuniuProtocol.isValidFrame(allowedSlice))
        XCTAssertEqual(guardPolicy.validateOutbound(allowedSlice, permission: .readOnlyTelemetry), .allowed)

        let f3 = SuniuTestFrameBuilder.buildRunRealtimeReply(
            voltageVolts: 72.0, busCurrentAmps: 12.5, mosTempC: 34.0, motorTempC: 48.0, rpm: 500
        )
        let f3Slice = (Data([0xDE, 0xAD, 0xBE]) + f3).dropFirst(3)
        XCTAssertGreaterThan(f3Slice.startIndex, 0)
        XCTAssertTrue(SuniuProtocol.isValidFrame(f3Slice))
        if case .runRealtime(let decoded) = SuniuProtocol.decodeFrame(f3Slice) {
            XCTAssertEqual(decoded.busVoltageVolts, 72.0, accuracy: 0.05)
            XCTAssertEqual(decoded.motorRPM, 500)
        } else {
            XCTFail("Expected runRealtime decode from non-zero startIndex slice")
        }

        var acc = SuniuFrameAccumulator()
        let (frames, dropped) = acc.feed(f3Slice)
        XCTAssertEqual(frames.count, 1)
        XCTAssertEqual(dropped, 0)

        let driver = SuniuControllerDriver(circumferenceMeters: 1.50)
        let obs = driver.ingestNotification(
            data: f3Slice,
            characteristicUUID: SuniuProtocol.ffe1CharacteristicUUIDString,
            timestamp: Date(),
            uptime: 50.0
        )
        XCTAssertEqual(obs.count, 1)
        XCTAssertEqual(try XCTUnwrap(obs.first?.speedKmh), 45.0, accuracy: 0.05)

        let cfgData = try XCTUnwrap(SuniuVehicleConfig(autoConnect: false, isAlwaysPowered: true).encodedData())
        let cfgSlice = (Data([0x01, 0x02]) + cfgData).dropFirst(2)
        XCTAssertGreaterThan(cfgSlice.startIndex, 0)
        let decodedCfg = try XCTUnwrap(SuniuVehicleConfig.decode(from: cfgSlice))
        XCTAssertFalse(decodedCfg.autoConnect)
        XCTAssertTrue(decodedCfg.isAlwaysPowered)
    }

    // MARK: - 6. Fail-Closed CommandGuardPolicy Rejection Matrix

    func testCommandGuardPolicyAllowAndRejectionMatrix() {
        let policy = SuniuCommandGuardPolicy()
        XCTAssertEqual(policy.policyID, "guard.controller.suniu")

        let allowed = [
            SuniuProtocol.cmdConnect,
            SuniuProtocol.cmdFaults,
            SuniuProtocol.cmdFuncGear,
            SuniuProtocol.cmdRunRealtime
        ]
        for cmd in allowed {
            XCTAssertEqual(policy.validateOutbound(cmd, permission: .readOnlyTelemetry), .allowed)
            XCTAssertFalse(policy.validateOutbound(cmd, permission: .whitelistedDisplayControl).isAllowed)
            XCTAssertFalse(policy.validateOutbound(cmd, permission: .explicitUserPairing).isAllowed)
        }

        // Non-whitelisted frames (write opcodes, unknown D3 subcommands, replies, bad XOR, extra bytes, AT cmds)
        let blockedFrames: [Data] = [
            Data(),
            Data([0x28, 0x01, 0xD0, 0xD0, 0x29]),                                      // corrupted XOR
            SuniuProtocol.cmdConnect + Data([0x00]),                                   // extra trailing byte
            Data([0x28, 0x01, 0xD0, 0xD1]),                                            // truncated
            SuniuProtocol.buildFrame(cmd: 0xD1, data: [0x01, 0x02]) ?? Data([0xFF]),   // param write opcode
            SuniuProtocol.buildFrame(cmd: 0xD2, data: [0x10, 0x20]) ?? Data([0xFF]),   // config write opcode
            SuniuProtocol.buildFrame(cmd: 0xD4, data: [0x00]) ?? Data([0xFF]),         // calibration/write opcode
            SuniuProtocol.buildFrame(cmd: 0xD3, data: [0xF2]) ?? Data([0xFF]),         // unknown D3 subcommand
            SuniuProtocol.buildFrame(cmd: 0xD3, data: [0xF4]) ?? Data([0xFF]),         // unknown D3 subcommand
            SuniuProtocol.buildFrame(cmd: 0x90, data: [0x01]) ?? Data([0xFF]),         // reply opcode
            SuniuProtocol.buildFrame(cmd: 0x93, data: [0xF3]) ?? Data([0xFF]),         // reply opcode
            Data("AT+RESET\r\n".utf8)                                                  // ASCII AT command
        ]

        for frame in blockedFrames {
            let result = policy.validateOutbound(frame, permission: .readOnlyTelemetry)
            XCTAssertFalse(result.isAllowed, "Expected blocked frame to be rejected: \(SuniuProtocol.hexString(of: frame))")
        }
    }

    // MARK: - 7. matchConfidence Collision Rejection Matrix (incl. JBD FF00 & Ninebot)

    func testMatchConfidenceStrictAntiCollisionMatrix() {
        let driver = SuniuControllerDriver()
        let boundID = UUID()

        func makePeripheral(
            id: UUID = UUID(),
            name: String,
            localName: String? = nil,
            services: [String] = []
        ) -> BLEDiscoveredPeripheral {
            BLEDiscoveredPeripheral(
                id: id,
                name: name,
                rssi: -55,
                advertisedServiceUUIDs: services,
                localName: localName
            )
        }

        // Guard against DeviceLeaseTable self-exclusion: excludedNameKeywords must never substring-match Suniu names
        for validName in ["SUNIU-72100", "SUNIU_72100", "SUNIU-84", "SUNIU-PRO", "SUNIU", "速牛_F120", "速牛控制器"] {
            let upper = validName.uppercased()
            XCTAssertFalse(
                SuniuControllerDriver.excludedNameKeywords.contains { upper.contains($0) },
                "excludedNameKeywords must not self-exclude '\(validName)'"
            )
        }

        // Exact Suniu name + known service -> 90
        XCTAssertEqual(driver.matchConfidence(
            for: makePeripheral(name: "SUNIU-72100", services: ["FF00"]),
            boundPeripheralID: nil
        ), 90)
        XCTAssertEqual(driver.matchConfidence(
            for: makePeripheral(name: "SUNIU_72100", services: ["FF00"]),
            boundPeripheralID: nil
        ), 90)
        XCTAssertEqual(driver.matchConfidence(
            for: makePeripheral(name: "速牛_F120", services: ["FFE0"]),
            boundPeripheralID: nil
        ), 90)
        XCTAssertEqual(driver.matchConfidence(
            for: makePeripheral(name: "SUNIU-84", services: ["FFF0"]),
            boundPeripheralID: nil
        ), 90)
        XCTAssertEqual(driver.matchConfidence(
            for: makePeripheral(name: "SUNIU-PRO", services: [SuniuProtocol.fe40ServiceUUIDString]),
            boundPeripheralID: nil
        ), 90)

        // Name match without advertised service -> 80
        XCTAssertEqual(driver.matchConfidence(
            for: makePeripheral(name: "SUNIU-72100", services: []),
            boundPeripheralID: nil
        ), 80)
        XCTAssertEqual(driver.matchConfidence(
            for: makePeripheral(name: "SUNIU_72100", services: []),
            boundPeripheralID: nil
        ), 80)
        XCTAssertEqual(driver.matchConfidence(
            for: makePeripheral(name: "", localName: "速牛控制器", services: []),
            boundPeripheralID: nil
        ), 80)

        // Bound peripheral -> 100
        XCTAssertEqual(driver.matchConfidence(
            for: makePeripheral(id: boundID, name: "Custom-Motor", services: ["FF00"]),
            boundPeripheralID: boundID
        ), 100)

        // Nordic/Ninebot NUS (6E400001*) -> ALWAYS 0 (even when named SUNIU or bound!)
        XCTAssertEqual(driver.matchConfidence(
            for: makePeripheral(id: boundID, name: "SUNIU-72100", services: ["6E400001-B5A3-F393-E0A9-E50E24DCCA9E"]),
            boundPeripheralID: boundID
        ), 0)
        XCTAssertEqual(driver.matchConfidence(
            for: makePeripheral(name: "SUNIU-72100", services: ["6E400001-0000-0000-006E-696E65626F74"]),
            boundPeripheralID: nil
        ), 0)

        // Generic unnamed FF00 / FFE0 / FFF0 / FE400001 -> 0 (prevents JBD BMS & generic UART collision!)
        XCTAssertEqual(driver.matchConfidence(
            for: makePeripheral(name: "", services: ["FF00"]),
            boundPeripheralID: nil
        ), 0)
        XCTAssertEqual(driver.matchConfidence(
            for: makePeripheral(name: "BLE-Module", services: ["FF00", "FFE0"]),
            boundPeripheralID: nil
        ), 0)
        XCTAssertEqual(driver.matchConfidence(
            for: makePeripheral(name: "", services: ["FFE0"]),
            boundPeripheralID: nil
        ), 0)
        XCTAssertEqual(driver.matchConfidence(
            for: makePeripheral(name: "", services: ["FFF0"]),
            boundPeripheralID: nil
        ), 0)

        // JBD BMS & all other controllers / BMS / vehicle heads -> 0
        let excludedNames: [(String, [String])] = [
            ("JBD-SP24S004", ["FF00"]),
            ("XiaoxiangBMS", ["FF00"]),
            ("嘉佰达BMS", ["FF00"]),
            ("LLT-BMS-20S", ["FF00"]),
            ("Ninebot-E125", ["FFE0"]),
            ("Segway-GT2", ["FF00"]),
            ("NIU-N1S", ["FF00"]),
            ("NIU_123", ["FF00"]),
            ("NIU", ["FF00"]),
            ("LB-72150", ["FFF0"]),
            ("Lingbo-FOC", ["FFF0"]),
            ("FD-72300", ["FFE0"]),
            ("FarDriver-ND72450", ["FFE0"]),
            ("APT-F400", ["FFE0"]),
            ("AUSI-W500", ["FFE0"]),
            ("HW_72150A", ["FFE0"]),
            ("SPD-72100", ["FFE0"]),
            ("VITMC-72100", ["FFE0"]),
            ("BLE_VIT", ["FFE0"]),
            ("Yanxin-72", ["FFE0"]),
            ("BST-72200", ["FF00"]),
            ("ANT-BMS", ["FFE0"]),
            ("JK-B2A24S", ["FFE0"]),
            ("DL-BMS", ["FFF0"]),
            ("TP_BMS", ["FF00"]),
            ("TIANPWR-24S", ["FF00"]),
            ("YY-BMS", ["FFE0"]),
            ("YYBMS-20S", ["FFE0"]),
            ("彦阳BMS", ["FFE0"]),
            ("Lanbao-BMS", ["FFE0"]),
            ("BLUEBABE-01", ["FFE0"]),
            ("Luxing-BMS", ["FFE0"]),
            ("Xiaoha-BLE", ["FFE0"]),
            ("AirPods Pro", ["FF00"]),
            ("LEDDMX-01", ["FFF0"])
        ]
        for (name, services) in excludedNames {
            XCTAssertEqual(
                driver.matchConfidence(for: makePeripheral(name: name, services: services), boundPeripheralID: nil),
                0,
                "Expected excluded peripheral '\(name)' to return 0"
            )
        }
    }

    // MARK: - 8. Accumulator Bound, Characteristic Filtering & Lossy Config

    func testAccumulatorBufferBoundOverflowAndCharacteristicFiltering() throws {
        var acc = SuniuFrameAccumulator(maxBufferBytes: 2048)
        let f3 = SuniuTestFrameBuilder.buildRunRealtimeReply(
            voltageVolts: 72.0, busCurrentAmps: 10.0, mosTempC: 30.0, motorTempC: 40.0, rpm: 400
        )
        var oversized = [UInt8](repeating: 0xAA, count: 3000)
        oversized.append(contentsOf: [UInt8](f3))

        let (frames, dropped) = acc.feed(Data(oversized))
        XCTAssertEqual(frames.count, 1)
        XCTAssertEqual(dropped, 3000)
        XCTAssertEqual(acc.validFrames, 1)

        // 1-byte chunked delivery across all accepted characteristic UUIDs + excluded NUS/2A05 rejection
        let driver = SuniuControllerDriver(circumferenceMeters: 1.50)
        let now = Date()

        XCTAssertTrue(driver.ingestNotification(
            data: f3,
            characteristicUUID: "6E400003-B5A3-F393-E0A9-E50E24DCCA9E",
            timestamp: now,
            uptime: 60.0
        ).isEmpty)
        XCTAssertTrue(driver.ingestNotification(
            data: f3,
            characteristicUUID: "2A05",
            timestamp: now,
            uptime: 60.1
        ).isEmpty)

        let bytes = [UInt8](f3)
        var oneByteObs: [TelemetryObservation] = []
        for b in bytes {
            oneByteObs.append(contentsOf: driver.ingestNotification(
                data: Data([b]),
                characteristicUUID: SuniuProtocol.fe40NotifyCharacteristicUUIDString,
                timestamp: now,
                uptime: 60.2
            ))
        }
        XCTAssertEqual(oneByteObs.count, 1)
        XCTAssertEqual(try XCTUnwrap(oneByteObs.first?.speedKmh), 36.0, accuracy: 0.05)
    }

    func testVehicleConfigLossyDecodingAndKeywordSanitization() throws {
        XCTAssertNil(SuniuVehicleConfig.decode(from: Data()))
        XCTAssertNil(SuniuVehicleConfig.decode(from: Data("{not-json".utf8)))

        let partial = Data("{\"autoConnect\":false,\"isAlwaysPowered\":\"invalid\"}".utf8)
        let decodedPartial = try XCTUnwrap(SuniuVehicleConfig.decode(from: partial))
        XCTAssertFalse(decodedPartial.autoConnect)
        XCTAssertFalse(decodedPartial.isAlwaysPowered)
        XCTAssertTrue(decodedPartial.whitelistedNameKeywords.isEmpty)
        XCTAssertNil(decodedPartial.boundPeripheralName)

        let noisyKeywords = (0..<24).map { "  key_\($0)  " } + ["KEY_0", "", "   "]
        let cfg = SuniuVehicleConfig(
            autoConnect: true,
            isAlwaysPowered: true,
            whitelistedNameKeywords: noisyKeywords,
            boundPeripheralName: "  SUNIU-72100  "
        )
        XCTAssertEqual(cfg.whitelistedNameKeywords.count, 16)
        XCTAssertEqual(cfg.whitelistedNameKeywords.first, "KEY_0")
        XCTAssertEqual(cfg.boundPeripheralName, "SUNIU-72100")

        let encoded = try XCTUnwrap(cfg.encodedData())
        let roundTripped = try XCTUnwrap(SuniuVehicleConfig.decode(from: encoded))
        XCTAssertEqual(roundTripped, cfg)
    }

    // MARK: - 9. Deterministic 10,000-Iteration Fuzz Test

    func testDeterministic10000IterationParserAndDriverFuzz() throws {
        var rng = SeededPRNG(seed: 0x504E_4955_2829_0001)
        let driver = SuniuControllerDriver(circumferenceMeters: 1.50)
        let policy = SuniuCommandGuardPolicy()
        var acc = SuniuFrameAccumulator(maxBufferBytes: 2048)

        let baseValidFrames: [[UInt8]] = [
            [UInt8](SuniuTestFrameBuilder.buildConnectAck()),
            [UInt8](SuniuTestFrameBuilder.buildFaultReply(b1: 0x05, b2: 0x42, b3: 0x01, b4: 0x02)),
            [UInt8](SuniuTestFrameBuilder.buildFuncGearReply(gearIndex: 2)),
            [UInt8](SuniuTestFrameBuilder.buildRunRealtimeReply(
                voltageVolts: 72.4,
                busCurrentAmps: 18.5,
                phaseCurrentAmps: 42.0,
                mosTempC: 36.2,
                motorTempC: 49.8,
                rpm: 520
            ))
        ]

        let now = Date(timeIntervalSince1970: 1_700_000_000)
        var validObservationCount = 0

        for iter in 0..<10_000 {
            let mode = rng.nextInt(5)
            let rawBytes: [UInt8]
            switch mode {
            case 0:
                // Pure random bytes (0...96B)
                rawBytes = rng.nextBytes(count: rng.nextInt(97))
            case 1:
                // Mutated valid frame (single-byte bitflip, truncation, or extension)
                var mutated = baseValidFrames[rng.nextInt(baseValidFrames.count)]
                if !mutated.isEmpty {
                    let flipIdx = rng.nextInt(mutated.count)
                    mutated[flipIdx] ^= UInt8(1 << rng.nextInt(8))
                }
                if rng.nextInt(3) == 0 && mutated.count > 1 {
                    mutated.removeLast(rng.nextInt(mutated.count))
                } else if rng.nextInt(3) == 0 {
                    mutated.append(contentsOf: rng.nextBytes(count: rng.nextInt(8)))
                }
                rawBytes = mutated
            case 2:
                // Valid frame wrapped with random noise prefix/suffix
                var wrapped = rng.nextBytes(count: rng.nextInt(12))
                wrapped.append(contentsOf: baseValidFrames[rng.nextInt(baseValidFrames.count)])
                wrapped.append(contentsOf: rng.nextBytes(count: rng.nextInt(12)))
                rawBytes = wrapped
            case 3:
                // Synthetic 0x28 ... 0x29 framed random payload with valid XOR
                let payloadLen = rng.nextInt(32)
                let cmd = UInt8(truncatingIfNeeded: rng.nextUInt64())
                let data = rng.nextBytes(count: payloadLen)
                if let built = SuniuProtocol.buildFrame(cmd: cmd, data: data) {
                    rawBytes = [UInt8](built)
                } else {
                    rawBytes = rng.nextBytes(count: 8)
                }
            default:
                // Spurious 0x28 / 0x29 bursts
                var burst: [UInt8] = []
                let count = 1 + rng.nextInt(24)
                for _ in 0..<count {
                    let pick = rng.nextInt(4)
                    if pick == 0 { burst.append(0x28) }
                    else if pick == 1 { burst.append(0x29) }
                    else { burst.append(UInt8(truncatingIfNeeded: rng.nextUInt64())) }
                }
                rawBytes = burst
            }

            // Exercise non-zero startIndex Data slice
            let prefixLen = 1 + rng.nextInt(4)
            let slicedData = (Data(repeating: 0xEE, count: prefixLen) + Data(rawBytes)).dropFirst(prefixLen)

            _ = SuniuProtocol.isValidFrame(slicedData)
            _ = SuniuProtocol.decodeFrame(slicedData)
            _ = acc.feed(slicedData)

            // Guard policy MUST NEVER allow any non-whitelisted random bytes
            let guardRes = policy.validateOutbound(slicedData, permission: .readOnlyTelemetry)
            if guardRes.isAllowed {
                XCTAssertTrue(SuniuProtocol.allowedReadOnlyCommands.contains(rawBytes))
            }

            let observations = driver.ingestNotification(
                data: slicedData,
                characteristicUUID: SuniuProtocol.ff01CharacteristicUUIDString,
                timestamp: now,
                uptime: 100.0 + Double(iter) * 0.01
            )
            for obs in observations {
                validObservationCount += 1
                if let v = obs.busVoltageVolts {
                    XCTAssertTrue(v.isFinite && v >= 10.0 && v <= 320.0)
                }
                if let c = obs.lineCurrentAmps {
                    XCTAssertTrue(c.isFinite && abs(c) <= 1500.0)
                }
                if let p = obs.phaseCurrentAmps {
                    XCTAssertTrue(p.isFinite && p >= 0 && p <= 3200.0)
                }
                if let spd = obs.speedKmh {
                    XCTAssertTrue(spd.isFinite && spd >= 0 && spd <= 350.0)
                }
                if let rpm = obs.motorRPM {
                    XCTAssertTrue(rpm >= 0 && rpm <= 15_000)
                }
                if let tMos = obs.controllerTempC {
                    XCTAssertTrue(tMos.isFinite && tMos >= -50.0 && tMos <= 220.0)
                }
                if let tMot = obs.motorTempC {
                    XCTAssertTrue(tMot.isFinite && tMot >= -50.0 && tMot <= 260.0)
                }
                XCTAssertEqual(obs.controllerSummary?.protocolLabel, "速牛 (28..29)")
            }

            if iter % 500 == 499 {
                driver.resetSession()
                acc.reset()
            }
        }

        XCTAssertGreaterThan(validObservationCount, 0)

        // Confirm clean post-fuzz recovery after resetSession()
        driver.resetSession()
        let golden = SuniuTestFrameBuilder.buildRunRealtimeReply(
            voltageVolts: 72.0, busCurrentAmps: 10.0, mosTempC: 30.0, motorTempC: 40.0, rpm: 400
        )
        let recovered = try XCTUnwrap(driver.ingestNotification(
            data: golden,
            characteristicUUID: SuniuProtocol.ff01CharacteristicUUIDString,
            timestamp: now,
            uptime: 500.0
        ).first)
        XCTAssertEqual(try XCTUnwrap(recovered.busVoltageVolts), 72.0, accuracy: 0.05)
        XCTAssertEqual(try XCTUnwrap(recovered.speedKmh), 36.0, accuracy: 0.05)
    }
}
