import ERideDomain
import Foundation
import XCTest
@testable import PluginControllerLingbo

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
        var bytes = [UInt8]()
        bytes.reserveCapacity(count)
        for _ in 0..<count {
            bytes.append(UInt8(truncatingIfNeeded: nextUInt64() >> 24))
        }
        return bytes
    }
}

final class PluginControllerLingboTests: XCTestCase {
    // Captured real Lingbo X260M 41-byte FOC monitor frame samples
    private let realFrame1Hex = "aa55266296005d000000ac141f001900190000000000920000000c43f00000002a0013001d081d08e3"
    private let realFrame2Hex = "aa55266204025d0000009e14790019001900000000008c0000000943b60000002a00ecff2606260642"

    // MARK: - Migrated Legacy Tests (7)

    func testQueryCommandsChecksumAndReadOnly() {
        XCTAssertEqual(LingboProtocol.queryFOCMonitor, Data([0xAA, 0x55, 0x03, 0x22, 0x00, 0x24]))
        XCTAssertTrue(LingboProtocol.verifyChecksum(LingboProtocol.queryFOCMonitor))
        XCTAssertEqual(LingboProtocol.queryControllerBasic, Data([0xAA, 0x55, 0x03, 0x01, 0x00, 0x03]))
        XCTAssertTrue(LingboProtocol.verifyChecksum(LingboProtocol.queryControllerBasic))
        XCTAssertEqual(LingboProtocol.queryMotorCoeff, Data([0xAA, 0x55, 0x03, 0x20, 0x00, 0x22]))
        XCTAssertTrue(LingboProtocol.verifyChecksum(LingboProtocol.queryMotorCoeff))
        XCTAssertEqual(LingboProtocol.readParamSlot, Data([0xAA, 0x55, 0x06, 0x10, 0xB0, 0xB1, 0xB2, 0xB3, 0xDB]))
        XCTAssertTrue(LingboProtocol.verifyChecksum(LingboProtocol.readParamSlot))
        XCTAssertEqual(LingboProtocol.queryMotorCoeffShort, Data([0xAA, 0x55, 0x02, 0x20, 0x21]))
        XCTAssertTrue(LingboProtocol.verifyChecksum(LingboProtocol.queryMotorCoeffShort))
        XCTAssertEqual(LingboProtocol.queryFOCMonitorShort, Data([0xAA, 0x55, 0x02, 0x22, 0x23]))
        XCTAssertTrue(LingboProtocol.verifyChecksum(LingboProtocol.queryFOCMonitorShort))
        XCTAssertEqual(LingboReadOnlyCommand.allCases.map(\.rawValue), [0x01, 0x10, 0x20, 0x22])
    }

    func testParseRealX260MMotorCoeffAndPhaseCurrentAndGear() throws {
        let realCoeffHex = "aa550d60ee01c01232006400110807e3"
        let coeffData = try XCTUnwrap(LingboProtocol.data(fromHex: realCoeffHex))
        let coeff = try XCTUnwrap(LingboProtocol.parseMotorCoeff(coeffData))
        XCTAssertEqual(coeff.iBase, 494)
        XCTAssertEqual(coeff.vBaseVolts ?? 0, 48.0, accuracy: 0.01)

        let f1 = try XCTUnwrap(LingboProtocol.data(fromHex: realFrame1Hex))
        let t1 = try XCTUnwrap(LingboProtocol.parseFOCMonitor(f1, circumferenceMeters: 0.8286, motorIBase: coeff.iBase))
        XCTAssertEqual(t1.motorIBase, 494)
        XCTAssertEqual(t1.phaseCurrentA ?? 0, sqrt(93.0) * 494.0 / 1024.0, accuracy: 0.01)
        XCTAssertEqual(t1.faultFlags, 0)
        XCTAssertEqual(t1.rawByte26, 0x0C)
        XCTAssertEqual(t1.rawByte27, 0x43)
        XCTAssertEqual(t1.gear, 12)

        var bytes = [UInt8](repeating: 0, count: 40)
        bytes[0] = 0xAA; bytes[1] = 0x55; bytes[2] = 0x26; bytes[3] = 0x62
        bytes[6] = 0x10; bytes[7] = 0x27 // phaseSq = 10000 -> 50.0A
        bytes[18] = 0x04 // faultFlags = 4
        bytes[26] = 0x03 // gear = 3
        bytes.append(UInt8(bytes.reduce(0) { ($0 + Int($1)) & 0xFF }))

        let tFault = try XCTUnwrap(LingboProtocol.parseFOCMonitor(Data(bytes), circumferenceMeters: 0.8286, motorIBase: 512))
        XCTAssertEqual(tFault.phaseCurrentA ?? 0, 50.0, accuracy: 0.01)
        XCTAssertEqual(tFault.faultFlags, 4)
        XCTAssertEqual(tFault.gear, 3)
    }

    func testAdaptivePollCadenceSwitchesBetween100msAnd300ms() {
        var cadence = LingboAdaptivePollCadence()

        let idle0 = cadence.update(speedKmh: 0, powerWatts: 0, nowUptime: 10.0, adaptiveEnabled: true, manualIntervalMs: 200)
        XCTAssertEqual(idle0.intervalMs, 300)
        XCTAssertTrue(idle0.changed)

        let move1 = cadence.update(speedKmh: 5.0, powerWatts: 450, nowUptime: 12.0, adaptiveEnabled: true, manualIntervalMs: 200)
        XCTAssertEqual(move1.intervalMs, 100)
        XCTAssertTrue(move1.changed)

        let briefStop = cadence.update(speedKmh: 0.5, powerWatts: 0, nowUptime: 12.8, adaptiveEnabled: true, manualIntervalMs: 200)
        XCTAssertEqual(briefStop.intervalMs, 100)
        XCTAssertFalse(briefStop.changed)

        let fullStop = cadence.update(speedKmh: 0.0, powerWatts: 0, nowUptime: 13.6, adaptiveEnabled: true, manualIntervalMs: 200)
        XCTAssertEqual(fullStop.intervalMs, 300)
        XCTAssertTrue(fullStop.changed)

        let launch = cadence.update(speedKmh: 1.0, powerWatts: 300, nowUptime: 15.0, adaptiveEnabled: true, manualIntervalMs: 200)
        XCTAssertEqual(launch.intervalMs, 100)
        XCTAssertTrue(launch.changed)

        let manual = cadence.update(speedKmh: 40.0, powerWatts: 1200, nowUptime: 16.0, adaptiveEnabled: false, manualIntervalMs: 250)
        XCTAssertEqual(manual.intervalMs, 250)
        XCTAssertTrue(manual.changed)
    }

    func testParseRealCapturedFrames() throws {
        let f1 = try XCTUnwrap(LingboProtocol.data(fromHex: realFrame1Hex))
        XCTAssertEqual(f1.count, 41)
        XCTAssertTrue(LingboProtocol.verifyChecksum(f1))

        let t1 = try XCTUnwrap(LingboProtocol.parseFOCMonitor(f1, circumferenceMeters: 1.26))
        XCTAssertEqual(t1.rpm, 150)
        XCTAssertEqual(t1.vdc ?? 0, 52.92, accuracy: 0.001)
        XCTAssertEqual(t1.idc ?? 0, 0.62, accuracy: 0.001)
        XCTAssertEqual(t1.ecuTemp, 25)
        XCTAssertEqual(t1.motorTemp, 25)
        XCTAssertEqual(t1.speedKmh ?? 0, 150.0 * 1.26 * 60.0 / 1000.0, accuracy: 0.001)
        XCTAssertEqual(t1.powerW ?? 0, 52.92 * 0.62, accuracy: 0.01)

        let f2 = try XCTUnwrap(LingboProtocol.data(fromHex: realFrame2Hex))
        let t2 = try XCTUnwrap(LingboProtocol.parseFOCMonitor(f2, circumferenceMeters: 1.26))
        XCTAssertEqual(t2.rpm, 516)
        XCTAssertEqual(t2.vdc ?? 0, 52.78, accuracy: 0.001)
        XCTAssertEqual(t2.idc ?? 0, 2.42, accuracy: 0.001)
        XCTAssertEqual(t2.speedKmh ?? 0, 516.0 * 1.26 * 60.0 / 1000.0, accuracy: 0.001)
        XCTAssertEqual(t2.powerW ?? 0, 52.78 * 2.42, accuracy: 0.01)
    }

    func testNegativeCurrentRegenDecoding() throws {
        var bytes = [UInt8](repeating: 0, count: 40)
        bytes[0] = 0xAA; bytes[1] = 0x55; bytes[2] = 0x26; bytes[3] = 0x62
        bytes[4] = 0x2C; bytes[5] = 0x01 // 300 rpm
        bytes[10] = 0x6A; bytes[11] = 0x15 // 54.82V
        bytes[12] = 0xEF; bytes[13] = 0xFF // -0.34A
        bytes[14] = 28; bytes[16] = 31
        bytes.append(UInt8(bytes.reduce(0) { ($0 + Int($1)) & 0xFF }))

        let t = try XCTUnwrap(LingboProtocol.parseFOCMonitor(Data(bytes), circumferenceMeters: 1.26))
        XCTAssertEqual(t.rpm, 300)
        XCTAssertEqual(t.vdc ?? 0, 54.82, accuracy: 0.001)
        XCTAssertEqual(t.idc ?? 0, -0.34, accuracy: 0.001)
        XCTAssertEqual(t.powerW ?? 0, -18.6388, accuracy: 0.01)
        XCTAssertEqual(t.ecuTemp, 28)
        XCTAssertEqual(t.motorTemp, 31)
    }

    func testMTUSplitAndGarbageResync() throws {
        let f1 = try XCTUnwrap(LingboProtocol.data(fromHex: realFrame1Hex))
        let f2 = try XCTUnwrap(LingboProtocol.data(fromHex: realFrame2Hex))

        var stream = [UInt8]([0x00, 0x11, 0xAA, 0x55, 0x03, 0x62, 0x00, 0xFF])
        stream.append(contentsOf: f1)
        stream.append(contentsOf: [0x99, 0x88])
        stream.append(contentsOf: f2)

        var acc = LingboFrameAccumulator()
        var decoded: [Data] = []
        var offset = 0
        while offset < stream.count {
            let end = min(offset + 7, stream.count)
            decoded.append(contentsOf: acc.feed(Data(stream[offset..<end])))
            offset = end
        }

        XCTAssertEqual(decoded.count, 2)
        XCTAssertEqual(decoded[0], f1)
        XCTAssertEqual(decoded[1], f2)
        XCTAssertEqual(acc.validFrames, 2)
        XCTAssertGreaterThanOrEqual(acc.checksumErrors, 1)
    }

    func testControllerDriverEndToEnd() throws {
        let driver = LingboControllerDriver(circumferenceMeters: 1.26)
        let profile = VehicleProfile.template(
            name: "Lingbo Test",
            controllerPluginID: LingboControllerDriver.pluginID,
            calibration: CalibrationSpec(circumferenceMeters: 1.26)
        )
        driver.configure(profile: profile)

        XCTAssertEqual(driver.initialHandshakeCommands(), [
            LingboProtocol.queryControllerBasic,
            LingboProtocol.queryMotorCoeff
        ])

        let f2 = try XCTUnwrap(LingboProtocol.data(fromHex: realFrame2Hex))
        let obs1 = driver.ingestNotification(data: f2.prefix(20), characteristicUUID: LingboProtocol.notifyUUIDString, timestamp: Date(), uptime: 10.0)
        XCTAssertTrue(obs1.isEmpty)

        let obs2 = driver.ingestNotification(data: f2.dropFirst(20), characteristicUUID: LingboProtocol.notifyUUIDString, timestamp: Date(), uptime: 10.1)
        XCTAssertEqual(obs2.count, 1)
        XCTAssertEqual(obs2[0].origin.domain, .controller)
        XCTAssertEqual(obs2[0].motorRPM, 516)
        XCTAssertEqual(obs2[0].busVoltageVolts ?? 0, 52.78, accuracy: 0.001)
        XCTAssertEqual(obs2[0].batteryVoltageVolts ?? 0, 52.78, accuracy: 0.001)
        XCTAssertEqual(obs2[0].powerEvidence?.tier, .ignitionSwitched)
        XCTAssertEqual(obs2[0].powerEvidence?.state, .on)
    }

    // MARK: - New Security, Slice, Sanitization & Config Tests

    func testNonZeroStartIndexDataSlicesDoNotTrap() throws {
        let f1 = try XCTUnwrap(LingboProtocol.data(fromHex: realFrame1Hex))
        let slicedFOC = (Data([0xDE, 0xAD]) + f1).dropFirst(2)
        XCTAssertNotEqual(slicedFOC.startIndex, 0)
        XCTAssertTrue(LingboProtocol.verifyChecksum(slicedFOC))
        let parsedFOC = try XCTUnwrap(LingboProtocol.parseFOCMonitor(slicedFOC, circumferenceMeters: 1.26))
        XCTAssertEqual(parsedFOC.rpm, 150)

        let coeffData = try XCTUnwrap(LingboProtocol.data(fromHex: "aa550d60ee01c01232006400110807e3"))
        let slicedCoeff = (Data([0x11, 0x22]) + coeffData).dropFirst(2)
        let parsedCoeff = try XCTUnwrap(LingboProtocol.parseMotorCoeff(slicedCoeff))
        XCTAssertEqual(parsedCoeff.iBase, 494)

        var basicBytes: [UInt8] = [0xAA, 0x55, 0x0E, 0x41]
        basicBytes.append(contentsOf: Array("LB260MAX-JH".utf8))
        basicBytes.append(UInt8(basicBytes.reduce(0) { ($0 + Int($1)) & 0xFF }))
        let slicedBasic = (Data([0xFE, 0xED]) + Data(basicBytes)).dropFirst(2)
        let parsedBasic = try XCTUnwrap(LingboProtocol.parseControllerBasic(slicedBasic))
        XCTAssertEqual(parsedBasic.rawText, "LB260MAX-JH")

        var acc = LingboFrameAccumulator()
        let fed = acc.feed(slicedFOC)
        XCTAssertEqual(fed, [f1])

        let guardPolicy = LingboCommandGuardPolicy()
        let slicedCmd = (Data([0x00, 0x99]) + LingboProtocol.queryFOCMonitor).dropFirst(2)
        XCTAssertEqual(guardPolicy.validateOutbound(slicedCmd, permission: .readOnlyTelemetry), .allowed)
    }

    func testDiscoveryMatchConfidenceRejectsUnboundGenericFFF0AndAllowsBoundUUID() {
        let driver = LingboControllerDriver()
        let boundID = UUID()

        let genericFFF0 = BLEDiscoveredPeripheral(
            id: UUID(),
            name: "BLE-Module",
            rssi: -55,
            advertisedServiceUUIDs: ["FFF0"]
        )
        XCTAssertEqual(driver.matchConfidence(for: genericFFF0, boundPeripheralID: nil), 0)

        let unnamedFFF0 = BLEDiscoveredPeripheral(
            id: UUID(),
            name: "",
            rssi: -50,
            advertisedServiceUUIDs: [LingboProtocol.serviceUUIDString]
        )
        XCTAssertEqual(driver.matchConfidence(for: unnamedFFF0, boundPeripheralID: nil), 0)

        let dalyBMS = BLEDiscoveredPeripheral(
            id: UUID(),
            name: "DALY-BMS-48V",
            rssi: -45,
            advertisedServiceUUIDs: ["FFF0"]
        )
        XCTAssertEqual(driver.matchConfidence(for: dalyBMS, boundPeripheralID: nil), 0)

        let ninebotNUS = BLEDiscoveredPeripheral(
            id: boundID,
            name: "LB260MAX-Spoof",
            rssi: -40,
            advertisedServiceUUIDs: [LingboProtocol.excludedNordicNUSServiceUUID]
        )
        XCTAssertEqual(driver.matchConfidence(for: ninebotNUS, boundPeripheralID: boundID), 0)

        let customNUS = BLEDiscoveredPeripheral(
            id: boundID,
            name: "LB260MAX-CustomNUS",
            rssi: -40,
            advertisedServiceUUIDs: ["6E400001-1234-5678-9ABC-DEF012345678"]
        )
        XCTAssertEqual(driver.matchConfidence(for: customNUS, boundPeripheralID: boundID), 0)

        let customLowercaseNUS = BLEDiscoveredPeripheral(
            id: boundID,
            name: "LB260MAX-LowerNUS",
            rssi: -40,
            advertisedServiceUUIDs: ["6e400001-dead-beef-cafe-000000000001"]
        )
        XCTAssertEqual(driver.matchConfidence(for: customLowercaseNUS, boundPeripheralID: boundID), 0)

        let renamedBoundFFF0 = BLEDiscoveredPeripheral(
            id: boundID,
            name: "CustomRenamedDevice",
            rssi: -50,
            advertisedServiceUUIDs: ["FFF0"]
        )
        XCTAssertEqual(driver.matchConfidence(for: renamedBoundFFF0, boundPeripheralID: boundID), 100)

        let whitelistedLB = BLEDiscoveredPeripheral(
            id: UUID(),
            name: "LB260MAX-JH",
            rssi: -48,
            advertisedServiceUUIDs: ["FFF0"]
        )
        XCTAssertGreaterThanOrEqual(driver.matchConfidence(for: whitelistedLB, boundPeripheralID: nil), 80)
    }

    func testDiscoveryMatchConfidenceRejectsDalyBMSFFF0TokensAndPreservesLingboKeywords() {
        let driver = LingboControllerDriver()
        XCTAssertTrue(driver.linkProfile.excludedNameKeywords.contains("DLBMS"))
        XCTAssertTrue(driver.linkProfile.excludedNameKeywords.contains("DL-"))
        XCTAssertTrue(driver.linkProfile.excludedNameKeywords.contains("DL_"))

        for dalyName in ["DLBMS", "DL-40D6FD3223A2", "DL_BMS"] {
            let p = BLEDiscoveredPeripheral(
                id: UUID(),
                name: dalyName,
                rssi: -45,
                advertisedServiceUUIDs: ["FFF0"]
            )
            XCTAssertEqual(driver.matchConfidence(for: p, boundPeripheralID: nil), 0, "Expected 0 for \(dalyName)")
        }

        for lingboName in ["LB", "LB-72182", "LB72182", "LINGBO", "LBMC", "X260", "凌博"] {
            let p = BLEDiscoveredPeripheral(
                id: UUID(),
                name: lingboName,
                rssi: -45,
                advertisedServiceUUIDs: ["FFF0"]
            )
            XCTAssertEqual(driver.matchConfidence(for: p, boundPeripheralID: nil), 90, "Expected 90 for \(lingboName)")
        }
    }

    func testBoundPeripheralWithExcludedNameOrLocalNameReturnsZero() {
        let driver = LingboControllerDriver()
        let boundID = UUID()

        for excludedName in ["DL-40D6FD3223A2", "DLBMS", "DALY-BMS", "JK-B2A24S", "ANT-BMS", "Fardriver-72360", "Ninebot-GT2"] {
            let p = BLEDiscoveredPeripheral(
                id: boundID,
                name: excludedName,
                rssi: -45,
                advertisedServiceUUIDs: ["FFF0"]
            )
            XCTAssertEqual(driver.matchConfidence(for: p, boundPeripheralID: boundID), 0, "Bound excluded name \(excludedName) must return 0")
        }

        let excludedLocalName = BLEDiscoveredPeripheral(
            id: boundID,
            name: "CustomAlias",
            rssi: -45,
            advertisedServiceUUIDs: ["FFE0"],
            localName: "JK-B2A24S20P"
        )
        XCTAssertEqual(driver.matchConfidence(for: excludedLocalName, boundPeripheralID: boundID), 0)
    }

    func testSentinelSanitizationTurnsFFFFAndOutOfRangeToNil() throws {
        // Short 19-byte frame with 0xFFFF sentinels across rpm/phaseSq/vdc/ecuTemp/motorTemp + extreme idc
        var bytes = [UInt8](repeating: 0xFF, count: 18)
        bytes[0] = 0xAA
        bytes[1] = 0x55
        bytes[2] = 16 // totalLength = 19
        bytes[3] = 0x62
        // idc = Int16.min (0x8000) -> invalid sentinel
        bytes[12] = 0x00
        bytes[13] = 0x80
        bytes.append(UInt8(bytes.reduce(0) { ($0 + Int($1)) & 0xFF }))

        let t = try XCTUnwrap(LingboProtocol.parseFOCMonitor(Data(bytes), circumferenceMeters: 1.26))
        XCTAssertNil(t.rpm)
        XCTAssertNil(t.speedKmh)
        XCTAssertNil(t.phaseCurrentA)
        XCTAssertNil(t.vdc)
        XCTAssertNil(t.idc)
        XCTAssertNil(t.powerW)
        XCTAssertNil(t.ecuTemp)
        XCTAssertNil(t.motorTemp)
        XCTAssertNil(t.faultFlags)
        XCTAssertNil(t.gear)
    }

    func testCommandGuardPolicyBlocksWritesAndMalformedFrames() {
        let policy = LingboCommandGuardPolicy()
        XCTAssertEqual(policy.validateOutbound(LingboProtocol.queryControllerBasic, permission: .readOnlyTelemetry), .allowed)
        XCTAssertEqual(policy.validateOutbound(LingboProtocol.queryMotorCoeff, permission: .readOnlyTelemetry), .allowed)
        XCTAssertEqual(policy.validateOutbound(LingboProtocol.queryFOCMonitor, permission: .readOnlyTelemetry), .allowed)

        // Write command 0x21 with valid checksum must be rejected
        var writeBytes: [UInt8] = [0xAA, 0x55, 0x03, 0x21, 0x00]
        writeBytes.append(UInt8(writeBytes.reduce(0) { ($0 + Int($1)) & 0xFF }))
        XCTAssertFalse(policy.validateOutbound(Data(writeBytes), permission: .explicitUserPairing).isAllowed)

        // Bad checksum rejected
        XCTAssertFalse(policy.validateOutbound(Data([0xAA, 0x55, 0x03, 0x22, 0x00, 0x99]), permission: .readOnlyTelemetry).isAllowed)

        // Truncated frame rejected
        XCTAssertFalse(policy.validateOutbound(Data([0xAA, 0x55, 0x03]), permission: .readOnlyTelemetry).isAllowed)
    }

    func testAlwaysPoweredMotionEvidenceAndFFC0PreSubscribeWrite() throws {
        let config = LingboVehicleConfig(
            adaptivePollingEnabled: true,
            manualPollIntervalMs: 150,
            isAlwaysPowered: true,
            ffc0Password: "123456"
        )
        let configData = try XCTUnwrap(config.encodedData())
        let profile = VehicleProfile.template(
            name: "AlwaysPowered",
            controllerPluginID: LingboControllerDriver.pluginID,
            calibration: CalibrationSpec(circumferenceMeters: 1.26),
            pluginConfigs: [LingboControllerDriver.pluginID: configData]
        )

        let driver = LingboControllerDriver()
        driver.configure(profile: profile)

        let lp = driver.linkProfile
        XCTAssertTrue(lp.isAlwaysPowered)
        XCTAssertEqual(lp.preSubscribeAuthWrite?.serviceUUID, LingboProtocol.atBondServiceUUIDString)
        XCTAssertEqual(lp.preSubscribeAuthWrite?.characteristicUUID, "")
        XCTAssertEqual(lp.preSubscribeAuthWrite?.payload, Data("AT+BOND=123456\r\n".utf8))
        XCTAssertEqual(lp.preSubscribeAuthWrite?.writeWithResponse, true)
        XCTAssertEqual(lp.preSubscribeAuthWrite?.postWriteDelaySeconds ?? 0, 0.12, accuracy: 0.0001)
        XCTAssertEqual(lp.preSubscribeAuthWrite?.requirePinnedPeripheralID, true)

        // Stationary always-powered frame (0 rpm, 0 W) -> .off with .motionDerived
        var idleBytes = [UInt8](repeating: 0, count: 40)
        idleBytes[0] = 0xAA; idleBytes[1] = 0x55; idleBytes[2] = 0x26; idleBytes[3] = 0x62
        idleBytes[10] = 0x88; idleBytes[11] = 0x13 // 50.00V
        idleBytes.append(UInt8(idleBytes.reduce(0) { ($0 + Int($1)) & 0xFF }))

        let idleObs = driver.ingestNotification(data: Data(idleBytes), characteristicUUID: "FFF1", timestamp: Date(), uptime: 20.0)
        XCTAssertEqual(idleObs.count, 1)
        XCTAssertEqual(idleObs[0].powerEvidence?.tier, .motionDerived)
        XCTAssertEqual(idleObs[0].powerEvidence?.state, .off)

        // Active frame -> .on with .motionDerived
        let f1 = try XCTUnwrap(LingboProtocol.data(fromHex: realFrame1Hex))
        let activeObs = driver.ingestNotification(data: f1, characteristicUUID: "FFF1", timestamp: Date(), uptime: 21.0)
        XCTAssertEqual(activeObs.count, 1)
        XCTAssertEqual(activeObs[0].powerEvidence?.tier, .motionDerived)
        XCTAssertEqual(activeObs[0].powerEvidence?.state, .on)

        // Low-speed / 35W active frame (rpm=20, vdc=50.00V, idc=0.70A -> 35.0W) -> .on with .motionDerived
        var lowActiveBytes = [UInt8](repeating: 0, count: 40)
        lowActiveBytes[0] = 0xAA; lowActiveBytes[1] = 0x55; lowActiveBytes[2] = 0x26; lowActiveBytes[3] = 0x62
        lowActiveBytes[4] = 0x14; lowActiveBytes[5] = 0x00 // rpm = 20
        lowActiveBytes[10] = 0x88; lowActiveBytes[11] = 0x13 // 50.00V
        lowActiveBytes[12] = 0x23; lowActiveBytes[13] = 0x00 // 35 * 0.02 = 0.70A -> 35.0W
        lowActiveBytes.append(UInt8(lowActiveBytes.reduce(0) { ($0 + Int($1)) & 0xFF }))
        let lowActiveObs = driver.ingestNotification(data: Data(lowActiveBytes), characteristicUUID: "FFF1", timestamp: Date(), uptime: 22.0)
        XCTAssertEqual(lowActiveObs.count, 1)
        XCTAssertEqual(lowActiveObs[0].motorRPM, 20)
        XCTAssertEqual(lowActiveObs[0].powerWatts ?? 0, 35.0, accuracy: 0.01)
        XCTAssertEqual(lowActiveObs[0].powerEvidence?.tier, .motionDerived)
        XCTAssertEqual(lowActiveObs[0].powerEvidence?.state, .on)
    }

    // MARK: - 10,000-Iteration Parser Fuzz Test

    func testLingboParser10000IterationFuzzNeverCrashes() throws {
        var prng = SeededPRNG(seed: 0x4C49_4E47_424F_2026)
        var acc = LingboFrameAccumulator()
        let policy = LingboCommandGuardPolicy()
        let realF1 = try XCTUnwrap(LingboProtocol.data(fromHex: realFrame1Hex))

        for i in 0..<10_000 {
            let mode = i % 5
            let rawData: Data
            if mode == 0 {
                // Random garbage bytes with non-zero slice
                let count = prng.nextInt(64)
                let bytes = prng.nextBytes(count: count + 2)
                rawData = Data(bytes).dropFirst(prng.nextInt(3))
            } else if mode == 1 {
                // Mutated AA 55 frame with random length byte
                var bytes = [UInt8]([0xAA, 0x55, UInt8(prng.nextInt(256)), UInt8(prng.nextInt(256))])
                bytes.append(contentsOf: prng.nextBytes(count: prng.nextInt(48)))
                rawData = Data(bytes)
            } else if mode == 2 {
                // Truncated real frame + random suffix
                let prefixLen = prng.nextInt(realF1.count + 1)
                var bytes = Array(realF1.prefix(prefixLen))
                bytes.append(contentsOf: prng.nextBytes(count: prng.nextInt(12)))
                rawData = Data(bytes)
            } else if mode == 3 {
                // Concatenated sliced real frames with corrupted byte
                var combined = Array(realF1) + Array(realF1)
                if !combined.isEmpty {
                    combined[prng.nextInt(combined.count)] ^= UInt8(1 + prng.nextInt(255))
                }
                let sliceStart = prng.nextInt(min(4, combined.count + 1))
                rawData = Data(combined).dropFirst(sliceStart)
            } else {
                // Valid checksum over random payload length 5...45
                let total = 5 + prng.nextInt(41)
                var bytes = prng.nextBytes(count: total - 1)
                bytes[0] = 0xAA
                bytes[1] = 0x55
                bytes[2] = UInt8(total - 3)
                bytes[3] = [0x62, 0x60, 0x50, 0x41, 0x22, 0x10, 0x01, 0x20, 0xE2, 0xFF][prng.nextInt(10)]
                bytes.append(LingboProtocol.checksum(of: bytes))
                rawData = Data([0xAA] + bytes).dropFirst(1)
            }

            _ = LingboProtocol.verifyChecksum(rawData)
            _ = LingboProtocol.isValidReadParamSlotReply(rawData)
            _ = LingboProtocol.parseFOCMonitor(
                rawData,
                circumferenceMeters: 1.26,
                motorIBase: prng.nextInt(10_000),
                gearRatio: 1.5,
                speedCalibrationFactor: 1.05
            )
            _ = LingboProtocol.parseMotorCoeff(rawData)
            _ = LingboProtocol.parseControllerBasic(rawData)
            _ = policy.validateOutbound(rawData, permission: .readOnlyTelemetry)

            let frames = acc.feed(rawData)
            for frame in frames {
                _ = LingboProtocol.parseFOCMonitor(frame, circumferenceMeters: 1.26)
                _ = LingboProtocol.parseMotorCoeff(frame)
                _ = LingboProtocol.parseControllerBasic(frame)
            }
            if i % 500 == 0 {
                acc.reset()
            }
        }
    }

    func testLingboVehicleConfigAutoConnectDefaultsTrueAndRoundTrips() throws {
        // Legacy JSON missing autoConnect must default to true for seamless auto-connect
        let legacyJSON = #"{"adaptivePollingEnabled":true,"manualPollIntervalMs":200,"isAlwaysPowered":false}"#
        let decodedLegacy = try JSONDecoder().decode(LingboVehicleConfig.self, from: Data(legacyJSON.utf8))
        XCTAssertTrue(decodedLegacy.autoConnect)

        // Explicit false persists across VehicleProfile encoding and configures driver.autoConnectEnabled
        let driver = LingboControllerDriver()
        XCTAssertTrue(driver.autoConnectEnabled)

        var profile = VehicleProfile(name: "TestLingbo", controllerPluginID: LingboControllerDriver.pluginID)
        let disabledCfg = LingboVehicleConfig(autoConnect: false, adaptivePollingEnabled: false, manualPollIntervalMs: 300)
        profile.pluginConfigs[LingboControllerDriver.pluginID] = disabledCfg.encodedData()

        driver.configure(profile: profile)
        XCTAssertFalse(driver.autoConnectEnabled)
        XCTAssertEqual(LingboVehicleConfig.decode(from: profile).autoConnect, false)
    }

    // MARK: - Wave 1 Foundation Upgrades & Real-Hardware Protocol Fixes

    func testFFC0SecretBondingFallbackChannelsAndCapabilities() {
        let driver = LingboControllerDriver()
        let caps = driver.capabilities
        XCTAssertEqual(caps.passwordPolicy, .numeric6Digits)
        XCTAssertTrue(caps.usesWheelGeometryForSpeed)
        XCTAssertFalse(caps.usesPolePairsForSpeed)
        XCTAssertTrue(caps.supportsSpeedCalibrationFactor)
        XCTAssertTrue(caps.supportsAdaptivePolling)
        XCTAssertTrue(caps.usesRandomAddressPerBoot)
        XCTAssertEqual(driver.extraHandshakeGraceSeconds, 2.0, accuracy: 0.0001)
        XCTAssertTrue(driver.supportsWriteModeAutoFlip)

        let profile = VehicleProfile.template(name: "LingboSecret", controllerPluginID: LingboControllerDriver.pluginID)
        driver.configure(profile: profile, secret: "654321")

        let lp = driver.linkProfile
        XCTAssertTrue(lp.usesRandomAddressPerBoot)
        XCTAssertEqual(lp.additionalChannels.count, 3)
        XCTAssertEqual(lp.additionalChannels[0], BLEGATTChannel(
            serviceUUID: LingboProtocol.ffe0ServiceUUIDString,
            writeCharacteristicUUID: LingboProtocol.ffe2CharacteristicUUIDString,
            notifyCharacteristicUUID: LingboProtocol.ffe1CharacteristicUUIDString
        ))
        XCTAssertEqual(lp.additionalChannels[1], BLEGATTChannel(
            serviceUUID: LingboProtocol.ffe0ServiceUUIDString,
            writeCharacteristicUUID: LingboProtocol.ffe1CharacteristicUUIDString,
            notifyCharacteristicUUID: LingboProtocol.ffe1CharacteristicUUIDString
        ))
        XCTAssertEqual(lp.additionalChannels[2], BLEGATTChannel(
            serviceUUID: LingboProtocol.fe40ServiceUUIDString,
            writeCharacteristicUUID: LingboProtocol.fe40WriteCharacteristicUUIDString,
            notifyCharacteristicUUID: LingboProtocol.fe40NotifyCharacteristicUUIDString
        ))
        XCTAssertEqual(lp.preSubscribeAuthWrite?.serviceUUID, LingboProtocol.atBondServiceUUIDString)
        XCTAssertEqual(lp.preSubscribeAuthWrite?.characteristicUUID, "")
        XCTAssertEqual(lp.preSubscribeAuthWrite?.payload, Data("AT+BOND=654321\r\n".utf8))
        XCTAssertEqual(lp.preSubscribeAuthWrite?.postWriteDelaySeconds ?? 0, 0.12, accuracy: 0.0001)
        XCTAssertEqual(lp.preSubscribeAuthWrite?.requirePinnedPeripheralID, true)

        // Invalid non-6-digit secrets must NOT produce a preSubscribeAuthWrite
        let badSecretLP = driver.linkProfile(forDeviceNameHint: "LBMC", secret: "12345")
        XCTAssertNil(badSecretLP.preSubscribeAuthWrite)
        let alphaSecretLP = driver.linkProfile(forDeviceNameHint: "LBMC", secret: "BOND99")
        XCTAssertNil(alphaSecretLP.preSubscribeAuthWrite)

        // Legacy config non-6-digit fallback keeps E2E_T1_A8_01 compatible when secret is nil
        let legacyDriver = LingboControllerDriver(config: LingboVehicleConfig(ffc0Password: "BOND99"))
        let legacyLP = legacyDriver.linkProfile(forDeviceNameHint: "LB_Controller", secret: nil)
        XCTAssertEqual(legacyLP.preSubscribeAuthWrite?.serviceUUID, LingboProtocol.serviceUUIDString)
        XCTAssertEqual(legacyLP.preSubscribeAuthWrite?.characteristicUUID, LingboProtocol.authCharacteristicUUIDString)
        XCTAssertEqual(legacyLP.preSubscribeAuthWrite?.payload, Data("AT+BOND=BOND99\r\n".utf8))
    }

    func testCommandGuardAllowsReadParamSlotAnd5Byte6ByteQueriesOnly() {
        let policy = LingboCommandGuardPolicy()
        XCTAssertEqual(policy.validateOutbound(LingboProtocol.readParamSlot, permission: .readOnlyTelemetry), .allowed)
        XCTAssertEqual(policy.validateOutbound(LingboProtocol.queryMotorCoeffShort, permission: .readOnlyTelemetry), .allowed)
        XCTAssertEqual(policy.validateOutbound(LingboProtocol.queryFOCMonitorShort, permission: .readOnlyTelemetry), .allowed)
        XCTAssertEqual(policy.validateOutbound(LingboProtocol.queryMotorCoeff, permission: .readOnlyTelemetry), .allowed)
        XCTAssertEqual(policy.validateOutbound(LingboProtocol.queryFOCMonitor, permission: .readOnlyTelemetry), .allowed)

        // Non-zero startIndex slice of readParamSlot must pass cleanly
        let slicedSlot = (Data([0x99, 0x88]) + LingboProtocol.readParamSlot).dropFirst(2)
        XCTAssertEqual(policy.validateOutbound(slicedSlot, permission: .readOnlyTelemetry), .allowed)

        // Mutated 0x10 payload with valid checksum MUST be rejected (fail-closed)
        var badSlot: [UInt8] = [0xAA, 0x55, 0x06, 0x10, 0xB0, 0xB1, 0xB2, 0xFF]
        badSlot.append(LingboProtocol.checksum(of: badSlot))
        XCTAssertFalse(policy.validateOutbound(Data(badSlot), permission: .explicitUserPairing).isAllowed)

        // Non-zero param on 0x22 with valid checksum MUST be rejected
        var badFoc: [UInt8] = [0xAA, 0x55, 0x03, 0x22, 0x01]
        badFoc.append(LingboProtocol.checksum(of: badFoc))
        XCTAssertFalse(policy.validateOutbound(Data(badFoc), permission: .explicitUserPairing).isAllowed)
    }

    func testHandshakeBurstWriteModeFlipAndMotorCoeffRetryPlan() throws {
        let driver = LingboControllerDriver()
        let hs = driver.initialHandshakeFrames()
        XCTAssertEqual(hs.map(\.data), [
            LingboProtocol.readParamSlot,
            LingboProtocol.queryControllerBasic,
            LingboProtocol.queryMotorCoeff,
            LingboProtocol.queryFOCMonitor
        ])
        XCTAssertEqual(hs.map(\.delayAfterMs), [80, 80, 80, 0])
        XCTAssertEqual(driver.onWriteModeFlipped(uptime: 5.0), hs)

        // Before 1.2s from connectedAtUptime: normal FOC poll only
        let plan0 = driver.nextPollPlan(
            speedKmh: 20.0,
            powerWatts: 500.0,
            nowUptime: 10.5,
            connectedAtUptime: 10.0,
            lastRealtimeUptime: 10.4,
            lastWriteUptime: 10.4
        )
        XCTAssertEqual(plan0.frames.map(\.data), [LingboProtocol.queryFOCMonitor])
        XCTAssertEqual(plan0.nextPollIntervalMs, 100)

        // At +1.2s without 0x60 reply: retry #1 sends queryMotorCoeff (60ms) + queryFOCMonitor
        let retry1 = driver.nextPollPlan(
            speedKmh: 0.0,
            powerWatts: 0.0,
            nowUptime: 12.1,
            connectedAtUptime: 10.0,
            lastRealtimeUptime: 11.9,
            lastWriteUptime: 11.9
        )
        XCTAssertEqual(retry1.frames.map(\.data), [LingboProtocol.queryMotorCoeff, LingboProtocol.queryFOCMonitor])
        XCTAssertEqual(retry1.frames[0].delayAfterMs, 60)
        XCTAssertEqual(retry1.nextPollIntervalMs, 300)

        // At +2.5s (1.3s after retry #1): retry #2 fires
        let retry2 = driver.nextPollPlan(
            speedKmh: 15.0,
            powerWatts: 300.0,
            nowUptime: 13.4,
            connectedAtUptime: 10.0,
            lastRealtimeUptime: 13.3,
            lastWriteUptime: 13.3
        )
        XCTAssertEqual(retry2.frames.map(\.data), [LingboProtocol.queryMotorCoeff, LingboProtocol.queryFOCMonitor])
        XCTAssertEqual(retry2.nextPollIntervalMs, 100)

        // Max 2 retries reached -> no retry #3 even after another 2.0s
        let afterMax = driver.nextPollPlan(
            speedKmh: 15.0,
            powerWatts: 300.0,
            nowUptime: 16.0,
            connectedAtUptime: 10.0,
            lastRealtimeUptime: 15.9,
            lastWriteUptime: 15.9
        )
        XCTAssertEqual(afterMax.frames.map(\.data), [LingboProtocol.queryFOCMonitor])

        // Reset session, deliver 0x60 reply -> no retries needed
        driver.resetSession()
        let coeffData = try XCTUnwrap(LingboProtocol.data(fromHex: "aa550d60ee01c01232006400110807e3"))
        let coeffObs = driver.ingestNotification(data: coeffData, characteristicUUID: "FFE1", timestamp: Date(), uptime: 20.5)
        XCTAssertEqual(coeffObs.count, 1)
        let afterCoeff = driver.nextPollPlan(
            speedKmh: 20.0,
            powerWatts: 400.0,
            nowUptime: 25.0,
            connectedAtUptime: 20.0,
            lastRealtimeUptime: 24.9,
            lastWriteUptime: 24.9
        )
        XCTAssertEqual(afterCoeff.frames.map(\.data), [LingboProtocol.queryFOCMonitor])
    }

    func testBigEndianCoeffSubZeroShortTempAbsRpmSummaryAndHotReload() throws {
        // 1. 0x60 Big-Endian iBase / vBase fallback (iBase = 500 = 0x01F4 BE -> LE would be 0xF401 = -3071 or 62465;
        //    use iBase = 0x0125 = 293 BE -> LE = 0x2501 = 9473 (> 8192 implausible!), vBase = 7200 = 0x1C20 BE -> 72.00V)
        var beCoeff: [UInt8] = [0xAA, 0x55, 0x0D, 0x60]
        beCoeff.append(contentsOf: [0x01, 0x25]) // BE iBase = 293; LE = 9473 (implausible)
        beCoeff.append(contentsOf: [0x1C, 0x20]) // BE vBase = 7200 (72.00V)
        beCoeff.append(contentsOf: [UInt8](repeating: 0, count: 7))
        beCoeff.append(LingboProtocol.checksum(of: beCoeff))
        let parsedBECoeff = try XCTUnwrap(LingboProtocol.parseMotorCoeff(Data(beCoeff)))
        XCTAssertEqual(parsedBECoeff.iBase, 293)
        XCTAssertEqual(parsedBECoeff.vBaseVolts ?? 0, 72.0, accuracy: 0.01)

        // 1b. All-0xFF sentinel 0x60 frame MUST return nil (never corrupt motorIBase to 1)
        var sentinelCoeff = [UInt8](repeating: 0xFF, count: 15)
        sentinelCoeff[0] = 0xAA; sentinelCoeff[1] = 0x55; sentinelCoeff[2] = 0x0D; sentinelCoeff[3] = 0x60
        sentinelCoeff.append(LingboProtocol.checksum(of: sentinelCoeff))
        XCTAssertNil(LingboProtocol.parseMotorCoeff(Data(sentinelCoeff)))

        // 1c. 41-byte long frame also supports winter sub-zero temperatures (-8 C ECU, -3 C motor)
        var longSubZero = [UInt8](repeating: 0, count: 40)
        longSubZero[0] = 0xAA; longSubZero[1] = 0x55; longSubZero[2] = 0x26; longSubZero[3] = 0x62
        let negLongEcu = UInt16(bitPattern: Int16(-8))
        longSubZero[14] = UInt8(negLongEcu & 0xFF); longSubZero[15] = UInt8(negLongEcu >> 8)
        let negLongMotor = UInt16(bitPattern: Int16(-3))
        longSubZero[16] = UInt8(negLongMotor & 0xFF); longSubZero[17] = UInt8(negLongMotor >> 8)
        longSubZero.append(LingboProtocol.checksum(of: longSubZero))
        let parsedLongSubZero = try XCTUnwrap(LingboProtocol.parseFOCMonitor(Data(longSubZero), circumferenceMeters: 1.42))
        XCTAssertEqual(parsedLongSubZero.ecuTemp, -8)
        XCTAssertEqual(parsedLongSubZero.motorTemp, -3)

        // 2. 0x62 error-bit status (0xE2, bit7=1) and request echo (0x22, bit6=0) must be rejected
        var errFrame = Array(try XCTUnwrap(LingboProtocol.data(fromHex: realFrame1Hex)))
        errFrame[3] = 0xE2
        errFrame[errFrame.count - 1] = LingboProtocol.checksum(of: Array(errFrame.dropLast()))
        XCTAssertNil(LingboProtocol.parseFOCMonitor(Data(errFrame), circumferenceMeters: 1.42))

        errFrame[3] = 0x22
        errFrame[errFrame.count - 1] = LingboProtocol.checksum(of: Array(errFrame.dropLast()))
        XCTAssertNil(LingboProtocol.parseFOCMonitor(Data(errFrame), circumferenceMeters: 1.42))

        // 3. 19-byte short frame with winter sub-zero temperatures (-12 C ECU, -5 C motor) and negative RPM (-300 rpm)
        var shortFrame = [UInt8](repeating: 0, count: 18)
        shortFrame[0] = 0xAA; shortFrame[1] = 0x55; shortFrame[2] = 16; shortFrame[3] = 0x62
        let negRpm = UInt16(bitPattern: Int16(-300))
        shortFrame[4] = UInt8(negRpm & 0xFF); shortFrame[5] = UInt8(negRpm >> 8)
        shortFrame[10] = 0x20; shortFrame[11] = 0x1C // 72.00V
        shortFrame[12] = 0xF4; shortFrame[13] = 0x01 // +10.00A (500 / 50)
        let negEcu = UInt16(bitPattern: Int16(-12))
        shortFrame[14] = UInt8(negEcu & 0xFF); shortFrame[15] = UInt8(negEcu >> 8)
        let negMotor = UInt16(bitPattern: Int16(-5))
        shortFrame[16] = UInt8(negMotor & 0xFF); shortFrame[17] = UInt8(negMotor >> 8)
        shortFrame.append(LingboProtocol.checksum(of: shortFrame))

        let driver = LingboControllerDriver()
        let profile = VehicleProfile.template(
            name: "WinterLingbo",
            controllerPluginID: LingboControllerDriver.pluginID,
            calibration: CalibrationSpec(
                circumferenceMeters: 1.42,
                speedCalibrationFactor: 1.10,
                gearRatio: 2.0
            )
        )
        driver.configure(profile: profile, secret: nil)

        // Deliver basic info first on FE400003 fallback characteristic
        var basicBytes: [UInt8] = [0xAA, 0x55, 0x09, 0x41]
        basicBytes.append(contentsOf: Array("LB72182".utf8))
        basicBytes.append(LingboProtocol.checksum(of: basicBytes))
        _ = driver.ingestNotification(
            data: Data(basicBytes),
            characteristicUUID: LingboProtocol.fe40NotifyCharacteristicUUIDString,
            timestamp: Date(),
            uptime: 10.0
        )

        // Restricted NUS notify characteristic must be ignored
        let nusIgnored = driver.ingestNotification(
            data: Data(shortFrame),
            characteristicUUID: "6E400003-B5A3-F393-E0A9-E50E24DCCA9E",
            timestamp: Date(),
            uptime: 10.1
        )
        XCTAssertTrue(nusIgnored.isEmpty)

        // Short frame on FFE1 fallback characteristic decodes sub-zero temps, abs(rpm) speed, and ControllerTelemetrySummary
        let obsList = driver.ingestNotification(
            data: Data(shortFrame),
            characteristicUUID: "FFE1",
            timestamp: Date(),
            uptime: 10.2
        )
        XCTAssertEqual(obsList.count, 1)
        let obs = obsList[0]
        XCTAssertEqual(obs.controllerTempC ?? 999, -12.0, accuracy: 0.01)
        XCTAssertEqual(obs.motorTempC ?? 999, -5.0, accuracy: 0.01)
        let expectedSpeed = (300.0 / 2.0) * 1.42 * 60.0 / 1000.0 * 1.10
        XCTAssertEqual(obs.speedKmh ?? 0, expectedSpeed, accuracy: 0.001)
        XCTAssertEqual(obs.controllerSummary?.protocolLabel, "凌博(AA55 短帧)")
        XCTAssertEqual(obs.controllerSummary?.controllerModel, "LB72182")
        XCTAssertEqual(obs.controllerSummary?.hasFault, false)
        XCTAssertGreaterThanOrEqual(obs.controllerSummary?.validFrames ?? 0, 2)

        // Hot-reload calibration without session reconnect
        var updatedProfile = profile
        updatedProfile.calibration.gearRatio = 1.0
        updatedProfile.calibration.speedCalibrationFactor = 1.0
        XCTAssertFalse(driver.requiresSessionReconnect(from: profile, oldSecret: nil, to: updatedProfile, newSecret: nil))
        XCTAssertTrue(driver.requiresSessionReconnect(from: profile, oldSecret: nil, to: updatedProfile, newSecret: "123456"))

        driver.configure(profile: updatedProfile, secret: nil)
        let recomputed = try XCTUnwrap(driver.recomputeDerivedObservationIfPossible(timestamp: Date(), uptime: 10.5))
        XCTAssertEqual(recomputed.speedKmh ?? 0, 300.0 * 1.42 * 60.0 / 1000.0, accuracy: 0.001)
        XCTAssertEqual(recomputed.controllerSummary?.controllerModel, "LB72182")
    }

    func testMatchConfidenceExcludesNewControllerAndBMSBrandsAndAcceptsGoldenMotor() {
        let driver = LingboControllerDriver()
        let boundID = UUID()

        let excludedNames = [
            "SPD-72200", "HW_FOC_01", "HOBBYWING-X", "好盈电控",
            "VITMC-400", "BLE_VIT_01", "YANXIN-72V", "雁鑫控",
            "BST-200A", "AUSI-F750", "SUNIU-300", "速牛控制器",
            "YUANQU-72", "YUNQU-72", "FD-72360", "FD_CTRL", "CONTROLDM", "ANPEI-A8",
            "TIANPOWER-BMS", "TIANPWR-16S", "BLUEBABE-BMS", "蓝宝BMS",
            "XIAOXIANG-BMS", "YANYANG-20S", "YY-BMS", "YY_20S", "YYBMS-01",
            "LUXING-BMS", "HBB-LED", "LEDDMX-01"
        ]
        for name in excludedNames {
            let p = BLEDiscoveredPeripheral(
                id: boundID,
                name: name,
                rssi: -45,
                advertisedServiceUUIDs: ["FFF0"]
            )
            XCTAssertEqual(driver.matchConfidence(for: p, boundPeripheralID: boundID), 0, "Expected 0 for excluded \(name)")
        }

        let goldenMotor = BLEDiscoveredPeripheral(
            id: UUID(),
            name: "GOLDENMOTOR-VEC",
            rssi: -46,
            advertisedServiceUUIDs: [LingboProtocol.fe40ServiceUUIDString]
        )
        XCTAssertEqual(driver.matchConfidence(for: goldenMotor, boundPeripheralID: nil), 90)
    }
}
