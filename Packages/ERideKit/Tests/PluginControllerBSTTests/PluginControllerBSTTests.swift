// SPDX-License-Identifier: GPL-3.0-or-later
// Deterministic offline unit, capture-replay, security, slice-safety, and 10,000-iteration fuzz tests
// for PluginControllerBST.

import ERideDomain
import Foundation
import XCTest
@testable import PluginControllerBST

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

final class PluginControllerBSTTests: XCTestCase {
    // Real captured hardware frames (btsnoop_hci.log cross-checked against video capture):
    // #7950: moving (RPM 633.894, speed 47.034 km/h, 78.475 V, 7.245 A, phase 5.625 A, MOS 16 C)
    private let golden7950Hex =
        "55e00200000030b28d93013c791e441ff39c4282d6e74044fcb3400000000000008041000000000a37a63f0000000000000100c2223c423d"

    // #5797: standstill split across 2 ATT notifications
    private let captured5797Chunks = [
        "55e00200000030f68726f500000000d6629d420000000000000000000000000000804100000000a8ad5f3f000000000000010000",
        "000000cb"
    ]

    // #8445: high-speed moving (85.713 km/h) split across 2 ATT notifications
    private let captured8445Chunks = [
        "55e00200000030b7a6cf2dce549044f4f79c42f935c7407aa41442000000000000804100000000336ec73f00",
        "00000000000100236dab420e"
    ]

    // #8436: high bus current (17.413 A) & phase current (37.028 A)
    private let captured8436Hex =
        "55e0020000003051b5085ba0b78c4478709c42794d8b41791c14420000000000008041000000009499c03f00000000000001002016a74247"

    // #7308: standstill with real hardware subnormal float residuals (rpm bits 0x0000001e, speed bits 0x00000002)
    private let captured7308DenormalHex =
        "55e0020000003095aa575f1e000000b4539d42000000000000000000000000000080410000000023b85f3f0000000000000100020000009d"

    // #7304: ATT-split standstill with real hardware subnormal float residuals (rpm 0x0005391a, speed 0x00006a46)
    private let captured7304SplitDenormalChunks = [
        "55e002000000301d6a92591a390500c9579d420000000000000000000000000000804100",
        "000000c0a05f3f0000000000000100466a0000a0"
    ]

    // MARK: - Golden Hardware Capture Replay

    func testCapturedGoldenSample7950DecodesAllConfirmedFieldsAndLeavesUnknownsNil() throws {
        let frame = try XCTUnwrap(BSTProtocol.data(fromHex: golden7950Hex))
        XCTAssertEqual(frame.count, 56)
        XCTAssertTrue(BSTProtocol.isValidReplyFrame(frame))

        let driver = BSTControllerDriver()
        let timestamp = Date(timeIntervalSince1970: 1_700_000_000)
        let obsList = driver.ingestNotification(
            data: frame,
            characteristicUUID: BSTProtocol.notifyCharacteristicUUIDString,
            timestamp: timestamp,
            uptime: 10.0
        )

        XCTAssertEqual(obsList.count, 1)
        let obs = try XCTUnwrap(obsList.first)
        XCTAssertEqual(obs.origin.domain, .controller)
        XCTAssertEqual(obs.origin.pluginID, BSTControllerDriver.pluginID)
        XCTAssertEqual(obs.origin.displayLabel, "蓝石控制器")
        XCTAssertEqual(obs.observedUptime, 10.0, accuracy: 1e-9)
        XCTAssertEqual(obs.motorRPM, 634)
        XCTAssertEqual(try XCTUnwrap(driver.lastRealtimeSample?.motorRpm), 633.894287109375, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(obs.speedKmh), 47.03394317626953, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(obs.busVoltageVolts), 78.47484588623047, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(obs.batteryVoltageVolts), 78.47484588623047, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(obs.lineCurrentAmps), 7.244935035705566, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(obs.phaseCurrentAmps), 5.624544143676758, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(obs.powerWatts), 78.47484588623047 * 7.244935035705566, accuracy: 1e-4)
        XCTAssertEqual(try XCTUnwrap(obs.controllerTempC), 16.0, accuracy: 1e-6)

        // Unconfirmed / unknown hardware fields MUST stay nil
        XCTAssertNil(obs.motorTempC)
        XCTAssertNil(obs.batteryPercent)
        XCTAssertNil(obs.controllerGear)
        XCTAssertNil(obs.controllerFaultFlags)
        XCTAssertNil(obs.controllerSummary?.brakeActive)
        XCTAssertNil(obs.controllerSummary?.faultSummary)
        XCTAssertEqual(obs.controllerSummary?.hasFault, false)

        // Controller summary & power evidence
        XCTAssertEqual(obs.controllerSummary?.protocolLabel, "蓝石 (SUM8/CRC32)")
        XCTAssertEqual(obs.controllerSummary?.validFrames, 1)
        XCTAssertEqual(obs.controllerSummary?.checksumErrors, 0)
        XCTAssertFalse((obs.controllerSummary?.rawFrameHex ?? "").isEmpty)
        XCTAssertEqual(obs.powerEvidence?.tier, .ignitionSwitched)
        XCTAssertEqual(obs.powerEvidence?.state, .on)
        XCTAssertEqual(driver.frameStats.validFrames, 1)
        XCTAssertEqual(driver.frameStats.checksumErrors, 0)
    }

    func testAdditionalRealCapturedSamplesIncludingATTSplitsAndHardwareDenormals() throws {
        let driver = BSTControllerDriver()
        let ts = Date(timeIntervalSince1970: 1_700_000_010)

        // #5797 split standstill
        let c5797_0 = try XCTUnwrap(BSTProtocol.data(fromHex: captured5797Chunks[0]))
        let c5797_1 = try XCTUnwrap(BSTProtocol.data(fromHex: captured5797Chunks[1]))
        XCTAssertTrue(driver.ingestNotification(data: c5797_0, characteristicUUID: BSTProtocol.notifyCharacteristicUUIDString, timestamp: ts, uptime: 1.0).isEmpty)
        let obs5797 = driver.ingestNotification(data: c5797_1, characteristicUUID: BSTProtocol.notifyCharacteristicUUIDString, timestamp: ts, uptime: 1.05)
        XCTAssertEqual(obs5797.count, 1)
        XCTAssertEqual(obs5797[0].motorRPM, 0)
        XCTAssertEqual(try XCTUnwrap(obs5797[0].speedKmh), 0.0, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(obs5797[0].busVoltageVolts), 78.69303894042969, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(obs5797[0].controllerTempC), 16.0, accuracy: 1e-6)

        // #8445 split high speed
        let c8445_0 = try XCTUnwrap(BSTProtocol.data(fromHex: captured8445Chunks[0]))
        let c8445_1 = try XCTUnwrap(BSTProtocol.data(fromHex: captured8445Chunks[1]))
        XCTAssertTrue(driver.ingestNotification(data: c8445_0, characteristicUUID: BSTProtocol.notifyCharacteristicUUIDString, timestamp: ts, uptime: 2.0).isEmpty)
        let obs8445 = driver.ingestNotification(data: c8445_1, characteristicUUID: BSTProtocol.notifyCharacteristicUUIDString, timestamp: ts, uptime: 2.05)
        XCTAssertEqual(obs8445.count, 1)
        XCTAssertEqual(obs8445[0].motorRPM, 1155)
        XCTAssertEqual(try XCTUnwrap(obs8445[0].speedKmh), 85.7131576538086, accuracy: 1e-5)
        XCTAssertEqual(try XCTUnwrap(obs8445[0].phaseCurrentAmps), 37.160621643066406, accuracy: 1e-5)

        // #8436 high bus current
        let f8436 = try XCTUnwrap(BSTProtocol.data(fromHex: captured8436Hex))
        let obs8436 = driver.ingestNotification(data: f8436, characteristicUUID: BSTProtocol.notifyCharacteristicUUIDString, timestamp: ts, uptime: 3.0)
        XCTAssertEqual(obs8436.count, 1)
        XCTAssertEqual(try XCTUnwrap(obs8436[0].lineCurrentAmps), 17.41282844543457, accuracy: 1e-5)
        XCTAssertEqual(try XCTUnwrap(obs8436[0].busVoltageVolts), 78.21966552734375, accuracy: 1e-5)

        // #7308 real hardware denormal float residuals zeroed
        let f7308 = try XCTUnwrap(BSTProtocol.data(fromHex: captured7308DenormalHex))
        let obs7308 = driver.ingestNotification(data: f7308, characteristicUUID: BSTProtocol.notifyCharacteristicUUIDString, timestamp: ts, uptime: 4.0)
        XCTAssertEqual(obs7308.count, 1)
        XCTAssertEqual(obs7308[0].motorRPM, 0)
        XCTAssertEqual(try XCTUnwrap(obs7308[0].speedKmh), 0.0, accuracy: 0.0)
        XCTAssertEqual(try XCTUnwrap(obs7308[0].busVoltageVolts), 78.66348266601562, accuracy: 1e-5)

        // #7304 split real hardware denormal float residuals zeroed
        let c7304_0 = try XCTUnwrap(BSTProtocol.data(fromHex: captured7304SplitDenormalChunks[0]))
        let c7304_1 = try XCTUnwrap(BSTProtocol.data(fromHex: captured7304SplitDenormalChunks[1]))
        XCTAssertTrue(driver.ingestNotification(data: c7304_0, characteristicUUID: BSTProtocol.notifyCharacteristicUUIDString, timestamp: ts, uptime: 5.0).isEmpty)
        let obs7304 = driver.ingestNotification(data: c7304_1, characteristicUUID: BSTProtocol.notifyCharacteristicUUIDString, timestamp: ts, uptime: 5.05)
        XCTAssertEqual(obs7304.count, 1)
        XCTAssertEqual(obs7304[0].motorRPM, 0)
        XCTAssertEqual(try XCTUnwrap(obs7304[0].speedKmh), 0.0, accuracy: 0.0)
        XCTAssertEqual(driver.frameStats.validFrames, 5)
        XCTAssertEqual(driver.frameStats.checksumErrors, 0)
        XCTAssertEqual(driver.totalDroppedBytes, 0)
    }

    // MARK: - ATT Fragmentation, Coalescing & Non-Zero Padding SUM8

    func testEveryATTSplitBoundaryByteByByteCoalescingAndNonZeroPaddingSUM8() throws {
        let golden = try XCTUnwrap(BSTProtocol.data(fromHex: golden7950Hex))
        let ackNonZeroPad = makeReplyFrame(
            payload: BSTProtocol.handshakeAckPayload,
            family: BSTProtocol.replyFamilyHandshake,
            kind: BSTProtocol.replyKindHandshake,
            paddingByte: 0xA7
        )
        XCTAssertEqual(ackNonZeroPad.count, 16)
        XCTAssertTrue(BSTProtocol.isValidReplyFrame(ackNonZeroPad))

        // Every single 2-chunk split boundary
        for split in 1..<golden.count {
            let driver = BSTControllerDriver()
            let first = driver.ingestNotification(
                data: Data(golden.prefix(split)),
                characteristicUUID: BSTProtocol.notifyCharacteristicUUIDString,
                timestamp: Date(timeIntervalSince1970: 100),
                uptime: 10.0
            )
            XCTAssertTrue(first.isEmpty, "split \(split) should not emit early")

            let second = driver.ingestNotification(
                data: Data(golden.dropFirst(split)),
                characteristicUUID: BSTProtocol.notifyCharacteristicUUIDString,
                timestamp: Date(timeIntervalSince1970: 101),
                uptime: 10.1
            )
            XCTAssertEqual(second.count, 1, "split \(split) should emit exactly one observation")
            XCTAssertEqual(try XCTUnwrap(second.first?.speedKmh), 47.03394317626953, accuracy: 1e-6)
            XCTAssertEqual(driver.totalDroppedBytes, 0)
        }

        // Byte-by-byte delivery
        let byteDriver = BSTControllerDriver()
        let goldenBytes = [UInt8](golden)
        var emitted: [TelemetryObservation] = []
        for byte in goldenBytes {
            emitted.append(contentsOf: byteDriver.ingestNotification(
                data: Data([byte]),
                characteristicUUID: BSTProtocol.notifyCharacteristicUUIDString,
                timestamp: Date(timeIntervalSince1970: 200),
                uptime: 20.0
            ))
        }
        XCTAssertEqual(emitted.count, 1)
        XCTAssertEqual(try XCTUnwrap(emitted.first?.speedKmh), 47.03394317626953, accuracy: 1e-6)

        // Coalesced multi-frame chunk (ACK + golden + golden)
        var acc = BSTFrameAccumulator()
        var combined = Data()
        combined.append(ackNonZeroPad)
        combined.append(golden)
        combined.append(golden)
        let fed = acc.feed(combined)
        XCTAssertEqual(fed.frames.count, 3)
        XCTAssertEqual(fed.droppedBytes, 0)
        XCTAssertEqual(fed.outerChecksumErrors, 0)
    }

    // MARK: - Bad Outer SUM8, Overflow Resync & Bad Inner CRC32

    func testBadOuterSUM8GarbageResyncAndAccumulatorOverflow() throws {
        let golden = try XCTUnwrap(BSTProtocol.data(fromHex: golden7950Hex))
        var badSumBytes = [UInt8](golden)
        badSumBytes[badSumBytes.count - 1] ^= 0x01
        let garbage: [UInt8] = [0x00, 0x55, 0x70, 0x04, 0x55, 0xFF, 0x00, 0x00, 0x00]

        var stream = Data(garbage)
        stream.append(contentsOf: badSumBytes)
        stream.append(golden)

        var acc = BSTFrameAccumulator()
        let fed = acc.feed(stream)
        XCTAssertEqual(fed.frames.count, 1)
        XCTAssertEqual(fed.frames[0], [UInt8](golden))
        XCTAssertEqual(fed.droppedBytes, garbage.count + badSumBytes.count)
        XCTAssertGreaterThanOrEqual(fed.outerChecksumErrors, 1)

        // Overflow recovery when chunk exceeds bounded capacity (minimumCapacity = 263)
        var smallAcc = BSTFrameAccumulator(maxBufferBytes: 1)
        XCTAssertEqual(smallAcc.capacity, BSTFrameAccumulator.minimumCapacity)
        var overflowData = Data(repeating: 0x00, count: 5000)
        overflowData.append(golden)
        let overflowFed = smallAcc.feed(overflowData)
        XCTAssertEqual(overflowFed.frames.count, 1)
        XCTAssertEqual(overflowFed.frames[0], [UInt8](golden))
        XCTAssertEqual(overflowFed.droppedBytes, 5000)

        // Empty chunk & malformed header checks
        let emptyFed = acc.feed(Data())
        XCTAssertTrue(emptyFed.frames.isEmpty)
        XCTAssertEqual(emptyFed.droppedBytes, 0)
        XCTAssertFalse(BSTProtocol.isValidReplyFrame([0x55]))
        XCTAssertFalse(BSTProtocol.isReplyHeader([UInt8](golden), offset: -1))
        XCTAssertFalse(BSTProtocol.isValidReplyFrame([UInt8](golden) + [0x00]))
    }

    func testBadInnerCRC32WithValidOuterSUM8IsRejectedWithoutClobberingExistingTelemetry() throws {
        let golden = try XCTUnwrap(BSTProtocol.data(fromHex: golden7950Hex))
        let driver = BSTControllerDriver()
        let first = driver.ingestNotification(
            data: golden,
            characteristicUUID: BSTProtocol.notifyCharacteristicUUIDString,
            timestamp: Date(timeIntervalSince1970: 100),
            uptime: 10.0
        )
        XCTAssertEqual(first.count, 1)
        let savedSample = try XCTUnwrap(driver.lastRealtimeSample)

        var badCRC = [UInt8](golden)
        badCRC[BSTProtocol.headerLength + 12] ^= 0x01
        badCRC[badCRC.count - 1] = BSTProtocol.sum8(badCRC, length: badCRC.count - 1)
        XCTAssertTrue(BSTProtocol.isValidReplyFrame(badCRC))
        XCTAssertEqual(BSTProtocol.decodeFrame(badCRC), .invalidInnerCRC)

        let rejected = driver.ingestNotification(
            data: Data(badCRC),
            characteristicUUID: BSTProtocol.notifyCharacteristicUUIDString,
            timestamp: Date(timeIntervalSince1970: 200),
            uptime: 20.0
        )
        XCTAssertTrue(rejected.isEmpty)
        XCTAssertEqual(driver.lastRealtimeSample, savedSample)
        XCTAssertEqual(driver.frameStats.validFrames, 1)
        XCTAssertEqual(driver.frameStats.checksumErrors, 1)
        XCTAssertEqual(driver.totalDroppedBytes, badCRC.count)

        // Subsequent valid frame still decodes cleanly
        let recovered = driver.ingestNotification(
            data: golden,
            characteristicUUID: BSTProtocol.notifyCharacteristicUUIDString,
            timestamp: Date(timeIntervalSince1970: 210),
            uptime: 21.0
        )
        XCTAssertEqual(recovered.count, 1)
        XCTAssertEqual(recovered[0].controllerSummary?.validFrames, 2)
        XCTAssertEqual(recovered[0].controllerSummary?.checksumErrors, 1)
    }

    // MARK: - Denormal Float Zeroing, Signed Regen & Atomic Range Rejection

    func testSyntheticDenormalFloatZeroingAndUnknownWordsStayNil() throws {
        let frame = try makeModifiedGoldenFrame { payload in
            writeUInt32LE(&payload, offset: 4, value: 30)          // subnormal +30 ULP -> 0.0
            writeUInt32LE(&payload, offset: 44, value: 0x8000_0002) // negative subnormal -> 0.0
            writeUInt32LE(&payload, offset: 12, value: 0x8000_0000) // -0.0 -> 0.0
            // Populate unknown/unconfirmed offsets with non-zero bits to ensure they are ignored
            writeUInt32LE(&payload, offset: 20, value: 123)
            writeUInt32LE(&payload, offset: 28, value: 0xFFFF)
            writeUInt32LE(&payload, offset: 36, value: 1)
            writeUInt32LE(&payload, offset: 40, value: 3)
        }
        let driver = BSTControllerDriver()
        let obsList = driver.ingestNotification(
            data: frame,
            characteristicUUID: BSTProtocol.notifyCharacteristicUUIDString,
            timestamp: Date(timeIntervalSince1970: 100),
            uptime: 10.0
        )
        XCTAssertEqual(obsList.count, 1)
        let obs = obsList[0]
        XCTAssertEqual(obs.motorRPM, 0)
        XCTAssertEqual(try XCTUnwrap(obs.speedKmh), 0.0, accuracy: 0.0)
        XCTAssertEqual(try XCTUnwrap(obs.lineCurrentAmps), 0.0, accuracy: 0.0)
        XCTAssertNil(obs.controllerGear)
        XCTAssertNil(obs.controllerFaultFlags)
        XCTAssertNil(obs.motorTempC)
        XCTAssertNil(obs.batteryPercent)
        XCTAssertNil(obs.controllerSummary?.brakeActive)
    }

    func testNegativeBusCurrentPreservesSignedPowerAndPhaseCurrentUsesAbs() throws {
        let frame = try makeModifiedGoldenFrame { payload in
            writeFloatLE(&payload, offset: 12, value: -12.5)
            writeFloatLE(&payload, offset: 16, value: -20.25)
        }
        let driver = BSTControllerDriver()
        let obs = try XCTUnwrap(driver.ingestNotification(
            data: frame,
            characteristicUUID: BSTProtocol.notifyCharacteristicUUIDString,
            timestamp: Date(timeIntervalSince1970: 100),
            uptime: 10.0
        ).first)
        let volts = try XCTUnwrap(obs.busVoltageVolts)
        XCTAssertEqual(try XCTUnwrap(obs.lineCurrentAmps), -12.5, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(obs.phaseCurrentAmps), 20.25, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(obs.powerWatts), volts * -12.5, accuracy: 1e-4)
    }

    func testNonFiniteAndOutOfBoundsFieldsTriggerAtomicWholeFrameRejection() throws {
        let golden = try XCTUnwrap(BSTProtocol.data(fromHex: golden7950Hex))
        let invalidCases: [(offset: Int, value: Float, label: String)] = [
            (4, .nan, "rpm NaN"),
            (4, -0.1, "rpm negative"),
            (4, 25_001.0, "rpm > 25000"),
            (8, .infinity, "volts +Inf"),
            (8, 9.9, "volts < 10"),
            (8, 320.1, "volts > 320"),
            (12, -.infinity, "amps -Inf"),
            (12, -1_500.1, "amps < -1500"),
            (12, 1_500.1, "amps > 1500"),
            (16, -3_200.1, "phaseAmps < -3200"),
            (16, 3_200.1, "phaseAmps > 3200"),
            (24, .nan, "mosTemp NaN"),
            (24, -50.1, "mosTemp < -50"),
            (24, 220.1, "mosTemp > 220"),
            (44, -0.1, "speedKmh < 0"),
            (44, 350.1, "speedKmh > 350")
        ]

        for testCase in invalidCases {
            let driver = BSTControllerDriver()
            let baseline = driver.ingestNotification(
                data: golden,
                characteristicUUID: BSTProtocol.notifyCharacteristicUUIDString,
                timestamp: Date(timeIntervalSince1970: 100),
                uptime: 10.0
            )
            XCTAssertEqual(baseline.count, 1)
            let baselineSample = driver.lastRealtimeSample

            let badFrame = try makeModifiedGoldenFrame { payload in
                writeFloatLE(&payload, offset: testCase.offset, value: testCase.value)
            }
            XCTAssertEqual(BSTProtocol.decodeFrame(badFrame), .invalidFieldValues, testCase.label)

            let rejected = driver.ingestNotification(
                data: badFrame,
                characteristicUUID: BSTProtocol.notifyCharacteristicUUIDString,
                timestamp: Date(timeIntervalSince1970: 200),
                uptime: 20.0
            )
            XCTAssertTrue(rejected.isEmpty, "Expected atomic rejection for \(testCase.label)")
            XCTAssertEqual(driver.lastRealtimeSample, baselineSample, testCase.label)
            XCTAssertEqual(driver.frameStats.validFrames, 1, testCase.label)
            XCTAssertEqual(driver.frameStats.checksumErrors, 1, testCase.label)
        }
    }

    // MARK: - Handshake ACK, 2s Retry & Polling Cadence

    func testHandshakeACKDoesNotEmitLiveTelemetryOrSuppressRetry() throws {
        let driver = BSTControllerDriver()
        let ack = makeReplyFrame(
            payload: BSTProtocol.handshakeAckPayload,
            family: BSTProtocol.replyFamilyHandshake,
            kind: BSTProtocol.replyKindHandshake,
            paddingByte: 0x42
        )

        let ackObsList = driver.ingestNotification(
            data: ack,
            characteristicUUID: BSTProtocol.notifyCharacteristicUUIDString,
            timestamp: Date(timeIntervalSince1970: 100),
            uptime: 10.2
        )
        // Counts as diagnostic valid frame, MUST NOT emit live telemetry (speed/rpm/voltage/current/power/powerEvidence all nil)
        XCTAssertEqual(driver.frameStats.validFrames, 1)
        XCTAssertEqual(driver.frameStats.checksumErrors, 0)
        XCTAssertNil(driver.lastRealtimeSample)
        XCTAssertEqual(ackObsList.count, 1)
        let ackObs = ackObsList[0]
        XCTAssertNil(ackObs.speedKmh)
        XCTAssertNil(ackObs.motorRPM)
        XCTAssertNil(ackObs.busVoltageVolts)
        XCTAssertNil(ackObs.batteryVoltageVolts)
        XCTAssertNil(ackObs.lineCurrentAmps)
        XCTAssertNil(ackObs.phaseCurrentAmps)
        XCTAssertNil(ackObs.powerWatts)
        XCTAssertNil(ackObs.controllerTempC)
        XCTAssertNil(ackObs.powerEvidence)
        XCTAssertEqual(ackObs.controllerSummary?.protocolLabel, "蓝石 (SUM8/CRC32)")
        XCTAssertEqual(ackObs.controllerSummary?.validFrames, 1)
        XCTAssertEqual(ackObs.diagnostics["bst.event"], "handshake_ack")

        // Other valid outer replies (non-ACK 70/02, non-48B E0/02, E0/03) emit nothing
        let otherFrames = [
            makeReplyFrame(payload: [0xA5, 0x18, 0x00], family: 0x70, kind: 0x02),
            makeReplyFrame(payload: [UInt8](repeating: 0, count: 12), family: 0xE0, kind: 0x02),
            makeReplyFrame(payload: [UInt8](repeating: 0, count: 48), family: 0xE0, kind: 0x03)
        ]
        for other in otherFrames {
            let res = driver.ingestNotification(
                data: other,
                characteristicUUID: BSTProtocol.notifyCharacteristicUUIDString,
                timestamp: Date(timeIntervalSince1970: 101),
                uptime: 10.5
            )
            XCTAssertTrue(res.isEmpty)
        }

        // Initial handshake burst & timing properties
        XCTAssertEqual(driver.defaultPollIntervalMs, 50)
        XCTAssertEqual(driver.extraHandshakeGraceSeconds, 2.0, accuracy: 1e-9)
        XCTAssertFalse(driver.supportsWriteModeAutoFlip)

        let initial = driver.initialHandshakeFrames()
        XCTAssertEqual(initial.count, 2)
        XCTAssertEqual(initial[0].data, BSTProtocol.handshakePacket)
        XCTAssertEqual(initial[0].delayAfterMs, 200)
        XCTAssertEqual(initial[1].data, BSTProtocol.readRealtimePacket)
        XCTAssertEqual(initial[1].delayAfterMs, 0)
        for frame in initial {
            let bytes = [UInt8](frame.data)
            XCTAssertEqual(bytes.last, BSTProtocol.sum8(bytes, length: bytes.count - 1))
        }

        // Before 200ms cadence: returns .none
        let tooEarly = driver.nextPollPlan(
            speedKmh: nil,
            powerWatts: nil,
            nowUptime: 10.10,
            connectedAtUptime: 10.0,
            lastRealtimeUptime: nil,
            lastWriteUptime: nil
        )
        XCTAssertTrue(tooEarly.frames.isEmpty)

        // At +2.0s with only ACK received (no realtime): retries handshake + readRealtime ONCE
        let retry = driver.nextPollPlan(
            speedKmh: nil,
            powerWatts: nil,
            nowUptime: 12.0,
            connectedAtUptime: 10.0,
            lastRealtimeUptime: nil,
            lastWriteUptime: 11.7
        )
        XCTAssertEqual(retry.frames.count, 2)
        XCTAssertEqual(retry.frames[0].data, BSTProtocol.handshakePacket)
        XCTAssertEqual(retry.frames[0].delayAfterMs, 200)
        XCTAssertEqual(retry.frames[1].data, BSTProtocol.readRealtimePacket)
        XCTAssertNotNil(retry.diagnosticMessage)

        // Subsequent poll at +4.0s does NOT retry handshake a second time
        let afterRetry = driver.nextPollPlan(
            speedKmh: nil,
            powerWatts: nil,
            nowUptime: 14.0,
            connectedAtUptime: 10.0,
            lastRealtimeUptime: nil,
            lastWriteUptime: 13.7
        )
        XCTAssertEqual(afterRetry.frames.map(\.data), [BSTProtocol.readRealtimePacket])
        XCTAssertNil(afterRetry.diagnosticMessage)

        // Once realtime telemetry arrives, a late ACK must NOT emit an empty observation that overwrites live data
        let golden = try XCTUnwrap(BSTProtocol.data(fromHex: golden7950Hex))
        let liveObs = driver.ingestNotification(
            data: golden,
            characteristicUUID: BSTProtocol.notifyCharacteristicUUIDString,
            timestamp: Date(timeIntervalSince1970: 115),
            uptime: 15.0
        )
        XCTAssertEqual(liveObs.count, 1)
        let lateAckObs = driver.ingestNotification(
            data: ack,
            characteristicUUID: BSTProtocol.notifyCharacteristicUUIDString,
            timestamp: Date(timeIntervalSince1970: 116),
            uptime: 16.0
        )
        XCTAssertTrue(lateAckObs.isEmpty)
        XCTAssertEqual(driver.frameStats.validFrames, 3)

        // 200ms poll cadence over 20 x 50ms ticks produces exactly 5 reads
        var lastWrite = 16.0
        var pollCount = 0
        for tick in 1...20 {
            let now = 16.0 + Double(tick) * 0.05
            let plan = driver.nextPollPlan(
                speedKmh: 47.0,
                powerWatts: 560.0,
                nowUptime: now,
                connectedAtUptime: 10.0,
                lastRealtimeUptime: 15.0,
                lastWriteUptime: lastWrite
            )
            if !plan.frames.isEmpty {
                XCTAssertEqual(plan.frames.map(\.data), [BSTProtocol.readRealtimePacket])
                lastWrite = now
                pollCount += 1
            }
        }
        XCTAssertEqual(pollCount, 5)

        // resetSession() restores fresh retry eligibility & clears partial frame buffers
        driver.resetSession()
        let freshRetry = driver.nextPollPlan(
            speedKmh: nil,
            powerWatts: nil,
            nowUptime: 12.0,
            connectedAtUptime: 10.0,
            lastRealtimeUptime: nil,
            lastWriteUptime: 11.7
        )
        XCTAssertEqual(freshRetry.frames.count, 2)
    }

    // MARK: - Non-Compounding Calibration Slider & Wheel-Geometry Independence

    func testDirectSpeedCalibrationDoesNotCompoundIgnoresWheelGeometryAndClearsOnReset() throws {
        let driver = BSTControllerDriver()
        let golden = try XCTUnwrap(BSTProtocol.data(fromHex: golden7950Hex))
        let rawSpeed = 47.03394317626953

        // Verify capabilities declare direct controller speed
        XCTAssertFalse(driver.capabilities.supportsAutoParamSync)
        XCTAssertFalse(driver.capabilities.usesPolePairsForSpeed)
        XCTAssertFalse(driver.capabilities.usesWheelGeometryForSpeed)
        XCTAssertTrue(driver.capabilities.supportsSpeedCalibrationFactor)
        XCTAssertEqual(driver.capabilities.passwordPolicy, .none)
        XCTAssertFalse(driver.capabilities.usesRandomAddressPerBoot)

        // Configure odd wheel geometry + 1.10 speed calibration factor
        var profile = VehicleProfile.template(
            name: "BST Test",
            controllerPluginID: BSTControllerDriver.pluginID,
            calibration: CalibrationSpec(
                circumferenceMeters: 3.0,
                speedCalibrationFactor: 1.10,
                polePairs: 1,
                gearRatio: 20.0
            )
        )
        driver.configure(profile: profile)

        let first = try XCTUnwrap(driver.ingestNotification(
            data: golden,
            characteristicUUID: BSTProtocol.notifyCharacteristicUUIDString,
            timestamp: Date(timeIntervalSince1970: 100),
            uptime: 10.0
        ).first)
        XCTAssertEqual(try XCTUnwrap(first.speedKmh), rawSpeed * 1.10, accuracy: 1e-6)

        // Repeatedly recomputing with 1.10 MUST NOT compound
        for step in 1...5 {
            driver.configure(profile: profile)
            let recomputed = try XCTUnwrap(driver.recomputeDerivedObservationIfPossible(
                timestamp: Date(timeIntervalSince1970: 100 + Double(step)),
                uptime: 10.0 + Double(step)
            ))
            XCTAssertEqual(try XCTUnwrap(recomputed.speedKmh), rawSpeed * 1.10, accuracy: 1e-6)
        }

        // Restoring to 1.00 restores exact raw controller speed
        profile.calibration.speedCalibrationFactor = 1.0
        driver.configure(profile: profile)
        let restored = try XCTUnwrap(driver.recomputeDerivedObservationIfPossible(
            timestamp: Date(timeIntervalSince1970: 110),
            uptime: 20.0
        ))
        XCTAssertEqual(try XCTUnwrap(restored.speedKmh), rawSpeed, accuracy: 1e-6)

        // Clamping checks (0.70...1.30 and NaN -> 1.0), bypassing CalibrationSpec.init to exercise driver clamping directly
        profile.calibration.speedCalibrationFactor = 3.0
        driver.configure(profile: profile)
        let upper = try XCTUnwrap(driver.recomputeDerivedObservationIfPossible(timestamp: Date(), uptime: 21.0))
        XCTAssertEqual(try XCTUnwrap(upper.speedKmh), rawSpeed * 1.30, accuracy: 1e-6)

        profile.calibration.speedCalibrationFactor = 0.1
        driver.configure(profile: profile)
        let lower = try XCTUnwrap(driver.recomputeDerivedObservationIfPossible(timestamp: Date(), uptime: 22.0))
        XCTAssertEqual(try XCTUnwrap(lower.speedKmh), rawSpeed * 0.70, accuracy: 1e-6)

        profile.calibration.speedCalibrationFactor = .nan
        driver.configure(profile: profile)
        let nanFallback = try XCTUnwrap(driver.recomputeDerivedObservationIfPossible(timestamp: Date(), uptime: 23.0))
        XCTAssertEqual(try XCTUnwrap(nanFallback.speedKmh), rawSpeed, accuracy: 1e-6)
        XCTAssertEqual(driver.currentSpeedCalibrationFactor, 1.0, accuracy: 1e-9)

        let nanDriver = BSTControllerDriver(speedCalibrationFactor: .nan)
        XCTAssertEqual(nanDriver.currentSpeedCalibrationFactor, 1.0, accuracy: 1e-9)

        // Calibration edits must NOT require BLE reconnect; toggling isAlwaysPowered MUST
        var sameLinkProfile = profile
        sameLinkProfile.calibration.speedCalibrationFactor = 1.05
        XCTAssertFalse(driver.requiresSessionReconnect(
            from: profile,
            oldSecret: nil,
            to: sameLinkProfile,
            newSecret: nil
        ))

        var alwaysPoweredProfile = profile
        alwaysPoweredProfile.pluginConfigs[BSTControllerDriver.pluginID] = BSTVehicleConfig(isAlwaysPowered: true).encodedData()
        XCTAssertTrue(driver.requiresSessionReconnect(
            from: profile,
            oldSecret: nil,
            to: alwaysPoweredProfile,
            newSecret: nil
        ))

        // resetSession() clears cached raw speed so disconnected readings are NEVER resurrected
        driver.resetSession()
        XCTAssertNil(driver.recomputeDerivedObservationIfPossible(timestamp: Date(), uptime: 30.0))
    }

    // MARK: - Critical GATT Safety & Always-Powered Mode

    func testCriticalGATTSafetyProfileAndCharacteristicFiltering() throws {
        let driver = BSTControllerDriver()
        let profile = driver.linkProfile

        XCTAssertEqual(profile.slotID, .controller)
        XCTAssertEqual(profile.pluginID, "controller.bst")
        XCTAssertEqual(profile.serviceUUIDs, ["00002760-08C2-11E1-9073-0E8AC72E1001"])
        XCTAssertEqual(profile.writeCharacteristicUUIDs, ["00002760-08C2-11E1-9073-0E8AC72E0001"])
        XCTAssertEqual(profile.notifyCharacteristicUUIDs, ["00002760-08C2-11E1-9073-0E8AC72E0002"])
        XCTAssertTrue(profile.additionalChannels.isEmpty)
        XCTAssertNil(profile.preSubscribeAuthWrite)
        // CRITICAL: Never fall back to arbitrary write/notify characteristics (BT config char lives in same service!)
        XCTAssertFalse(profile.allowGenericEndpointFallback)
        XCTAssertFalse(profile.usesRandomAddressPerBoot)

        // Notifications from non-notify characteristic UUIDs are ignored
        let golden = try XCTUnwrap(BSTProtocol.data(fromHex: golden7950Hex))
        let wrongChar = driver.ingestNotification(
            data: golden,
            characteristicUUID: "00002760-08C2-11E1-9073-0E8AC72E0003",
            timestamp: Date(),
            uptime: 10.0
        )
        XCTAssertTrue(wrongChar.isEmpty)
        XCTAssertEqual(driver.frameStats.validFrames, 0)

        // Always-powered mode uses motionDerived powerEvidence
        let alwaysPoweredDriver = BSTControllerDriver(config: BSTVehicleConfig(isAlwaysPowered: true))
        XCTAssertTrue(alwaysPoweredDriver.linkProfile.isAlwaysPowered)
        let moving = try XCTUnwrap(alwaysPoweredDriver.ingestNotification(
            data: golden,
            characteristicUUID: BSTProtocol.notifyCharacteristicUUIDString,
            timestamp: Date(),
            uptime: 10.0
        ).first)
        XCTAssertEqual(moving.powerEvidence?.tier, .motionDerived)
        XCTAssertEqual(moving.powerEvidence?.state, .on)

        let standstill = try XCTUnwrap(BSTProtocol.data(fromHex: captured7308DenormalHex))
        let parked = try XCTUnwrap(alwaysPoweredDriver.ingestNotification(
            data: standstill,
            characteristicUUID: BSTProtocol.notifyCharacteristicUUIDString,
            timestamp: Date(),
            uptime: 11.0
        ).first)
        XCTAssertEqual(parked.powerEvidence?.tier, .motionDerived)
        XCTAssertEqual(parked.powerEvidence?.state, .off)
    }

    // MARK: - Non-Zero startIndex Data Slice Safety

    func testNonZeroStartIndexDataSlicesDoNotTrap() throws {
        let golden = try XCTUnwrap(BSTProtocol.data(fromHex: golden7950Hex))
        let slicedFrame = (Data([0xDE, 0xAD]) + golden).dropFirst(2)
        XCTAssertNotEqual(slicedFrame.startIndex, 0)
        XCTAssertTrue(BSTProtocol.isValidReplyFrame(slicedFrame))

        if case .decoded(.realtime(let sample)) = BSTProtocol.decodeFrame(slicedFrame) {
            XCTAssertEqual(sample.roundedRpm, 634)
        } else {
            XCTFail("Expected sliced golden frame to decode as realtime sample")
        }

        var acc = BSTFrameAccumulator()
        let fed = acc.feed(slicedFrame)
        XCTAssertEqual(fed.frames.count, 1)
        XCTAssertEqual(fed.droppedBytes, 0)

        let driver = BSTControllerDriver()
        let obs = driver.ingestNotification(
            data: slicedFrame,
            characteristicUUID: BSTProtocol.notifyCharacteristicUUIDString,
            timestamp: Date(),
            uptime: 10.0
        )
        XCTAssertEqual(obs.count, 1)
        XCTAssertEqual(obs[0].motorRPM, 634)

        let guardPolicy = BSTCommandGuardPolicy()
        let slicedHandshake = (Data([0xAA, 0xBB]) + BSTProtocol.handshakePacket).dropFirst(2)
        let slicedRead = (Data([0xCC, 0xDD]) + BSTProtocol.readRealtimePacket).dropFirst(2)
        XCTAssertNotEqual(slicedHandshake.startIndex, 0)
        XCTAssertNotEqual(slicedRead.startIndex, 0)
        XCTAssertEqual(guardPolicy.validateOutbound(slicedHandshake, permission: .readOnlyTelemetry), .allowed)
        XCTAssertEqual(guardPolicy.validateOutbound(slicedRead, permission: .readOnlyTelemetry), .allowed)

        let cfgData = try XCTUnwrap(BSTVehicleConfig(autoConnect: false, isAlwaysPowered: true, boundPeripheralName: "BST-01B1").encodedData())
        let slicedCfgData = (Data([0x11, 0x22, 0x33]) + cfgData).dropFirst(3)
        XCTAssertNotEqual(slicedCfgData.startIndex, 0)
        let decodedCfg = try XCTUnwrap(BSTVehicleConfig.decode(from: slicedCfgData))
        XCTAssertFalse(decodedCfg.autoConnect)
        XCTAssertTrue(decodedCfg.isAlwaysPowered)
        XCTAssertEqual(decodedCfg.boundPeripheralName, "BST-01B1")
    }

    // MARK: - Fail-Closed CommandGuardPolicy Rejection Matrix

    func testCommandGuardPolicyAllowsOnlyExactTwoReadOnlyFramesAndRejectsAllElse() {
        let policy = BSTCommandGuardPolicy()

        // Allowed exact commands under .readOnlyTelemetry
        XCTAssertEqual(policy.validateOutbound(BSTProtocol.handshakePacket, permission: .readOnlyTelemetry), .allowed)
        XCTAssertEqual(policy.validateOutbound(BSTProtocol.readRealtimePacket, permission: .readOnlyTelemetry), .allowed)

        // Rejected under elevated / non-telemetry permissions
        XCTAssertFalse(policy.validateOutbound(BSTProtocol.handshakePacket, permission: .whitelistedDisplayControl).isAllowed)
        XCTAssertFalse(policy.validateOutbound(BSTProtocol.handshakePacket, permission: .explicitUserPairing).isAllowed)
        XCTAssertFalse(policy.validateOutbound(BSTProtocol.readRealtimePacket, permission: .whitelistedDisplayControl).isAllowed)
        XCTAssertFalse(policy.validateOutbound(BSTProtocol.readRealtimePacket, permission: .explicitUserPairing).isAllowed)

        // Mutated checksum, mutated opcode, truncated, extended, config/write/OTA attempts
        var badHandshakeChecksum = BSTProtocol.handshakePacketBytes
        badHandshakeChecksum[badHandshakeChecksum.count - 1] ^= 0x01

        var mutatedWriteOpcode = BSTProtocol.readRealtimePacketBytes
        mutatedWriteOpcode[7] = 0x41 // hypothetical parameter write command
        mutatedWriteOpcode[mutatedWriteOpcode.count - 1] = BSTProtocol.sum8(mutatedWriteOpcode, length: mutatedWriteOpcode.count - 1)

        var mutatedFamily = BSTProtocol.readRealtimePacketBytes
        mutatedFamily[1] = 0x71
        mutatedFamily[mutatedFamily.count - 1] = BSTProtocol.sum8(mutatedFamily, length: mutatedFamily.count - 1)

        var mutatedKind = BSTProtocol.readRealtimePacketBytes
        mutatedKind[2] = 0x07
        mutatedKind[mutatedKind.count - 1] = BSTProtocol.sum8(mutatedKind, length: mutatedKind.count - 1)

        let forbiddenFrames: [Data] = [
            Data(),
            Data([0x55]),
            Data(BSTProtocol.handshakePacketBytes.dropLast()),
            Data(BSTProtocol.handshakePacketBytes + [0x00]),
            Data(BSTProtocol.readRealtimePacketBytes.dropLast()),
            Data(BSTProtocol.readRealtimePacketBytes + [0x00]),
            Data(badHandshakeChecksum),
            Data(mutatedWriteOpcode),
            Data(mutatedFamily),
            Data(mutatedKind),
            Data("AT+NAME=HACK\r\n".utf8),
            Data([0xAA, 0x55, 0x03, 0x22, 0x00, 0x24])
        ]

        for frame in forbiddenFrames {
            XCTAssertFalse(
                policy.validateOutbound(frame, permission: .readOnlyTelemetry).isAllowed,
                "Expected BSTCommandGuardPolicy to reject \(BSTProtocol.hexString(of: frame))"
            )
        }
    }

    // MARK: - Strict matchConfidence Collision Matrix

    func testMatchConfidenceStrictAntiCollisionMatrix() {
        let driver = BSTControllerDriver()
        let boundID = UUID()

        // 0 on 6E400001* even when boundPeripheralID matches
        let nordicNUS = BLEDiscoveredPeripheral(
            id: boundID,
            name: "BST-01B1",
            rssi: -40,
            advertisedServiceUUIDs: [BSTProtocol.excludedNordicNUSServiceUUID]
        )
        XCTAssertEqual(driver.matchConfidence(for: nordicNUS, boundPeripheralID: boundID), 0)

        let customLowerNUS = BLEDiscoveredPeripheral(
            id: boundID,
            name: "BST-01B1",
            rssi: -40,
            advertisedServiceUUIDs: ["6e400001-dead-beef-cafe-000000000001"]
        )
        XCTAssertEqual(driver.matchConfidence(for: customLowerNUS, boundPeripheralID: boundID), 0)

        // 0 on excluded vendor / accessory names even if advertising primary service or bound
        for excludedName in [
            "Ninebot-F90", "Segway-E200P", "SPD-72100", "HW_FOC_01", "Hobbywing-72V", "好盈电调",
            "JK-B2A24S", "ANT-BMS-24S", "DALY-BMS", "JBD-SP04S",
            "LB260MAX", "LB72200", "Lingbo-FOC", "FarDriver-ND72450",
            "APT-F400", "ANPEI-A8", "安沛控制器", "AUSI-72", "玉铖电控",
            "VITMC-01", "BLE_VIT_99", "雁鑫控制器",
            "AirPods Pro", "Bluetooth Headphones"
        ] {
            let p = BLEDiscoveredPeripheral(
                id: UUID(),
                name: excludedName,
                rssi: -48,
                advertisedServiceUUIDs: [BSTProtocol.serviceUUIDString]
            )
            XCTAssertEqual(driver.matchConfidence(for: p, boundPeripheralID: nil), 0, excludedName)
        }

        // 100 on exact boundPeripheralID (non-NUS, non-excluded)
        let boundRenamed = BLEDiscoveredPeripheral(
            id: boundID,
            name: "CustomMotorBLE",
            rssi: -52,
            advertisedServiceUUIDs: []
        )
        XCTAssertEqual(driver.matchConfidence(for: boundRenamed, boundPeripheralID: boundID), 100)

        // 95 on exact 128-bit BST primary service UUID (case-insensitive, even unnamed)
        let exactServiceUnnamed = BLEDiscoveredPeripheral(
            id: UUID(),
            name: "未命名",
            rssi: -50,
            advertisedServiceUUIDs: [BSTProtocol.serviceUUIDString.lowercased()]
        )
        XCTAssertEqual(driver.matchConfidence(for: exactServiceUnnamed, boundPeripheralID: nil), 95)

        // 85 on ^BST[-_][A-Z0-9]+$ (case-insensitive) or prefix 蓝石 (including embedded non-prefix "LB")
        for validName in ["BST-01B1", " bst_01b1 ", "BST-A9Z0", "BST-LB01", "蓝石", "蓝石控制器"] {
            let p = BLEDiscoveredPeripheral(id: UUID(), name: validName, rssi: -55)
            XCTAssertEqual(driver.matchConfidence(for: p, boundPeripheralID: nil), 85, validName)
        }

        let localNameMatch = BLEDiscoveredPeripheral(
            id: UUID(),
            name: "",
            rssi: -55,
            localName: "BST_02C4"
        )
        XCTAssertEqual(driver.matchConfidence(for: localNameMatch, boundPeripheralID: nil), 85)

        // 0 for malformed BST-like names and generic peripherals (FFE0 / FFF0 / FF00)
        for rejectedName in ["BST-", "BST_", "BST01B1", "MYBST-01B1", "BST-01 B1", "BST-01-02", "我的蓝石", "BLE-Module", ""] {
            let p = BLEDiscoveredPeripheral(
                id: UUID(),
                name: rejectedName,
                rssi: -50,
                advertisedServiceUUIDs: ["FFE0", "FFF0", "FF00"]
            )
            XCTAssertEqual(driver.matchConfidence(for: p, boundPeripheralID: nil), 0, rejectedName)
        }
    }

    // MARK: - Lossy Config Decoding

    func testBSTVehicleConfigLossyDecodingHandlesMissingAndCorruptFields() throws {
        let cfg = BSTVehicleConfig(autoConnect: false, isAlwaysPowered: true, boundPeripheralName: "  BST-01B1  ")
        XCTAssertEqual(cfg.boundPeripheralName, "BST-01B1")

        let data = try XCTUnwrap(cfg.encodedData())
        let roundTripped = try XCTUnwrap(BSTVehicleConfig.decode(from: data))
        XCTAssertEqual(roundTripped, cfg)

        // Corrupt JSON types fall back safely without throwing
        let corruptJSON = Data("{\"autoConnect\":\"yes\",\"isAlwaysPowered\":123,\"boundPeripheralName\":\"   \"}".utf8)
        let recovered = try XCTUnwrap(BSTVehicleConfig.decode(from: corruptJSON))
        XCTAssertTrue(recovered.autoConnect)
        XCTAssertFalse(recovered.isAlwaysPowered)
        XCTAssertNil(recovered.boundPeripheralName)
    }

    // MARK: - Deterministic 10,000-Iteration Fuzz Test

    func testDeterministic10000IterationParserAndGuardFuzzNeverTraps() throws {
        var prng = SeededPRNG(seed: 0xB570_01B1_2026_1213)
        let goldenBytes = [UInt8](try XCTUnwrap(BSTProtocol.data(fromHex: golden7950Hex)))
        let driver = BSTControllerDriver()
        let policy = BSTCommandGuardPolicy()
        var acc = BSTFrameAccumulator()
        let ts = Date(timeIntervalSince1970: 1_700_000_000)

        for iteration in 0..<10_000 {
            let mode = prng.nextInt(5)
            var raw: [UInt8]

            switch mode {
            case 0:
                // Completely random bytes (0...96B)
                raw = prng.nextBytes(count: prng.nextInt(97))
            case 1:
                // Valid header prefix + random tail
                let payloadLen = UInt8(prng.nextInt(64))
                let family: UInt8 = prng.nextInt(2) == 0 ? 0xE0 : 0x70
                let kind: UInt8 = family == 0x70 ? 0x02 : UInt8(2 + prng.nextInt(2))
                raw = [0x55, family, kind, 0, 0, 0, payloadLen] + prng.nextBytes(count: prng.nextInt(80))
            case 2:
                // Mutated golden frame with recomputed outer SUM8 (tests inner CRC32 & float bounds)
                raw = goldenBytes
                let mutIdx = prng.nextInt(raw.count - 1)
                raw[mutIdx] ^= UInt8(1 << prng.nextInt(8))
                raw[raw.count - 1] = BSTProtocol.sum8(raw, length: raw.count - 1)
            case 3:
                // Mutated golden payload with valid BOTH inner CRC32 and outer SUM8 (fuzzes float validation!)
                var payload = Array(goldenBytes[BSTProtocol.headerLength..<(BSTProtocol.headerLength + BSTProtocol.realtimePayloadLength)])
                let targetOff = 4 + prng.nextInt(44)
                payload[targetOff] ^= UInt8(truncatingIfNeeded: prng.nextUInt64())
                let crc = BSTProtocol.crc32(payload, offset: 4, length: 44)
                writeUInt32LE(&payload, offset: 0, value: crc)
                raw = [UInt8](makeReplyFrame(payload: payload, family: 0xE0, kind: 0x02))
            default:
                // Truncated / sliced golden frame
                let start = prng.nextInt(goldenBytes.count)
                let end = start + prng.nextInt(goldenBytes.count - start + 1)
                raw = Array(goldenBytes[start..<end])
            }

            // Exercise non-zero startIndex slice path on odd iterations
            let chunk: Data
            if iteration % 2 == 1 {
                let prefixLen = 1 + prng.nextInt(4)
                chunk = (Data(repeating: 0xFE, count: prefixLen) + Data(raw)).dropFirst(prefixLen)
            } else {
                chunk = Data(raw)
            }

            _ = BSTProtocol.isValidReplyFrame(chunk)
            _ = BSTProtocol.decodeFrame(chunk)
            _ = acc.feed(chunk)

            let guardResult = policy.validateOutbound(chunk, permission: .readOnlyTelemetry)
            if guardResult.isAllowed {
                let normalized = [UInt8](chunk)
                XCTAssertTrue(
                    normalized == BSTProtocol.handshakePacketBytes
                        || normalized == BSTProtocol.readRealtimePacketBytes
                )
            }

            let observations = driver.ingestNotification(
                data: chunk,
                characteristicUUID: BSTProtocol.notifyCharacteristicUUIDString,
                timestamp: ts,
                uptime: Double(iteration) * 0.05
            )
            for obs in observations {
                if let speed = obs.speedKmh {
                    XCTAssertTrue(speed.isFinite)
                    XCTAssertTrue(BSTProtocol.validSpeedKmhRange.contains(speed))
                }
                if let rpm = obs.motorRPM {
                    XCTAssertTrue((0...25_000).contains(rpm))
                }
                if let volts = obs.busVoltageVolts {
                    XCTAssertTrue(volts.isFinite)
                    XCTAssertTrue(BSTProtocol.validVoltageRange.contains(volts))
                }
                if let amps = obs.lineCurrentAmps {
                    XCTAssertTrue(amps.isFinite)
                    XCTAssertTrue(BSTProtocol.validBusCurrentRange.contains(amps))
                }
                if let phase = obs.phaseCurrentAmps {
                    XCTAssertTrue(phase.isFinite)
                    XCTAssertGreaterThanOrEqual(phase, 0.0)
                    XCTAssertLessThanOrEqual(phase, 3_200.0)
                }
                if let mos = obs.controllerTempC {
                    XCTAssertTrue(mos.isFinite)
                    XCTAssertTrue(BSTProtocol.validMosTempRange.contains(mos))
                }
                if let power = obs.powerWatts {
                    XCTAssertTrue(power.isFinite)
                }
            }

            if iteration % 250 == 249 {
                driver.resetSession()
                acc.reset()
            }
        }
    }

    // MARK: - Test Frame Construction Helpers

    private func makeReplyFrame(
        payload: [UInt8],
        family: UInt8 = BSTProtocol.replyFamilyRealtime,
        kind: UInt8 = BSTProtocol.replyKindRealtime,
        paddingByte: UInt8 = 0x00
    ) -> Data {
        var bytes: [UInt8] = [
            BSTProtocol.frameHead,
            family,
            kind,
            0x00, 0x00, 0x00,
            UInt8(truncatingIfNeeded: payload.count)
        ]
        bytes.append(contentsOf: payload)
        if payload.count < BSTProtocol.minimumPaddedPayloadLength {
            let padCount = BSTProtocol.minimumPaddedPayloadLength - payload.count
            bytes.append(contentsOf: [UInt8](repeating: paddingByte, count: padCount))
        }
        bytes.append(BSTProtocol.sum8(bytes))
        return Data(bytes)
    }

    private func makeModifiedGoldenFrame(_ mutate: (inout [UInt8]) -> Void) throws -> Data {
        let golden = [UInt8](try XCTUnwrap(BSTProtocol.data(fromHex: golden7950Hex)))
        var payload = Array(golden[BSTProtocol.headerLength..<(BSTProtocol.headerLength + BSTProtocol.realtimePayloadLength)])
        mutate(&payload)
        let crc = BSTProtocol.crc32(payload, offset: 4, length: BSTProtocol.realtimePayloadLength - 4)
        writeUInt32LE(&payload, offset: 0, value: crc)
        return makeReplyFrame(payload: payload, family: BSTProtocol.replyFamilyRealtime, kind: BSTProtocol.replyKindRealtime)
    }

    private func writeUInt32LE(_ bytes: inout [UInt8], offset: Int, value: UInt32) {
        bytes[offset] = UInt8(truncatingIfNeeded: value)
        bytes[offset + 1] = UInt8(truncatingIfNeeded: value >> 8)
        bytes[offset + 2] = UInt8(truncatingIfNeeded: value >> 16)
        bytes[offset + 3] = UInt8(truncatingIfNeeded: value >> 24)
    }

    private func writeFloatLE(_ bytes: inout [UInt8], offset: Int, value: Float) {
        writeUInt32LE(&bytes, offset: offset, value: value.bitPattern)
    }
}
