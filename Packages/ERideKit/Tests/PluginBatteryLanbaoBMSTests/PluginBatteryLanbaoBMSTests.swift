// SPDX-License-Identifier: GPL-3.0-or-later

import ERideDomain
import Foundation
import PluginBatteryLanbaoBMS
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

final class PluginBatteryLanbaoBMSTests: XCTestCase {

    // MARK: - Test Frame Builders

    private static func putUInt16BE(_ buf: inout [UInt8], at i: Int, _ v: UInt16) {
        buf[i] = UInt8((v >> 8) & 0xFF)
        buf[i + 1] = UInt8(v & 0xFF)
    }

    private static func putUInt32BE(_ buf: inout [UInt8], at i: Int, _ v: UInt32) {
        buf[i] = UInt8((v >> 24) & 0xFF)
        buf[i + 1] = UInt8((v >> 16) & 0xFF)
        buf[i + 2] = UInt8((v >> 8) & 0xFF)
        buf[i + 3] = UInt8(v & 0xFF)
    }

    private static func putInt32BE(_ buf: inout [UInt8], at i: Int, _ v: Int32) {
        putUInt32BE(&buf, at: i, UInt32(bitPattern: v))
    }

    private static func makeFA50Frame(
        payload: [UInt8],
        command: UInt8,
        matchCodeBytes: [UInt8] = LanbaoBMSProtocol.defaultMatchCodeBytes
    ) -> Data {
        var frame = [UInt8](repeating: 0, count: LanbaoBMSProtocol.frameHeaderLength + payload.count + 3)
        frame[0] = 0xFA
        frame[1] = 0x50
        frame[2] = 0x28
        frame[3] = 0xA0
        frame[4] = 0x15
        for (idx, b) in matchCodeBytes.prefix(6).enumerated() {
            frame[7 + idx] = b
        }
        frame[13] = command
        frame[15] = UInt8(payload.count)
        for (idx, b) in payload.enumerated() {
            frame[LanbaoBMSProtocol.frameHeaderLength + idx] = b
        }
        let crcEnd = LanbaoBMSProtocol.frameHeaderLength + payload.count
        let crc = LanbaoBMSProtocol.crc16Reflected(frame[0..<crcEnd], polynomial: LanbaoBMSProtocol.crcPolynomial)
        frame[crcEnd] = UInt8((crc >> 8) & 0xFF)
        frame[crcEnd + 1] = UInt8(crc & 0xFF)
        frame[crcEnd + 2] = LanbaoBMSProtocol.frameTail
        return Data(frame)
    }

    private static func makeMainFrame(
        voltageCentiV: UInt16 = 7685,
        currentCentiA: Int32 = -1425,
        socDeciPct: UInt16 = 864,
        tempC: Int8 = 27,
        remainingMicro10Ah: UInt32 = 3_456_000,
        powerW: Int32 = -1095,
        relayBrand: UInt8 = 3,
        relayName: String = "JK-B2A20S20P",
        maxCellMv: UInt16 = 3852,
        minCellMv: UInt16 = 3838,
        deltaMv: UInt16 = 14,
        matchCodeBytes: [UInt8] = LanbaoBMSProtocol.defaultMatchCodeBytes
    ) -> Data {
        var d = [UInt8](repeating: 0, count: Int(LanbaoBMSProtocol.mainDataLength))
        putUInt16BE(&d, at: 0, voltageCentiV)
        putInt32BE(&d, at: 2, currentCentiA)
        putUInt16BE(&d, at: 6, socDeciPct)
        d[14] = UInt8(bitPattern: tempC)
        putUInt32BE(&d, at: 15, remainingMicro10Ah)
        putInt32BE(&d, at: 19, powerW)
        d[50] = relayBrand
        for (i, b) in relayName.utf8.enumerated() where i < 25 {
            d[57 + i] = b
        }
        putUInt16BE(&d, at: 82, maxCellMv)
        putUInt16BE(&d, at: 84, minCellMv)
        putUInt16BE(&d, at: 86, deltaMv)
        return makeFA50Frame(payload: d, command: LanbaoBMSProtocol.mainCommandCode, matchCodeBytes: matchCodeBytes)
    }

    private static func makeAuxFrame(
        serial: String = "LB20261202",
        hwVersion: String = "HW2.1",
        swVersion: String = "SW3.4",
        cellCount: UInt8 = 20,
        designMilliAh: UInt32 = 40_000,
        cycles: UInt16 = 128,
        matchCodeBytes: [UInt8] = LanbaoBMSProtocol.defaultMatchCodeBytes
    ) -> Data {
        var d = [UInt8](repeating: 0, count: Int(LanbaoBMSProtocol.auxDataLength))
        for (i, b) in serial.utf8.enumerated() where i < 16 { d[i] = b }
        for (i, b) in hwVersion.utf8.enumerated() where i < 8 { d[16 + i] = b }
        for (i, b) in swVersion.utf8.enumerated() where i < 8 { d[24 + i] = b }
        d[47] = cellCount
        putUInt32BE(&d, at: 48, designMilliAh)
        putUInt16BE(&d, at: 57, cycles)
        return makeFA50Frame(payload: d, command: LanbaoBMSProtocol.auxCommandCode, matchCodeBytes: matchCodeBytes)
    }

    // MARK: - 1. Link Profile, Descriptor, and Request Structure

    func testLinkProfileDescriptorAndDefaultReadCommands() {
        let driver = LanbaoBMSDriver()
        XCTAssertEqual(driver.pluginID, "battery.lanbao_bms")
        XCTAssertEqual(LanbaoBMSDriver.settingsDescriptor.pluginID, "battery.lanbao_bms")
        XCTAssertEqual(LanbaoBMSDriver.settingsDescriptor.displayName, "Lanbao / 蓝宝 FA50 计量模块")
        XCTAssertEqual(LanbaoBMSDriver.settingsDescriptor.slotKind, .batteryAndRange)
        XCTAssertTrue(LanbaoBMSDriver.settingsDescriptor.supportsBLEScanning)
        XCTAssertFalse(LanbaoBMSDriver.settingsDescriptor.supportsDedicatedSettingsSheet)
        XCTAssertFalse(driver.passiveAdvertisementOnly)
        XCTAssertEqual(driver.defaultPollIntervalMs, 2000)

        let profile = driver.linkProfile
        XCTAssertEqual(profile.slotID, .batteryBMS)
        XCTAssertEqual(profile.serviceUUIDs, [LanbaoBMSProtocol.serviceUUIDString])
        XCTAssertEqual(profile.notifyCharacteristicUUIDs, [LanbaoBMSProtocol.notifyUUIDString])
        XCTAssertEqual(profile.writeCharacteristicUUIDs, [LanbaoBMSProtocol.writeUUIDString])
        XCTAssertEqual(profile.additionalChannels, [
            BLEGATTChannel(
                serviceUUID: LanbaoBMSProtocol.serviceUUIDString,
                writeCharacteristicUUID: LanbaoBMSProtocol.notifyUUIDString,
                notifyCharacteristicUUID: LanbaoBMSProtocol.notifyUUIDString
            )
        ])
        XCTAssertTrue(profile.excludedServiceUUIDs.contains(LanbaoBMSProtocol.excludedNordicNUSServiceUUID))
        XCTAssertTrue(profile.excludedServiceUUIDs.contains(LanbaoBMSProtocol.excludedNinebotNUSServiceUUID))

        let mainCmd = LanbaoBMSProtocol.defaultMainCommand
        let auxCmd = LanbaoBMSProtocol.defaultAuxCommand
        XCTAssertEqual(mainCmd.count, 19)
        XCTAssertEqual(auxCmd.count, 19)
        XCTAssertTrue(LanbaoBMSProtocol.verifyReadOnlyCommand(mainCmd))
        XCTAssertTrue(LanbaoBMSProtocol.verifyReadOnlyCommand(auxCmd))
        XCTAssertNotEqual(mainCmd, auxCmd)

        let mainBytes = [UInt8](mainCmd)
        XCTAssertEqual(Array(mainBytes[0..<7]), [0xFA, 0x50, 0x28, 0xA0, 0x15, 0x00, 0x09])
        XCTAssertEqual(Array(mainBytes[7..<13]), [6, 6, 6, 6, 6, 6])
        XCTAssertEqual(mainBytes[13], 0x01)
        XCTAssertEqual(mainBytes[14], 0x00)
        XCTAssertEqual(mainBytes[15], 111)
        XCTAssertEqual(mainBytes[18], 0xE5)

        let auxBytes = [UInt8](auxCmd)
        XCTAssertEqual(auxBytes[13], 0x02)
        XCTAssertEqual(auxBytes[14], 0x00)
        XCTAssertEqual(auxBytes[15], 134)
        XCTAssertEqual(auxBytes[18], 0xE5)

        // Making a request with an unknown command opcode still clamps safely to read-only main command
        let clamped = LanbaoBMSProtocol.makeReadCommand(command: 0x99)
        XCTAssertEqual(clamped, mainCmd)
        XCTAssertTrue(LanbaoBMSProtocol.verifyReadOnlyCommand(clamped))

        XCTAssertNil(
            driver.ingestAdvertisement(
                BLEDiscoveredPeripheral(id: UUID(), name: "BLUEBABE-72V", rssi: -55),
                uptime: 1.0
            )
        )
    }

    // MARK: - 2. Main 130B & Aux 153B Decoding Across 20B MTU Chunks + Relayed Summary

    func testMain130BAndAux153BDecodingAcross20BChunksAndRelayedSummary() throws {
        let driver = LanbaoBMSDriver()
        let mainFrame = Self.makeMainFrame(
            voltageCentiV: 7685,
            currentCentiA: -1425,          // wire -14.25A (discharging) -> ERideKit +14.25A
            socDeciPct: 864,               // 86.4%
            tempC: 27,
            remainingMicro10Ah: 3_456_000, // 34.56 Ah
            powerW: -1095,
            relayBrand: 3,                 // 极空
            relayName: "JK-B2A20S20P",
            maxCellMv: 3852,
            minCellMv: 3838,
            deltaMv: 14
        )
        XCTAssertEqual(mainFrame.count, 130)

        let mainBytes = [UInt8](mainFrame)
        var collectedMain: [TelemetryObservation] = []
        var offset = 0
        while offset < mainBytes.count {
            let end = min(offset + 20, mainBytes.count)
            let chunk = Data(mainBytes[offset..<end])
            collectedMain.append(
                contentsOf: driver.ingestNotification(
                    data: chunk,
                    characteristicUUID: "FFE1",
                    timestamp: Date(timeIntervalSince1970: 1_700_000_000),
                    uptime: 10.0
                )
            )
            offset = end
        }

        XCTAssertEqual(collectedMain.count, 1)
        let obs = try XCTUnwrap(collectedMain.first)
        XCTAssertEqual(obs.origin.domain, .batteryBMS)
        XCTAssertEqual(obs.origin.pluginID, "battery.lanbao_bms")
        XCTAssertNil(obs.powerEvidence)
        XCTAssertEqual(obs.batteryVoltageVolts ?? 0, 76.85, accuracy: 0.005)
        XCTAssertEqual(obs.lineCurrentAmps ?? 0, 14.25, accuracy: 0.01)
        XCTAssertEqual(obs.powerWatts ?? 0, 76.85 * 14.25, accuracy: 0.1)
        XCTAssertEqual(obs.batteryPercent ?? 0, 86.4, accuracy: 0.05)
        XCTAssertEqual(obs.controllerTempC ?? 0, 27.0, accuracy: 0.1)

        let summary1 = try XCTUnwrap(obs.bmsSummary)
        XCTAssertEqual(summary1.protocolLabel, "蓝宝 FA50（中继：极空）")
        XCTAssertEqual(summary1.deviceModel, "JK-B2A20S20P")
        XCTAssertEqual(summary1.maxCellVolts ?? 0, 3.852, accuracy: 0.0005)
        XCTAssertEqual(summary1.minCellVolts ?? 0, 3.838, accuracy: 0.0005)
        XCTAssertEqual(summary1.deltaCellMillivolts, 14)
        XCTAssertEqual(summary1.remainingCapacityAh ?? 0, 34.56, accuracy: 0.01)
        XCTAssertEqual(summary1.cellTemperaturesC, [27.0])
        XCTAssertTrue(summary1.cellVoltagesVolts.isEmpty)
        XCTAssertEqual(summary1.faultCode, 0)
        XCTAssertFalse(summary1.hasFault)

        // Feed 153B Aux frame across 20B MTU chunks using full 128-bit lowercase UUID
        let auxFrame = Self.makeAuxFrame(
            serial: "LB20261202",
            hwVersion: "HW2.1",
            swVersion: "SW3.4",
            cellCount: 20,
            designMilliAh: 40_000,
            cycles: 128
        )
        XCTAssertEqual(auxFrame.count, 153)

        let auxBytes = [UInt8](auxFrame)
        var collectedAux: [TelemetryObservation] = []
        offset = 0
        while offset < auxBytes.count {
            let end = min(offset + 20, auxBytes.count)
            let chunk = Data(auxBytes[offset..<end])
            collectedAux.append(
                contentsOf: driver.ingestNotification(
                    data: chunk,
                    characteristicUUID: "0000ffe1-0000-1000-8000-00805f9b34fb",
                    timestamp: Date(timeIntervalSince1970: 1_700_000_002),
                    uptime: 12.0
                )
            )
            offset = end
        }

        XCTAssertEqual(collectedAux.count, 1)
        let auxObs = try XCTUnwrap(collectedAux.first)
        // Retains merged pack telemetry from latest main frame
        XCTAssertEqual(auxObs.batteryVoltageVolts ?? 0, 76.85, accuracy: 0.005)
        XCTAssertEqual(auxObs.lineCurrentAmps ?? 0, 14.25, accuracy: 0.01)
        XCTAssertEqual(auxObs.batteryPercent ?? 0, 86.4, accuracy: 0.05)

        let summary2 = try XCTUnwrap(auxObs.bmsSummary)
        XCTAssertEqual(summary2.protocolLabel, "蓝宝 FA50（中继：极空）")
        XCTAssertEqual(summary2.deviceModel, "JK-B2A20S20P")
        XCTAssertEqual(summary2.firmwareVersion, "SW3.4 / HW HW2.1")
        XCTAssertEqual(summary2.cellCount, 20)
        XCTAssertEqual(summary2.designCapacityAh ?? 0, 40.0, accuracy: 0.01)
        XCTAssertEqual(summary2.cycleCount, 128)
        XCTAssertEqual(summary2.remainingCapacityAh ?? 0, 34.56, accuracy: 0.01)

        // All 4 relayed BMS brands decode properly
        let expectedBrands: [(UInt8, String)] = [
            (1, "蓝宝 FA50（中继：ANT）"),
            (2, "蓝宝 FA50（中继：彦阳）"),
            (3, "蓝宝 FA50（中继：极空）"),
            (4, "蓝宝 FA50（中继：JBD）")
        ]
        for (code, expectedLabel) in expectedBrands {
            let f = Self.makeMainFrame(relayBrand: code, relayName: "Pack-\(code)")
            let out = driver.ingestNotification(data: f, characteristicUUID: "FFE1", timestamp: Date(), uptime: 15.0 + Double(code))
            XCTAssertEqual(out.first?.bmsSummary?.protocolLabel, expectedLabel)
            XCTAssertEqual(out.first?.bmsSummary?.deviceModel, "Pack-\(code)")
        }

        // Standalone shunt mode (charging +5.0A wire -> -5.0A ERideKit, no relay -> falls back to serial for deviceModel)
        let standalone = Self.makeMainFrame(
            voltageCentiV: 7200,
            currentCentiA: 500,
            socDeciPct: 910,
            tempC: -5,
            remainingMicro10Ah: 3_640_000,
            powerW: 360,
            relayBrand: 0,
            relayName: "",
            maxCellMv: 0,
            minCellMv: 0,
            deltaMv: 0
        )
        let standObs = try XCTUnwrap(
            driver.ingestNotification(data: standalone, characteristicUUID: "FFE1", timestamp: Date(), uptime: 25.0).first
        )
        XCTAssertEqual(standObs.lineCurrentAmps ?? 0, -5.0, accuracy: 0.01)
        XCTAssertEqual(standObs.powerWatts ?? 0, -360.0, accuracy: 0.1)
        XCTAssertEqual(standObs.controllerTempC ?? 0, -5.0, accuracy: 0.1)
        XCTAssertEqual(standObs.bmsSummary?.protocolLabel, "蓝宝 FA50")
        XCTAssertEqual(standObs.bmsSummary?.deviceModel, "LB20261202")
        XCTAssertNil(standObs.bmsSummary?.minCellVolts)
        XCTAssertNil(standObs.bmsSummary?.maxCellVolts)
        XCTAssertNil(standObs.bmsSummary?.deltaCellMillivolts)

        // Unrelated characteristic UUID ignored
        XCTAssertTrue(driver.ingestNotification(data: standalone, characteristicUUID: "FFE2", timestamp: Date(), uptime: 26.0).isEmpty)
        XCTAssertTrue(driver.ingestNotification(data: standalone, characteristicUUID: "FFF1", timestamp: Date(), uptime: 26.0).isEmpty)

        // invertCurrentPolarity flips sign dynamically (including cached lastMainReading)
        var profile = VehicleProfile(name: "Lanbao Inverted", batteryPluginID: LanbaoBMSDriver.pluginID)
        profile.pluginConfigs[LanbaoBMSDriver.pluginID] = LanbaoBMSConfig(invertCurrentPolarity: true).encodedData()
        driver.configure(profile: profile)
        XCTAssertEqual(driver.lastMainReading?.dischargeCurrentAmps ?? 0, 5.0, accuracy: 0.01)
        XCTAssertEqual(driver.lastMainReading?.dischargePowerWatts ?? 0, 360.0, accuracy: 0.1)
        let invertedObs = try XCTUnwrap(
            driver.ingestNotification(data: standalone, characteristicUUID: "FFE1", timestamp: Date(), uptime: 27.0).first
        )
        XCTAssertEqual(invertedObs.lineCurrentAmps ?? 0, 5.0, accuracy: 0.01)
        XCTAssertEqual(invertedObs.powerWatts ?? 0, 360.0, accuracy: 0.1)
    }

    // MARK: - 3. Match Code Parsing, Config Lossy Decoding & Zero-Leak Privacy

    func testMatchCodeParsingConfigDecodingAndZeroLeakInDiagnostics() throws {
        XCTAssertEqual(LanbaoBMSProtocol.parseMatchCode(nil), [6, 6, 6, 6, 6, 6])
        XCTAssertEqual(LanbaoBMSProtocol.parseMatchCode(""), [6, 6, 6, 6, 6, 6])
        XCTAssertEqual(LanbaoBMSProtocol.parseMatchCode("666666"), [6, 6, 6, 6, 6, 6])
        XCTAssertEqual(LanbaoBMSProtocol.parseMatchCode("123456"), [1, 2, 3, 4, 5, 6])
        XCTAssertEqual(LanbaoBMSProtocol.parseMatchCode("0A 1B 2C 3D 4E 5F"), [0x0A, 0x1B, 0x2C, 0x3D, 0x4E, 0x5F])
        XCTAssertEqual(LanbaoBMSProtocol.parseMatchCode("0a:1b:2c:3d:4e:5f"), [0x0A, 0x1B, 0x2C, 0x3D, 0x4E, 0x5F])
        XCTAssertEqual(LanbaoBMSProtocol.parseMatchCode("0A-1B-2C-3D-4E-5F"), [0x0A, 0x1B, 0x2C, 0x3D, 0x4E, 0x5F])
        XCTAssertEqual(LanbaoBMSProtocol.parseMatchCode("060606060606"), [6, 6, 6, 6, 6, 6])
        XCTAssertEqual(LanbaoBMSProtocol.parseMatchCode("bad"), [6, 6, 6, 6, 6, 6])

        XCTAssertTrue(LanbaoBMSProtocol.isValidMatchCodeInput(""))
        XCTAssertTrue(LanbaoBMSProtocol.isValidMatchCodeInput("123456"))
        XCTAssertTrue(LanbaoBMSProtocol.isValidMatchCodeInput("060606060606"))
        XCTAssertTrue(LanbaoBMSProtocol.isValidMatchCodeInput("0A 1B 2C 3D 4E 5F"))
        XCTAssertFalse(LanbaoBMSProtocol.isValidMatchCodeInput("12345"))
        XCTAssertFalse(LanbaoBMSProtocol.isValidMatchCodeInput("1234567"))
        XCTAssertFalse(LanbaoBMSProtocol.isValidMatchCodeInput("ZZ1122334455"))

        // Lossy Codable decoding + clamping + sanitization
        let partialJSON = #"{"autoConnect":false,"pollIntervalMs":100,"matchCode":"987654","whitelistedNameKeywords":[" mypack ","MYPACK",""],"boundPeripheralName":"  MyMeter  "}"#
        let decoded = try XCTUnwrap(LanbaoBMSConfig.decode(from: Data(partialJSON.utf8)))
        XCTAssertFalse(decoded.autoConnect)
        XCTAssertEqual(decoded.pollIntervalMs, 500)
        XCTAssertEqual(decoded.matchCode, "987654")
        XCTAssertEqual(decoded.resolvedMatchCodeBytes, [9, 8, 7, 6, 5, 4])
        XCTAssertTrue(decoded.usesCustomMatchCode)
        XCTAssertEqual(decoded.whitelistedNameKeywords, ["MYPACK"])
        XCTAssertEqual(decoded.boundPeripheralName, "MyMeter")

        let corruptJSON = #"{"autoConnect":"yes","pollIntervalMs":999999,"invertCurrentPolarity":"true","matchCode":"invalid_code"}"#
        let decodedCorrupt = try XCTUnwrap(LanbaoBMSConfig.decode(from: Data(corruptJSON.utf8)))
        XCTAssertTrue(decodedCorrupt.autoConnect)
        XCTAssertEqual(decodedCorrupt.pollIntervalMs, 10_000)
        XCTAssertFalse(decodedCorrupt.invertCurrentPolarity)
        XCTAssertEqual(decodedCorrupt.matchCode, "")
        XCTAssertEqual(decodedCorrupt.resolvedMatchCodeBytes, [6, 6, 6, 6, 6, 6])
        XCTAssertFalse(decodedCorrupt.usesCustomMatchCode)

        // Custom match code emitted in 19B poll commands, NEVER leaked into diagnostics or summary
        let secretCode = "739158"
        let secretBytes: [UInt8] = [7, 3, 9, 1, 5, 8]
        let cfg = LanbaoBMSConfig(matchCode: secretCode)
        let driver = LanbaoBMSDriver(config: cfg)

        let handshake = driver.initialHandshakeCommands()
        XCTAssertEqual(handshake.count, 1)
        let cmdBytes = [UInt8](handshake[0])
        XCTAssertEqual(Array(cmdBytes[7..<13]), secretBytes)
        XCTAssertNotEqual(handshake[0], LanbaoBMSProtocol.defaultMainCommand)
        XCTAssertTrue(driver.commandGuard.validateOutbound(handshake[0], permission: .readOnlyTelemetry).isAllowed)

        let mainFrame = Self.makeMainFrame(matchCodeBytes: secretBytes)
        let auxFrame = Self.makeAuxFrame(matchCodeBytes: secretBytes)
        let mainObs = try XCTUnwrap(
            driver.ingestNotification(data: mainFrame, characteristicUUID: "FFE1", timestamp: Date(), uptime: 1.0).first
        )
        let auxObs = try XCTUnwrap(
            driver.ingestNotification(data: auxFrame, characteristicUUID: "FFE1", timestamp: Date(), uptime: 1.5).first
        )

        let secretHexUpper = "070309010508"
        let secretHexSpaced = "07 03 09 01 05 08"
        for obs in [mainObs, auxObs] {
            for (k, v) in obs.diagnostics {
                let lowerKey = k.lowercased()
                XCTAssertFalse(lowerKey.contains("matchcode"), "Diagnostics key must not expose matchCode: \(k)")
                XCTAssertFalse(lowerKey.contains("rawhex"), "Diagnostics must not expose rawHex containing header bytes: \(k)")
                XCTAssertFalse(v.contains(secretCode), "Custom matchCode leaked into diagnostics[\(k)]")
                XCTAssertFalse(v.uppercased().contains(secretHexUpper), "Custom matchCode hex leaked into diagnostics[\(k)]")
                XCTAssertFalse(v.uppercased().contains(secretHexSpaced), "Custom matchCode spaced hex leaked into diagnostics[\(k)]")
            }
        }
    }

    // MARK: - 4. Embedded-Frame Resync After Corrupt FA 50 Prefix & Echoed Request

    func testEmbeddedFrameResyncAfterCorruptFA50PrefixAndEchoedRequest() throws {
        let driver = LanbaoBMSDriver()
        let mainFrame = Self.makeMainFrame(voltageCentiV: 7420, currentCentiA: -850, socDeciPct: 795)
        let auxFrame = Self.makeAuxFrame(serial: "LB-RESYNC", cellCount: 20, designMilliAh: 50_000, cycles: 64)

        // 1. Garbage + fake FA 50 .. 15 prefix (7B) + complete 130B main frame = 137B (< 153B!).
        // Must immediately resync via findEmbeddedValidFrameStart without stalling for 153B!
        var stream1 = Data([0x00, 0x11, 0xFA, 0x50, 0x00, 0x00, 0x15])
        stream1.append(mainFrame)
        XCTAssertEqual(stream1.count, 137)

        let obs1 = driver.ingestNotification(data: stream1, characteristicUUID: "FFE1", timestamp: Date(), uptime: 1.0)
        XCTAssertEqual(obs1.count, 1)
        XCTAssertEqual(obs1[0].batteryVoltageVolts ?? 0, 74.20, accuracy: 0.01)
        XCTAssertEqual(obs1[0].lineCurrentAmps ?? 0, 8.50, accuracy: 0.01)
        XCTAssertEqual(obs1[0].batteryPercent ?? 0, 79.5, accuracy: 0.05)

        // 2. Echoed 19-byte FA50 TX request directly ahead of 130B main frame (total 149B < 153B)
        var stream2 = LanbaoBMSProtocol.defaultMainCommand
        stream2.append(mainFrame)
        XCTAssertEqual(stream2.count, 149)

        let obs2 = driver.ingestNotification(data: stream2, characteristicUUID: "FFE1", timestamp: Date(), uptime: 2.0)
        XCTAssertEqual(obs2.count, 1)
        XCTAssertEqual(obs2[0].batteryVoltageVolts ?? 0, 74.20, accuracy: 0.01)

        // 3. Corrupt 130B frame (bad CRC) followed by valid 153B aux frame
        var badMain = [UInt8](mainFrame)
        badMain[127] ^= 0xFF
        var stream3 = Data(badMain)
        stream3.append(auxFrame)

        let obs3 = driver.ingestNotification(data: stream3, characteristicUUID: "FFE1", timestamp: Date(), uptime: 3.0)
        XCTAssertEqual(obs3.count, 1)
        XCTAssertEqual(obs3[0].bmsSummary?.cellCount, 20)
        XCTAssertEqual(obs3[0].bmsSummary?.designCapacityAh ?? 0, 50.0, accuracy: 0.01)
        XCTAssertEqual(obs3[0].bmsSummary?.cycleCount, 64)
        XCTAssertGreaterThanOrEqual(driver.frameStats.checksumErrors, 1)
        XCTAssertGreaterThanOrEqual(driver.frameStats.droppedBytes, 7)
    }

    // MARK: - 5. Single-In-Flight Polling State Machine

    func testSingleInFlightPollingAndAuxFollowUpStateMachine() throws {
        let driver = LanbaoBMSDriver(config: LanbaoBMSConfig(pollIntervalMs: 2000))
        let mainCmd = LanbaoBMSProtocol.defaultMainCommand
        let auxCmd = LanbaoBMSProtocol.defaultAuxCommand
        let mainFrame = Self.makeMainFrame()
        let auxFrame = Self.makeAuxFrame()

        // Handshake sends main 0x01
        XCTAssertEqual(driver.initialHandshakeCommands(), [mainCmd])

        // Silent handshake -> first poll retries main, then holds single-in-flight for 1.5s
        XCTAssertEqual(driver.pollCommand(nowUptime: 2.0), mainCmd)
        XCTAssertNil(driver.pollCommand(nowUptime: 2.5))
        XCTAssertNil(driver.pollCommand(nowUptime: 3.4))
        XCTAssertEqual(driver.pollCommand(nowUptime: 3.55), mainCmd)

        // Main reply arrives at t = 4.0 -> aux follow-up waits >= 0.25s then sends aux 0x02
        _ = driver.ingestNotification(data: mainFrame, characteristicUUID: "FFE1", timestamp: Date(), uptime: 4.0)
        XCTAssertNil(driver.pollCommand(nowUptime: 4.1))
        XCTAssertEqual(driver.pollCommand(nowUptime: 4.3), auxCmd)

        // While aux is in flight, no overlapping command is sent for < 1.5s
        XCTAssertNil(driver.pollCommand(nowUptime: 5.0))

        // Aux reply arrives at t = 4.6 (or 5.1)
        _ = driver.ingestNotification(data: auxFrame, characteristicUUID: "FFE1", timestamp: Date(), uptime: 5.1)

        // Periodic main polling every 2.0s; aux refreshes on cycle 5 (or >= 15s)
        var t = 6.1
        for cycle in 1...4 {
            XCTAssertEqual(driver.pollCommand(nowUptime: t), mainCmd, "Cycle \(cycle) should emit main command")
            _ = driver.ingestNotification(data: mainFrame, characteristicUUID: "FFE1", timestamp: Date(), uptime: t + 0.1)
            // Cycles 1..4 should not emit aux follow-up (since lastAux was recent at 5.1 and cycle < 5)
            XCTAssertNil(driver.pollCommand(nowUptime: t + 0.5), "Cycle \(cycle) should not trigger aux")
            t += 2.0
        }

        // Cycle 5 triggers main followed by aux follow-up
        XCTAssertEqual(driver.pollCommand(nowUptime: t), mainCmd)
        _ = driver.ingestNotification(data: mainFrame, characteristicUUID: "FFE1", timestamp: Date(), uptime: t + 0.1)
        XCTAssertEqual(driver.pollCommand(nowUptime: t + 0.5), auxCmd)

        // Aux timeout after 1.5s recovers cleanly and resumes main polling
        XCTAssertNil(driver.pollCommand(nowUptime: t + 1.5))
        XCTAssertEqual(driver.pollCommand(nowUptime: t + 2.1), mainCmd)

        // Elapsed >= 15s since last aux also triggers aux follow-up even when cycleCounter % 5 != 0
        _ = driver.ingestNotification(data: mainFrame, characteristicUUID: "FFE1", timestamp: Date(), uptime: t + 2.2)
        _ = driver.ingestNotification(data: auxFrame, characteristicUUID: "FFE1", timestamp: Date(), uptime: t + 2.3)
        let after16s = t + 18.5
        XCTAssertEqual(driver.pollCommand(nowUptime: after16s), mainCmd)
        _ = driver.ingestNotification(data: mainFrame, characteristicUUID: "FFE1", timestamp: Date(), uptime: after16s + 0.1)
        XCTAssertEqual(driver.pollCommand(nowUptime: after16s + 0.4), auxCmd)

        // resetSession clears cached readings and stats
        driver.resetSession()
        XCTAssertNil(driver.lastMainReading)
        XCTAssertNil(driver.lastAuxReading)
    }

    // MARK: - 6. Non-Zero startIndex Data.dropFirst(...) Slice Safety

    func testNonZeroStartIndexDataSliceSafety() throws {
        let prefix = Data([0xDE, 0xAD, 0xBE, 0xEF])
        let mainFrame = Self.makeMainFrame(voltageCentiV: 6840, currentCentiA: -1200, socDeciPct: 720)
        let auxFrame = Self.makeAuxFrame(serial: "SLICE-SN", cellCount: 16, designMilliAh: 32_000, cycles: 55)

        let mainSlice = (prefix + mainFrame).dropFirst(4)
        let auxSlice = (prefix + auxFrame).dropFirst(4)
        let cmdSlice = (prefix + LanbaoBMSProtocol.defaultMainCommand).dropFirst(4)
        let cfgData = try XCTUnwrap(LanbaoBMSConfig(pollIntervalMs: 1500, matchCode: "123456").encodedData())
        let cfgSlice = (prefix + cfgData).dropFirst(4)

        XCTAssertEqual(mainSlice.startIndex, 4)
        XCTAssertEqual(auxSlice.startIndex, 4)
        XCTAssertEqual(cmdSlice.startIndex, 4)
        XCTAssertEqual(cfgSlice.startIndex, 4)

        XCTAssertTrue(LanbaoBMSProtocol.verifyReadOnlyCommand(cmdSlice))
        let guardPolicy = LanbaoBMSCommandGuardPolicy()
        XCTAssertEqual(guardPolicy.validateOutbound(cmdSlice, permission: .readOnlyTelemetry), .allowed)

        let decodedCfg = try XCTUnwrap(LanbaoBMSConfig.decode(from: cfgSlice))
        XCTAssertEqual(decodedCfg.pollIntervalMs, 1500)
        XCTAssertEqual(decodedCfg.matchCode, "123456")

        if case .main(let m) = LanbaoBMSProtocol.parseFrame(mainSlice) {
            XCTAssertEqual(m.packVoltageVolts, 68.40, accuracy: 0.01)
            XCTAssertEqual(m.dischargeCurrentAmps ?? 0, 12.0, accuracy: 0.01)
            XCTAssertEqual(m.socPercent, 72.0, accuracy: 0.05)
        } else {
            XCTFail("Expected .main from non-zero startIndex Data slice")
        }

        if case .aux(let a) = LanbaoBMSProtocol.parseFrame(auxSlice) {
            XCTAssertEqual(a.serialNumber, "SLICE-SN")
            XCTAssertEqual(a.cellCount, 16)
            XCTAssertEqual(a.designCapacityAh ?? 0, 32.0, accuracy: 0.01)
            XCTAssertEqual(a.cycleCount, 55)
        } else {
            XCTFail("Expected .aux from non-zero startIndex Data slice")
        }

        let driver = LanbaoBMSDriver()
        let obsMain = driver.ingestNotification(data: mainSlice, characteristicUUID: "FFE1", timestamp: Date(), uptime: 1.0)
        XCTAssertEqual(obsMain.count, 1)
        let obsAux = driver.ingestNotification(data: auxSlice, characteristicUUID: "FFE1", timestamp: Date(), uptime: 2.0)
        XCTAssertEqual(obsAux.count, 1)
        XCTAssertEqual(obsAux[0].bmsSummary?.cellCount, 16)
    }

    // MARK: - 7. Sentinel & Overflow Sanitization

    func testSentinelAndOutOfRangeSanitization() throws {
        // Zero voltage or > 650V or SOC > 1009 must be rejected cleanly
        XCTAssertNil(LanbaoBMSProtocol.parseFrame(Self.makeMainFrame(voltageCentiV: 0)))
        XCTAssertNil(LanbaoBMSProtocol.parseFrame(Self.makeMainFrame(voltageCentiV: 65001)))
        XCTAssertNil(LanbaoBMSProtocol.parseFrame(Self.makeMainFrame(socDeciPct: 1010)))

        // SOC 1005 (100.5%) clamps to 100.0%
        if case .main(let m) = LanbaoBMSProtocol.parseFrame(Self.makeMainFrame(socDeciPct: 1005)) {
            XCTAssertEqual(m.socPercent, 100.0, accuracy: 0.001)
        } else {
            XCTFail("Expected 1005 deci-SOC to clamp to 100.0%")
        }

        // Int32.min current, out-of-range temp (-128C), 0xFFFFFFFF remaining Ah, inverted min/max cells
        let sentinelMain = Self.makeMainFrame(
            voltageCentiV: 5200,
            currentCentiA: Int32.min,
            socDeciPct: 500,
            tempC: Int8.min,
            remainingMicro10Ah: 0xFFFF_FFFF,
            maxCellMv: 3500,
            minCellMv: 3900,
            deltaMv: 0xFFFF
        )
        if case .main(let m) = LanbaoBMSProtocol.parseFrame(sentinelMain) {
            XCTAssertEqual(m.packVoltageVolts, 52.0, accuracy: 0.01)
            XCTAssertNil(m.rawCurrentAmps)
            XCTAssertNil(m.dischargeCurrentAmps)
            XCTAssertNil(m.dischargePowerWatts)
            XCTAssertNil(m.temperatureC)
            XCTAssertNil(m.remainingCapacityAh)
            XCTAssertNil(m.maxCellVolts)
            XCTAssertNil(m.minCellVolts)
            XCTAssertNil(m.deltaCellMillivolts)
        } else {
            XCTFail("Expected valid pack voltage frame with sanitized sentinel fields")
        }

        // Aux sentinels (cellCount 0 / 255, designAh 0xFFFFFFFF, cycles 0xFFFF)
        let sentinelAux = Self.makeAuxFrame(
            serial: "",
            hwVersion: "",
            swVersion: "",
            cellCount: 255,
            designMilliAh: 0xFFFF_FFFF,
            cycles: 0xFFFF
        )
        if case .aux(let a) = LanbaoBMSProtocol.parseFrame(sentinelAux) {
            XCTAssertNil(a.serialNumber)
            XCTAssertNil(a.hardwareVersion)
            XCTAssertNil(a.softwareVersion)
            XCTAssertNil(a.cellCount)
            XCTAssertNil(a.designCapacityAh)
            XCTAssertNil(a.cycleCount)
        } else {
            XCTFail("Expected aux frame with sanitized sentinel fields")
        }
    }

    // MARK: - 8. CommandGuardPolicy Fail-Closed Rejection Matrix

    func testCommandGuardPolicyFailClosedMatrix() {
        let policy = LanbaoBMSCommandGuardPolicy()
        let defaultMain = LanbaoBMSProtocol.defaultMainCommand
        let defaultAux = LanbaoBMSProtocol.defaultAuxCommand
        let customMain = LanbaoBMSProtocol.buildReadCommand(command: .mainRealtime, matchCodeBytes: [1, 2, 3, 4, 5, 6])
        let customAux = LanbaoBMSProtocol.buildReadCommand(command: .auxInfo, matchCodeBytes: [0x0A, 0x1B, 0x2C, 0x3D, 0x4E, 0x5F])

        // Allowed under readOnlyTelemetry
        XCTAssertEqual(policy.validateOutbound(defaultMain, permission: .readOnlyTelemetry), .allowed)
        XCTAssertEqual(policy.validateOutbound(defaultAux, permission: .readOnlyTelemetry), .allowed)
        XCTAssertEqual(policy.validateOutbound(customMain, permission: .readOnlyTelemetry), .allowed)
        XCTAssertEqual(policy.validateOutbound(customAux, permission: .readOnlyTelemetry), .allowed)

        // Rejected under non-readOnlyTelemetry permissions
        XCTAssertFalse(policy.validateOutbound(defaultMain, permission: .whitelistedDisplayControl).isAllowed)
        XCTAssertFalse(policy.validateOutbound(defaultMain, permission: .explicitUserPairing).isAllowed)

        // Rejected empty / wrong length
        XCTAssertFalse(policy.validateOutbound(Data(), permission: .readOnlyTelemetry).isAllowed)
        XCTAssertFalse(policy.validateOutbound(Data([UInt8](defaultMain).prefix(18)), permission: .readOnlyTelemetry).isAllowed)
        XCTAssertFalse(policy.validateOutbound(defaultMain + Data([0x00]), permission: .readOnlyTelemetry).isAllowed)

        // Helper to craft a raw 19B frame with valid CRC for arbitrary opcodes/lengths
        func raw19WithValidCRC(
            prefix: [UInt8] = LanbaoBMSProtocol.requestHeaderPrefix,
            matchCode: [UInt8] = [6, 6, 6, 6, 6, 6],
            cmd: UInt8,
            reserved: UInt8 = 0x00,
            len: UInt8,
            tail: UInt8 = LanbaoBMSProtocol.frameTail
        ) -> Data {
            var b = prefix + matchCode + [cmd, reserved, len]
            let crc = LanbaoBMSProtocol.crc16Reflected(b[0..<16], polynomial: LanbaoBMSProtocol.crcPolynomial)
            b.append(UInt8((crc >> 8) & 0xFF))
            b.append(UInt8(crc & 0xFF))
            b.append(tail)
            return Data(b)
        }

        // Write / calibration / password / MOS control opcodes must ALL be rejected even with valid CRC!
        for forbiddenCmd: UInt8 in [0x00, 0x03, 0x04, 0x05, 0x06, 0x10, 0x20, 0x5A, 0xFF] {
            let f = raw19WithValidCRC(cmd: forbiddenCmd, len: 111)
            XCTAssertFalse(
                policy.validateOutbound(f, permission: .readOnlyTelemetry).isAllowed,
                String(format: "Command 0x%02X must be rejected", forbiddenCmd)
            )
        }

        // Mismatched cmd/len combinations rejected even with valid CRC
        XCTAssertFalse(policy.validateOutbound(raw19WithValidCRC(cmd: 0x01, len: 134), permission: .readOnlyTelemetry).isAllowed)
        XCTAssertFalse(policy.validateOutbound(raw19WithValidCRC(cmd: 0x02, len: 111), permission: .readOnlyTelemetry).isAllowed)
        XCTAssertFalse(policy.validateOutbound(raw19WithValidCRC(cmd: 0x01, len: 0), permission: .readOnlyTelemetry).isAllowed)

        // Non-zero reserved byte 14, wrong prefix, wrong tail, bad CRC all rejected
        XCTAssertFalse(policy.validateOutbound(raw19WithValidCRC(cmd: 0x01, reserved: 0x01, len: 111), permission: .readOnlyTelemetry).isAllowed)
        XCTAssertFalse(
            policy.validateOutbound(
                raw19WithValidCRC(prefix: [0xFA, 0x50, 0x28, 0xA0, 0x15, 0x00, 0x08], cmd: 0x01, len: 111),
                permission: .readOnlyTelemetry
            ).isAllowed
        )
        XCTAssertFalse(policy.validateOutbound(raw19WithValidCRC(cmd: 0x01, len: 111, tail: 0xE4), permission: .readOnlyTelemetry).isAllowed)

        var badCRC = [UInt8](customMain)
        badCRC[16] ^= 0xFF
        let badCRCRes = policy.validateOutbound(Data(badCRC), permission: .readOnlyTelemetry)
        XCTAssertFalse(badCRCRes.isAllowed)
        if case .rejected(let reason) = badCRCRes {
            XCTAssertFalse(reason.contains("123456"), "Rejection reason must never leak custom match code")
        }
    }

    // MARK: - 9. matchConfidence Collision Rejection Tests (Including Lingbo FFF0)

    func testMatchConfidenceAndCollisionRejection() {
        let driver = LanbaoBMSDriver()
        let boundID = UUID()

        // Positive brand matches
        let bluebabeFFE0 = BLEDiscoveredPeripheral(id: UUID(), name: "BLUEBABE-72V", rssi: -52, advertisedServiceUUIDs: ["FFE0"])
        XCTAssertEqual(driver.matchConfidence(for: bluebabeFFE0, boundPeripheralID: nil), 95)

        let bluebabeNoSvc = BLEDiscoveredPeripheral(id: UUID(), name: "BLUEBABE-72V", rssi: -55, advertisedServiceUUIDs: [])
        XCTAssertEqual(driver.matchConfidence(for: bluebabeNoSvc, boundPeripheralID: nil), 90)

        let chineseFFE0 = BLEDiscoveredPeripheral(id: UUID(), name: "蓝宝FA50", rssi: -54, advertisedServiceUUIDs: ["0000FFE0-0000-1000-8000-00805F9B34FB"])
        XCTAssertEqual(driver.matchConfidence(for: chineseFFE0, boundPeripheralID: nil), 95)

        let bluePrefixFFE0 = BLEDiscoveredPeripheral(id: UUID(), name: "BLUE8899", rssi: -58, advertisedServiceUUIDs: ["FFE0"])
        XCTAssertEqual(driver.matchConfidence(for: bluePrefixFFE0, boundPeripheralID: nil), 85)

        let bluePrefixNoSvc = BLEDiscoveredPeripheral(id: UUID(), name: "BLUE8899", rssi: -60, advertisedServiceUUIDs: [])
        XCTAssertEqual(driver.matchConfidence(for: bluePrefixNoSvc, boundPeripheralID: nil), 65)

        // Bluetooth speaker must NOT match BLUE*
        let btSpeaker = BLEDiscoveredPeripheral(id: UUID(), name: "Bluetooth Speaker", rssi: -45, advertisedServiceUUIDs: ["FFE0"])
        XCTAssertEqual(driver.matchConfidence(for: btSpeaker, boundPeripheralID: nil), 0)

        // LB- / LB_ / LB<hex> match ONLY on pure FFE0, NEVER on FFF0 (Lingbo controller!) or dual FFE0+FFF0 or empty services
        for lbName in ["LB-A1B2C3", "LB_001122", "LBA1B2C3", "LB12FD34"] {
            let onFFE0 = BLEDiscoveredPeripheral(id: UUID(), name: lbName, rssi: -55, advertisedServiceUUIDs: ["FFE0"])
            XCTAssertEqual(driver.matchConfidence(for: onFFE0, boundPeripheralID: nil), 85, "\(lbName) on FFE0 must match")

            let onFFF0 = BLEDiscoveredPeripheral(id: UUID(), name: lbName, rssi: -55, advertisedServiceUUIDs: ["FFF0"])
            XCTAssertEqual(driver.matchConfidence(for: onFFF0, boundPeripheralID: nil), 0, "\(lbName) on FFF0 (Lingbo!) must be rejected")

            let onBoth = BLEDiscoveredPeripheral(id: UUID(), name: lbName, rssi: -55, advertisedServiceUUIDs: ["FFE0", "FFF0"])
            XCTAssertEqual(driver.matchConfidence(for: onBoth, boundPeripheralID: nil), 0, "\(lbName) on FFE0+FFF0 must be rejected")

            let noServices = BLEDiscoveredPeripheral(id: UUID(), name: lbName, rssi: -55, advertisedServiceUUIDs: [])
            XCTAssertEqual(driver.matchConfidence(for: noServices, boundPeripheralID: nil), 0, "\(lbName) without FFE0 must be rejected")
        }

        // Bound peripheral returns 100 on FFE0 or empty services, but still rejects NUS and pure FFF0
        let boundRenamed = BLEDiscoveredPeripheral(id: boundID, name: "MyCustom72V", rssi: -50, advertisedServiceUUIDs: ["FFE0"])
        XCTAssertEqual(driver.matchConfidence(for: boundRenamed, boundPeripheralID: boundID), 100)
        let boundEmptySvc = BLEDiscoveredPeripheral(id: boundID, name: "MyCustom72V", rssi: -50, advertisedServiceUUIDs: [])
        XCTAssertEqual(driver.matchConfidence(for: boundEmptySvc, boundPeripheralID: boundID), 100)

        let boundNUS = BLEDiscoveredPeripheral(
            id: boundID,
            name: "BLUEBABE-NUS",
            rssi: -50,
            advertisedServiceUUIDs: [LanbaoBMSProtocol.excludedNordicNUSServiceUUID]
        )
        XCTAssertEqual(driver.matchConfidence(for: boundNUS, boundPeripheralID: boundID), 0)

        let ninebotNUS = BLEDiscoveredPeripheral(
            id: UUID(),
            name: "BLUEBABE-NB",
            rssi: -50,
            advertisedServiceUUIDs: [LanbaoBMSProtocol.excludedNinebotNUSServiceUUID]
        )
        XCTAssertEqual(driver.matchConfidence(for: ninebotNUS, boundPeripheralID: nil), 0)

        // Excluded controller & other BMS keywords must return 0 even on FFE0
        let excludedNames = [
            "LINGBO-FOC", "LBMC-72182", "X260-CTRL", "凌博控制器",
            "JK-B2A20S20P", "ANT-BLE20S", "DL-40D63C", "DALY-BMS",
            "JBD-SP20S", "FARD-72450", "NINEBOT-M95C", "EM2APP-01", "EM02-72V"
        ]
        for badName in excludedNames {
            let p = BLEDiscoveredPeripheral(id: UUID(), name: badName, rssi: -50, advertisedServiceUUIDs: ["FFE0"])
            XCTAssertEqual(driver.matchConfidence(for: p, boundPeripheralID: nil), 0, "\(badName) must be rejected")
        }

        // Anti-blind-connect: generic unnamed / unknown FFE0 / FFF0 / FF00 must return 0
        for svc in ["FFE0", "FFF0", "FF00"] {
            let generic = BLEDiscoveredPeripheral(id: UUID(), name: "", rssi: -50, advertisedServiceUUIDs: [svc])
            XCTAssertEqual(driver.matchConfidence(for: generic, boundPeripheralID: nil), 0)
            let unknown = BLEDiscoveredPeripheral(id: UUID(), name: "BT-UART-01", rssi: -50, advertisedServiceUUIDs: [svc])
            XCTAssertEqual(driver.matchConfidence(for: unknown, boundPeripheralID: nil), 0)
        }

        // Custom whitelisted keyword matches
        let customDriver = LanbaoBMSDriver(config: LanbaoBMSConfig(whitelistedNameKeywords: ["MYSHUNT"]))
        let customDev = BLEDiscoveredPeripheral(id: UUID(), name: "MyShunt-72V", rssi: -55, advertisedServiceUUIDs: ["FFE0"])
        XCTAssertEqual(customDriver.matchConfidence(for: customDev, boundPeripheralID: nil), 90)
    }

    // MARK: - 10. Deterministic 10,000-Iteration Fuzz Test

    func testDeterministicTenThousandIterationFuzz() {
        var prng = SeededPRNG(seed: 0xFA50_C328_2026_1213)
        let driver = LanbaoBMSDriver()
        let policy = LanbaoBMSCommandGuardPolicy()
        var accumulator = LanbaoBMSFrameAccumulator()

        let validMainBytes = [UInt8](Self.makeMainFrame())
        let validAuxBytes = [UInt8](Self.makeAuxFrame())

        for iteration in 0..<10_000 {
            let mode = iteration % 5
            let chunkBytes: [UInt8]

            switch mode {
            case 0:
                // Completely random byte stream (0...220B)
                chunkBytes = prng.nextBytes(count: prng.nextInt(221))
            case 1:
                // Header-seeded FA 50 .. 15 random payload to stress embedded-frame resync & CRC path
                var bytes = prng.nextBytes(count: 10 + prng.nextInt(190))
                if bytes.count >= 5 {
                    bytes[0] = 0xFA
                    bytes[1] = 0x50
                    bytes[4] = 0x15
                }
                if prng.nextInt(3) == 0, !bytes.isEmpty {
                    bytes[bytes.count - 1] = LanbaoBMSProtocol.frameTail
                }
                chunkBytes = bytes
            case 2:
                // Mutated main or aux frame (1-3 flipped bytes or truncation)
                var base = (iteration % 2 == 0) ? validMainBytes : validAuxBytes
                let flips = 1 + prng.nextInt(3)
                for _ in 0..<flips {
                    let idx = prng.nextInt(base.count)
                    base[idx] ^= UInt8(1 + prng.nextInt(255))
                }
                let cut = prng.nextInt(base.count + 1)
                chunkBytes = Array(base.prefix(cut))
            case 3:
                // Random noise + valid frame + random trailing bytes
                let lead = prng.nextBytes(count: prng.nextInt(24))
                let body = (prng.nextInt(2) == 0) ? validMainBytes : validAuxBytes
                let tail = prng.nextBytes(count: prng.nextInt(16))
                chunkBytes = lead + body + tail
            default:
                // Random 19B candidate checked against CommandGuardPolicy + parser
                chunkBytes = prng.nextBytes(count: prng.nextInt(32))
            }

            let rawData = Data(chunkBytes)
            let slicedData = (Data([0xAA, 0xBB]) + rawData).dropFirst(2)

            _ = LanbaoBMSProtocol.parseFrame(slicedData)
            _ = accumulator.feed(slicedData)
            let observations = driver.ingestNotification(
                data: slicedData,
                characteristicUUID: "FFE1",
                timestamp: Date(timeIntervalSince1970: Double(iteration)),
                uptime: Double(iteration) * 0.1
            )
            for obs in observations {
                if let v = obs.batteryVoltageVolts { XCTAssertTrue(v.isFinite) }
                if let i = obs.lineCurrentAmps { XCTAssertTrue(i.isFinite) }
                if let p = obs.powerWatts { XCTAssertTrue(p.isFinite) }
                if let soc = obs.batteryPercent {
                    XCTAssertTrue(soc.isFinite && soc >= 0.0 && soc <= 100.0)
                }
            }

            let guardResult = policy.validateOutbound(slicedData, permission: .readOnlyTelemetry)
            if guardResult.isAllowed {
                XCTAssertTrue(LanbaoBMSProtocol.verifyReadOnlyCommand(slicedData))
            }

            if iteration % 250 == 0 {
                accumulator.reset()
                driver.resetSession()
            }
        }
    }
}
