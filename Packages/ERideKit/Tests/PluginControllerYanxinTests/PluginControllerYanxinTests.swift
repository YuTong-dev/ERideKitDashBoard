// SPDX-License-Identifier: GPL-3.0-or-later

import ERideDomain
import Foundation
import PluginControllerYanxin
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

private enum YanxinTestFrameBuilder {
    static func wrapMessage(
        _ message: [UInt8],
        maxFragmentPayload: Int = 18,
        protocolVersion: UInt8 = 3
    ) -> [Data] {
        YanxinProtocol.buildFrames(
            payload: message,
            maxFragmentPayload: maxFragmentPayload,
            protocolVersion: protocolVersion
        )
    }

    static func handshakeReply(commandByte: UInt8 = YanxinProtocol.cmdHandshakeModern) -> Data {
        let msg: [UInt8] = [YanxinProtocol.deviceID, commandByte, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00]
        return wrapMessage(msg, maxFragmentPayload: 18).first ?? Data()
    }

    static func errorReply(errCmd: UInt8, errCode: UInt8, errDetail: UInt32 = 0) -> Data {
        let msg: [UInt8] = [
            YanxinProtocol.deviceID,
            YanxinProtocol.cmdError,
            errCmd,
            errCode,
            UInt8(errDetail & 0xFF),
            UInt8((errDetail >> 8) & 0xFF),
            UInt8((errDetail >> 16) & 0xFF),
            UInt8((errDetail >> 24) & 0xFF)
        ]
        return wrapMessage(msg, maxFragmentPayload: 18).first ?? Data()
    }

    static func heartbeatReply(
        busVoltageVolts: Double,
        busCurrentAmps: Double,
        motorSpeedRpm: Int,
        phaseCurrentAmps: Double = 0.0,
        mosTempC: Double = 32.0,
        motorTempC: Double = 45.0,
        throttleVolts: Double = 1.2,
        gearRaw: Int = 4,
        brakeActive: Bool = false,
        hardBrake: Bool = false,
        powerStageEnabled: Bool = true,
        faultState32: UInt32 = 0,
        maxFragmentPayload: Int = 18
    ) -> [Data] {
        var msg = [UInt8](repeating: 0, count: 40)
        msg[0] = YanxinProtocol.deviceID
        msg[1] = YanxinProtocol.cmdHeartbeat

        putU32LE(&msg, 4, faultState32)
        putU16LE(&msg, 8, clampedU16((busVoltageVolts * 10.0).rounded()))
        putU16LE(&msg, 10, clampedU16(((busCurrentAmps + 1500.0) * 10.0).rounded()))
        putU16LE(&msg, 12, UInt16(max(0, min(65_535, motorSpeedRpm + 20_000))))
        putU16LE(&msg, 14, clampedU16(((phaseCurrentAmps + 3000.0) * 10.0).rounded()))
        putU16LE(&msg, 16, clampedU16(3000.0 * 10.0))
        putU16LE(&msg, 18, clampedU16(((mosTempC + 60.0) * 10.0).rounded()))
        putU16LE(&msg, 20, clampedU16(((motorTempC + 60.0) * 10.0).rounded()))
        putU16LE(&msg, 22, clampedU16((throttleVolts * 100.0).rounded()))

        var runW1: UInt16 = UInt16(gearRaw & 0x0F)
        if brakeActive { runW1 |= (1 << 7) }
        var runW2: UInt16 = 0
        if hardBrake { runW2 |= (1 << 15) }
        let runState = UInt32(runW1) | (UInt32(runW2) << 16)
        putU32LE(&msg, 24, runState)

        let chipIo: UInt32 = powerStageEnabled ? (1 << 22) : 0
        putU32LE(&msg, 28, chipIo)

        return wrapMessage(msg, maxFragmentPayload: maxFragmentPayload)
    }

    static func multiReadReply(values: [UInt16], maxFragmentPayload: Int = 18) -> [Data] {
        var msg: [UInt8] = [YanxinProtocol.deviceID, YanxinProtocol.cmdMultiRead]
        for value in values {
            msg.append(UInt8(value & 0xFF))
            msg.append(UInt8((value >> 8) & 0xFF))
        }
        return wrapMessage(msg, maxFragmentPayload: maxFragmentPayload)
    }

    static func readWordReply(address: UInt16, value: UInt16) -> Data {
        let msg: [UInt8] = [
            YanxinProtocol.deviceID,
            YanxinProtocol.cmdRead,
            UInt8(address & 0xFF),
            UInt8((address >> 8) & 0xFF),
            UInt8(value & 0xFF),
            UInt8((value >> 8) & 0xFF)
        ]
        return wrapMessage(msg, maxFragmentPayload: 18).first ?? Data()
    }

    static func readStringReply(address: UInt16, text: String, maxFragmentPayload: Int = 18) -> [Data] {
        var msg: [UInt8] = [
            YanxinProtocol.deviceID,
            YanxinProtocol.cmdRead,
            UInt8(address & 0xFF),
            UInt8((address >> 8) & 0xFF)
        ]
        msg.append(contentsOf: text.utf8.prefix(32))
        msg.append(0x00)
        return wrapMessage(msg, maxFragmentPayload: maxFragmentPayload)
    }

    static func makeCustomCommandFrame(
        deviceID: UInt8 = YanxinProtocol.deviceID,
        cmd: UInt8,
        tail: [UInt8] = [0x00, 0x00, 0x00, 0x00, 0x00, 0x00]
    ) -> Data {
        let payload = [deviceID, cmd] + tail
        return wrapMessage(payload, maxFragmentPayload: 18).first ?? Data()
    }

    private static func clampedU16(_ value: Double) -> UInt16 {
        guard value.isFinite else { return 0 }
        let clamped = max(0.0, min(65_535.0, value))
        return UInt16(clamped)
    }

    private static func putU16LE(_ buf: inout [UInt8], _ offset: Int, _ val: UInt16) {
        buf[offset] = UInt8(val & 0xFF)
        buf[offset + 1] = UInt8((val >> 8) & 0xFF)
    }

    private static func putU32LE(_ buf: inout [UInt8], _ offset: Int, _ val: UInt32) {
        buf[offset] = UInt8(val & 0xFF)
        buf[offset + 1] = UInt8((val >> 8) & 0xFF)
        buf[offset + 2] = UInt8((val >> 16) & 0xFF)
        buf[offset + 3] = UInt8((val >> 24) & 0xFF)
    }
}

private final class AutoParamCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [AutoSyncedVehicleParams] = []

    func append(_ params: AutoSyncedVehicleParams) {
        lock.withLock { items.append(params) }
    }

    func snapshot() -> [AutoSyncedVehicleParams] {
        lock.withLock { items }
    }
}

final class PluginControllerYanxinTests: XCTestCase {

    // MARK: - 1. Multi-Fragment TX/RX Framing & Resync

    func testMultiFragmentTXAndRXReassemblyWithATTSplitsAndNoise() {
        // 40-byte payload splits into 18 + 18 + 4 bytes across 3 wire frames (frameIdx 0, 1, 2)
        let originalPayload: [UInt8] = (0..<40).map { UInt8(($0 * 7 + 3) & 0xFF) }
        let txFrames = YanxinProtocol.buildFrames(payload: originalPayload, maxFragmentPayload: 18)
        XCTAssertEqual(txFrames.count, 3)

        let f0 = [UInt8](txFrames[0])
        let f1 = [UInt8](txFrames[1])
        let f2 = [UInt8](txFrames[2])
        XCTAssertEqual(f0[0], 0xAA)
        XCTAssertEqual(f0[1], 22) // 18 + 4
        XCTAssertEqual(f0[2], 0)
        XCTAssertEqual(f0[3], 0x33) // proto 3, moreFragments = true
        XCTAssertEqual(f1[2], 1)
        XCTAssertEqual(f1[3], 0x33)
        XCTAssertEqual(f2[1], 8) // 4 + 4
        XCTAssertEqual(f2[2], 2)
        XCTAssertEqual(f2[3], 0x31) // proto 3, moreFragments = false
        XCTAssertTrue(YanxinProtocol.isValidWireFrame(txFrames[0]))
        XCTAssertTrue(YanxinProtocol.isValidWireFrame(txFrames[1]))
        XCTAssertTrue(YanxinProtocol.isValidWireFrame(txFrames[2]))

        // Corrupt a copy of f0 to verify checksum error accounting
        var corruptedF0 = f0
        corruptedF0[corruptedF0.count - 1] ^= 0xFF
        XCTAssertFalse(YanxinProtocol.isValidWireFrame(corruptedF0))

        // Build noisy byte stream: garbage + bad-CRC 0xAA frame + 3 valid fragments + single handshake reply
        let ack = YanxinTestFrameBuilder.handshakeReply()
        var stream: [UInt8] = [0x11, 0x22, 0xFF]
        stream.append(contentsOf: corruptedF0)
        stream.append(contentsOf: [0x99, 0xAA, 0x02]) // invalid len=2 (< 4)
        stream.append(contentsOf: f0)
        stream.append(contentsOf: f1)
        stream.append(contentsOf: f2)
        stream.append(contentsOf: [UInt8](ack))

        var acc = YanxinFrameAccumulator()
        var decodedMessages: [[UInt8]] = []
        var offset = 0
        while offset < stream.count {
            let end = min(offset + 5, stream.count)
            let chunk = Data(stream[offset..<end])
            let (msgs, _) = acc.feed(chunk)
            decodedMessages.append(contentsOf: msgs)
            offset = end
        }

        XCTAssertEqual(decodedMessages.count, 2)
        XCTAssertEqual(decodedMessages[0], originalPayload)
        XCTAssertEqual(decodedMessages[1].first, YanxinProtocol.deviceID)
        XCTAssertEqual(decodedMessages[1][1], YanxinProtocol.cmdHandshakeModern)
        XCTAssertEqual(acc.validFrames, 4)
        XCTAssertGreaterThanOrEqual(acc.checksumErrors, 1)

        // Out-of-order fragment index (frameIdx=2 without frameIdx=0/1) is safely dropped
        let (orphanMsgs, _) = acc.feed(txFrames[2])
        XCTAssertTrue(orphanMsgs.isEmpty)

        // Oversized reassembly exceeding maxReassemblyBytes is dropped safely
        var smallAcc = YanxinFrameAccumulator(maxBufferBytes: 256, maxReassemblyBytes: 128)
        let hugePayload = [UInt8](repeating: 0x42, count: 160)
        let hugeFrags = YanxinProtocol.buildFrames(payload: hugePayload, maxFragmentPayload: 18)
        var hugeMsgs: [[UInt8]] = []
        for frag in hugeFrags {
            hugeMsgs.append(contentsOf: smallAcc.feed(frag).messages)
        }
        XCTAssertTrue(hugeMsgs.isEmpty)
    }

    // MARK: - 2. Handshake Probe Machine, errCode=5 Advance, errCode=6 Backoff & Session Expiry

    func testHandshakeProbeProgressionAndErrCode5Advance() {
        let driver = YanxinControllerDriver()

        // Initial handshake is modern (0x1F) with customerId=2
        let initFrames = driver.initialHandshakeFrames()
        XCTAssertEqual(initFrames.count, 1)
        XCTAssertEqual(initFrames[0].delayAfterMs, 0)
        let firstBytes = [UInt8](initFrames[0].data)
        XCTAssertEqual(firstBytes[5], YanxinProtocol.cmdHandshakeModern)
        XCTAssertEqual(firstBytes[10], 0x00)
        XCTAssertEqual(firstBytes[11], 0x02)

        // Before 0.55s timeout: no advance
        let waitPlan = driver.nextPollPlan(
            speedKmh: nil,
            powerWatts: nil,
            nowUptime: 10.40,
            connectedAtUptime: 10.0,
            lastRealtimeUptime: nil,
            lastWriteUptime: 10.0
        )
        XCTAssertTrue(waitPlan.frames.isEmpty)

        // At >= 0.55s timeout: advances to legacy handshake (0x0F) cid=2
        let probe1 = driver.nextPollPlan(
            speedKmh: nil,
            powerWatts: nil,
            nowUptime: 10.56,
            connectedAtUptime: 10.0,
            lastRealtimeUptime: nil,
            lastWriteUptime: 10.0
        )
        XCTAssertEqual(probe1.frames.count, 1)
        let p1Bytes = [UInt8](probe1.frames[0].data)
        XCTAssertEqual(p1Bytes[5], YanxinProtocol.cmdHandshakeLegacy)
        XCTAssertEqual(p1Bytes[11], 0x02)

        // errCode == 5 triggers immediate advance (even before 0.55s!) to legacyHeartbeat (0x01) when no password
        let err5 = YanxinTestFrameBuilder.errorReply(
            errCmd: YanxinProtocol.cmdHandshakeLegacy,
            errCode: YanxinProtocol.errCodeIncompatibleHandshake
        )
        let err5Obs = driver.ingestNotification(data: err5, characteristicUUID: "FFE1", timestamp: Date(), uptime: 10.60)
        XCTAssertTrue(err5Obs.isEmpty)

        let probe2 = driver.nextPollPlan(
            speedKmh: nil,
            powerWatts: nil,
            nowUptime: 10.65,
            connectedAtUptime: 10.0,
            lastRealtimeUptime: nil,
            lastWriteUptime: 10.55
        )
        XCTAssertEqual(probe2.frames.count, 1)
        let p2Bytes = [UInt8](probe2.frames[0].data)
        XCTAssertEqual(p2Bytes[5], YanxinProtocol.cmdHeartbeat)

        // Next timeout advances to modern cid=0, then legacy cid=0, cid=1, cid=3, cid=4
        let expectedSequence: [(UInt8, UInt8)] = [
            (YanxinProtocol.cmdHandshakeModern, 0),
            (YanxinProtocol.cmdHandshakeLegacy, 0),
            (YanxinProtocol.cmdHandshakeModern, 1),
            (YanxinProtocol.cmdHandshakeLegacy, 1),
            (YanxinProtocol.cmdHandshakeModern, 3),
            (YanxinProtocol.cmdHandshakeLegacy, 3),
            (YanxinProtocol.cmdHandshakeModern, 4),
            (YanxinProtocol.cmdHandshakeLegacy, 4)
        ]
        var t = 11.20
        for (expectedCmd, expectedCid) in expectedSequence {
            let plan = driver.nextPollPlan(
                speedKmh: nil,
                powerWatts: nil,
                nowUptime: t,
                connectedAtUptime: 10.0,
                lastRealtimeUptime: nil,
                lastWriteUptime: t - 0.56
            )
            XCTAssertEqual(plan.frames.count, 1)
            let b = [UInt8](plan.frames[0].data)
            XCTAssertEqual(b[5], expectedCmd)
            XCTAssertEqual(b[11], expectedCid)
            t += 0.60
        }
    }

    func testPasswordInjectionSkipsLegacyHeartbeatAndHandlesErrCode6Backoff() throws {
        var profile = VehicleProfile(name: "Yanxin Pw Test", controllerPluginID: YanxinControllerDriver.pluginID)
        let cfg = YanxinVehicleConfig(autoConnect: true, isAlwaysPowered: false)
        profile.pluginConfigs[YanxinControllerDriver.pluginID] = cfg.encodedData()

        // Verify password is NEVER stored in YanxinVehicleConfig JSON
        let jsonString = String(decoding: try XCTUnwrap(cfg.encodedData()), as: UTF8.self)
        XCTAssertFalse(jsonString.contains("password"))
        XCTAssertFalse(jsonString.contains("A1#9"))

        let driver = YanxinControllerDriver()
        driver.configure(profile: profile, secret: "A1#9")

        let initFrames = driver.initialHandshakeFrames()
        XCTAssertEqual(initFrames.count, 1)
        let f0 = [UInt8](initFrames[0].data)
        XCTAssertEqual(f0[5], YanxinProtocol.cmdHandshakeModern)
        XCTAssertEqual(Array(f0[6..<10]), Array("A1#9".utf8))
        XCTAssertEqual(f0[11], 0x02)

        // Probe 1 -> legacy cid=2; Probe 2 -> modern cid=0 (skips legacyHeartbeat because password is set!)
        let p1 = driver.nextPollPlan(speedKmh: nil, powerWatts: nil, nowUptime: 10.60, connectedAtUptime: 10.0, lastRealtimeUptime: nil, lastWriteUptime: 10.0)
        XCTAssertEqual([UInt8](try XCTUnwrap(p1.frames.first?.data))[5], YanxinProtocol.cmdHandshakeLegacy)

        let p2 = driver.nextPollPlan(speedKmh: nil, powerWatts: nil, nowUptime: 11.20, connectedAtUptime: 10.0, lastRealtimeUptime: nil, lastWriteUptime: 10.60)
        let p2Bytes = [UInt8](try XCTUnwrap(p2.frames.first?.data))
        XCTAssertEqual(p2Bytes[5], YanxinProtocol.cmdHandshakeModern)
        XCTAssertEqual(p2Bytes[11], 0x00)

        // Controller rejects password with errCode=6 on handshake
        let err6 = YanxinTestFrameBuilder.errorReply(
            errCmd: YanxinProtocol.cmdHandshakeModern,
            errCode: YanxinProtocol.errCodeAuthOrSessionRequired
        )
        let diagObs = driver.ingestNotification(data: err6, characteristicUUID: "FFE1", timestamp: Date(), uptime: 11.25)
        XCTAssertTrue(driver.isPasswordRejected)
        XCTAssertEqual(diagObs.count, 1)
        // Diagnostic-only observation must NOT carry live speed/voltage/powerEvidence
        XCTAssertNil(diagObs[0].speedKmh)
        XCTAssertNil(diagObs[0].busVoltageVolts)
        XCTAssertNil(diagObs[0].powerEvidence)
        XCTAssertEqual(diagObs[0].controllerSummary?.hasFault, true)
        XCTAssertTrue(diagObs[0].controllerSummary?.faultSummary?.contains("4 位连接密码错误") == true)

        // Rate-limited to 2.5s: 1.0s later returns no frame (but flushes diagnostic message)
        let blockedPlan = driver.nextPollPlan(speedKmh: nil, powerWatts: nil, nowUptime: 12.20, connectedAtUptime: 10.0, lastRealtimeUptime: nil, lastWriteUptime: 11.20)
        XCTAssertTrue(blockedPlan.frames.isEmpty)
        XCTAssertTrue(blockedPlan.diagnosticMessage?.contains("密码错误") == true)

        // At 2.5s elapsed: retries locked (modern, cid=0) handshake once
        let retryPlan = driver.nextPollPlan(speedKmh: nil, powerWatts: nil, nowUptime: 13.75, connectedAtUptime: 10.0, lastRealtimeUptime: nil, lastWriteUptime: 11.20)
        XCTAssertEqual(retryPlan.frames.count, 1)
        let retryBytes = [UInt8](retryPlan.frames[0].data)
        XCTAssertEqual(retryBytes[5], YanxinProtocol.cmdHandshakeModern)
        XCTAssertEqual(retryBytes[11], 0x00)
        XCTAssertEqual(Array(retryBytes[6..<10]), Array("A1#9".utf8))

        // Verify password-required message when password is empty
        let noPwDriver = YanxinControllerDriver()
        _ = noPwDriver.initialHandshakeFrames()
        let noPwDiag = noPwDriver.ingestNotification(data: err6, characteristicUUID: "FFE1", timestamp: Date(), uptime: 1.0)
        XCTAssertEqual(noPwDiag.count, 1)
        XCTAssertTrue(noPwDiag[0].controllerSummary?.faultSummary?.contains("已启用连接密码") == true)
    }

    func testHandshakeAckImmediateHeartbeatAndPostHandshakeSessionExpiryRehandshake() {
        let driver = YanxinControllerDriver()
        _ = driver.initialHandshakeFrames()

        // Handshake ACK completes handshake without emitting fake live telemetry
        let ack = YanxinTestFrameBuilder.handshakeReply(commandByte: YanxinProtocol.cmdHandshakeModern)
        let ackObs = driver.ingestNotification(data: ack, characteristicUUID: "FFE1", timestamp: Date(), uptime: 20.0)
        XCTAssertTrue(ackObs.isEmpty)
        XCTAssertTrue(driver.isHandshakeCompleted)

        // Next tick immediately emits first heartbeat
        let immediatePlan = driver.nextPollPlan(
            speedKmh: nil,
            powerWatts: nil,
            nowUptime: 20.05,
            connectedAtUptime: 19.9,
            lastRealtimeUptime: nil,
            lastWriteUptime: 19.95
        )
        XCTAssertEqual(immediatePlan.frames.count, 1)
        XCTAssertEqual([UInt8](immediatePlan.frames[0].data)[5], YanxinProtocol.cmdHeartbeat)

        // Session expires post-handshake (errCode == 6 on cmdHeartbeat 0x01)
        let expiredErr = YanxinTestFrameBuilder.errorReply(
            errCmd: YanxinProtocol.cmdHeartbeat,
            errCode: YanxinProtocol.errCodeAuthOrSessionRequired
        )
        _ = driver.ingestNotification(data: expiredErr, characteristicUUID: "FFE1", timestamp: Date(), uptime: 30.0)
        XCTAssertFalse(driver.isHandshakeCompleted)

        // Within 0.20s cooldown: waits
        let waitRehs = driver.nextPollPlan(
            speedKmh: 25.0,
            powerWatts: 500.0,
            nowUptime: 30.10,
            connectedAtUptime: 19.9,
            lastRealtimeUptime: 29.8,
            lastWriteUptime: 30.0
        )
        XCTAssertTrue(waitRehs.frames.isEmpty)
        XCTAssertTrue(waitRehs.diagnosticMessage?.contains("重新握手") == true)

        // At >= 0.20s: automatically re-handshakes with locked profile (0x1F, cid=2)
        let rehsPlan = driver.nextPollPlan(
            speedKmh: 25.0,
            powerWatts: 500.0,
            nowUptime: 30.25,
            connectedAtUptime: 19.9,
            lastRealtimeUptime: 29.8,
            lastWriteUptime: 30.0
        )
        XCTAssertEqual(rehsPlan.frames.count, 1)
        let rehsBytes = [UInt8](rehsPlan.frames[0].data)
        XCTAssertEqual(rehsBytes[5], YanxinProtocol.cmdHandshakeModern)
        XCTAssertEqual(rehsBytes[11], 0x02)
    }

    // MARK: - 3. Chip IO Bit 22 Zero-Drift Gating, Heartbeat Decoding, Gear, Brake & Calibration

    func testHeartbeatDecodingBit22ZeroDriftGatingGearBrakeAndFaults() throws {
        let driver = YanxinControllerDriver(
            circumferenceMeters: 1.50,
            gearRatio: 1.0,
            speedCalibrationFactor: 1.0
        )
        _ = driver.initialHandshakeFrames()
        _ = driver.ingestNotification(data: YanxinTestFrameBuilder.handshakeReply(), characteristicUUID: "FFE1", timestamp: Date(), uptime: 1.0)

        // 1. Power-stage bit 22 OFF -> non-zero raw ADC current drift MUST be zeroed out!
        let driftFrags = YanxinTestFrameBuilder.heartbeatReply(
            busVoltageVolts: 72.4,
            busCurrentAmps: 14.7,
            motorSpeedRpm: 0,
            phaseCurrentAmps: -48.5,
            mosTempC: 31.5,
            motorTempC: 42.0,
            throttleVolts: 0.85,
            gearRaw: 0, // P
            brakeActive: false,
            hardBrake: false,
            powerStageEnabled: false,
            faultState32: 0
        )
        var driftObs: [TelemetryObservation] = []
        for frag in driftFrags {
            driftObs.append(contentsOf: driver.ingestNotification(data: frag, characteristicUUID: "FFE1", timestamp: Date(), uptime: 2.0))
        }
        XCTAssertEqual(driftObs.count, 1)
        XCTAssertEqual(driftObs[0].busVoltageVolts ?? 0, 72.4, accuracy: 0.05)
        XCTAssertEqual(driftObs[0].lineCurrentAmps ?? -1, 0.0, accuracy: 0.001)
        XCTAssertEqual(driftObs[0].phaseCurrentAmps ?? -1, 0.0, accuracy: 0.001)
        XCTAssertEqual(driftObs[0].powerWatts ?? -1, 0.0, accuracy: 0.001)
        XCTAssertEqual(driftObs[0].motorRPM, 0)
        XCTAssertEqual(driftObs[0].speedKmh ?? -1, 0.0, accuracy: 0.001)
        XCTAssertEqual(driftObs[0].controllerGear, 0)
        XCTAssertEqual(driftObs[0].controllerTempC ?? 0, 31.5, accuracy: 0.05)
        XCTAssertEqual(driftObs[0].motorTempC ?? 0, 42.0, accuracy: 0.05)
        XCTAssertEqual(driftObs[0].controllerSummary?.brakeActive, false)
        XCTAssertEqual(driftObs[0].controllerSummary?.hasFault, false)
        XCTAssertEqual(driftObs[0].controllerSummary?.protocolLabel, "雁鑫 (VIT 协议)")
        XCTAssertEqual(driftObs[0].diagnostics["yanxin.powerStage"], "0")

        // 2. Power-stage bit 22 ON -> real current, speed, regen/positive power, hard brake & fault decoded
        // 500 RPM * 1.50m * 60 / 1000 = 45.0 km/h
        let activeFrags = YanxinTestFrameBuilder.heartbeatReply(
            busVoltageVolts: 70.0,
            busCurrentAmps: 25.5,
            motorSpeedRpm: 500,
            phaseCurrentAmps: -82.3,
            mosTempC: 48.2,
            motorTempC: 65.4,
            throttleVolts: 3.15,
            gearRaw: 5, // S -> 4
            brakeActive: false,
            hardBrake: true,
            powerStageEnabled: true,
            faultState32: 0x0002_0004
        )
        var activeObs: [TelemetryObservation] = []
        for frag in activeFrags {
            activeObs.append(contentsOf: driver.ingestNotification(data: frag, characteristicUUID: "FFE1", timestamp: Date(), uptime: 2.2))
        }
        XCTAssertEqual(activeObs.count, 1)
        XCTAssertEqual(activeObs[0].busVoltageVolts ?? 0, 70.0, accuracy: 0.05)
        XCTAssertEqual(activeObs[0].lineCurrentAmps ?? 0, 25.5, accuracy: 0.05)
        XCTAssertEqual(activeObs[0].phaseCurrentAmps ?? 0, 82.3, accuracy: 0.05)
        XCTAssertEqual(activeObs[0].powerWatts ?? 0, 1785.0, accuracy: 5.0)
        XCTAssertEqual(activeObs[0].motorRPM, 500)
        XCTAssertEqual(activeObs[0].speedKmh ?? 0, 45.0, accuracy: 0.05)
        XCTAssertEqual(activeObs[0].controllerGear, 4)
        XCTAssertEqual(activeObs[0].controllerFaultFlags, 0x0002_0004)
        XCTAssertEqual(activeObs[0].controllerSummary?.brakeActive, true)
        XCTAssertEqual(activeObs[0].controllerSummary?.hasFault, true)
        XCTAssertEqual(activeObs[0].controllerSummary?.faultSummary, "故障码 0x00020004")
        XCTAssertEqual(activeObs[0].controllerSummary?.throttleDisplayText, "3.15 V")
        XCTAssertEqual(activeObs[0].diagnostics["yanxin.powerStage"], "1")

        // 3. Soft brake (runW1 bit 7) + full gear map verification
        let gearCases: [(raw: Int, mapped: Int?)] = [
            (0, 0), (1, nil), (2, 1), (3, 2), (4, 3), (5, 4), (6, 6), (7, nil)
        ]
        for pair in gearCases {
            XCTAssertEqual(YanxinProtocol.mapGear(rawNibble: pair.raw), pair.mapped)
        }
        let softBrakeFrags = YanxinTestFrameBuilder.heartbeatReply(
            busVoltageVolts: 70.0,
            busCurrentAmps: -10.0,
            motorSpeedRpm: -300,
            gearRaw: 6, // R -> 6
            brakeActive: true,
            hardBrake: false,
            powerStageEnabled: true
        )
        var softObs: [TelemetryObservation] = []
        for frag in softBrakeFrags {
            softObs.append(contentsOf: driver.ingestNotification(data: frag, characteristicUUID: "FFE1", timestamp: Date(), uptime: 2.4))
        }
        XCTAssertEqual(softObs.count, 1)
        XCTAssertEqual(softObs[0].controllerGear, 6)
        XCTAssertEqual(softObs[0].controllerSummary?.brakeActive, true)
        XCTAssertEqual(softObs[0].lineCurrentAmps ?? 0, -10.0, accuracy: 0.05)
        XCTAssertEqual(softObs[0].powerWatts ?? 0, -700.0, accuracy: 5.0)
        XCTAssertEqual(softObs[0].motorRPM, 300)

        // 4. Calibration edit live recompute (non-compounding!) + resetSession clears cached heartbeat
        var calProfile = VehicleProfile(
            name: "Calib Test",
            controllerPluginID: YanxinControllerDriver.pluginID,
            calibration: CalibrationSpec(
                circumferenceMeters: 2.0,
                speedCalibrationFactor: 1.10,
                gearRatio: 2.0
            )
        )
        driver.configure(profile: calProfile, secret: nil)
        // 300 RPM / gearRatio 2.0 * 2.0m * 60 / 1000 * 1.10 = 19.8 km/h
        let recomputed1 = try XCTUnwrap(driver.recomputeDerivedObservationIfPossible(timestamp: Date(), uptime: 2.5))
        XCTAssertEqual(recomputed1.speedKmh ?? 0, 19.8, accuracy: 0.05)

        // Applying same factor again MUST NOT compound
        calProfile.calibration.speedCalibrationFactor = 1.0
        driver.configure(profile: calProfile, secret: nil)
        let recomputed2 = try XCTUnwrap(driver.recomputeDerivedObservationIfPossible(timestamp: Date(), uptime: 2.6))
        XCTAssertEqual(recomputed2.speedKmh ?? 0, 18.0, accuracy: 0.05)

        driver.resetSession()
        XCTAssertNil(driver.recomputeDerivedObservationIfPossible(timestamp: Date(), uptime: 2.7))
    }

    // MARK: - 4. MultiRead -> Single-Read Fallback, Model/FW AutoParamSync & ReSync

    func testMultiReadSuccessModelFirmwareAutoParamsAndReSync() throws {
        let driver = YanxinControllerDriver()
        let collector = AutoParamCollector()
        driver.onAutoParamsDiscovered = { collector.append($0) }

        _ = driver.initialHandshakeFrames()
        _ = driver.ingestNotification(data: YanxinTestFrameBuilder.handshakeReply(), characteristicUUID: "FFE1", timestamp: Date(), uptime: 10.0)

        // First heartbeat unlocks metadata polling
        let hbFrags = YanxinTestFrameBuilder.heartbeatReply(busVoltageVolts: 72.0, busCurrentAmps: 10.0, motorSpeedRpm: 400, powerStageEnabled: true)
        for frag in hbFrags {
            _ = driver.ingestNotification(data: frag, characteristicUUID: "FFE1", timestamp: Date(), uptime: 10.1)
        }

        // Next due heartbeat emits paced [hb (80ms), MultiRead (0ms)]
        let burstPlan = driver.nextPollPlan(
            speedKmh: 25.0,
            powerWatts: 720.0,
            nowUptime: 10.40,
            connectedAtUptime: 9.9,
            lastRealtimeUptime: 10.1,
            lastWriteUptime: 10.15
        )
        XCTAssertEqual(burstPlan.frames.count, 2)
        XCTAssertEqual(burstPlan.frames[0].delayAfterMs, 80)
        XCTAssertEqual([UInt8](burstPlan.frames[0].data)[5], YanxinProtocol.cmdHeartbeat)
        XCTAssertEqual(burstPlan.frames[1].delayAfterMs, 0)
        XCTAssertEqual([UInt8](burstPlan.frames[1].data)[5], YanxinProtocol.cmdMultiRead)

        // Feed MultiRead reply: polePairs=20, wheelCircMm=1570 (1.57m), gearRatioRaw=400 (1.0), ratedV=72, maxBusRaw=800 (80.0A)
        let mrFrags = YanxinTestFrameBuilder.multiReadReply(values: [20, 1570, 400, 72, 800])
        for frag in mrFrags {
            _ = driver.ingestNotification(data: frag, characteristicUUID: "FFE1", timestamp: Date(), uptime: 10.50)
        }

        // Next interleaved meta query reads controller model (0xF800)
        let modelPlan = driver.nextPollPlan(
            speedKmh: 25.0,
            powerWatts: 720.0,
            nowUptime: 10.65,
            connectedAtUptime: 9.9,
            lastRealtimeUptime: 10.5,
            lastWriteUptime: 10.55
        )
        XCTAssertEqual(modelPlan.frames.count, 1)
        let modelBytes = [UInt8](modelPlan.frames[0].data)
        XCTAssertEqual(modelBytes[5], YanxinProtocol.cmdRead)
        XCTAssertEqual(YanxinProtocol.u16LE(modelBytes, offset: 6), YanxinProtocol.regControllerModel)

        for frag in YanxinTestFrameBuilder.readStringReply(address: YanxinProtocol.regControllerModel, text: "VIT-X7280") {
            _ = driver.ingestNotification(data: frag, characteristicUUID: "FFE1", timestamp: Date(), uptime: 10.70)
        }

        // Next interleaved meta query reads firmware version (0xF830)
        let fwPlan = driver.nextPollPlan(
            speedKmh: 25.0,
            powerWatts: 720.0,
            nowUptime: 10.85,
            connectedAtUptime: 9.9,
            lastRealtimeUptime: 10.7,
            lastWriteUptime: 10.75
        )
        XCTAssertEqual(fwPlan.frames.count, 1)
        let fwBytes = [UInt8](fwPlan.frames[0].data)
        XCTAssertEqual(fwBytes[5], YanxinProtocol.cmdRead)
        XCTAssertEqual(YanxinProtocol.u16LE(fwBytes, offset: 6), YanxinProtocol.regFirmwareVersion)

        for frag in YanxinTestFrameBuilder.readStringReply(address: YanxinProtocol.regFirmwareVersion, text: "V3.2.1") {
            _ = driver.ingestNotification(data: frag, characteristicUUID: "FFE1", timestamp: Date(), uptime: 10.90)
        }

        // Check final AutoSyncedVehicleParams
        let emitted = collector.snapshot()
        XCTAssertEqual(emitted.count, 3)
        let finalParams = try XCTUnwrap(emitted.last)
        XCTAssertEqual(finalParams.pluginID, YanxinControllerDriver.pluginID)
        XCTAssertEqual(finalParams.polePairs, 20)
        XCTAssertEqual(finalParams.suggestedCircumferenceMeters ?? 0, 1.57, accuracy: 0.001)
        XCTAssertEqual(finalParams.gearRatio ?? 0, 1.0, accuracy: 0.001)
        XCTAssertEqual(finalParams.ratedVoltageVolts ?? 0, 72.0, accuracy: 0.01)
        XCTAssertEqual(finalParams.maxLineCurrentAmps ?? 0, 80.0, accuracy: 0.01)
        XCTAssertEqual(finalParams.controllerModelName, "VIT-X7280")
        XCTAssertEqual(finalParams.firmwareVersion, "V3.2.1")

        // Heartbeat summary reflects synced model, firmware, and autoSyncedSummary
        var summaryObs: [TelemetryObservation] = []
        for frag in hbFrags {
            summaryObs.append(contentsOf: driver.ingestNotification(data: frag, characteristicUUID: "FFE1", timestamp: Date(), uptime: 11.0))
        }
        XCTAssertEqual(summaryObs.count, 1)
        XCTAssertEqual(summaryObs[0].controllerSummary?.controllerModel, "VIT-X7280")
        XCTAssertEqual(summaryObs[0].controllerSummary?.firmwareVersion, "V3.2.1")
        XCTAssertNotNil(summaryObs[0].controllerSummary?.autoSyncedSummary)
        XCTAssertGreaterThan(summaryObs[0].controllerSummary?.validFrames ?? 0, 0)

        // requestReSyncAutoParams restarts MultiRead and re-emits even for identical values
        driver.requestReSyncAutoParams()
        let resyncPlan = driver.nextPollPlan(
            speedKmh: 25.0,
            powerWatts: 720.0,
            nowUptime: 11.30,
            connectedAtUptime: 9.9,
            lastRealtimeUptime: 11.0,
            lastWriteUptime: 11.05
        )
        XCTAssertEqual(resyncPlan.frames.count, 2)
        XCTAssertEqual([UInt8](resyncPlan.frames[1].data)[5], YanxinProtocol.cmdMultiRead)
        for frag in mrFrags {
            _ = driver.ingestNotification(data: frag, characteristicUUID: "FFE1", timestamp: Date(), uptime: 11.40)
        }
        XCTAssertEqual(collector.snapshot().count, 4)
    }

    func testMultiReadFailureFallsBackToSingleRegisterReads() throws {
        let driver = YanxinControllerDriver()
        let collector = AutoParamCollector()
        driver.onAutoParamsDiscovered = { collector.append($0) }

        _ = driver.initialHandshakeFrames()
        _ = driver.ingestNotification(data: YanxinTestFrameBuilder.handshakeReply(), characteristicUUID: "FFE1", timestamp: Date(), uptime: 10.0)
        for frag in YanxinTestFrameBuilder.heartbeatReply(busVoltageVolts: 60.0, busCurrentAmps: 5.0, motorSpeedRpm: 200) {
            _ = driver.ingestNotification(data: frag, characteristicUUID: "FFE1", timestamp: Date(), uptime: 10.1)
        }

        // Trigger MultiRead
        let mrPlan = driver.nextPollPlan(speedKmh: 15.0, powerWatts: 300.0, nowUptime: 10.40, connectedAtUptime: 9.9, lastRealtimeUptime: 10.1, lastWriteUptime: 10.15)
        XCTAssertEqual(mrPlan.frames.count, 2)
        XCTAssertEqual([UInt8](mrPlan.frames[1].data)[5], YanxinProtocol.cmdMultiRead)

        // Controller rejects MultiRead with error -> driver falls back to single reads in singleFallbackOrder
        let mrErr = YanxinTestFrameBuilder.errorReply(errCmd: YanxinProtocol.cmdMultiRead, errCode: YanxinProtocol.errCodeInvalidAddr)
        _ = driver.ingestNotification(data: mrErr, characteristicUUID: "FFE1", timestamp: Date(), uptime: 10.45)

        let expectedFallbackReads: [(addr: UInt16, value: UInt16)] = [
            (YanxinProtocol.regWheelCircumferenceMm, 1420), // 1.42m
            (YanxinProtocol.regGearRatioRaw, 480),          // 1.20
            (YanxinProtocol.regMotorPolePairs, 28),
            (YanxinProtocol.regRatedVoltage, 60),
            (YanxinProtocol.regMaxBusCurrentRaw, 650)       // 65.0A
        ]

        var t = 10.60
        for item in expectedFallbackReads {
            let plan = driver.nextPollPlan(
                speedKmh: 15.0,
                powerWatts: 300.0,
                nowUptime: t,
                connectedAtUptime: 9.9,
                lastRealtimeUptime: t - 0.1,
                lastWriteUptime: t - 0.10
            )
            XCTAssertEqual(plan.frames.count, 1)
            let b = [UInt8](plan.frames[0].data)
            XCTAssertEqual(b[5], YanxinProtocol.cmdRead)
            XCTAssertEqual(YanxinProtocol.u16LE(b, offset: 6), item.addr)

            let reply = YanxinTestFrameBuilder.readWordReply(address: item.addr, value: item.value)
            _ = driver.ingestNotification(data: reply, characteristicUUID: "FFE1", timestamp: Date(), uptime: t + 0.02)
            t += 0.16
        }

        // Next read after 5 single registers is regControllerModel (0xF800)
        let modelPlan = driver.nextPollPlan(
            speedKmh: 15.0,
            powerWatts: 300.0,
            nowUptime: t,
            connectedAtUptime: 9.9,
            lastRealtimeUptime: t - 0.1,
            lastWriteUptime: t - 0.10
        )
        XCTAssertEqual(modelPlan.frames.count, 1)
        XCTAssertEqual(YanxinProtocol.u16LE([UInt8](modelPlan.frames[0].data), offset: 6), YanxinProtocol.regControllerModel)

        let finalParams = try XCTUnwrap(collector.snapshot().last)
        XCTAssertEqual(finalParams.suggestedCircumferenceMeters ?? 0, 1.42, accuracy: 0.001)
        XCTAssertEqual(finalParams.gearRatio ?? 0, 1.20, accuracy: 0.001)
        XCTAssertEqual(finalParams.polePairs, 28)
        XCTAssertEqual(finalParams.ratedVoltageVolts ?? 0, 60.0, accuracy: 0.01)
        XCTAssertEqual(finalParams.maxLineCurrentAmps ?? 0, 65.0, accuracy: 0.01)
    }

    func testMultiReadTimeoutFallbackAndLegacyNoHandshakeMode() {
        let driver = YanxinControllerDriver()
        _ = driver.initialHandshakeFrames()

        // Direct heartbeat without prior handshake ACK locks legacy no-handshake mode
        var hbObs: [TelemetryObservation] = []
        for frag in YanxinTestFrameBuilder.heartbeatReply(busVoltageVolts: 60.0, busCurrentAmps: 10.0, motorSpeedRpm: 300) {
            hbObs.append(contentsOf: driver.ingestNotification(data: frag, characteristicUUID: "FFE1", timestamp: Date(), uptime: 10.0))
        }
        XCTAssertEqual(hbObs.count, 1)
        XCTAssertTrue(driver.isHandshakeCompleted)
        XCTAssertEqual(hbObs[0].controllerSummary?.protocolLabel, "雁鑫 (VIT 免握手)")

        // First MultiRead attempt at t=10.30
        let mr1 = driver.nextPollPlan(speedKmh: 20.0, powerWatts: 600.0, nowUptime: 10.30, connectedAtUptime: 9.5, lastRealtimeUptime: 10.0, lastWriteUptime: 10.05)
        XCTAssertEqual(mr1.frames.count, 2)
        XCTAssertEqual([UInt8](mr1.frames[1].data)[5], YanxinProtocol.cmdMultiRead)

        // After 0.90s timeout (t=11.25): retries MultiRead once
        let mr2 = driver.nextPollPlan(speedKmh: 20.0, powerWatts: 600.0, nowUptime: 11.25, connectedAtUptime: 9.5, lastRealtimeUptime: 11.0, lastWriteUptime: 11.00)
        XCTAssertEqual(mr2.frames.count, 2)
        XCTAssertEqual([UInt8](mr2.frames[1].data)[5], YanxinProtocol.cmdMultiRead)

        // After second 0.90s timeout (t=12.20): falls back to single Read of regWheelCircumferenceMm (16)
        let fb1 = driver.nextPollPlan(speedKmh: 20.0, powerWatts: 600.0, nowUptime: 12.20, connectedAtUptime: 9.5, lastRealtimeUptime: 11.9, lastWriteUptime: 11.95)
        XCTAssertEqual(fb1.frames.count, 2)
        let fbBytes = [UInt8](fb1.frames[1].data)
        XCTAssertEqual(fbBytes[5], YanxinProtocol.cmdRead)
        XCTAssertEqual(YanxinProtocol.u16LE(fbBytes, offset: 6), YanxinProtocol.regWheelCircumferenceMm)
    }

    // MARK: - 5. Write Mode Flip, Adaptive Polling, Capabilities & Profile Wiring

    func testWriteModeFlippedAdaptivePollingAndDriverMetadata() {
        let driver = YanxinControllerDriver()

        // Verify capabilities & linkProfile contract
        XCTAssertEqual(driver.pluginID, "controller.yanxin")
        XCTAssertEqual(driver.displayName, "雁鑫控制器")
        XCTAssertTrue(driver.capabilities.supportsAutoParamSync)
        XCTAssertFalse(driver.capabilities.usesPolePairsForSpeed)
        XCTAssertTrue(driver.capabilities.usesWheelGeometryForSpeed)
        XCTAssertTrue(driver.capabilities.supportsSpeedCalibrationFactor)
        XCTAssertEqual(driver.capabilities.passwordPolicy, .printableASCII4)
        XCTAssertTrue(driver.capabilities.usesRandomAddressPerBoot)
        XCTAssertEqual(driver.extraHandshakeGraceSeconds, 10.0, accuracy: 0.001)
        XCTAssertEqual(driver.minimumWriteModeProbeSeconds, 6.5, accuracy: 0.001)
        XCTAssertTrue(driver.supportsWriteModeAutoFlip)

        let lp = driver.linkProfile
        XCTAssertEqual(lp.serviceUUIDs, [YanxinProtocol.primaryServiceUUID])
        XCTAssertEqual(lp.notifyCharacteristicUUIDs, [YanxinProtocol.notifyFFE1UUID])
        XCTAssertEqual(lp.writeCharacteristicUUIDs, [YanxinProtocol.notifyFFE1UUID, YanxinProtocol.writeFFE2UUID])
        XCTAssertEqual(lp.additionalChannels.count, 3)
        XCTAssertTrue(lp.usesRandomAddressPerBoot)
        XCTAssertEqual(lp.silentWriteFlipTimeoutSeconds, 6.5, accuracy: 0.001)
        XCTAssertTrue(lp.excludedServiceUUIDs.allSatisfy { $0.hasPrefix("6E400001") })

        // Advance handshake probe, then simulate onWriteModeFlipped -> resets to probe 0 (modern cid=2)
        _ = driver.initialHandshakeFrames()
        _ = driver.nextPollPlan(speedKmh: nil, powerWatts: nil, nowUptime: 10.60, connectedAtUptime: 10.0, lastRealtimeUptime: nil, lastWriteUptime: 10.0)
        let replay = driver.onWriteModeFlipped(uptime: 16.5)
        XCTAssertEqual(replay.count, 1)
        let rb = [UInt8](replay[0].data)
        XCTAssertEqual(rb[5], YanxinProtocol.cmdHandshakeModern)
        XCTAssertEqual(rb[11], 0x02)
        XCTAssertFalse(driver.isHandshakeCompleted)

        // Complete handshake + receive heartbeat, then check adaptive polling (200ms active vs 400ms idle)
        _ = driver.ingestNotification(data: YanxinTestFrameBuilder.handshakeReply(), characteristicUUID: "FFE1", timestamp: Date(), uptime: 17.0)
        _ = driver.nextPollPlan(speedKmh: nil, powerWatts: nil, nowUptime: 17.05, connectedAtUptime: 16.5, lastRealtimeUptime: nil, lastWriteUptime: 16.5)
        for frag in YanxinTestFrameBuilder.heartbeatReply(busVoltageVolts: 72.0, busCurrentAmps: 0.0, motorSpeedRpm: 0, powerStageEnabled: false) {
            _ = driver.ingestNotification(data: frag, characteristicUUID: "FFE1", timestamp: Date(), uptime: 17.10)
        }
        // Exhaust meta reads so only heartbeat cadence is tested
        for frag in YanxinTestFrameBuilder.multiReadReply(values: [20, 1500, 400, 72, 800]) {
            _ = driver.ingestNotification(data: frag, characteristicUUID: "FFE1", timestamp: Date(), uptime: 17.15)
        }
        for frag in YanxinTestFrameBuilder.readStringReply(address: YanxinProtocol.regControllerModel, text: "VIT") {
            _ = driver.ingestNotification(data: frag, characteristicUUID: "FFE1", timestamp: Date(), uptime: 17.16)
        }
        for frag in YanxinTestFrameBuilder.readStringReply(address: YanxinProtocol.regFirmwareVersion, text: "1.0") {
            _ = driver.ingestNotification(data: frag, characteristicUUID: "FFE1", timestamp: Date(), uptime: 17.17)
        }

        // Idle (< 3 km/h): at +250ms NOT due; at +400ms DUE
        let idleWait = driver.nextPollPlan(speedKmh: 0.5, powerWatts: 0.0, nowUptime: 17.45, connectedAtUptime: 16.5, lastRealtimeUptime: 17.10, lastWriteUptime: 17.20)
        XCTAssertTrue(idleWait.frames.isEmpty)
        let idleDue = driver.nextPollPlan(speedKmh: 0.5, powerWatts: 0.0, nowUptime: 17.60, connectedAtUptime: 16.5, lastRealtimeUptime: 17.10, lastWriteUptime: 17.20)
        XCTAssertEqual(idleDue.frames.count, 1)
        XCTAssertEqual([UInt8](idleDue.frames[0].data)[5], YanxinProtocol.cmdHeartbeat)

        // Active (>= 3 km/h): at +200ms DUE
        let activeDue = driver.nextPollPlan(speedKmh: 15.0, powerWatts: 400.0, nowUptime: 17.80, connectedAtUptime: 16.5, lastRealtimeUptime: 17.60, lastWriteUptime: 17.60)
        XCTAssertEqual(activeDue.frames.count, 1)
        XCTAssertEqual([UInt8](activeDue.frames[0].data)[5], YanxinProtocol.cmdHeartbeat)

        // requiresSessionReconnect returns true on password change, false on calibration-only change
        let pOld = VehicleProfile(name: "Y", controllerPluginID: YanxinControllerDriver.pluginID)
        var pNew = pOld
        pNew.calibration.circumferenceMeters = 1.65
        XCTAssertFalse(driver.requiresSessionReconnect(from: pOld, oldSecret: "1234", to: pNew, newSecret: "1234"))
        XCTAssertTrue(driver.requiresSessionReconnect(from: pOld, oldSecret: "1234", to: pNew, newSecret: "5678"))
        XCTAssertTrue(driver.requiresSessionReconnect(from: pOld, oldSecret: nil, to: pNew, newSecret: "1234"))
    }

    // MARK: - 6. Non-Zero startIndex Data Slice Safety

    func testNonZeroStartIndexSlicesSafeAcrossAllEntryPoints() throws {
        let ack = YanxinTestFrameBuilder.handshakeReply()
        let slicedAck = (Data([0xDE, 0xAD]) + ack).dropFirst(2)
        XCTAssertNotEqual(slicedAck.startIndex, 0)
        XCTAssertTrue(YanxinProtocol.isValidWireFrame(slicedAck))

        var acc = YanxinFrameAccumulator()
        let (accMsgs, _) = acc.feed(slicedAck)
        XCTAssertEqual(accMsgs.count, 1)

        let hbFrags = YanxinTestFrameBuilder.heartbeatReply(busVoltageVolts: 72.0, busCurrentAmps: 12.0, motorSpeedRpm: 400, powerStageEnabled: true)
        let driver = YanxinControllerDriver()
        var obs: [TelemetryObservation] = []
        for frag in hbFrags {
            let sliced = (Data([0xAA, 0xBB, 0xCC]) + frag).dropFirst(3)
            XCTAssertNotEqual(sliced.startIndex, 0)
            obs.append(contentsOf: driver.ingestNotification(data: sliced, characteristicUUID: "FFE1", timestamp: Date(), uptime: 5.0))
        }
        XCTAssertEqual(obs.count, 1)
        XCTAssertEqual(obs[0].motorRPM, 400)

        let hbTx = YanxinProtocol.buildHeartbeatFrame(seq: 1, prevSeq: 0)
        let slicedTx = (Data([0x12, 0x34]) + hbTx).dropFirst(2)
        XCTAssertNotEqual(slicedTx.startIndex, 0)
        XCTAssertEqual(YanxinCommandGuardPolicy().validateOutbound(slicedTx, permission: .readOnlyTelemetry), .allowed)

        let mfgRaw = Data([0x01, 0x02, 0x56, 0x49, 0x54, 0x59, 0x58, 0x4D, 0x56]) // VIT + YXMV
        let slicedMfg = (Data([0xFF, 0xEE]) + mfgRaw).dropFirst(2)
        XCTAssertNotEqual(slicedMfg.startIndex, 0)
        XCTAssertTrue(YanxinProtocol.hasManufacturerSignature(slicedMfg))
        XCTAssertEqual(YanxinProtocol.detectCustomerID(fromManufacturerData: slicedMfg), 3)

        let cfgData = try XCTUnwrap(YanxinVehicleConfig(autoConnect: false, isAlwaysPowered: true).encodedData())
        let slicedCfg = (Data([0x55, 0x66]) + cfgData).dropFirst(2)
        XCTAssertNotEqual(slicedCfg.startIndex, 0)
        let decodedCfg = try XCTUnwrap(YanxinVehicleConfig.decode(from: slicedCfg))
        XCTAssertFalse(decodedCfg.autoConnect)
        XCTAssertTrue(decodedCfg.isAlwaysPowered)
    }

    // MARK: - 7. Fail-Closed CommandGuardPolicy Rejection Matrix

    func testCommandGuardPolicyFailClosedMatrix() {
        let guardPolicy = YanxinCommandGuardPolicy()

        let allowedFrames: [Data] = [
            YanxinProtocol.buildHandshakeFrame(password: "", customerId: 2, commandByte: YanxinProtocol.cmdHandshakeModern),
            YanxinProtocol.buildHandshakeFrame(password: "A9!z", customerId: 3, commandByte: YanxinProtocol.cmdHandshakeLegacy),
            YanxinProtocol.buildHeartbeatFrame(seq: 1, prevSeq: 0),
            YanxinProtocol.buildReadFrame(address: YanxinProtocol.regControllerModel),
            YanxinProtocol.buildMultiReadFrame(addresses: YanxinProtocol.autoReadParamAddresses)
        ]

        // All 5 strictly read-only commands allowed ONLY under .readOnlyTelemetry
        for frame in allowedFrames {
            XCTAssertEqual(guardPolicy.validateOutbound(frame, permission: .readOnlyTelemetry), .allowed)
            XCTAssertFalse(guardPolicy.validateOutbound(frame, permission: .whitelistedDisplayControl).isAllowed)
            XCTAssertFalse(guardPolicy.validateOutbound(frame, permission: .explicitUserPairing).isAllowed)
        }

        // Write / Execute / IAP / Error opcodes MUST be rejected even with valid CRC16/MODBUS!
        let forbiddenOpcodes: [UInt8] = [0x00, 0x02, 0x03, 0x06, 0x07, 0x08, 0x09, 0x0A, 0xFF]
        for opcode in forbiddenOpcodes {
            let dangerousFrame = YanxinTestFrameBuilder.makeCustomCommandFrame(cmd: opcode)
            for perm in [BLELinkPermission.readOnlyTelemetry, .whitelistedDisplayControl, .explicitUserPairing] {
                XCTAssertFalse(
                    guardPolicy.validateOutbound(dangerousFrame, permission: perm).isAllowed,
                    String(format: "Expected opcode 0x%02X to be rejected", opcode)
                )
            }
        }

        // Wrong deviceID rejected
        let wrongDevID = YanxinTestFrameBuilder.makeCustomCommandFrame(deviceID: 0x02, cmd: YanxinProtocol.cmdHeartbeat)
        XCTAssertFalse(guardPolicy.validateOutbound(wrongDevID, permission: .readOnlyTelemetry).isAllowed)

        // Corrupted CRC rejected
        var badCRCBytes = [UInt8](YanxinProtocol.buildHeartbeatFrame(seq: 1, prevSeq: 0))
        badCRCBytes[badCRCBytes.count - 1] ^= 0x01
        XCTAssertFalse(guardPolicy.validateOutbound(Data(badCRCBytes), permission: .readOnlyTelemetry).isAllowed)

        // Fragmented outbound frame rejected (prevents opcode smuggling across fragments)
        let longMulti: [UInt8] = [YanxinProtocol.deviceID, YanxinProtocol.cmdMultiRead] + [UInt8](repeating: 0x10, count: 20)
        let frags = YanxinProtocol.buildFrames(payload: longMulti, maxFragmentPayload: 18)
        XCTAssertEqual(frags.count, 2)
        XCTAssertFalse(guardPolicy.validateOutbound(frags[0], permission: .readOnlyTelemetry).isAllowed)
        XCTAssertFalse(guardPolicy.validateOutbound(frags[1], permission: .readOnlyTelemetry).isAllowed)

        // Truncated & malformed frames rejected
        XCTAssertFalse(guardPolicy.validateOutbound(Data(), permission: .readOnlyTelemetry).isAllowed)
        XCTAssertFalse(guardPolicy.validateOutbound(Data([0xAA, 0x06, 0x00, 0x31]), permission: .readOnlyTelemetry).isAllowed)
        let badReadLen = YanxinTestFrameBuilder.makeCustomCommandFrame(cmd: YanxinProtocol.cmdRead, tail: [0x10, 0x00])
        XCTAssertFalse(guardPolicy.validateOutbound(badReadLen, permission: .readOnlyTelemetry).isAllowed)
        let oddMultiRead = YanxinTestFrameBuilder.makeCustomCommandFrame(cmd: YanxinProtocol.cmdMultiRead, tail: [0x10, 0x00, 0x11])
        XCTAssertFalse(guardPolicy.validateOutbound(oddMultiRead, permission: .readOnlyTelemetry).isAllowed)
    }

    // MARK: - 8. matchConfidence Collision Rejection, Manufacturer Data & Customer Tags

    func testMatchConfidenceManufacturerTagsAndExclusions() {
        let driver = YanxinControllerDriver()
        let boundID = UUID()

        // Customer tag detection from VIT manufacturer data
        let vitYXZN = Data([UInt8]([0x00, 0x00]) + Array("VITYXZN".utf8))
        let vitYXAP = Data(Array("VIT_YXAP".utf8))
        let vitYXMV = Data(Array("VIT-YXMV".utf8))
        let vitSKFZ = Data(Array("VITSKFZ".utf8))
        let vitPlain = Data(Array("VIT0001".utf8))
        let nonVit = Data(Array("YXZN1234".utf8))

        XCTAssertEqual(YanxinProtocol.detectCustomerID(fromManufacturerData: vitYXZN), 2)
        XCTAssertEqual(YanxinProtocol.detectCustomerID(fromManufacturerData: vitYXAP), 2)
        XCTAssertEqual(YanxinProtocol.detectCustomerID(fromManufacturerData: vitYXMV), 3)
        XCTAssertEqual(YanxinProtocol.detectCustomerID(fromManufacturerData: vitSKFZ), 4)
        XCTAssertEqual(YanxinProtocol.detectCustomerID(fromManufacturerData: vitPlain), 0)
        XCTAssertNil(YanxinProtocol.detectCustomerID(fromManufacturerData: nonVit))

        // 6E400001* restricted UART -> 0 even when bound, named VITMC1234, with VIT mfg data
        let nus = BLEDiscoveredPeripheral(
            id: boundID,
            name: "VITMC1234",
            rssi: -45,
            advertisedServiceUUIDs: ["6E400001-B5A3-F393-E0A9-E50E24DCCA9E"],
            manufacturerData: vitYXZN
        )
        XCTAssertEqual(driver.matchConfidence(for: nus, boundPeripheralID: boundID), 0)

        // Excluded names -> 0 even when bound
        for excluded in ["Ninebot-F90", "Segway-GT2", "Fardriver-ND72360", "FD-72360", "LINGBO-72182", "LB260MAX", "SUNIU-01", "APT-96600", "AUSI-01", "BST-01", "JK-B2A24S", "ANT-BMS", "DALY-BMS", "JBD-SP24", "TIANPWR-16S", "YYBMS-01", "AirPods"] {
            let p = BLEDiscoveredPeripheral(id: boundID, name: excluded, rssi: -50, advertisedServiceUUIDs: ["FFE0"])
            XCTAssertEqual(driver.matchConfidence(for: p, boundPeripheralID: boundID), 0, "Expected 0 for excluded \(excluded)")
        }

        // Bound peripheral -> 100
        let bound = BLEDiscoveredPeripheral(id: boundID, name: "MyScooter", rssi: -50, advertisedServiceUUIDs: ["FFE0"])
        XCTAssertEqual(driver.matchConfidence(for: bound, boundPeripheralID: boundID), 100)

        // Unbound VIT manufacturer signature -> 95
        let vitMfgDevice = BLEDiscoveredPeripheral(id: UUID(), name: "BT05", rssi: -50, advertisedServiceUUIDs: ["FFE0"], manufacturerData: vitYXZN)
        XCTAssertEqual(driver.matchConfidence(for: vitMfgDevice, boundPeripheralID: nil), 95)

        // Official Yanxin name patterns -> 85
        for validName in ["VITMC2026", "X12", "X72A", "X72AB_01", "Y500-PRO", "YX8888", "BLE_VIT01", "YANXIN_01", "雁鑫01"] {
            let p = BLEDiscoveredPeripheral(id: UUID(), name: validName, rssi: -55, advertisedServiceUUIDs: ["FFE0"])
            XCTAssertEqual(driver.matchConfidence(for: p, boundPeripheralID: nil), 85, "Expected 85 for \(validName)")
        }

        // LocalName fallback -> 85
        let localOnly = BLEDiscoveredPeripheral(id: UUID(), name: "", rssi: -55, advertisedServiceUUIDs: ["FFE0"], localName: "VITMC99")
        XCTAssertEqual(driver.matchConfidence(for: localOnly, boundPeripheralID: nil), 85)

        // Generic/unnamed FFE0 or invalid patterns -> 0
        for rejectedName in ["", "BT05", "HC-08", "VITMC_ABC", "X12ABC", "X12A+1", "X1234567890123456"] {
            let p = BLEDiscoveredPeripheral(id: UUID(), name: rejectedName, rssi: -50, advertisedServiceUUIDs: ["FFE0"])
            XCTAssertEqual(driver.matchConfidence(for: p, boundPeripheralID: nil), 0, "Expected 0 for \(rejectedName)")
        }
    }

    // MARK: - 9. Lossy Config & Always-Powered Motion Evidence

    func testLossyConfigNeverPersistsPasswordAndAlwaysPoweredEvidence() throws {
        let messyJSON = #"{"autoConnect":false,"isAlwaysPowered":true,"password":"1234","yanxinPassword":"ABCD","whitelistedNameKeywords":["  vitcustom ","","vitcustom"]}"#
        let decoded = try JSONDecoder().decode(YanxinVehicleConfig.self, from: Data(messyJSON.utf8))
        XCTAssertFalse(decoded.autoConnect)
        XCTAssertTrue(decoded.isAlwaysPowered)
        XCTAssertEqual(decoded.whitelistedNameKeywords, ["VITCUSTOM"])

        let encodedText = String(decoding: try XCTUnwrap(decoded.encodedData()), as: UTF8.self)
        XCTAssertFalse(encodedText.contains("1234"))
        XCTAssertFalse(encodedText.contains("ABCD"))
        XCTAssertFalse(encodedText.contains("password"))

        // Always-powered mode: standstill -> .motionDerived .off; moving -> .motionDerived .on
        var profile = VehicleProfile(name: "AlwaysPowered", controllerPluginID: YanxinControllerDriver.pluginID)
        profile.pluginConfigs[YanxinControllerDriver.pluginID] = decoded.encodedData()
        let driver = YanxinControllerDriver()
        driver.configure(profile: profile, secret: nil)
        XCTAssertFalse(driver.autoConnectEnabled)
        XCTAssertTrue(driver.linkProfile.isAlwaysPowered)

        var idleObs: [TelemetryObservation] = []
        for frag in YanxinTestFrameBuilder.heartbeatReply(busVoltageVolts: 72.0, busCurrentAmps: 0.0, motorSpeedRpm: 0, powerStageEnabled: false) {
            idleObs.append(contentsOf: driver.ingestNotification(data: frag, characteristicUUID: "FFE1", timestamp: Date(), uptime: 1.0))
        }
        XCTAssertEqual(idleObs.count, 1)
        XCTAssertEqual(idleObs[0].powerEvidence?.tier, .motionDerived)
        XCTAssertEqual(idleObs[0].powerEvidence?.state, .off)

        var movingObs: [TelemetryObservation] = []
        for frag in YanxinTestFrameBuilder.heartbeatReply(busVoltageVolts: 72.0, busCurrentAmps: 15.0, motorSpeedRpm: 350, powerStageEnabled: true) {
            movingObs.append(contentsOf: driver.ingestNotification(data: frag, characteristicUUID: "FFE1", timestamp: Date(), uptime: 2.0))
        }
        XCTAssertEqual(movingObs.count, 1)
        XCTAssertEqual(movingObs[0].powerEvidence?.tier, .motionDerived)
        XCTAssertEqual(movingObs[0].powerEvidence?.state, .on)
    }

    // MARK: - 10. Deterministic 10,000-Iteration Fuzz Test

    func testYanxinParser10000IterationFuzzNeverCrashes() {
        var prng = SeededPRNG(seed: 0x5941_4E58_494E_5649) // "YANXINVI"
        var acc = YanxinFrameAccumulator()
        let driver = YanxinControllerDriver()
        let guardPolicy = YanxinCommandGuardPolicy()
        let baseHb = YanxinTestFrameBuilder.heartbeatReply(
            busVoltageVolts: 72.5,
            busCurrentAmps: 20.0,
            motorSpeedRpm: 450,
            phaseCurrentAmps: 60.0,
            powerStageEnabled: true
        )

        for idx in 0..<10_000 {
            let mode = idx % 6
            let rawData: Data
            if mode == 0 {
                let bytes = prng.nextBytes(count: prng.nextInt(48) + 1)
                rawData = Data(bytes).dropFirst(prng.nextInt(min(4, bytes.count)))
            } else if mode == 1 {
                var bytes: [UInt8] = [0xAA, UInt8(prng.nextInt(256)), UInt8(prng.nextInt(4)), UInt8(prng.nextInt(256))]
                bytes.append(contentsOf: prng.nextBytes(count: prng.nextInt(32)))
                rawData = Data(bytes)
            } else if mode == 2 {
                // Valid CRC frame with arbitrary payload
                let payload = prng.nextBytes(count: prng.nextInt(42) + 1)
                let frags = YanxinProtocol.buildFrames(payload: payload, maxFragmentPayload: 18)
                let combined = frags.reduce(Data(), +)
                rawData = (Data([0xDE, 0xAD]) + combined).dropFirst(2)
            } else if mode == 3 {
                // Mutated heartbeat fragment stream
                var combined = baseHb.reduce([UInt8]()) { $0 + [UInt8]($1) }
                if !combined.isEmpty {
                    combined[prng.nextInt(combined.count)] ^= UInt8(1 + prng.nextInt(255))
                }
                let cut = prng.nextInt(combined.count + 1)
                rawData = Data(combined.prefix(cut))
            } else if mode == 4 {
                // Coalesced frames with garbage
                var bytes = prng.nextBytes(count: prng.nextInt(8))
                for frag in baseHb {
                    bytes.append(contentsOf: [UInt8](frag))
                }
                bytes.append(contentsOf: prng.nextBytes(count: prng.nextInt(8)))
                let sliceStart = prng.nextInt(min(5, bytes.count + 1))
                rawData = Data(bytes).dropFirst(sliceStart)
            } else {
                // Valid CRC command with random opcode to fuzz guard policy & message parser
                let payload = [UInt8(prng.nextInt(3)), UInt8(prng.nextInt(32))] + prng.nextBytes(count: prng.nextInt(16))
                let frame = YanxinProtocol.buildFrames(payload: payload, maxFragmentPayload: 18).first ?? Data()
                rawData = (Data([0x77]) + frame).dropFirst(1)
            }

            _ = YanxinProtocol.isValidWireFrame(rawData)
            _ = YanxinProtocol.hasManufacturerSignature(rawData)
            _ = YanxinProtocol.detectCustomerID(fromManufacturerData: rawData)
            _ = guardPolicy.validateOutbound(rawData, permission: .readOnlyTelemetry)

            let (msgs, _) = acc.feed(rawData)
            for msg in msgs {
                _ = YanxinProtocol.parseMessage(msg)
            }

            let observations = driver.ingestNotification(
                data: rawData,
                characteristicUUID: "FFE1",
                timestamp: Date(),
                uptime: Double(idx) * 0.01
            )
            for obs in observations {
                if let speed = obs.speedKmh {
                    XCTAssertTrue(speed.isFinite && speed >= 0.0 && speed <= 350.0)
                }
                if let power = obs.powerWatts {
                    XCTAssertTrue(power.isFinite)
                }
            }

            if idx % 500 == 0 {
                acc.reset(clearStats: false)
                driver.resetSession()
            }
        }
    }
}
