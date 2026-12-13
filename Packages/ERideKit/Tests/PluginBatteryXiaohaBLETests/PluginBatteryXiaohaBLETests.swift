// SPDX-License-Identifier: GPL-3.0-or-later

import ERideDomain
import Foundation
import PluginBatteryXiaohaBLE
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

    mutating func nextASCIIString(length: Int, alphabet: [Character]) -> String {
        guard length > 0, !alphabet.isEmpty else { return "" }
        var chars: [Character] = []
        chars.reserveCapacity(length)
        for _ in 0..<length {
            chars.append(alphabet[nextInt(alphabet.count)])
        }
        return String(chars)
    }
}

final class PluginBatteryXiaohaBLETests: XCTestCase {
    func testBroadcastNameParsingValidAndInvalidCases() throws {
        let id = UUID()
        let fixedDate = Date(timeIntervalSince1970: 1_700_000_000)

        // Standard 3-digit SOC
        let r46 = try XCTUnwrap(
            XiaohaBLEProtocol.parse(
                name: "HBB1000000001SOC046",
                peripheralID: id,
                rssi: -62,
                observedAt: fixedDate,
                uptime: 12.5
            )
        )
        XCTAssertEqual(r46.percent, 46)
        XCTAssertEqual(r46.devicePrefix, "HBB1000000001")
        XCTAssertEqual(r46.rawName, "HBB1000000001SOC046")
        XCTAssertEqual(r46.peripheralID, id)
        XCTAssertEqual(r46.rssi, -62)
        XCTAssertEqual(r46.observedAt, fixedDate)
        XCTAssertEqual(r46.observedUptime, 12.5, accuracy: 0.0001)

        // 2-digit SOC, boundaries 00 / 000 / 100
        XCTAssertEqual(XiaohaBLEProtocol.parse(name: "HBB1000000001SOC46", peripheralID: id, rssi: -60)?.percent, 46)
        XCTAssertEqual(XiaohaBLEProtocol.parse(name: "HBBSOC50", peripheralID: id, rssi: -60)?.percent, 50)
        XCTAssertEqual(XiaohaBLEProtocol.parse(name: "HBBSOC50", peripheralID: id, rssi: -60)?.devicePrefix, "HBB")
        XCTAssertEqual(XiaohaBLEProtocol.parse(name: "HBB1000000001SOC00", peripheralID: id, rssi: -60)?.percent, 0)
        XCTAssertEqual(XiaohaBLEProtocol.parse(name: "HBB1000000001SOC000", peripheralID: id, rssi: -60)?.percent, 0)
        XCTAssertEqual(XiaohaBLEProtocol.parse(name: "HBB1000000001SOC099", peripheralID: id, rssi: -60)?.percent, 99)
        XCTAssertEqual(XiaohaBLEProtocol.parse(name: "HBB1000000001SOC100", peripheralID: id, rssi: -60)?.percent, 100)

        // Lowercase, whitespace trimming, separator trimming, and backwards SOC matching
        let lower = try XCTUnwrap(
            XiaohaBLEProtocol.parse(name: "  hbb-001_soc072 \n", peripheralID: id, rssi: -58)
        )
        XCTAssertEqual(lower.percent, 72)
        XCTAssertEqual(lower.devicePrefix, "HBB-001")
        XCTAssertEqual(lower.rawName, "hbb-001_soc072")

        let doubleSOC = try XCTUnwrap(
            XiaohaBLEProtocol.parse(name: "HBB_SOC_123SOC046", peripheralID: id, rssi: -55)
        )
        XCTAssertEqual(doubleSOC.percent, 46)
        XCTAssertEqual(doubleSOC.devicePrefix, "HBB_SOC_123")

        let dashTrim = try XCTUnwrap(
            XiaohaBLEProtocol.parse(name: "HBB---SOC088", peripheralID: id, rssi: -55)
        )
        XCTAssertEqual(dashTrim.percent, 88)
        XCTAssertEqual(dashTrim.devicePrefix, "HBB")

        // Invalid names MUST be rejected
        let invalidNames: [String] = [
            "",
            "   ",
            "HBBSOC5",
            "HBB1000000001SOC1",
            "HBB1000000001SOC101",
            "HBB1000000001SOC199",
            "HBB1000000001SOC999",
            "HBB1000000001SOC0050",
            "HBB1000000001SOC",
            "HBB1000000001SOC-5",
            "HBB1000000001SOC+50",
            "HBB1000000001SOC50%",
            "HBB1000000001SOC 50",
            "HBB1000000001SOC046X",
            "HBB_SOC_050",
            "HBB1000000001SOC\u{0665}\u{0660}",
            "HBB1000000001SOC0\u{0301}5",
            "XYZ1000000001SOC046",
            "-HBB1000000001SOC046",
            "HBB1000000001",
            "SOC050",
            "JK-B2A8S20P",
            "DL-40D63C3223A2",
            "NINEBOT-F90"
        ]
        for bad in invalidNames {
            XCTAssertNil(
                XiaohaBLEProtocol.parse(name: bad, peripheralID: id, rssi: -60),
                "Expected nil for invalid name '\(bad)'"
            )
        }
    }

    func testLocalNamePrecedenceAndFallbackToPeripheralName() throws {
        let id = UUID()

        // localName updates live while CBPeripheral.name can stay cached — localName MUST win
        let liveLocal = BLEDiscoveredPeripheral(
            id: id,
            name: "HBB1000000001SOC046",
            rssi: -58,
            localName: "HBB1000000001SOC045"
        )
        let parsedLive = try XCTUnwrap(XiaohaBLEProtocol.parse(peripheral: liveLocal, uptime: 10.0))
        XCTAssertEqual(parsedLive.percent, 45)
        XCTAssertEqual(parsedLive.rawName, "HBB1000000001SOC045")

        // Fallback to peripheral.name when localName is nil or non-Xiaoha
        let fallbackNil = BLEDiscoveredPeripheral(
            id: id,
            name: "HBB1000000001SOC077",
            rssi: -60,
            localName: nil
        )
        XCTAssertEqual(XiaohaBLEProtocol.parse(peripheral: fallbackNil, uptime: 11.0)?.percent, 77)

        let fallbackNonXiaohaLocal = BLEDiscoveredPeripheral(
            id: id,
            name: "HBB1000000001SOC078",
            rssi: -60,
            localName: "Generic BLE"
        )
        XCTAssertEqual(XiaohaBLEProtocol.parse(peripheral: fallbackNonXiaohaLocal, uptime: 12.0)?.percent, 78)

        // Empty peripheral.name with valid localName succeeds
        let localOnly = BLEDiscoveredPeripheral(
            id: id,
            name: "",
            rssi: -55,
            localName: "HBB2000000002SOC091"
        )
        let parsedLocalOnly = try XCTUnwrap(XiaohaBLEProtocol.parse(peripheral: localOnly, uptime: 13.0))
        XCTAssertEqual(parsedLocalOnly.percent, 91)
        XCTAssertEqual(parsedLocalOnly.devicePrefix, "HBB2000000002")
    }

    func testPassiveDriverContractAndObservationPayload() throws {
        let driver = XiaohaBLEDriver()
        XCTAssertEqual(driver.pluginID, "battery.xiaoha_ble")
        XCTAssertEqual(XiaohaBLEDriver.settingsDescriptor.pluginID, "battery.xiaoha_ble")
        XCTAssertEqual(XiaohaBLEDriver.settingsDescriptor.displayName, "Xiaoha / 小哈锂电（纯广播）")
        XCTAssertEqual(XiaohaBLEDriver.settingsDescriptor.slotKind, .batteryAndRange)
        XCTAssertTrue(XiaohaBLEDriver.settingsDescriptor.supportsBLEScanning)
        XCTAssertFalse(XiaohaBLEDriver.settingsDescriptor.supportsDedicatedSettingsSheet)
        XCTAssertTrue(driver.passiveAdvertisementOnly)

        // Link profile enforces passive unfiltered scan and NUS exclusion
        let profile = driver.linkProfile
        XCTAssertEqual(profile.slotID, .batteryBMS)
        XCTAssertEqual(profile.pluginID, "battery.xiaoha_ble")
        XCTAssertTrue(profile.serviceUUIDs.isEmpty)
        XCTAssertTrue(profile.notifyCharacteristicUUIDs.isEmpty)
        XCTAssertTrue(profile.writeCharacteristicUUIDs.isEmpty)
        XCTAssertTrue(profile.requiresUnfilteredForegroundScan)
        XCTAssertTrue(profile.excludedServiceUUIDs.contains(XiaohaBLEProtocol.excludedNordicNUSServiceUUID))
        XCTAssertTrue(profile.excludedServiceUUIDs.contains(XiaohaBLEProtocol.excludedNinebotNUSServiceUUID))

        // Zero GATT handshake, poll, or notification output
        XCTAssertTrue(driver.initialHandshakeCommands().isEmpty)
        XCTAssertNil(driver.pollCommand(nowUptime: 1.0))
        XCTAssertTrue(driver.pollCommands(nowUptime: 1.0).isEmpty)
        XCTAssertTrue(
            driver.ingestNotification(
                data: Data([0x55, 0xAA, 0x01, 0x02]),
                characteristicUUID: "FFE1",
                timestamp: Date(),
                uptime: 1.0
            ).isEmpty
        )

        // Passive advertisement emits structured observation with BMSTelemetrySummary and diagnostics
        let fixedDate = Date(timeIntervalSince1970: 1_700_000_123)
        let peripheral = BLEDiscoveredPeripheral(
            id: UUID(),
            name: "HBB1000000001SOC046",
            rssi: -61,
            localName: "HBB1000000001SOC046",
            lastSeen: fixedDate
        )
        let obs = try XCTUnwrap(driver.ingestAdvertisement(peripheral, uptime: 50.0))
        XCTAssertEqual(obs.origin.domain, .batteryBMS)
        XCTAssertEqual(obs.origin.pluginID, "battery.xiaoha_ble")
        XCTAssertEqual(obs.observedUptime, 50.0, accuracy: 0.0001)
        XCTAssertEqual(obs.timestamp, fixedDate)
        XCTAssertEqual(obs.batteryPercent ?? -1, 46.0, accuracy: 0.0001)
        XCTAssertNil(obs.batteryVoltageVolts)
        XCTAssertNil(obs.powerEvidence)
        XCTAssertEqual(obs.bmsSummary?.protocolLabel, "小哈锂电广播")
        XCTAssertEqual(obs.bmsSummary?.deviceModel, "HBB1000000001")
        XCTAssertEqual(obs.diagnostics["xiaoha.prefix"], "HBB1000000001")
        XCTAssertEqual(obs.diagnostics["xiaoha.rawName"], "HBB1000000001SOC046")
        XCTAssertEqual(obs.diagnostics["xiaoha.rssi"], "-61")
        XCTAssertEqual(obs.diagnostics["xiaoha.percent"], "46")

        // Freshness window & session reset
        XCTAssertEqual(driver.freshReading(atUptime: 100.0)?.percent, 46)
        XCTAssertEqual(driver.freshReading(atUptime: 230.0)?.percent, 46)
        XCTAssertNil(driver.freshReading(atUptime: 230.1))
        driver.resetSession()
        XCTAssertNil(driver.lastReading)
        XCTAssertNil(driver.activeDevicePrefix)
    }

    func testPrefixAndUUIDBindingAntiNeighborInterference() throws {
        let ownID1 = UUID()
        let ownIDRotated = UUID()
        let neighborID = UUID()

        let ownReading = try XCTUnwrap(
            XiaohaBLEProtocol.parse(name: "HBB1000000001SOC068", peripheralID: ownID1, rssi: -64)
        )
        let ownRotatedReading = try XCTUnwrap(
            XiaohaBLEProtocol.parse(name: "HBB1000000001SOC067", peripheralID: ownIDRotated, rssi: -63)
        )
        let neighborReading = try XCTUnwrap(
            XiaohaBLEProtocol.parse(name: "HBB2000000002SOC025", peripheralID: neighborID, rssi: -42)
        )

        // Pure helper tests: unbound, prefix-only, UUID-only, and both
        XCTAssertTrue(XiaohaBLEProtocol.matchesBinding(reading: ownReading, boundPrefix: nil, boundPeripheralID: nil))
        XCTAssertTrue(XiaohaBLEProtocol.matchesBinding(reading: neighborReading, boundPrefix: nil, boundPeripheralID: nil))

        XCTAssertTrue(XiaohaBLEProtocol.matchesBinding(reading: ownReading, boundPrefix: "hbb1000000001", boundPeripheralID: nil))
        XCTAssertTrue(XiaohaBLEProtocol.matchesBinding(reading: ownRotatedReading, boundPrefix: "HBB1000000001", boundPeripheralID: nil))
        XCTAssertFalse(XiaohaBLEProtocol.matchesBinding(reading: neighborReading, boundPrefix: "HBB1000000001", boundPeripheralID: nil))

        XCTAssertTrue(XiaohaBLEProtocol.matchesBinding(reading: ownReading, boundPrefix: nil, boundPeripheralID: ownID1))
        XCTAssertFalse(XiaohaBLEProtocol.matchesBinding(reading: ownRotatedReading, boundPrefix: nil, boundPeripheralID: ownID1))
        XCTAssertFalse(XiaohaBLEProtocol.matchesBinding(reading: neighborReading, boundPrefix: nil, boundPeripheralID: ownID1))

        // Prefix + old UUID still survives CoreBluetooth UUID rotation while rejecting neighbor
        XCTAssertTrue(XiaohaBLEProtocol.matchesBinding(reading: ownRotatedReading, boundPrefix: "HBB1000000001", boundPeripheralID: ownID1))
        XCTAssertFalse(XiaohaBLEProtocol.matchesBinding(reading: neighborReading, boundPrefix: "HBB1000000001", boundPeripheralID: ownID1))

        // Driver with boundPrefix: stronger adjacent bike at traffic light is strictly rejected
        let prefixDriver = XiaohaBLEDriver(config: XiaohaBLEConfig(boundPrefix: "HBB1000000001", minRSSI: -95))
        let ownP1 = BLEDiscoveredPeripheral(id: ownID1, name: "HBB1000000001SOC068", rssi: -68)
        let ownPRotated = BLEDiscoveredPeripheral(id: ownIDRotated, name: "HBB1000000001SOC067", rssi: -66)
        let neighborStrong = BLEDiscoveredPeripheral(id: neighborID, name: "HBB2000000002SOC025", rssi: -40)

        XCTAssertEqual(prefixDriver.ingestAdvertisement(ownP1, uptime: 10.0)?.batteryPercent, 68.0)
        XCTAssertNil(prefixDriver.ingestAdvertisement(neighborStrong, uptime: 11.0))
        XCTAssertEqual(prefixDriver.ingestAdvertisement(ownPRotated, uptime: 12.0)?.batteryPercent, 67.0)

        // Driver with boundPeripheralID: rejects neighbor even at stronger RSSI
        let uuidDriver = XiaohaBLEDriver(config: XiaohaBLEConfig(minRSSI: -95), boundPeripheralID: ownID1)
        XCTAssertEqual(uuidDriver.ingestAdvertisement(ownP1, uptime: 10.0)?.batteryPercent, 68.0)
        XCTAssertNil(uuidDriver.ingestAdvertisement(neighborStrong, uptime: 11.0))
        XCTAssertNil(uuidDriver.ingestAdvertisement(ownPRotated, uptime: 12.0))
    }

    func testUnboundStrongestSignalWindowAndHysteresisAntiHijack() throws {
        let driver = XiaohaBLEDriver(
            config: XiaohaBLEConfig(minRSSI: -95),
            switchHysteresisDB: 8,
            activeWindowSeconds: 15.0
        )

        let packA = UUID()
        let packB = UUID()
        let packC = UUID()

        // Below minRSSI (-96) and CoreBluetooth unavailable RSSI sentinel (+127) are rejected
        XCTAssertNil(driver.ingestAdvertisement(BLEDiscoveredPeripheral(id: packA, name: "HBB1000000001SOC080", rssi: -96), uptime: 1.0))
        XCTAssertNil(driver.ingestAdvertisement(BLEDiscoveredPeripheral(id: packA, name: "HBB1000000001SOC080", rssi: 127), uptime: 1.5))
        XCTAssertNil(driver.ingestAdvertisement(BLEDiscoveredPeripheral(id: packA, name: "HBB1000000001SOC080", rssi: -55), uptime: .nan))

        // Pack A becomes active at -58 dBm
        let obsA1 = try XCTUnwrap(driver.ingestAdvertisement(BLEDiscoveredPeripheral(id: packA, name: "HBB1000000001SOC080", rssi: -58), uptime: 10.0))
        XCTAssertEqual(obsA1.batteryPercent, 80.0)
        XCTAssertEqual(driver.activeDevicePrefix, "HBB1000000001")

        // Weak neighbor Pack B at -76 dBm cannot hijack
        XCTAssertNil(driver.ingestAdvertisement(BLEDiscoveredPeripheral(id: packB, name: "HBB2000000002SOC020", rssi: -76), uptime: 11.0))

        // Marginally stronger neighbor Pack B at -54 dBm (+4 dB < 8 dB hysteresis) STILL cannot hijack
        XCTAssertNil(driver.ingestAdvertisement(BLEDiscoveredPeripheral(id: packB, name: "HBB2000000002SOC020", rssi: -54), uptime: 12.0))

        // Same active Pack A updates cleanly even if RSSI fluctuates slightly
        let obsA2 = try XCTUnwrap(driver.ingestAdvertisement(BLEDiscoveredPeripheral(id: packA, name: "HBB1000000001SOC079", rssi: -60), uptime: 13.0))
        XCTAssertEqual(obsA2.batteryPercent, 79.0)

        // Significantly closer Pack C at -50 dBm (+10 dB >= 8 dB hysteresis over -60 dBm) cleanly takes over
        let obsC = try XCTUnwrap(driver.ingestAdvertisement(BLEDiscoveredPeripheral(id: packC, name: "HBB3000000003SOC095", rssi: -50), uptime: 14.0))
        XCTAssertEqual(obsC.batteryPercent, 95.0)
        XCTAssertEqual(driver.activeDevicePrefix, "HBB3000000003")

        // After active window (> 15.0s) expires without hearing Pack C, Pack B at -72 dBm can cleanly take over
        let obsB = try XCTUnwrap(driver.ingestAdvertisement(BLEDiscoveredPeripheral(id: packB, name: "HBB2000000002SOC033", rssi: -72), uptime: 30.0))
        XCTAssertEqual(obsB.batteryPercent, 33.0)
        XCTAssertEqual(driver.activeDevicePrefix, "HBB2000000002")
    }

    func testDenyAllCommandGuardRejectsAllOutboundFrames() {
        let driver = XiaohaBLEDriver()
        XCTAssertTrue(driver.commandGuard is DenyAllCommandGuardPolicy)

        let rawPayloads: [Data] = [
            Data(),
            Data([0x00]),
            Data([0x55, 0xAA, 0x01, 0x02]),
            Data([0xA5, 0x80, 0x90, 0x08]),
            (Data([0xDE, 0xAD]) + Data([0xAA, 0x55, 0x90, 0xEB])).dropFirst(2)
        ]
        let permissions: [BLELinkPermission] = [
            .readOnlyTelemetry,
            .whitelistedDisplayControl,
            .explicitUserPairing
        ]

        for payload in rawPayloads {
            for perm in permissions {
                let result = driver.commandGuard.validateOutbound(payload, permission: perm)
                XCTAssertFalse(result.isAllowed, "DenyAllCommandGuardPolicy MUST reject all writes for \(perm)")
                if case .rejected(let reason) = result {
                    XCTAssertFalse(reason.isEmpty)
                } else {
                    XCTFail("Expected .rejected result")
                }
            }
        }
    }

    func testMatchConfidenceCollisionRejectionAndBindingScores() {
        let boundID = UUID()
        let otherID = UUID()

        let unboundDriver = XiaohaBLEDriver()

        // Valid Xiaoha unbound -> 85; matching boundPeripheralID -> 100; mismatched boundPeripheralID -> 0
        let xiaohaA = BLEDiscoveredPeripheral(id: boundID, name: "HBB1000000001SOC046", rssi: -60)
        let xiaohaB = BLEDiscoveredPeripheral(id: otherID, name: "HBB2000000002SOC082", rssi: -55)
        XCTAssertEqual(unboundDriver.matchConfidence(for: xiaohaA, boundPeripheralID: nil), 85)
        XCTAssertEqual(unboundDriver.matchConfidence(for: xiaohaA, boundPeripheralID: boundID), 100)
        XCTAssertEqual(unboundDriver.matchConfidence(for: xiaohaB, boundPeripheralID: boundID), 0)

        // Prefix-bound driver -> 100 for matching prefix (even with different UUID!), 0 for other prefix
        let prefixDriver = XiaohaBLEDriver(config: XiaohaBLEConfig(boundPrefix: "HBB1000000001"))
        let xiaohaARotated = BLEDiscoveredPeripheral(id: otherID, name: "HBB1000000001SOC044", rssi: -62)
        XCTAssertEqual(prefixDriver.matchConfidence(for: xiaohaA, boundPeripheralID: nil), 100)
        XCTAssertEqual(prefixDriver.matchConfidence(for: xiaohaARotated, boundPeripheralID: nil), 100)
        XCTAssertEqual(prefixDriver.matchConfidence(for: xiaohaARotated, boundPeripheralID: boundID), 100)
        XCTAssertEqual(prefixDriver.matchConfidence(for: xiaohaB, boundPeripheralID: nil), 0)
        XCTAssertEqual(prefixDriver.matchConfidence(for: xiaohaB, boundPeripheralID: boundID), 0)

        // Restricted NUS services MUST return 0 even with valid Xiaoha name and matching boundPeripheralID
        let nusServices: [String] = [
            "6E400001-B5A3-F393-E0A9-E50E24DCCA9E",
            "6E400001-0000-0000-006E-696E65626F74",
            "6e400001-b5a3-f393-e0a9-e50e24dcca9e",
            "6E400001"
        ]
        for nus in nusServices {
            let spoofedNUS = BLEDiscoveredPeripheral(
                id: boundID,
                name: "HBB1000000001SOC046",
                rssi: -45,
                advertisedServiceUUIDs: [nus]
            )
            XCTAssertEqual(unboundDriver.matchConfidence(for: spoofedNUS, boundPeripheralID: boundID), 0, "Expected 0 for NUS \(nus)")
            XCTAssertEqual(prefixDriver.matchConfidence(for: spoofedNUS, boundPeripheralID: boundID), 0, "Expected 0 for NUS \(nus)")
            XCTAssertNil(prefixDriver.ingestAdvertisement(spoofedNUS, uptime: 5.0), "Expected nil ingest for NUS \(nus)")
        }

        // Generic FFE0 / FFF0 / FF00 and other vendor devices MUST return 0 even when bound
        let nonXiaohaPeripherals: [BLEDiscoveredPeripheral] = [
            BLEDiscoveredPeripheral(id: boundID, name: "JK-B2A8S20P", rssi: -50, advertisedServiceUUIDs: ["FFE0"]),
            BLEDiscoveredPeripheral(id: boundID, name: "DL-40D63C3223A2", rssi: -50, advertisedServiceUUIDs: ["FFF0"]),
            BLEDiscoveredPeripheral(id: boundID, name: "ANT-BMS", rssi: -50, advertisedServiceUUIDs: ["FFE0"]),
            BLEDiscoveredPeripheral(id: boundID, name: "LB-72182", rssi: -50, advertisedServiceUUIDs: ["FFF0"]),
            BLEDiscoveredPeripheral(id: boundID, name: "FD-84530", rssi: -50, advertisedServiceUUIDs: ["FFE0"]),
            BLEDiscoveredPeripheral(id: boundID, name: "Generic-FF00", rssi: -50, advertisedServiceUUIDs: ["FF00"]),
            BLEDiscoveredPeripheral(id: boundID, name: "NINEBOT-E300P", rssi: -50, advertisedServiceUUIDs: ["6E400001-0000-0000-006E-696E65626F74"]),
            BLEDiscoveredPeripheral(id: boundID, name: "", rssi: -50, advertisedServiceUUIDs: [])
        ]
        for dev in nonXiaohaPeripherals {
            XCTAssertEqual(unboundDriver.matchConfidence(for: dev, boundPeripheralID: boundID), 0)
            XCTAssertEqual(unboundDriver.matchConfidence(for: dev, boundPeripheralID: nil), 0)
            XCTAssertNil(unboundDriver.ingestAdvertisement(dev, uptime: 5.0))
        }
    }

    func testNonZeroStartIndexDataSliceSafety() throws {
        let driver = XiaohaBLEDriver()
        let mfgPayload = Data([0x4C, 0x00, 0x02, 0x15, 0xAA, 0xBB, 0xCC])
        let slicedMfg = (Data([0xDE, 0xAD, 0xBE, 0xEF]) + mfgPayload).dropFirst(4)
        XCTAssertNotEqual(slicedMfg.startIndex, 0)

        let peripheral = BLEDiscoveredPeripheral(
            id: UUID(),
            name: "HBB1000000001SOC051",
            rssi: -59,
            advertisedServiceUUIDs: [],
            manufacturerData: slicedMfg,
            localName: "HBB1000000001SOC051"
        )

        let parsed = try XCTUnwrap(XiaohaBLEProtocol.parse(peripheral: peripheral, uptime: 25.0))
        XCTAssertEqual(parsed.percent, 51)
        XCTAssertEqual(driver.matchConfidence(for: peripheral, boundPeripheralID: nil), 85)
        let obs = try XCTUnwrap(driver.ingestAdvertisement(peripheral, uptime: 25.0))
        XCTAssertEqual(obs.batteryPercent, 51.0)

        // Non-zero startIndex Data slice into XiaohaBLEConfig.decode(from:) and ingestNotification
        let cfgData = try XCTUnwrap(
            XiaohaBLEConfig(
                autoConnect: false,
                boundPrefix: "HBB1000000001",
                boundPeripheralName: "My Xiaoha",
                minRSSI: -80,
                staleHoldSeconds: 300.0
            ).encodedData()
        )
        let slicedCfg = (Data([0xDE, 0xAD]) + cfgData).dropFirst(2)
        XCTAssertNotEqual(slicedCfg.startIndex, 0)
        let decodedCfg = try XCTUnwrap(XiaohaBLEConfig.decode(from: slicedCfg))
        XCTAssertFalse(decodedCfg.autoConnect)
        XCTAssertEqual(decodedCfg.boundPrefix, "HBB1000000001")
        XCTAssertEqual(decodedCfg.boundPeripheralName, "My Xiaoha")
        XCTAssertEqual(decodedCfg.minRSSI, -80)
        XCTAssertEqual(decodedCfg.staleHoldSeconds, 300.0, accuracy: 0.001)

        XCTAssertTrue(
            driver.ingestNotification(
                data: slicedMfg,
                characteristicUUID: "FFE1",
                timestamp: Date(),
                uptime: 26.0
            ).isEmpty
        )
    }

    func testConfigLossyDecodingClampingAndProfileRoundtrip() throws {
        // Default values
        let defaults = XiaohaBLEConfig()
        XCTAssertTrue(defaults.autoConnect)
        XCTAssertNil(defaults.boundPrefix)
        XCTAssertNil(defaults.boundPeripheralName)
        XCTAssertEqual(defaults.minRSSI, -95)
        XCTAssertEqual(defaults.staleHoldSeconds, 180.0, accuracy: 0.001)

        // Clamping & NaN/Inf protection on direct init
        let clampedLow = XiaohaBLEConfig(minRSSI: -200, staleHoldSeconds: 5.0)
        XCTAssertEqual(clampedLow.minRSSI, -110)
        XCTAssertEqual(clampedLow.staleHoldSeconds, 30.0, accuracy: 0.001)

        let clampedHigh = XiaohaBLEConfig(minRSSI: 10, staleHoldSeconds: 9999.0)
        XCTAssertEqual(clampedHigh.minRSSI, -30)
        XCTAssertEqual(clampedHigh.staleHoldSeconds, 1800.0, accuracy: 0.001)

        let nonFinite = XiaohaBLEConfig(staleHoldSeconds: .nan)
        XCTAssertEqual(nonFinite.staleHoldSeconds, 180.0, accuracy: 0.001)

        // Lossy JSON with wrong types, whitespace, and out-of-range values
        let messyJSON = #"{"autoConnect":false,"boundPrefix":"  hbb1000000001- ","boundPeripheralName":"  Xiaoha Pack  ","minRSSI":-250,"staleHoldSeconds":5000}"#
        let decoded = try JSONDecoder().decode(XiaohaBLEConfig.self, from: Data(messyJSON.utf8))
        XCTAssertFalse(decoded.autoConnect)
        XCTAssertEqual(decoded.boundPrefix, "HBB1000000001")
        XCTAssertEqual(decoded.boundPeripheralName, "Xiaoha Pack")
        XCTAssertEqual(decoded.minRSSI, -110)
        XCTAssertEqual(decoded.staleHoldSeconds, 1800.0, accuracy: 0.001)

        let badTypesJSON = #"{"autoConnect":"yes","boundPrefix":"   ","minRSSI":"loud","staleHoldSeconds":"forever"}"#
        let fallbackDecoded = try JSONDecoder().decode(XiaohaBLEConfig.self, from: Data(badTypesJSON.utf8))
        XCTAssertTrue(fallbackDecoded.autoConnect)
        XCTAssertNil(fallbackDecoded.boundPrefix)
        XCTAssertEqual(fallbackDecoded.minRSSI, -95)
        XCTAssertEqual(fallbackDecoded.staleHoldSeconds, 180.0, accuracy: 0.001)

        // Profile roundtrip + configure hot-reload + corrupt data fallback
        var profile = VehicleProfile(name: "Xiaoha Test", batteryPluginID: XiaohaBLEDriver.pluginID)
        profile.pluginConfigs[XiaohaBLEDriver.pluginID] = decoded.encodedData()
        let driver = XiaohaBLEDriver()
        driver.configure(profile: profile)
        XCTAssertEqual(driver.currentConfig, decoded)

        XCTAssertNil(XiaohaBLEConfig.decode(from: Data()))
        profile.pluginConfigs[XiaohaBLEDriver.pluginID] = Data([0xFF, 0x00, 0xFE])
        driver.configure(profile: profile)
        XCTAssertEqual(driver.currentConfig, XiaohaBLEConfig())
    }

    func testXiaohaBroadcastParser10000IterationFuzzNeverCrashes() {
        var prng = SeededPRNG(seed: 0x5849_414F_4841_4201)
        let driver = XiaohaBLEDriver()
        let alphabet: [Character] = Array("HBSOC0123456789abcdefghijklmnopqrstuvwxyz-_ !@#%$ß\u{0665}") + [Character("0\u{0301}")]
        let servicePool: [[String]] = [
            [],
            ["FFE0"],
            ["FFF0"],
            ["6E400001-B5A3-F393-E0A9-E50E24DCCA9E"],
            ["6E400001-0000-0000-006E-696E65626F74"],
            ["180F"]
        ]

        for i in 0..<10_000 {
            let mode = i % 5
            let candidateName: String
            let candidateLocal: String?

            if mode == 0 {
                // Fully random broadcast strings
                candidateName = prng.nextASCIIString(length: prng.nextInt(32), alphabet: alphabet)
                candidateLocal = (i % 2 == 0) ? prng.nextASCIIString(length: prng.nextInt(32), alphabet: alphabet) : nil
            } else if mode == 1 {
                // HBB + random middle + SOC + random suffix
                let mid = prng.nextASCIIString(length: prng.nextInt(16), alphabet: alphabet)
                let tail = prng.nextASCIIString(length: prng.nextInt(6), alphabet: alphabet)
                candidateName = "HBB\(mid)SOC\(tail)"
                candidateLocal = nil
            } else if mode == 2 {
                // Valid-looking HBB...SOCxxx with random percent 0...255
                let serial = prng.nextInt(999_999)
                let pct = prng.nextInt(256)
                let fmt = (i % 2 == 0) ? String(format: "%03d", pct) : String(format: "%02d", pct)
                candidateName = "HBB\(serial)SOC\(fmt)"
                candidateLocal = candidateName
            } else if mode == 3 {
                // Random UTF-8 decoded from arbitrary byte buffers
                let rawBytes = prng.nextBytes(count: prng.nextInt(40))
                candidateName = String(decoding: rawBytes, as: UTF8.self)
                candidateLocal = String(decoding: prng.nextBytes(count: prng.nextInt(24)), as: UTF8.self)
            } else {
                // Prefix separators and multiple SOC occurrences
                let sep = prng.nextASCIIString(length: prng.nextInt(5), alphabet: Array("-_ "))
                let pct = prng.nextInt(120)
                candidateName = "  hbb\(sep)SOC\(sep)123soc\(String(format: "%03d", pct))  "
                candidateLocal = (i % 3 == 0) ? "HBB999SOC050" : nil
            }

            let rssiChoices: [Int] = [-127, -110, -96, -95, -70, -55, -30, 0, 127, Int.min, Int.max]
            let rssi = (i % 4 == 0) ? rssiChoices[prng.nextInt(rssiChoices.count)] : -(30 + prng.nextInt(85))
            let services = servicePool[prng.nextInt(servicePool.count)]
            let mfgBytes = prng.nextBytes(count: prng.nextInt(24) + 2)
            let mfgSlice = Data(mfgBytes).dropFirst(prng.nextInt(2))
            let id = UUID()

            let peripheral = BLEDiscoveredPeripheral(
                id: id,
                name: candidateName,
                rssi: rssi,
                advertisedServiceUUIDs: services,
                manufacturerData: mfgSlice,
                localName: candidateLocal
            )

            if let reading = XiaohaBLEProtocol.parse(peripheral: peripheral, uptime: Double(i) * 0.1) {
                XCTAssertTrue((0...100).contains(reading.percent))
                XCTAssertTrue(reading.devicePrefix.hasPrefix("HBB"))
                XCTAssertFalse(XiaohaBLEProtocol.hasRestrictedNUSService(services))
            }

            let confidence = driver.matchConfidence(for: peripheral, boundPeripheralID: (i % 10 == 0) ? id : nil)
            XCTAssertTrue((0...100).contains(confidence))
            if XiaohaBLEProtocol.hasRestrictedNUSService(services) {
                XCTAssertEqual(confidence, 0)
            }

            if let obs = driver.ingestAdvertisement(peripheral, uptime: Double(i) * 0.1) {
                let pct = obs.batteryPercent ?? -1
                XCTAssertTrue((0.0...100.0).contains(pct))
                XCTAssertEqual(obs.bmsSummary?.protocolLabel, "小哈锂电广播")
            }

            if i % 500 == 0 {
                driver.resetSession()
            }
        }
    }
}
