// SPDX-License-Identifier: GPL-3.0-or-later

import ERideDomain
import Foundation
import PluginControllerAUSI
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

private enum AUSITestFrameBuilder {
    static func buildRealtimePayload(
        addr: UInt8 = 0x01,
        event: UInt8 = 0x00,
        faultState: UInt32 = 0,
        voltageVolts: Double,
        busCurrentAmps: Double,
        rpm: Int,
        phaseCurrentAmps: Double = 0,
        iqActAmps: Double = 0,
        mosTempC: Double,
        motorTempC: Double,
        throttleVolts: Double = 1.20,
        gear: UInt8 = 3,
        brake: Bool = false,
        hardBrake: Bool = false,
        totalBytes: Int = 44
    ) -> [UInt8] {
        var p = [UInt8](repeating: 0, count: max(40, totalBytes))
        p[0] = addr
        p[1] = AUSIProtocol.cmdRealtime
        p[2] = event

        func putU16(_ idx: Int, _ val: Int) {
            let clamped = UInt16(max(0, min(65535, val)))
            p[idx] = UInt8(clamped & 0xFF)
            p[idx + 1] = UInt8((clamped >> 8) & 0xFF)
        }
        func putU32(_ idx: Int, _ val: UInt32) {
            p[idx] = UInt8(val & 0xFF)
            p[idx + 1] = UInt8((val >> 8) & 0xFF)
            p[idx + 2] = UInt8((val >> 16) & 0xFF)
            p[idx + 3] = UInt8((val >> 24) & 0xFF)
        }

        putU32(4, faultState)
        putU16(8, Int((voltageVolts * 10.0).rounded()))
        putU16(10, Int(((busCurrentAmps + 1500.0) * 10.0).rounded()))
        putU16(12, rpm + 20_000)
        putU16(14, Int(((phaseCurrentAmps + 3000.0) * 10.0).rounded()))
        putU16(16, Int(((iqActAmps + 3000.0) * 10.0).rounded()))
        putU16(18, Int(((mosTempC + 60.0) * 10.0).rounded()))
        putU16(20, Int(((motorTempC + 60.0) * 10.0).rounded()))
        putU16(22, Int((throttleVolts * 100.0).rounded()))

        var runState = UInt32(gear & 0x0F)
        if brake { runState |= (1 << 7) }
        if hardBrake { runState |= (1 << 31) }
        putU32(24, runState)
        return p
    }

    static func buildFragmentedRealtimeFrames(
        faultState: UInt32 = 0,
        voltageVolts: Double,
        busCurrentAmps: Double,
        rpm: Int,
        phaseCurrentAmps: Double = 0,
        iqActAmps: Double = 0,
        mosTempC: Double,
        motorTempC: Double,
        gear: UInt8 = 3,
        brake: Bool = false,
        hardBrake: Bool = false,
        totalBytes: Int = 44
    ) -> [Data] {
        let payload = buildRealtimePayload(
            faultState: faultState,
            voltageVolts: voltageVolts,
            busCurrentAmps: busCurrentAmps,
            rpm: rpm,
            phaseCurrentAmps: phaseCurrentAmps,
            iqActAmps: iqActAmps,
            mosTempC: mosTempC,
            motorTempC: motorTempC,
            gear: gear,
            brake: brake,
            hardBrake: hardBrake,
            totalBytes: totalBytes
        )
        return AUSIProtocol.buildFrames(payload: payload)
    }

    static func buildHandshakeAckFrame(cmd: UInt8 = 0x1F) -> Data {
        AUSIProtocol.buildSingleFrame(
            seq: 0,
            frameType: AUSIProtocol.typeSingleOrLast,
            payload: [0x01, cmd, 0x00, 0x00]
        )
    }

    static func buildErrorFrame(errCmd: UInt8, errCode: UInt8) -> Data {
        AUSIProtocol.buildSingleFrame(
            seq: 0,
            frameType: AUSIProtocol.typeSingleOrLast,
            payload: [0x01, 0x00, errCmd, errCode, 0x00, 0x00, 0x00, 0x00]
        )
    }
}

final class PluginControllerAUSITests: XCTestCase {
    func testProtocolConstantsCRC16ModbusAndFraming() {
        let expectedHandshake: [UInt8] = [
            0xAA, 0x0C, 0x00, 0x31, 0x01, 0x1F, 0x01, 0x41, 0x55, 0x02, 0x00, 0x07, 0x83, 0x38
        ]
        XCTAssertEqual(AUSIProtocol.handshakePacket, Data(expectedHandshake))
        XCTAssertTrue(AUSIProtocol.isValidFrame(AUSIProtocol.handshakePacket))
        let handshakeBody: [UInt8] = [0x0C, 0x00, 0x31, 0x01, 0x1F, 0x01, 0x41, 0x55, 0x02, 0x00, 0x07]
        XCTAssertEqual(AUSIProtocol.crc16Modbus(handshakeBody), 0x3883)

        let expectedZeroHeartbeat: [UInt8] = [
            0xAA, 0x0C, 0x00, 0x31, 0x01, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0xB1, 0x29
        ]
        XCTAssertEqual(AUSIProtocol.makeHeartbeatPacket(seq: 0, ack: 0), Data(expectedZeroHeartbeat))
        XCTAssertEqual(AUSIProtocol.makeHeartbeatPacket(seq: 0, ack: 0), AUSIProtocol.zeroSeqHeartbeatPacket)
        XCTAssertTrue(AUSIProtocol.isValidFrame(AUSIProtocol.zeroSeqHeartbeatPacket))

        // Corrupted CRC, wrong magic, wrong length rejected
        var badCRC = expectedHandshake
        badCRC[12] ^= 0x01
        XCTAssertFalse(AUSIProtocol.isValidFrame(badCRC))

        var badMagic = expectedHandshake
        badMagic[0] = 0x55
        XCTAssertFalse(AUSIProtocol.isValidFrame(badMagic))

        XCTAssertFalse(AUSIProtocol.isValidFrame([0xAA, 0x03, 0x00, 0x31, 0x00]))
        XCTAssertFalse(AUSIProtocol.isValidFrame(Array(expectedHandshake.dropLast())))
        XCTAssertFalse(AUSIProtocol.isValidFrame(expectedHandshake + [0x00]))
    }

    func testMultiFragmentReassemblyAcrossArbitrarySplitsAndTelemetryDecode() throws {
        let expectedFault: UInt32 = (UInt32(1) << 3) | (UInt32(1) << 17)
        let frags = AUSITestFrameBuilder.buildFragmentedRealtimeFrames(
            faultState: expectedFault,
            voltageVolts: 72.0,
            busCurrentAmps: -12.5, // regenerative braking
            rpm: -800,             // negative/reverse hall phase -> positive speed magnitude
            phaseCurrentAmps: 65.0,
            iqActAmps: 12.0,
            mosTempC: 41.2,
            motorTempC: 53.8,
            gear: 3,
            brake: true,
            hardBrake: false,
            totalBytes: 44
        )
        XCTAssertEqual(frags.count, 3)
        XCTAssertEqual([UInt8](frags[0])[3], 0x33)
        XCTAssertEqual([UInt8](frags[1])[3], 0x33)
        XCTAssertEqual([UInt8](frags[2])[3], 0x31)

        // Verify reassembly across chunk sizes: 1B, 7B, 20B (BLE ATT MTU)
        for chunkSize in [1, 7, 20] {
            let driver = AUSIControllerDriver(circumferenceMeters: 1.50, gearRatio: 1.0, speedCalibrationFactor: 1.0)
            let now = Date(timeIntervalSince1970: 1_700_000_000)

            // Orphan seq=1 fragment first must NOT poison subsequent seq=0..2
            let orphanObs = driver.ingestNotification(
                data: frags[1],
                characteristicUUID: "FFE1",
                timestamp: now,
                uptime: 10.0
            )
            XCTAssertTrue(orphanObs.isEmpty)
            XCTAssertNil(driver.lastTelemetry)

            // Build noisy stream: spurious 0xAA garbage + bad-CRC frame + valid 3-fragment realtime payload
            var corruptedFrame = AUSIProtocol.handshakeBytes
            corruptedFrame[13] ^= 0xFF
            var wireBytes: [UInt8] = [0xAA, 0x02, 0xFF, 0x99]
            wireBytes.append(contentsOf: corruptedFrame)
            for f in frags {
                wireBytes.append(contentsOf: [UInt8](f))
            }

            var received: [TelemetryObservation] = []
            var offset = 0
            while offset < wireBytes.count {
                let end = min(wireBytes.count, offset + chunkSize)
                let obs = driver.ingestNotification(
                    data: Data(wireBytes[offset..<end]),
                    characteristicUUID: "FFE1",
                    timestamp: now,
                    uptime: 10.5
                )
                received.append(contentsOf: obs)
                offset = end
            }

            XCTAssertEqual(received.count, 1, "Failed chunkSize=\(chunkSize)")
            let obs = try XCTUnwrap(received.first)
            XCTAssertEqual(obs.origin.domain, .controller)
            XCTAssertEqual(obs.origin.pluginID, AUSIControllerDriver.pluginID)
            XCTAssertEqual(obs.busVoltageVolts ?? 0, 72.0, accuracy: 0.05)
            XCTAssertEqual(obs.batteryVoltageVolts ?? 0, 72.0, accuracy: 0.05)
            XCTAssertEqual(obs.lineCurrentAmps ?? 0, -12.5, accuracy: 0.05)
            XCTAssertEqual(obs.powerWatts ?? 0, -900.0, accuracy: 0.5)
            XCTAssertEqual(obs.motorRPM, 800)
            XCTAssertEqual(obs.speedKmh ?? 0, 72.0, accuracy: 0.05)
            XCTAssertEqual(obs.phaseCurrentAmps ?? 0, 65.0, accuracy: 0.1)
            XCTAssertEqual(obs.controllerTempC ?? 0, 41.2, accuracy: 0.15)
            XCTAssertEqual(obs.motorTempC ?? 0, 53.8, accuracy: 0.15)
            XCTAssertEqual(obs.controllerGear, 3)
            XCTAssertEqual(obs.controllerFaultFlags, expectedFault)
            XCTAssertEqual(obs.powerEvidence?.tier, .ignitionSwitched)
            XCTAssertEqual(obs.powerEvidence?.state, .on)

            let summary = try XCTUnwrap(obs.controllerSummary)
            XCTAssertEqual(summary.protocolLabel, "AUSI 玉铖")
            XCTAssertEqual(summary.brakeActive, true)
            XCTAssertEqual(summary.hasFault, true)
            XCTAssertEqual(summary.faultSummary, "故障码 0x00020008")
            XCTAssertGreaterThanOrEqual(summary.validFrames ?? 0, 4) // orphan + 3 frags
            XCTAssertGreaterThanOrEqual(summary.checksumErrors ?? 0, 1)
            XCTAssertFalse((summary.rawFrameHex ?? "").isEmpty)
        }

        // Verify iqAct fallback when phaseCurrent is near zero, and hardBrake bit31 detection
        let iqFallbackFrames = AUSITestFrameBuilder.buildFragmentedRealtimeFrames(
            faultState: 0,
            voltageVolts: 60.0,
            busCurrentAmps: 15.0,
            rpm: 400,
            phaseCurrentAmps: 0.0,
            iqActAmps: -88.5,
            mosTempC: 35.0,
            motorTempC: 42.0,
            gear: 2,
            brake: false,
            hardBrake: true
        )
        let driver2 = AUSIControllerDriver(circumferenceMeters: 1.50)
        var iqBytes: [UInt8] = []
        for f in iqFallbackFrames { iqBytes.append(contentsOf: [UInt8](f)) }
        let obs2 = try XCTUnwrap(driver2.ingestNotification(
            data: Data(iqBytes),
            characteristicUUID: "FFF1",
            timestamp: Date(),
            uptime: 5.0
        ).first)
        XCTAssertEqual(obs2.phaseCurrentAmps ?? 0, 88.5, accuracy: 0.1)
        XCTAssertEqual(obs2.controllerSummary?.brakeActive, true)
        XCTAssertEqual(obs2.controllerSummary?.hasFault, false)
        XCTAssertNil(obs2.controllerSummary?.faultSummary)

        // Verify accumulator maxBufferBytes & maxPendingBytes bounds stay safe and recover trailing valid frame
        var boundedAcc = AUSIFrameAccumulator(maxBufferBytes: 128, maxPendingBytes: 64)
        let hugeGarbage = [UInt8](repeating: 0x55, count: 300)
        let overflowRes = boundedAcc.feed(Data(hugeGarbage) + AUSIProtocol.handshakePacket)
        XCTAssertEqual(overflowRes.packets.count, 1)
        XCTAssertGreaterThan(overflowRes.droppedBytes, 0)

        let hugePayload = [UInt8](repeating: 0x22, count: 90) // > maxPendingBytes (64)
        let hugeFrags = AUSIProtocol.buildFrames(payload: hugePayload)
        var hugeWire: [UInt8] = []
        for f in hugeFrags { hugeWire.append(contentsOf: [UInt8](f)) }
        let cappedRes = boundedAcc.feed(Data(hugeWire))
        XCTAssertTrue(cappedRes.packets.isEmpty)
        // After pending overflow, a subsequent valid single frame still decodes cleanly
        let recoveredRes = boundedAcc.feed(AUSIProtocol.handshakePacket)
        XCTAssertEqual(recoveredRes.packets.count, 1)
    }

    func testHandshakeQuietWindowRetrySeqAckWraparoundAndWriteModeFlip() throws {
        let driver = AUSIControllerDriver()
        XCTAssertEqual(driver.defaultPollIntervalMs, 50)
        XCTAssertEqual(driver.extraHandshakeGraceSeconds, 3.0, accuracy: 0.001)
        XCTAssertTrue(driver.supportsWriteModeAutoFlip)

        // Initial handshake enforces 200ms quiet window
        let initFrames = driver.initialHandshakeFrames()
        XCTAssertEqual(initFrames.count, 1)
        XCTAssertEqual(initFrames[0].data, AUSIProtocol.handshakePacket)
        XCTAssertEqual(initFrames[0].delayAfterMs, 200)
        XCTAssertEqual(driver.initialHandshakeCommands(), [AUSIProtocol.handshakePacket])

        // Inside 200ms quiet window -> .none
        XCTAssertTrue(driver.nextPollPlan(
            speedKmh: nil, powerWatts: nil, nowUptime: 10.05,
            connectedAtUptime: 10.0, lastRealtimeUptime: nil, lastWriteUptime: 10.0
        ).frames.isEmpty)
        XCTAssertTrue(driver.nextPollPlan(
            speedKmh: nil, powerWatts: nil, nowUptime: 10.15,
            connectedAtUptime: 10.0, lastRealtimeUptime: nil, lastWriteUptime: 10.0
        ).frames.isEmpty)

        // Past 200ms -> heartbeat (seq=1, ack=0)
        let hb1 = driver.nextPollPlan(
            speedKmh: nil, powerWatts: nil, nowUptime: 10.21,
            connectedAtUptime: 10.0, lastRealtimeUptime: nil, lastWriteUptime: 10.0
        )
        XCTAssertEqual(hb1.frames.count, 1)
        XCTAssertEqual(hb1.frames[0].data, AUSIProtocol.makeHeartbeatPacket(seq: 1, ack: 0))

        // Inside 120ms heartbeat cadence -> .none
        XCTAssertTrue(driver.nextPollPlan(
            speedKmh: nil, powerWatts: nil, nowUptime: 10.28,
            connectedAtUptime: 10.0, lastRealtimeUptime: nil, lastWriteUptime: 10.21
        ).frames.isEmpty)

        // Past 120ms -> heartbeat (seq=2, ack=1)
        let hb2 = driver.nextPollPlan(
            speedKmh: nil, powerWatts: nil, nowUptime: 10.34,
            connectedAtUptime: 10.0, lastRealtimeUptime: nil, lastWriteUptime: 10.21
        )
        XCTAssertEqual(hb2.frames.first?.data, AUSIProtocol.makeHeartbeatPacket(seq: 2, ack: 1))

        // At 2.0s with lastRealtimeUptime == nil -> one-shot handshake retry with 200ms quiet window
        let retry = driver.nextPollPlan(
            speedKmh: nil, powerWatts: nil, nowUptime: 12.05,
            connectedAtUptime: 10.0, lastRealtimeUptime: nil, lastWriteUptime: 11.90
        )
        XCTAssertEqual(retry.frames.count, 1)
        XCTAssertEqual(retry.frames[0].data, AUSIProtocol.handshakePacket)
        XCTAssertEqual(retry.frames[0].delayAfterMs, 200)
        XCTAssertNotNil(retry.diagnosticMessage)

        // Fresh 200ms quiet window after retry handshake
        XCTAssertTrue(driver.nextPollPlan(
            speedKmh: nil, powerWatts: nil, nowUptime: 12.18,
            connectedAtUptime: 10.0, lastRealtimeUptime: nil, lastWriteUptime: 12.05
        ).frames.isEmpty)

        // After retry quiet window -> heartbeat restarts cleanly at (seq=1, ack=0) and NEVER retries a second time
        let afterRetry = driver.nextPollPlan(
            speedKmh: nil, powerWatts: nil, nowUptime: 12.26,
            connectedAtUptime: 10.0, lastRealtimeUptime: nil, lastWriteUptime: 12.05
        )
        XCTAssertEqual(afterRetry.frames.first?.data, AUSIProtocol.makeHeartbeatPacket(seq: 1, ack: 0))

        let noSecondRetry = driver.nextPollPlan(
            speedKmh: nil, powerWatts: nil, nowUptime: 15.00,
            connectedAtUptime: 10.0, lastRealtimeUptime: nil, lastWriteUptime: 14.80
        )
        XCTAssertEqual(noSecondRetry.frames.first?.data, AUSIProtocol.makeHeartbeatPacket(seq: 2, ack: 1))

        // Verify UInt8 seq/ack wraparound (255 -> 0 -> 1) and CommandGuardPolicy approval on every packet
        let wrapDriver = AUSIControllerDriver()
        let guardPolicy = AUSICommandGuardPolicy()
        var t: TimeInterval = 20.25
        for step in 1...260 {
            let plan = wrapDriver.nextPollPlan(
                speedKmh: 20.0, powerWatts: 500.0, nowUptime: t,
                connectedAtUptime: 20.0, lastRealtimeUptime: t - 0.1, lastWriteUptime: t - 0.12
            )
            let pkt = try XCTUnwrap(plan.frames.first?.data)
            let expectedSeq = UInt8(truncatingIfNeeded: step)
            let expectedAck = UInt8(truncatingIfNeeded: step - 1)
            XCTAssertEqual(pkt, AUSIProtocol.makeHeartbeatPacket(seq: expectedSeq, ack: expectedAck))
            XCTAssertEqual(guardPolicy.validateOutbound(pkt, permission: .readOnlyTelemetry), .allowed)
            t += 0.15
        }

        // Verify onWriteModeFlipped resets state, returns fresh handshake, honors 200ms quiet window,
        // and does not immediately re-trigger 2s retry from old connectedAtUptime
        let flippedFrames = driver.onWriteModeFlipped(uptime: 30.0)
        XCTAssertEqual(flippedFrames.count, 1)
        XCTAssertEqual(flippedFrames[0].data, AUSIProtocol.handshakePacket)
        XCTAssertEqual(flippedFrames[0].delayAfterMs, 200)
        XCTAssertTrue(driver.nextPollPlan(
            speedKmh: nil, powerWatts: nil, nowUptime: 30.10,
            connectedAtUptime: 10.0, lastRealtimeUptime: nil, lastWriteUptime: 30.0
        ).frames.isEmpty)
        let postFlipHB = driver.nextPollPlan(
            speedKmh: nil, powerWatts: nil, nowUptime: 30.22,
            connectedAtUptime: 10.0, lastRealtimeUptime: nil, lastWriteUptime: 30.0
        )
        XCTAssertEqual(postFlipHB.frames.first?.data, AUSIProtocol.makeHeartbeatPacket(seq: 1, ack: 0))
    }

    func testErrorAndHandshakeAckDiagnosticsAndTxEchoFiltering() throws {
        let driver = AUSIControllerDriver()
        let now = Date()

        // Exact TX echo of our own outbound handshake & heartbeat must be ignored
        XCTAssertTrue(driver.ingestNotification(
            data: AUSIProtocol.handshakePacket,
            characteristicUUID: "FFE1",
            timestamp: now,
            uptime: 1.0
        ).isEmpty)
        XCTAssertFalse(driver.handshakeAcknowledged)

        XCTAssertTrue(driver.ingestNotification(
            data: AUSIProtocol.makeHeartbeatPacket(seq: 1, ack: 0),
            characteristicUUID: "FFE1",
            timestamp: now,
            uptime: 1.1
        ).isEmpty)

        // Real controller handshake ACK (0x1F) emits diagnostic-only observation (NO live telemetry fields!)
        let ack1F = AUSITestFrameBuilder.buildHandshakeAckFrame(cmd: 0x1F)
        let ackObs = driver.ingestNotification(data: ack1F, characteristicUUID: "FFE1", timestamp: now, uptime: 1.2)
        XCTAssertEqual(ackObs.count, 1)
        XCTAssertTrue(driver.handshakeAcknowledged)
        XCTAssertNil(ackObs[0].speedKmh)
        XCTAssertNil(ackObs[0].motorRPM)
        XCTAssertNil(ackObs[0].busVoltageVolts)
        XCTAssertNil(ackObs[0].lineCurrentAmps)
        XCTAssertNil(ackObs[0].powerWatts)
        XCTAssertNil(ackObs[0].powerEvidence)
        XCTAssertEqual(ackObs[0].diagnostics["ausi.event"], "handshake_ack")
        XCTAssertEqual(ackObs[0].diagnostics["ausi.ackCmd"], "0x1F")

        // Alternate handshake ACK (0x0F) also recognized cleanly
        let driver0F = AUSIControllerDriver()
        let ack0FObs = driver0F.ingestNotification(
            data: AUSITestFrameBuilder.buildHandshakeAckFrame(cmd: 0x0F),
            characteristicUUID: "FFE1",
            timestamp: now,
            uptime: 1.2
        )
        XCTAssertEqual(ack0FObs.count, 1)
        XCTAssertTrue(driver0F.handshakeAcknowledged)
        XCTAssertEqual(ack0FObs[0].diagnostics["ausi.ackCmd"], "0x0F")

        // Error frame (cmd == 0x00) before live telemetry emits diagnostic-only fault observation
        let errFrame = AUSITestFrameBuilder.buildErrorFrame(errCmd: 0x1F, errCode: 7)
        let errObs = driver.ingestNotification(data: errFrame, characteristicUUID: "FFE1", timestamp: now, uptime: 1.3)
        XCTAssertEqual(errObs.count, 1)
        XCTAssertEqual(driver.lastErrorResponse?.command, 0x1F)
        XCTAssertEqual(driver.lastErrorResponse?.code, 7)
        XCTAssertNil(errObs[0].speedKmh)
        XCTAssertNil(errObs[0].busVoltageVolts)
        XCTAssertNil(errObs[0].powerEvidence)
        XCTAssertEqual(errObs[0].diagnostics["ausi.event"], "error")
        XCTAssertEqual(errObs[0].diagnostics["ausi.errorCmd"], "0x1F")
        XCTAssertEqual(errObs[0].diagnostics["ausi.errorCode"], "7")
        XCTAssertEqual(errObs[0].controllerSummary?.hasFault, true)

        // Once live telemetry is active, subsequent error/ACK updates diagnostic state without clobbering TelemetryHub
        let frags = AUSITestFrameBuilder.buildFragmentedRealtimeFrames(
            voltageVolts: 72.0, busCurrentAmps: 10.0, rpm: 500, mosTempC: 38.0, motorTempC: 45.0
        )
        var liveBytes: [UInt8] = []
        for f in frags { liveBytes.append(contentsOf: [UInt8](f)) }
        let liveObs = driver.ingestNotification(data: Data(liveBytes), characteristicUUID: "FFE1", timestamp: now, uptime: 2.0)
        XCTAssertEqual(liveObs.count, 1)
        XCTAssertNotNil(liveObs[0].speedKmh)

        let postLiveErr = driver.ingestNotification(
            data: AUSITestFrameBuilder.buildErrorFrame(errCmd: 0x01, errCode: 3),
            characteristicUUID: "FFE1",
            timestamp: now,
            uptime: 2.1
        )
        XCTAssertTrue(postLiveErr.isEmpty)
        XCTAssertEqual(driver.lastErrorResponse?.command, 0x01)
        XCTAssertEqual(driver.lastErrorResponse?.code, 3)

        // Standard GATT infrastructure characteristic (2A05) is ignored
        XCTAssertTrue(driver.ingestNotification(
            data: Data(liveBytes),
            characteristicUUID: "2A05",
            timestamp: now,
            uptime: 2.2
        ).isEmpty)
    }

    func testPlausibilityBoundsRecomputeCalibrationAndAlwaysPoweredMode() throws {
        // Out-of-bounds physical values rejected cleanly
        let badPayloads: [[UInt8]] = [
            AUSITestFrameBuilder.buildRealtimePayload(voltageVolts: 5.0, busCurrentAmps: 10.0, rpm: 100, mosTempC: 30, motorTempC: 40),
            AUSITestFrameBuilder.buildRealtimePayload(voltageVolts: 350.0, busCurrentAmps: 10.0, rpm: 100, mosTempC: 30, motorTempC: 40),
            AUSITestFrameBuilder.buildRealtimePayload(voltageVolts: 72.0, busCurrentAmps: 1600.0, rpm: 100, mosTempC: 30, motorTempC: 40),
            AUSITestFrameBuilder.buildRealtimePayload(voltageVolts: 72.0, busCurrentAmps: 10.0, rpm: 25_000, mosTempC: 30, motorTempC: 40),
            AUSITestFrameBuilder.buildRealtimePayload(voltageVolts: 72.0, busCurrentAmps: 10.0, rpm: 100, mosTempC: 250, motorTempC: 40),
            AUSITestFrameBuilder.buildRealtimePayload(voltageVolts: 72.0, busCurrentAmps: 10.0, rpm: 100, mosTempC: 30, motorTempC: 300)
        ]
        for bad in badPayloads {
            XCTAssertNil(AUSIProtocol.decodeRealtimePayload(bad))
        }

        // 0xFFFF sentinel on phaseCurrent gracefully falls back to iqAct
        var sentinelPhase = AUSITestFrameBuilder.buildRealtimePayload(
            voltageVolts: 72.0, busCurrentAmps: 10.0, rpm: 300, phaseCurrentAmps: 0, iqActAmps: 42.0, mosTempC: 30, motorTempC: 40
        )
        sentinelPhase[14] = 0xFF
        sentinelPhase[15] = 0xFF
        let decodedSentinel = try XCTUnwrap(AUSIProtocol.decodeRealtimePayload(sentinelPhase))
        XCTAssertEqual(decodedSentinel.phaseCurrentAmps ?? 0, 42.0, accuracy: 0.1)

        // recomputeDerivedObservationIfPossible returns nil before telemetry, updates non-compoundingly after configure(), and clears on resetSession()
        let driver = AUSIControllerDriver(circumferenceMeters: 1.50, gearRatio: 1.0, speedCalibrationFactor: 1.0)
        XCTAssertNil(driver.recomputeDerivedObservationIfPossible(timestamp: Date(), uptime: 1.0))

        let frags = AUSITestFrameBuilder.buildFragmentedRealtimeFrames(
            voltageVolts: 72.0, busCurrentAmps: 0.0, rpm: 500, mosTempC: 35.0, motorTempC: 40.0
        )
        var bytes: [UInt8] = []
        for f in frags { bytes.append(contentsOf: [UInt8](f)) }
        let obs1 = try XCTUnwrap(driver.ingestNotification(data: Data(bytes), characteristicUUID: "FFE1", timestamp: Date(), uptime: 5.0).first)
        XCTAssertEqual(obs1.speedKmh ?? 0, 45.0, accuracy: 0.05) // 500 * 1.50 * 0.06 = 45.0

        // Edit calibration factor (1.10) + gearRatio (1.5) + isAlwaysPowered (true)
        var profile = VehicleProfile(
            name: "AUSI Bike",
            controllerPluginID: AUSIControllerDriver.pluginID,
            calibration: CalibrationSpec(
                circumferenceMeters: 1.50,
                speedCalibrationFactor: 1.10,
                gearRatio: 1.5
            )
        )
        profile.pluginConfigs[AUSIControllerDriver.pluginID] = AUSIVehicleConfig(isAlwaysPowered: true).encodedData()
        driver.configure(profile: profile)

        let recomputed1 = try XCTUnwrap(driver.recomputeDerivedObservationIfPossible(timestamp: Date(), uptime: 6.0))
        // 500 / 1.5 * 1.50 * 0.06 * 1.10 = 33.0 km/h
        XCTAssertEqual(recomputed1.speedKmh ?? 0, 33.0, accuracy: 0.05)
        XCTAssertEqual(recomputed1.powerEvidence?.tier, .motionDerived)
        XCTAssertEqual(recomputed1.powerEvidence?.state, .on)

        // Recomputing again with same profile must NEVER compound speedCalibrationFactor
        let recomputed2 = try XCTUnwrap(driver.recomputeDerivedObservationIfPossible(timestamp: Date(), uptime: 7.0))
        XCTAssertEqual(recomputed2.speedKmh ?? 0, 33.0, accuracy: 0.05)

        // resetSession() clears cached telemetry so disconnected readings cannot be resurrected
        driver.resetSession()
        XCTAssertNil(driver.recomputeDerivedObservationIfPossible(timestamp: Date(), uptime: 8.0))
        XCTAssertNil(driver.lastTelemetry)

        // Always-powered controller at rest (0 RPM, 0W) emits .motionDerived .off
        let idleFrags = AUSITestFrameBuilder.buildFragmentedRealtimeFrames(
            voltageVolts: 72.0, busCurrentAmps: 0.0, rpm: 0, mosTempC: 25.0, motorTempC: 25.0
        )
        var idleBytes: [UInt8] = []
        for f in idleFrags { idleBytes.append(contentsOf: [UInt8](f)) }
        let idleObs = try XCTUnwrap(driver.ingestNotification(data: Data(idleBytes), characteristicUUID: "FFE1", timestamp: Date(), uptime: 9.0).first)
        XCTAssertEqual(idleObs.powerEvidence?.tier, .motionDerived)
        XCTAssertEqual(idleObs.powerEvidence?.state, .off)
    }

    func testNonZeroStartIndexDataSlicesSafeAcrossAllEntryPoints() throws {
        // 1. Handshake & heartbeat slices
        let slicedHandshake = (Data([0xDE, 0xAD]) + AUSIProtocol.handshakePacket).dropFirst(2)
        XCTAssertNotEqual(slicedHandshake.startIndex, 0)
        XCTAssertTrue(AUSIProtocol.isValidFrame(slicedHandshake))

        let policy = AUSICommandGuardPolicy()
        XCTAssertEqual(policy.validateOutbound(slicedHandshake, permission: .readOnlyTelemetry), .allowed)

        let hb = AUSIProtocol.makeHeartbeatPacket(seq: 7, ack: 6)
        let slicedHB = (Data([0x11, 0x22, 0x33]) + hb).dropFirst(3)
        XCTAssertNotEqual(slicedHB.startIndex, 0)
        XCTAssertEqual(policy.validateOutbound(slicedHB, permission: .readOnlyTelemetry), .allowed)

        // 2. Payload & packet decode slices
        let payload = AUSITestFrameBuilder.buildRealtimePayload(
            voltageVolts: 72.5, busCurrentAmps: 18.0, rpm: 600, phaseCurrentAmps: 45.0, mosTempC: 40.0, motorTempC: 50.0
        )
        let slicedPayload = (Data([0xBE, 0xEF]) + Data(payload)).dropFirst(2)
        XCTAssertNotEqual(slicedPayload.startIndex, 0)
        XCTAssertNotNil(AUSIProtocol.decodeRealtimePayload(slicedPayload))
        if case .realtime(let sample)? = AUSIProtocol.decodePacket(slicedPayload) {
            XCTAssertEqual(sample.rawRpm, 600)
        } else {
            XCTFail("Expected .realtime packet from non-zero startIndex Data slice")
        }

        // 3. Accumulator & driver ingestNotification slices
        let frags = AUSIProtocol.buildFrames(payload: payload)
        var acc = AUSIFrameAccumulator()
        let driver = AUSIControllerDriver(circumferenceMeters: 1.50)
        var emitted: [TelemetryObservation] = []
        for frag in frags {
            let slicedFrag = (Data([0x99, 0x88, 0x77]) + frag).dropFirst(3)
            XCTAssertNotEqual(slicedFrag.startIndex, 0)
            _ = acc.feed(slicedFrag)
            emitted.append(contentsOf: driver.ingestNotification(
                data: slicedFrag,
                characteristicUUID: "FFE1",
                timestamp: Date(),
                uptime: 3.0
            ))
        }
        XCTAssertEqual(acc.validFrames, 3)
        XCTAssertEqual(emitted.count, 1)
        XCTAssertEqual(emitted[0].motorRPM, 600)

        // 4. AUSIVehicleConfig.decode slice
        let cfgData = try XCTUnwrap(AUSIVehicleConfig(autoConnect: false, isAlwaysPowered: true, whitelistedNameKeywords: ["CUSTOM_AI"]).encodedData())
        let slicedCfg = (Data([0xAA, 0xBB]) + cfgData).dropFirst(2)
        XCTAssertNotEqual(slicedCfg.startIndex, 0)
        let decodedCfg = try XCTUnwrap(AUSIVehicleConfig.decode(from: slicedCfg))
        XCTAssertFalse(decodedCfg.autoConnect)
        XCTAssertTrue(decodedCfg.isAlwaysPowered)
        XCTAssertEqual(decodedCfg.whitelistedNameKeywords, ["CUSTOM_AI"])
    }

    func testCommandGuardPolicyFailClosedRejectionMatrix() {
        let policy = AUSICommandGuardPolicy()

        // Whitelisted read-only commands allowed ONLY under .readOnlyTelemetry
        let allowed: [Data] = [
            AUSIProtocol.handshakePacket,
            AUSIProtocol.zeroSeqHeartbeatPacket,
            AUSIProtocol.makeHeartbeatPacket(seq: 1, ack: 0),
            AUSIProtocol.makeHeartbeatPacket(seq: 0xFF, ack: 0xFE),
            AUSIProtocol.makeHeartbeatPacket(seq: 0x00, ack: 0xFF)
        ]
        for cmd in allowed {
            XCTAssertEqual(policy.validateOutbound(cmd, permission: .readOnlyTelemetry), .allowed)
            XCTAssertFalse(policy.validateOutbound(cmd, permission: .whitelistedDisplayControl).isAllowed)
            XCTAssertFalse(policy.validateOutbound(cmd, permission: .explicitUserPairing).isAllowed)
        }

        // Validly framed & CRC-signed forbidden frames MUST ALL be rejected!
        let paramWrite02 = AUSIProtocol.buildSingleFrame(seq: 0, frameType: 0x31, payload: [0x01, 0x02, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00])
        let paramWrite03 = AUSIProtocol.buildSingleFrame(seq: 0, frameType: 0x31, payload: [0x01, 0x03, 0x01, 0x02, 0x03, 0x04, 0x05, 0x06])
        let configWrite10 = AUSIProtocol.buildSingleFrame(seq: 0, frameType: 0x31, payload: [0x01, 0x10, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00])
        let otaWriteFE = AUSIProtocol.buildSingleFrame(seq: 0, frameType: 0x31, payload: [0x01, 0xFE, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00])
        let mutatedHandshake = AUSIProtocol.buildSingleFrame(seq: 0, frameType: 0x31, payload: [0x01, 0x1F, 0x01, 0x41, 0x55, 0x02, 0x00, 0x08])
        let dirtyHeartbeat = AUSIProtocol.buildSingleFrame(seq: 0, frameType: 0x31, payload: [0x01, 0x01, 0x01, 0x00, 0x00, 0x00, 0x00, 0x01])
        let wrongDeviceID = AUSIProtocol.buildSingleFrame(seq: 0, frameType: 0x31, payload: [0x02, 0x01, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00])
        let multiFragType = AUSIProtocol.buildSingleFrame(seq: 0, frameType: 0x33, payload: [0x01, 0x01, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00])
        let nonZeroWireSeq = AUSIProtocol.buildSingleFrame(seq: 1, frameType: 0x31, payload: [0x01, 0x01, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00])
        let shortPayload = AUSIProtocol.buildSingleFrame(seq: 0, frameType: 0x31, payload: [0x01, 0x01, 0x00, 0x00])
        var badCRCHeartbeat = [UInt8](AUSIProtocol.makeHeartbeatPacket(seq: 1, ack: 0))
        badCRCHeartbeat[12] ^= 0x80

        let forbidden: [Data] = [
            Data(),
            paramWrite02,
            paramWrite03,
            configWrite10,
            otaWriteFE,
            mutatedHandshake,
            dirtyHeartbeat,
            wrongDeviceID,
            multiFragType,
            nonZeroWireSeq,
            shortPayload,
            Data(badCRCHeartbeat),
            AUSIProtocol.handshakePacket + Data([0x00]),
            Data([0xFD, 0x48, 0x56]), // APT-AUSI legacy query must not pass AUSI guard
            Data([0xAA, 0x55, 0x03, 0x21, 0x00, 0x23])
        ]

        for perm in [BLELinkPermission.readOnlyTelemetry, .whitelistedDisplayControl, .explicitUserPairing] {
            for cmd in forbidden {
                XCTAssertFalse(
                    policy.validateOutbound(cmd, permission: perm).isAllowed,
                    "Expected rejection for \(AUSIProtocol.hexString(of: cmd)) under \(perm)"
                )
            }
        }
    }

    func testBLELinkProfileCapabilitiesAndBrandDisambiguation() {
        let driver = AUSIControllerDriver(config: AUSIVehicleConfig(whitelistedNameKeywords: ["MYCUSTOM"]))

        // Verify capabilities
        let caps = driver.capabilities
        XCTAssertFalse(caps.supportsAutoParamSync)
        XCTAssertFalse(caps.usesPolePairsForSpeed)
        XCTAssertTrue(caps.usesWheelGeometryForSpeed)
        XCTAssertTrue(caps.supportsSpeedCalibrationFactor)
        XCTAssertEqual(caps.passwordPolicy, .none)
        XCTAssertTrue(caps.usesRandomAddressPerBoot)

        // Verify BLELinkProfile primary + additionalChannels + 6E400001 exclusion
        let profile = driver.linkProfile
        XCTAssertEqual(profile.slotID, .controller)
        XCTAssertEqual(profile.pluginID, AUSIControllerDriver.pluginID)
        XCTAssertEqual(profile.serviceUUIDs, [AUSIProtocol.ffe0ServiceUUIDString])
        XCTAssertEqual(profile.notifyCharacteristicUUIDs, [AUSIProtocol.ffe1CharacteristicUUIDString])
        XCTAssertEqual(profile.writeCharacteristicUUIDs, [AUSIProtocol.ffe2CharacteristicUUIDString])
        XCTAssertTrue(profile.usesRandomAddressPerBoot)
        XCTAssertEqual(profile.allCandidateServiceUUIDs, [
            AUSIProtocol.ffe0ServiceUUIDString,
            AUSIProtocol.fff0ServiceUUIDString,
            AUSIProtocol.fe40ServiceUUIDString,
            AUSIProtocol.ff00ServiceUUIDString
        ])
        XCTAssertEqual(profile.additionalChannels.count, 6)
        XCTAssertTrue(profile.excludedServiceUUIDs.contains(AUSIProtocol.excludedNordicNUSServiceUUID))
        XCTAssertTrue(profile.excludedServiceUUIDs.contains(AUSIProtocol.excludedNinebotNUSServiceUUID))

        let boundID = UUID()

        // CRITICAL: APT-branded devices (including APT-AUSI!) MUST ALWAYS return 0 (even when bound)
        let aptNames = [
            "APT-AUSI", "aptAUSI_01", "APTAUSI", "APT-F750", "APTA8-F400",
            "ANPEI-AUSI", "安沛AUSI", "NeoPolo-AUSI", "AP-AUSI", "APL-AUSI", "AS-AUSI"
        ]
        for name in aptNames {
            let p = BLEDiscoveredPeripheral(id: boundID, name: name, rssi: -50, advertisedServiceUUIDs: ["FFE0"])
            XCTAssertEqual(driver.matchConfidence(for: p, boundPeripheralID: nil), 0, "Expected 0 for APT name \(name)")
            XCTAssertEqual(driver.matchConfidence(for: p, boundPeripheralID: boundID), 0, "Expected 0 even when bound for APT name \(name)")
        }

        // CRITICAL: AIRPOD / AIMA / unrelated AI* and other vendor/BMS/LED devices MUST return 0
        let excludedOrUnrelated = [
            "", "BT05", "HM-10", "BLE-Module", "AIRPOD", "AirPods Pro", "AIMA", "AIMA-EBike",
            "AIRTAG", "AIROHA", "Apple Watch", "Ninebot-GT2", "Segway-E300P", "FarDriver-72360",
            "LingBo_72182", "SUNIU-72100", "速牛_F120", "HW_72150A", "BST-72100", "蓝石FOC",
            "ANT@BLE24", "JK-B2A24S", "JBD-SP24", "DALY-BMS", "LEDDMX-01"
        ]
        for name in excludedOrUnrelated {
            let p = BLEDiscoveredPeripheral(id: UUID(), name: name, rssi: -55, advertisedServiceUUIDs: ["FFE0"])
            XCTAssertEqual(driver.matchConfidence(for: p, boundPeripheralID: nil), 0, "Expected 0 for \(name)")
        }

        // 6E400001* restricted UART service MUST return 0 even with standalone AUSI name or bound UUID
        let restricted = BLEDiscoveredPeripheral(
            id: boundID,
            name: "AUSI-72",
            rssi: -45,
            advertisedServiceUUIDs: ["6E400001-B5A3-F393-E0A9-E50E24DCCA9E"]
        )
        XCTAssertEqual(driver.matchConfidence(for: restricted, boundPeripheralID: boundID), 0)

        // Standalone AUSI / AI / AI<digit>* MUST match (90 with known service, 80 without)
        let validNames = ["AUSI-72", "AUSI-P400", "AUSI_V1000", "AI-100", "AI-500", "AI_720", "AI200", "AI7260"]
        for name in validNames {
            let withSvc = BLEDiscoveredPeripheral(id: UUID(), name: name, rssi: -55, advertisedServiceUUIDs: ["FFE0"])
            let withoutSvc = BLEDiscoveredPeripheral(id: UUID(), name: name, rssi: -55, advertisedServiceUUIDs: [])
            XCTAssertEqual(driver.matchConfidence(for: withSvc, boundPeripheralID: nil), 90, "Expected 90 for \(name) with FFE0")
            XCTAssertEqual(driver.matchConfidence(for: withoutSvc, boundPeripheralID: nil), 80, "Expected 80 for \(name) without service")
        }

        // Bound non-excluded peripheral returns 100
        let boundGeneric = BLEDiscoveredPeripheral(id: boundID, name: "BT-Controller", rssi: -50, advertisedServiceUUIDs: ["FFE0"])
        XCTAssertEqual(driver.matchConfidence(for: boundGeneric, boundPeripheralID: boundID), 100)

        // Excluded localName overrides benign name
        let excludedLocal = BLEDiscoveredPeripheral(
            id: boundID,
            name: "AUSI-72",
            rssi: -50,
            advertisedServiceUUIDs: ["FFE0"],
            localName: "APT-AUSI"
        )
        XCTAssertEqual(driver.matchConfidence(for: excludedLocal, boundPeripheralID: boundID), 0)

        // Custom whitelisted keyword matches
        let customDev = BLEDiscoveredPeripheral(id: UUID(), name: "MYCUSTOM-72", rssi: -50, advertisedServiceUUIDs: ["FF00"])
        XCTAssertEqual(driver.matchConfidence(for: customDev, boundPeripheralID: nil), 90)
    }

    func testVehicleConfigLossyDecoding() {
        let corrupt = Data("{not-valid-json".utf8)
        XCTAssertNil(AUSIVehicleConfig.decode(from: corrupt))

        let partial = Data(#"{"autoConnect":false,"whitelistedNameKeywords":["  yc-01 ","YC-01",""],"boundPeripheralName":"  AUSI-72  "}"#.utf8)
        let decoded = AUSIVehicleConfig.decode(from: partial)
        XCTAssertNotNil(decoded)
        XCTAssertEqual(decoded?.autoConnect, false)
        XCTAssertEqual(decoded?.isAlwaysPowered, false)
        XCTAssertEqual(decoded?.whitelistedNameKeywords, ["YC-01"])
        XCTAssertEqual(decoded?.boundPeripheralName, "AUSI-72")
    }

    func testDeterministic10000IterationParserAndGuardFuzz() {
        var rng = SeededPRNG(seed: 0xA051_2026_F0C1_7777)
        let driver = AUSIControllerDriver(circumferenceMeters: 1.45)
        let policy = AUSICommandGuardPolicy()
        var acc = AUSIFrameAccumulator()
        let baseDate = Date(timeIntervalSince1970: 1_700_000_000)

        for iter in 0..<10_000 {
            let mode = rng.nextInt(5)
            let chunk: Data
            switch mode {
            case 0:
                // Pure random bytes (0...96B)
                chunk = Data(rng.nextBytes(count: rng.nextInt(97)))
            case 1:
                // Synthesized 0xAA header with random len/seq/type/payload
                var raw = [UInt8]()
                raw.append(0xAA)
                raw.append(contentsOf: rng.nextBytes(count: rng.nextInt(80)))
                chunk = Data(raw)
            case 2:
                // Valid CRC frame with randomized payload & optional truncation
                let payload = rng.nextBytes(count: rng.nextInt(64))
                let frames = AUSIProtocol.buildFrames(payload: payload)
                var combined: [UInt8] = []
                for f in frames { combined.append(contentsOf: [UInt8](f)) }
                if !combined.isEmpty && rng.nextInt(3) == 0 {
                    combined = Array(combined.prefix(rng.nextInt(combined.count + 1)))
                }
                chunk = Data(combined)
            case 3:
                // Mutated realtime multi-fragment frame
                var payload = AUSITestFrameBuilder.buildRealtimePayload(
                    faultState: UInt32(truncatingIfNeeded: rng.nextUInt64()),
                    voltageVolts: Double(rng.nextInt(400)),
                    busCurrentAmps: Double(rng.nextInt(4000)) - 2000.0,
                    rpm: rng.nextInt(50_000) - 25_000,
                    phaseCurrentAmps: Double(rng.nextInt(7000)) - 3500.0,
                    iqActAmps: Double(rng.nextInt(7000)) - 3500.0,
                    mosTempC: Double(rng.nextInt(400)) - 80.0,
                    motorTempC: Double(rng.nextInt(450)) - 80.0
                )
                if !payload.isEmpty && rng.nextInt(2) == 0 {
                    payload[rng.nextInt(payload.count)] ^= UInt8(truncatingIfNeeded: rng.nextUInt64())
                }
                let frames = AUSIProtocol.buildFrames(payload: payload)
                var combined: [UInt8] = []
                for f in frames { combined.append(contentsOf: [UInt8](f)) }
                chunk = Data(combined)
            default:
                // Valid CRC single frame with random opcode tested against CommandGuardPolicy too
                let single = AUSIProtocol.buildSingleFrame(
                    seq: UInt8(truncatingIfNeeded: rng.nextUInt64()),
                    frameType: rng.nextInt(2) == 0 ? 0x31 : 0x33,
                    payload: rng.nextBytes(count: rng.nextInt(20))
                )
                chunk = single
            }

            // Exercise non-zero startIndex Data slices every iteration
            let prefixLen = 1 + rng.nextInt(4)
            let sliced = (Data(repeating: 0xEE, count: prefixLen) + chunk).dropFirst(prefixLen)

            _ = AUSIProtocol.isValidFrame(sliced)
            _ = AUSIProtocol.decodePacket(sliced)
            _ = AUSIProtocol.decodeRealtimePayload(sliced)
            _ = acc.feed(sliced)

            let observations = driver.ingestNotification(
                data: sliced,
                characteristicUUID: "FFE1",
                timestamp: baseDate.addingTimeInterval(Double(iter) * 0.01),
                uptime: Double(iter) * 0.01
            )
            for obs in observations {
                if let v = obs.busVoltageVolts {
                    XCTAssertTrue(v.isFinite && v >= 10.0 && v <= 320.0)
                }
                if let a = obs.lineCurrentAmps {
                    XCTAssertTrue(a.isFinite && abs(a) <= 1500.0)
                }
                if let s = obs.speedKmh {
                    XCTAssertTrue(s.isFinite && s >= 0.0 && s <= 350.0)
                }
                if let p = obs.powerWatts {
                    XCTAssertTrue(p.isFinite)
                }
                if let t = obs.controllerTempC {
                    XCTAssertTrue(t.isFinite && t >= -60.0 && t <= 220.0)
                }
                if let mt = obs.motorTempC {
                    XCTAssertTrue(mt.isFinite && mt >= -60.0 && mt <= 260.0)
                }
            }

            let guardResult = policy.validateOutbound(sliced, permission: .readOnlyTelemetry)
            if guardResult.isAllowed {
                let raw = [UInt8](sliced)
                XCTAssertEqual(raw.count, 14)
                XCTAssertEqual(raw[0], 0xAA)
                XCTAssertEqual(raw[1], 0x0C)
                XCTAssertEqual(raw[2], 0x00)
                XCTAssertEqual(raw[3], 0x31)
                XCTAssertEqual(raw[4], 0x01)
                XCTAssertTrue(raw == AUSIProtocol.handshakeBytes || raw[5] == 0x01)
            }

            if iter % 500 == 0 {
                driver.resetSession()
                acc.reset()
            }
        }
    }
}
