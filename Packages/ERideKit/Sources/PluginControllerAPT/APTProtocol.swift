// SPDX-License-Identifier: GPL-3.0-or-later
// Pure [UInt8]-backed APT / Anpei (APT-F / A8 / Legacy / AUSI) read-only wire protocol codec,
// stream accumulators, and fail-closed CommandGuardPolicy.

import ERideDomain
import Foundation

/// Active APT sub-protocol variant detected during live decoding.
public enum APTProtocolVariant: String, Codable, Equatable, Sendable {
    case a8Binary = "a8_binary"
    case a8CSV = "a8_csv"
    case legacyV5 = "legacy_v5"
    case legacyV6 = "legacy_v6"
    case ausi = "ausi"

    public var displayLabel: String {
        switch self {
        case .a8Binary: return "APT 新版(A8 二进制)"
        case .a8CSV: return "APT 新版(A8 CSV)"
        case .legacyV5: return "APT 旧版(FD4855)"
        case .legacyV6: return "APT 旧版(FD4860)"
        case .ausi: return "APT AUSI(FD4856)"
        }
    }
}

/// Validated A8 frame container decoded from either binary `0xA8` or ASCII CSV `A8,...`.
public struct APTA8Frame: Equatable, Sendable {
    public var payload: [UInt8]
    public var isRealtime: Bool
    public var isBinary: Bool
    public var rawHex: String

    public init(payload: [UInt8], isRealtime: Bool, isBinary: Bool, rawHex: String = "") {
        self.payload = payload
        self.isRealtime = isRealtime
        self.isBinary = isBinary
        self.rawHex = rawHex
    }
}

/// Locked byte-offset and endianness layout for an active APT A8 realtime session.
public struct APTA8Layout: Equatable, Sendable {
    public var offset: Int
    public var isLittleEndian: Bool

    public init(offset: Int, isLittleEndian: Bool) {
        self.offset = offset
        self.isLittleEndian = isLittleEndian
    }
}

/// Decoded APT A8 realtime telemetry payload.
public struct APTA8RealtimeSample: Equatable, Sendable {
    public var offset: Int
    public var isLittleEndian: Bool
    public var voltageVolts: Double
    public var busCurrentAmps: Double
    public var rawRpm: Int
    public var mosfetTempC: Int
    public var motorTempC: Int
    public var phaseCurrentPeakAmps: Double
    public var throttleVoltageVolts: Double
    public var gear: Int?
    public var statusBits: UInt16
    public var faultBits: UInt16
    public var portBits: UInt16
    public var iqRefRaw: Int
    public var iqActRaw: Int
    public var idRefRaw: Int
    public var idActRaw: Int
    public var brakeActive: Bool
    public var phaseCurrentAmps: Double?

    public init(
        offset: Int,
        isLittleEndian: Bool,
        voltageVolts: Double,
        busCurrentAmps: Double,
        rawRpm: Int,
        mosfetTempC: Int,
        motorTempC: Int,
        phaseCurrentPeakAmps: Double,
        throttleVoltageVolts: Double,
        gear: Int?,
        statusBits: UInt16,
        faultBits: UInt16,
        portBits: UInt16,
        iqRefRaw: Int,
        iqActRaw: Int,
        idRefRaw: Int,
        idActRaw: Int,
        brakeActive: Bool,
        phaseCurrentAmps: Double?
    ) {
        self.offset = offset
        self.isLittleEndian = isLittleEndian
        self.voltageVolts = voltageVolts
        self.busCurrentAmps = busCurrentAmps
        self.rawRpm = rawRpm
        self.mosfetTempC = mosfetTempC
        self.motorTempC = motorTempC
        self.phaseCurrentPeakAmps = phaseCurrentPeakAmps
        self.throttleVoltageVolts = throttleVoltageVolts
        self.gear = gear
        self.statusBits = statusBits
        self.faultBits = faultBits
        self.portBits = portBits
        self.iqRefRaw = iqRefRaw
        self.iqActRaw = iqActRaw
        self.idRefRaw = idRefRaw
        self.idActRaw = idActRaw
        self.brakeActive = brakeActive
        self.phaseCurrentAmps = phaseCurrentAmps
    }
}

/// Normalized APT controller telemetry snapshot emitted from A8 or Legacy/AUSI 32-byte frames.
public struct APTTelemetry: Equatable, Sendable {
    public var variant: APTProtocolVariant
    public var rawRpm: Int
    public var motorRPM: Int
    public var speedKmh: Double?
    public var busVoltageVolts: Double
    public var lineCurrentAmps: Double
    public var phaseCurrentAmps: Double?
    public var controllerTempC: Double
    public var motorTempC: Double
    public var gear: Int?
    public var brakeActive: Bool
    public var faultFlags: UInt32?
    public var throttleVoltageVolts: Double?
    public var statusBits: UInt16?
    public var portBits: UInt16?
    public var iqRefRaw: Int?
    public var iqActRaw: Int?
    public var idRefRaw: Int?
    public var idActRaw: Int?
    public var updatedAt: TimeInterval
    public var uptime: TimeInterval
    public var rawFrameHex: String

    public init(
        variant: APTProtocolVariant,
        rawRpm: Int,
        motorRPM: Int,
        speedKmh: Double? = nil,
        busVoltageVolts: Double,
        lineCurrentAmps: Double,
        phaseCurrentAmps: Double? = nil,
        controllerTempC: Double,
        motorTempC: Double,
        gear: Int? = nil,
        brakeActive: Bool = false,
        faultFlags: UInt32? = nil,
        throttleVoltageVolts: Double? = nil,
        statusBits: UInt16? = nil,
        portBits: UInt16? = nil,
        iqRefRaw: Int? = nil,
        iqActRaw: Int? = nil,
        idRefRaw: Int? = nil,
        idActRaw: Int? = nil,
        updatedAt: TimeInterval = 0,
        uptime: TimeInterval = 0,
        rawFrameHex: String = ""
    ) {
        self.variant = variant
        self.rawRpm = rawRpm
        self.motorRPM = motorRPM
        self.speedKmh = speedKmh
        self.busVoltageVolts = busVoltageVolts
        self.lineCurrentAmps = lineCurrentAmps
        self.phaseCurrentAmps = phaseCurrentAmps
        self.controllerTempC = controllerTempC
        self.motorTempC = motorTempC
        self.gear = gear
        self.brakeActive = brakeActive
        self.faultFlags = faultFlags
        self.throttleVoltageVolts = throttleVoltageVolts
        self.statusBits = statusBits
        self.portBits = portBits
        self.iqRefRaw = iqRefRaw
        self.iqActRaw = iqActRaw
        self.idRefRaw = idRefRaw
        self.idActRaw = idActRaw
        self.updatedAt = updatedAt
        self.uptime = uptime
        self.rawFrameHex = rawFrameHex
    }

    /// Bus-side electrical power (W); preserves negative sign for regenerative braking.
    public var powerWatts: Double? {
        let product = busVoltageVolts * lineCurrentAmps
        return product.isFinite ? product : nil
    }
}

/// Wire constants, lookup tables, and helpers for APT / Anpei motor controllers.
public enum APTProtocol {
    // MARK: - BLE Service & Characteristic UUIDs

    public static let ffe0ServiceUUIDString = "0000FFE0-0000-1000-8000-00805F9B34FB"
    public static let ff00ServiceUUIDString = "0000FF00-0000-1000-8000-00805F9B34FB"
    public static let fff0ServiceUUIDString = "0000FFF0-0000-1000-8000-00805F9B34FB"
    public static let fe40ServiceUUIDString = "FE400001-B5A3-F393-E0A9-E50E24DCCA9E"
    public static let ff01ServiceUUIDString = "0000FF01-0000-1000-8000-00805F9B34FB"
    public static let ffe5ServiceUUIDString = "0000FFE5-0000-1000-8000-00805F9B34FB"

    public static let ffe1CharacteristicUUIDString = "0000FFE1-0000-1000-8000-00805F9B34FB"
    public static let ffe2CharacteristicUUIDString = "0000FFE2-0000-1000-8000-00805F9B34FB"
    public static let ffe4CharacteristicUUIDString = "0000FFE4-0000-1000-8000-00805F9B34FB"
    public static let ffe5CharacteristicUUIDString = "0000FFE5-0000-1000-8000-00805F9B34FB"
    public static let ffe6CharacteristicUUIDString = "0000FFE6-0000-1000-8000-00805F9B34FB"
    public static let ffe9CharacteristicUUIDString = "0000FFE9-0000-1000-8000-00805F9B34FB"
    public static let ff01CharacteristicUUIDString = "0000FF01-0000-1000-8000-00805F9B34FB"
    public static let ff02CharacteristicUUIDString = "0000FF02-0000-1000-8000-00805F9B34FB"
    public static let ff03CharacteristicUUIDString = "0000FF03-0000-1000-8000-00805F9B34FB"
    public static let fff1CharacteristicUUIDString = "0000FFF1-0000-1000-8000-00805F9B34FB"
    public static let fff2CharacteristicUUIDString = "0000FFF2-0000-1000-8000-00805F9B34FB"
    public static let fe40WriteCharacteristicUUIDString = "FE400002-B5A3-F393-E0A9-E50E24DCCA9E"
    public static let fe40NotifyCharacteristicUUIDString = "FE400003-B5A3-F393-E0A9-E50E24DCCA9E"

    /// Ordered coherent same-service `(write, notify)` GATT channels for `.auto` multi-channel failover:
    /// `FFE0` -> `FF00` -> `FFF0` -> `FE400001` -> `FF01` -> `FFE5`.
    public static let autoAdditionalChannels: [BLEGATTChannel] = [
        BLEGATTChannel(
            serviceUUID: ffe0ServiceUUIDString,
            writeCharacteristicUUID: ffe2CharacteristicUUIDString,
            notifyCharacteristicUUID: ffe1CharacteristicUUIDString
        ),
        BLEGATTChannel(
            serviceUUID: ffe0ServiceUUIDString,
            writeCharacteristicUUID: ffe1CharacteristicUUIDString,
            notifyCharacteristicUUID: ffe1CharacteristicUUIDString
        ),
        BLEGATTChannel(
            serviceUUID: ffe0ServiceUUIDString,
            writeCharacteristicUUID: ffe1CharacteristicUUIDString,
            notifyCharacteristicUUID: ffe2CharacteristicUUIDString
        ),
        BLEGATTChannel(
            serviceUUID: ff00ServiceUUIDString,
            writeCharacteristicUUID: ff02CharacteristicUUIDString,
            notifyCharacteristicUUID: ff01CharacteristicUUIDString
        ),
        BLEGATTChannel(
            serviceUUID: ff00ServiceUUIDString,
            writeCharacteristicUUID: ff01CharacteristicUUIDString,
            notifyCharacteristicUUID: ff01CharacteristicUUIDString
        ),
        BLEGATTChannel(
            serviceUUID: ff00ServiceUUIDString,
            writeCharacteristicUUID: ff01CharacteristicUUIDString,
            notifyCharacteristicUUID: ff02CharacteristicUUIDString
        ),
        BLEGATTChannel(
            serviceUUID: fff0ServiceUUIDString,
            writeCharacteristicUUID: fff2CharacteristicUUIDString,
            notifyCharacteristicUUID: fff1CharacteristicUUIDString
        ),
        BLEGATTChannel(
            serviceUUID: fff0ServiceUUIDString,
            writeCharacteristicUUID: fff1CharacteristicUUIDString,
            notifyCharacteristicUUID: fff1CharacteristicUUIDString
        ),
        BLEGATTChannel(
            serviceUUID: fff0ServiceUUIDString,
            writeCharacteristicUUID: fff1CharacteristicUUIDString,
            notifyCharacteristicUUID: fff2CharacteristicUUIDString
        ),
        BLEGATTChannel(
            serviceUUID: fe40ServiceUUIDString,
            writeCharacteristicUUID: fe40WriteCharacteristicUUIDString,
            notifyCharacteristicUUID: fe40NotifyCharacteristicUUIDString
        ),
        BLEGATTChannel(
            serviceUUID: ff01ServiceUUIDString,
            writeCharacteristicUUID: ff02CharacteristicUUIDString,
            notifyCharacteristicUUID: ff01CharacteristicUUIDString
        ),
        BLEGATTChannel(
            serviceUUID: ff01ServiceUUIDString,
            writeCharacteristicUUID: ff01CharacteristicUUIDString,
            notifyCharacteristicUUID: ff01CharacteristicUUIDString
        ),
        BLEGATTChannel(
            serviceUUID: ff01ServiceUUIDString,
            writeCharacteristicUUID: ff03CharacteristicUUIDString,
            notifyCharacteristicUUID: ff02CharacteristicUUIDString
        ),
        BLEGATTChannel(
            serviceUUID: ffe5ServiceUUIDString,
            writeCharacteristicUUID: ffe9CharacteristicUUIDString,
            notifyCharacteristicUUID: ffe4CharacteristicUUIDString
        ),
        BLEGATTChannel(
            serviceUUID: ffe5ServiceUUIDString,
            writeCharacteristicUUID: ffe9CharacteristicUUIDString,
            notifyCharacteristicUUID: ffe9CharacteristicUUIDString
        ),
        BLEGATTChannel(
            serviceUUID: ffe5ServiceUUIDString,
            writeCharacteristicUUID: ffe6CharacteristicUUIDString,
            notifyCharacteristicUUID: ffe5CharacteristicUUIDString
        ),
        BLEGATTChannel(
            serviceUUID: ffe5ServiceUUIDString,
            writeCharacteristicUUID: ffe2CharacteristicUUIDString,
            notifyCharacteristicUUID: ffe1CharacteristicUUIDString
        ),
        BLEGATTChannel(
            serviceUUID: ffe5ServiceUUIDString,
            writeCharacteristicUUID: ffe1CharacteristicUUIDString,
            notifyCharacteristicUUID: ffe1CharacteristicUUIDString
        )
    ]

    /// Prioritized UART service list (`FFE0` > `FF00` > `FFF0` > `FE400001`) so dual-service modules
    /// bind the real UART service ahead of auxiliary `FFF0` OTA/config services.
    public static let preferredServiceUUIDs: [String] = [
        ffe0ServiceUUIDString,
        ff00ServiceUUIDString,
        fff0ServiceUUIDString,
        fe40ServiceUUIDString
    ]

    /// Fallback pass-through services; strictly excludes Nordic/Ninebot NUS (`6E400001*`).
    public static let fallbackServiceUUIDs: [String] = [
        ff01ServiceUUIDString,
        ffe5ServiceUUIDString
    ]

    /// Notify-capable UART characteristics (`FFE1`, `FF01`, `FFF1`, `FE400003`, plus `FFE2` fallback).
    /// `BLELinkSession.subscribeToNotifyCharacteristicsOnQueue` checks `.notify` / `.indicate` properties
    /// before subscribing, so write-only `FFE2` boards skip it cleanly without notify-timeout stalls while
    /// reversed `FFE1`-write / `FFE2`-notify boards are supported automatically.
    public static let preferredNotifyUUIDs: [String] = [
        ffe1CharacteristicUUIDString,
        ff01CharacteristicUUIDString,
        fff1CharacteristicUUIDString,
        fe40NotifyCharacteristicUUIDString,
        ffe2CharacteristicUUIDString
    ]

    public static let preferredWriteUUIDs: [String] = [
        ffe2CharacteristicUUIDString,
        ffe1CharacteristicUUIDString,
        ff02CharacteristicUUIDString,
        ff01CharacteristicUUIDString,
        fff2CharacteristicUUIDString,
        fff1CharacteristicUUIDString,
        fe40WriteCharacteristicUUIDString
    ]

    public static let excludedNordicNUSServiceUUID = "6E400001-B5A3-F393-E0A9-E50E24DCCA9E"
    public static let excludedNinebotNUSServiceUUID = "6E400001-0000-0000-006E-696E65626F74"

    // MARK: - Protocol Constants & Strictly Read-Only Commands

    public static let legacyFrameLength: Int = 32
    public static let legacyWarmupFrameCount: Int = 3
    public static let legacyRealtimeHead: UInt8 = 0xDF

    public static let a8FrameMagic: UInt8 = 0xA8
    public static let a8InitDelayMs: Int = 120
    public static let a8PollIntervalMs: Int = 80
    public static let legacyV5PollIntervalMs: Int = 100
    public static let legacyV6PollIntervalMs: Int = 120
    public static let ausiPollIntervalMs: Int = 100

    /// Strictly read-only 3-byte Legacy V6.0- realtime query (`FD 48 55`).
    public static let cmdRealtimeV5 = Data([0xFD, 0x48, 0x55])
    /// Strictly read-only 3-byte Legacy V6.0+ realtime query (`FD 48 60`).
    public static let cmdRealtimeV6 = Data([0xFD, 0x48, 0x60])
    /// Strictly read-only 3-byte APT AUSI custom realtime query (`FD 48 56`).
    public static let cmdRealtimeAusi = Data([0xFD, 0x48, 0x56])

    /// Legacy plain CSV init representation (`A8,02,01,22,0A,2A,59,A6`).
    public static let a8InitFrameString: String = APTA8Codec.buildCSVFrame(fields: ["02", "01", "22", "0A", "2A"])
    /// Strictly read-only binary A8 controller-info handshake (`A8 02 01 22 0A 2A 95 8A`).
    public static let a8InitPacket: Data = APTA8Codec.buildBinaryFrame(payload: [0x02, 0x01, 0x22, 0x0A, 0x2A])
    /// Strictly read-only binary A8 realtime telemetry poll (`A8 02 01 24 01 1B 8C 95`).
    public static let a8RealtimePacket: Data = APTA8Codec.buildBinaryFrame(payload: [0x02, 0x01, 0x24, 0x01, 0x1B])

    /// Closed compile-time whitelist of read-only outbound command byte sequences.
    public static let allowedReadOnlyCommands: [[UInt8]] = [
        [0xFD, 0x48, 0x55],
        [0xFD, 0x48, 0x60],
        [0xFD, 0x48, 0x56],
        [0xA8, 0x02, 0x01, 0x22, 0x0A, 0x2A, 0x95, 0x8A],
        [0xA8, 0x02, 0x01, 0x24, 0x01, 0x1B, 0x8C, 0x95]
    ]

    /// 256-entry substitution table `SUM_R` for APT A8 binary checksum verification.
    public static let a8SumR: [UInt8] = [
        179, 165, 196, 51, 108, 98, 15, 10, 5, 127, 69, 2, 141, 217, 157, 12,
        127, 19, 253, 0, 162, 232, 5, 146, 46, 191, 79, 131, 48, 128, 245, 20,
        47, 167, 84, 192, 16, 151, 16, 42, 55, 48, 89, 85, 239, 163, 108, 19,
        12, 133, 92, 192, 207, 35, 18, 47, 9, 22, 146, 229, 131, 23, 129, 133,
        158, 20, 228, 140, 55, 131, 43, 62, 205, 246, 110, 225, 230, 239, 246, 40,
        174, 246, 255, 242, 226, 234, 188, 53, 236, 149, 156, 52, 80, 130, 204, 249,
        70, 19, 253, 255, 168, 206, 103, 47, 15, 248, 14, 13, 58, 101, 68, 52,
        175, 142, 111, 0, 164, 228, 12, 138, 31, 100, 244, 217, 93, 108, 222, 86,
        113, 205, 38, 129, 45, 33, 205, 227, 69, 95, 192, 67, 178, 172, 93, 29,
        85, 116, 51, 80, 221, 186, 9, 23, 234, 172, 34, 58, 114, 123, 192, 134,
        101, 105, 231, 122, 140, 36, 99, 67, 183, 82, 13, 235, 23, 109, 73, 205,
        233, 209, 211, 76, 84, 19, 188, 196, 149, 149, 175, 193, 89, 87, 121, 111,
        106, 16, 200, 82, 142, 126, 51, 55, 173, 250, 123, 107, 49, 79, 17, 42,
        178, 204, 216, 90, 211, 152, 43, 122, 103, 70, 34, 213, 217, 169, 17, 251,
        202, 234, 82, 113, 251, 215, 69, 168, 110, 126, 148, 44, 200, 251, 188, 30,
        250, 142, 201, 228, 32, 241, 96, 31, 169, 232, 3, 221, 185, 25, 145, 17
    ]

    /// 256-entry substitution table `SUM_T` for APT A8 binary checksum verification.
    public static let a8SumT: [UInt8] = [
        39, 203, 5, 153, 7, 109, 150, 188, 87, 140, 74, 173, 160, 158, 143, 175,
        104, 32, 188, 79, 86, 45, 81, 153, 151, 79, 128, 139, 127, 149, 237, 202,
        116, 230, 179, 148, 8, 148, 167, 246, 101, 52, 224, 63, 238, 174, 119, 180,
        35, 144, 139, 133, 197, 168, 136, 0, 59, 209, 169, 5, 53, 13, 188, 186,
        143, 212, 38, 127, 120, 172, 38, 37, 211, 250, 94, 90, 221, 24, 143, 104,
        17, 167, 164, 32, 73, 39, 242, 16, 37, 197, 190, 253, 176, 115, 255, 141,
        65, 62, 102, 67, 160, 220, 156, 176, 106, 133, 203, 232, 183, 5, 95, 52,
        249, 14, 14, 6, 40, 210, 21, 50, 28, 209, 197, 90, 58, 240, 63, 170,
        82, 204, 124, 198, 200, 77, 144, 1, 242, 126, 47, 208, 194, 156, 112, 126,
        165, 109, 209, 33, 170, 210, 123, 204, 231, 160, 200, 6, 25, 172, 3, 123,
        138, 37, 111, 242, 56, 39, 138, 127, 51, 140, 146, 250, 71, 6, 73, 175,
        219, 107, 246, 87, 25, 79, 172, 72, 79, 216, 206, 232, 149, 206, 211, 103,
        177, 242, 71, 174, 55, 145, 18, 146, 245, 88, 253, 78, 141, 106, 114, 48,
        100, 176, 131, 146, 187, 112, 47, 12, 28, 34, 224, 232, 248, 127, 55, 214,
        142, 218, 12, 225, 14, 179, 177, 162, 255, 138, 119, 180, 222, 241, 116, 104,
        8, 229, 131, 185, 218, 94, 139, 130, 22, 37, 5, 238, 136, 230, 184, 48
    ]

    public static func computeSpeedKmh(
        rawRpm: Int,
        circumferenceMeters: Double,
        gearRatio: Double = 1.0,
        speedCalibrationFactor: Double = 1.0
    ) -> Double? {
        guard circumferenceMeters.isFinite, circumferenceMeters > 0,
              gearRatio.isFinite, gearRatio > 0,
              speedCalibrationFactor.isFinite, speedCalibrationFactor > 0 else {
            return nil
        }
        let motorRpm = Double(abs(rawRpm))
        let wheelRpm = motorRpm / max(0.2, gearRatio)
        let kmh = (wheelRpm * circumferenceMeters * 60.0 / 1000.0) * speedCalibrationFactor
        guard kmh.isFinite, kmh >= 0, kmh <= 350.0 else { return nil }
        return kmh
    }

    public static func hexString(of bytes: [UInt8]) -> String {
        bytes.map { String(format: "%02X", $0) }.joined(separator: " ")
    }

    public static func hexString(of data: Data) -> String {
        hexString(of: [UInt8](data))
    }

    public static func data(fromHex hexString: String) -> Data? {
        let cleaned = hexString
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "\n", with: "")
            .replacingOccurrences(of: "\r", with: "")
            .replacingOccurrences(of: "\t", with: "")
        guard !cleaned.isEmpty, cleaned.count % 2 == 0 else { return nil }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(cleaned.count / 2)
        var index = cleaned.startIndex
        while index < cleaned.endIndex {
            let next = cleaned.index(index, offsetBy: 2)
            guard let value = UInt8(cleaned[index..<next], radix: 16) else { return nil }
            bytes.append(value)
            index = next
        }
        return Data(bytes)
    }
}

// MARK: - APT Legacy / AUSI 32-Byte Binary Framing

public enum APTLegacyCodec {
    public static func u16LE(_ b: [UInt8], _ offset: Int) -> UInt16 {
        guard offset >= 0, offset + 1 < b.count else { return 0 }
        return UInt16(b[offset]) | (UInt16(b[offset + 1]) << 8)
    }

    /// Sign-magnitude 16-bit little-endian: bit 15 = sign, low 15 bits = magnitude.
    public static func sm16LE(_ b: [UInt8], _ offset: Int) -> Int {
        let v = u16LE(b, offset)
        return (v & 0x8000) != 0 ? -Int(v & 0x7FFF) : Int(v)
    }

    /// Strict realtime frame plausibility check: requires confirmed `0xDF` realtime head plus physical value bounds.
    /// Non-realtime parameter table headers (`FB/F0/F2/D2/F6/FE/D5/D6/D7`) are rejected.
    public static func isPlausibleRealtimeFrame(_ f: [UInt8]) -> Bool {
        guard f.count == APTProtocol.legacyFrameLength,
              f[0] == APTProtocol.legacyRealtimeHead else {
            return false
        }
        let volts = Double(u16LE(f, 2)) * 0.01
        let amps = Double(sm16LE(f, 4)) * 0.1
        let rpm = sm16LE(f, 6)
        let mosTemp = Int(f[8]) - 10
        let motorTemp = Int(f[12]) * 2
        let gearRaw = Int(f[30])
        return volts >= 10.0 && volts <= 220.0
            && abs(amps) <= 1000.0
            && abs(rpm) <= 15_000
            && mosTemp >= -40 && mosTemp <= 160
            && motorTemp >= 0 && motorTemp <= 240
            && gearRaw >= 0 && gearRaw <= 10
    }

    public static func isPlausibleRealtimeFrame(_ data: Data) -> Bool {
        isPlausibleRealtimeFrame([UInt8](data))
    }

    /// Decodes a validated 32-byte `0xDF` APT legacy/AUSI realtime frame.
    public static func parseRealtimeFrame(
        _ data: Data,
        variant: APTProtocolVariant = .legacyV5,
        circumferenceMeters: Double = CalibrationSpec.defaultCircumferenceMeters,
        gearRatio: Double = 1.0,
        speedCalibrationFactor: Double = 1.0,
        timestamp: TimeInterval = 0,
        uptime: TimeInterval = 0
    ) -> APTTelemetry? {
        parseRealtimeFrame(
            [UInt8](data),
            variant: variant,
            circumferenceMeters: circumferenceMeters,
            gearRatio: gearRatio,
            speedCalibrationFactor: speedCalibrationFactor,
            timestamp: timestamp,
            uptime: uptime
        )
    }

    public static func parseRealtimeFrame(
        _ f: [UInt8],
        variant: APTProtocolVariant = .legacyV5,
        circumferenceMeters: Double = CalibrationSpec.defaultCircumferenceMeters,
        gearRatio: Double = 1.0,
        speedCalibrationFactor: Double = 1.0,
        timestamp: TimeInterval = 0,
        uptime: TimeInterval = 0
    ) -> APTTelemetry? {
        guard isPlausibleRealtimeFrame(f) else { return nil }
        let volts = Double(u16LE(f, 2)) * 0.01
        let amps = Double(sm16LE(f, 4)) * 0.1
        let rawRpm = sm16LE(f, 6)
        let mosTemp = Int(f[8]) - 10
        let motorTemp = Int(f[12]) * 2
        let brakeActive = ((f[9] & 0x08) != 0) || ((f[17] & 0x06) != 0)
        let rawError = u16LE(f, 19)
        let faultFlags: UInt32? = rawError == 0xFFFF ? nil : UInt32(rawError)
        let iqAct = sm16LE(f, 21)
        let absIq = Double(abs(iqAct))
        let phaseCurrentA: Double? = (absIq.isFinite && absIq <= 3200.0) ? absIq : nil
        let rawGear = Int(f[30]) - 2
        let gear: Int? = rawGear >= 0 ? rawGear : nil
        let speedKmh = APTProtocol.computeSpeedKmh(
            rawRpm: rawRpm,
            circumferenceMeters: circumferenceMeters,
            gearRatio: gearRatio,
            speedCalibrationFactor: speedCalibrationFactor
        )

        return APTTelemetry(
            variant: variant,
            rawRpm: rawRpm,
            motorRPM: abs(rawRpm),
            speedKmh: speedKmh,
            busVoltageVolts: volts,
            lineCurrentAmps: amps,
            phaseCurrentAmps: phaseCurrentA,
            controllerTempC: Double(mosTemp),
            motorTempC: Double(motorTemp),
            gear: gear,
            brakeActive: brakeActive,
            faultFlags: faultFlags,
            iqActRaw: iqAct,
            updatedAt: timestamp,
            uptime: uptime,
            rawFrameHex: APTProtocol.hexString(of: f)
        )
    }
}

/// Resynchronizing `[UInt8]` stream extractor for checksum-less 32-byte APT `0xDF` realtime frames.
/// After any alignment loss (dropped bytes), requires confirming two consecutive plausible `0xDF` frames
/// before locking onto a candidate offset so misaligned payload bytes cannot poison live telemetry.
public struct APTLegacyFrameAccumulator: Sendable {
    private var buffer: [UInt8] = []
    private let maxBufferBytes: Int
    private var needsBoundaryConfirmation: Bool = false
    public private(set) var validFrames: Int = 0
    public private(set) var droppedBytes: Int = 0

    public init(maxBufferBytes: Int = 1024) {
        self.maxBufferBytes = max(128, maxBufferBytes)
    }

    public mutating func reset() {
        buffer.removeAll(keepingCapacity: true)
        needsBoundaryConfirmation = false
    }

    public mutating func feed(_ chunk: Data) -> (frames: [[UInt8]], droppedBytes: Int) {
        let incoming = [UInt8](chunk)
        guard !incoming.isEmpty else { return ([], 0) }
        buffer.append(contentsOf: incoming)
        var dropped = 0
        if buffer.count > maxBufferBytes {
            let excess = buffer.count - maxBufferBytes
            buffer.removeFirst(excess)
            dropped += excess
            needsBoundaryConfirmation = true
        }

        var frames: [[UInt8]] = []
        var i = 0
        let frameLen = APTProtocol.legacyFrameLength

        while buffer.count - i >= frameLen {
            if buffer[i] == APTProtocol.legacyRealtimeHead {
                let candidate = Array(buffer[i..<(i + frameLen)])
                if APTLegacyCodec.isPlausibleRealtimeFrame(candidate) {
                    if needsBoundaryConfirmation {
                        if buffer.count - i < frameLen * 2 {
                            break
                        }
                        let nextCand = Array(buffer[(i + frameLen)..<(i + frameLen * 2)])
                        if APTLegacyCodec.isPlausibleRealtimeFrame(nextCand) {
                            needsBoundaryConfirmation = false
                            frames.append(candidate)
                            validFrames += 1
                            i += frameLen
                            continue
                        }
                    } else {
                        frames.append(candidate)
                        validFrames += 1
                        i += frameLen
                        continue
                    }
                }
            }
            needsBoundaryConfirmation = true
            dropped += 1
            i += 1
        }

        if i > 0 {
            buffer.removeFirst(i)
        }
        if buffer.count < frameLen {
            if let firstSync = buffer.firstIndex(of: APTProtocol.legacyRealtimeHead) {
                if firstSync > 0 {
                    needsBoundaryConfirmation = true
                    dropped += firstSync
                    buffer.removeFirst(firstSync)
                }
            } else if !buffer.isEmpty {
                needsBoundaryConfirmation = true
                dropped += buffer.count
                buffer.removeAll(keepingCapacity: true)
            }
        }
        droppedBytes += dropped
        return (frames, dropped)
    }
}

// MARK: - APT New A8 Binary + CSV Codec & Accumulator

/// Disambiguation outcome for an A8 realtime payload, distinguishing genuine parked BE/LE ties
/// from short echoes or unparseable/sentinel payloads.
public enum APTA8PayloadResolution: Equatable, Sendable {
    case resolved(APTA8RealtimeSample)
    case ambiguousSameOffsetTie(bigEndianFallback: APTA8RealtimeSample)
    case unparseable
}

public enum APTA8Codec {
    /// Unscrambled plain `(sum, 255 - sum)` checksum used by ASCII CSV compatibility fixtures.
    public static func plainChecksum(_ bytes: [UInt8]) -> (UInt8, UInt8) {
        var sum: UInt32 = 0
        for b in bytes {
            sum &+= UInt32(b)
        }
        let s = UInt8(sum & 0xFF)
        return (s, UInt8((0xFF - Int(s)) & 0xFF))
    }

    /// Real-hardware A8 substitution-box checksum `(SUM_R[sum], SUM_T[255 - sum])`.
    public static func tableChecksum(_ bytes: [UInt8]) -> (UInt8, UInt8) {
        var sum: UInt32 = 0
        for b in bytes {
            sum &+= UInt32(b)
        }
        let idx = Int(sum & 0xFF)
        return (APTProtocol.a8SumR[idx], APTProtocol.a8SumT[(0xFF - idx) & 0xFF])
    }

    /// Builds a real-hardware binary A8 packet (`0xA8 | payload | SUM_R[sum] | SUM_T[255-sum]`).
    public static func buildBinaryFrame(payload: [UInt8]) -> Data {
        let (r, t) = tableChecksum(payload)
        var out: [UInt8] = [APTProtocol.a8FrameMagic]
        out.reserveCapacity(payload.count + 3)
        out.append(contentsOf: payload)
        out.append(r)
        out.append(t)
        return Data(out)
    }

    /// Zero-allocation checksum verification for a candidate binary A8 frame slice inside `buffer`.
    internal static func matchesBinaryFrameChecksum(in buffer: [UInt8], start: Int, length: Int) -> Bool {
        guard length >= 9, start >= 0, start + length <= buffer.count,
              buffer[start] == APTProtocol.a8FrameMagic else {
            return false
        }
        var sum: UInt32 = 0
        let payloadEnd = start + length - 2
        for idx in (start + 1)..<payloadEnd {
            sum &+= UInt32(buffer[idx])
        }
        let sIdx = Int(sum & 0xFF)
        let expR = APTProtocol.a8SumR[sIdx]
        let expT = APTProtocol.a8SumT[(0xFF - sIdx) & 0xFF]
        return buffer[payloadEnd] == expR && buffer[payloadEnd + 1] == expT
    }

    public static func parseBinaryFrame(_ data: Data) -> APTA8Frame? {
        parseBinaryFrame([UInt8](data))
    }

    public static func parseBinaryFrame(_ raw: [UInt8]) -> APTA8Frame? {
        guard raw.count >= 9, raw[0] == APTProtocol.a8FrameMagic else { return nil }
        let payload = Array(raw[1..<(raw.count - 2)])
        let sumA = raw[raw.count - 2]
        let sumB = raw[raw.count - 1]
        let (expR, expT) = tableChecksum(payload)
        guard sumA == expR && sumB == expT else { return nil }
        return APTA8Frame(
            payload: payload,
            isRealtime: containsRealtimeMarker(payload),
            isBinary: true,
            rawHex: APTProtocol.hexString(of: raw)
        )
    }

    public static func buildCSVFrame(fields: [String], useSubstitutionTable: Bool = false) -> String {
        let tokens = fields
            .flatMap { $0.split(separator: ",") }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() }
            .filter { !$0.isEmpty }
        let bytes = tokens.compactMap { parseStrictHexByte($0) }
        let (a, b) = useSubstitutionTable ? tableChecksum(bytes) : plainChecksum(bytes)
        let parts = ["A8"] + tokens + [String(format: "%02X", a), String(format: "%02X", b)]
        return parts.joined(separator: ",")
    }

    public static func parseStrictHexByte(_ token: String) -> UInt8? {
        guard !token.isEmpty, token.count <= 2 else { return nil }
        var value: UInt8 = 0
        for scalar in token.unicodeScalars {
            let v: UInt8
            switch scalar.value {
            case 48...57: v = UInt8(scalar.value - 48)
            case 65...70: v = UInt8(scalar.value - 55)
            case 97...102: v = UInt8(scalar.value - 87)
            default: return nil
            }
            value = (value << 4) | v
        }
        return value
    }

    public static func parseCSVFrame(_ rawLine: String) -> APTA8Frame? {
        let compact = rawLine
            .filter { !$0.isWhitespace }
            .uppercased()
        guard !compact.isEmpty, !compact.hasPrefix(","), !compact.hasSuffix(",") else { return nil }
        let tokens = compact.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
        guard tokens.count >= 5, tokens[0] == "A8" else { return nil }

        let payloadTokens = Array(tokens[1..<(tokens.count - 2)])
        var payload: [UInt8] = []
        payload.reserveCapacity(payloadTokens.count)
        for tok in payloadTokens {
            guard let b = parseStrictHexByte(tok) else { return nil }
            payload.append(b)
        }
        guard let sumA = parseStrictHexByte(tokens[tokens.count - 2]),
              let sumB = parseStrictHexByte(tokens[tokens.count - 1]) else {
            return nil
        }
        let (plainA, plainB) = plainChecksum(payload)
        let (tableA, tableB) = tableChecksum(payload)
        guard (sumA == tableA && sumB == tableB) || (sumA == plainA && sumB == plainB) else {
            return nil
        }
        return APTA8Frame(
            payload: payload,
            isRealtime: containsRealtimeMarker(payload),
            isBinary: false,
            rawHex: APTProtocol.hexString(of: [APTProtocol.a8FrameMagic] + payload + [sumA, sumB])
        )
    }

    public static func containsRealtimeMarker(_ payload: [UInt8]) -> Bool {
        guard payload.count >= 2 else { return false }
        for idx in 0..<(payload.count - 1) {
            if payload[idx] == 0x24 && payload[idx + 1] == 0x01 {
                return true
            }
        }
        return false
    }

    /// Decodes an A8 realtime payload (`[UInt8]` or slice-safe `Data` wrapper).
    public static func parseRealtimePayload(
        _ data: Data,
        confirmedLayout: APTA8Layout? = nil,
        allowDefaultBigEndianOnTie: Bool = false
    ) -> APTA8RealtimeSample? {
        parseRealtimePayload(
            [UInt8](data),
            confirmedLayout: confirmedLayout,
            allowDefaultBigEndianOnTie: allowDefaultBigEndianOnTie
        )
    }

    /// Resolves an A8 realtime payload while distinguishing unique matches, genuine same-offset
    /// BE/LE ties (parked controllers), and invalid/sentinel/short frames.
    /// When a `24 01 [1B]` realtime marker is present, candidates are strictly constrained to
    /// offsets at or after the marker so sentinel/corrupted payloads can never mis-lock onto header bytes.
    public static func resolveRealtimePayload(
        _ b: [UInt8],
        confirmedLayout: APTA8Layout? = nil
    ) -> APTA8PayloadResolution {
        guard b.count >= 12 else { return .unparseable }

        if let layout = confirmedLayout {
            guard layout.offset >= 0, layout.offset + 12 <= b.count,
                  let sample = decodeCandidate(b, off: layout.offset, le: layout.isLittleEndian) else {
                return .unparseable
            }
            return .resolved(sample)
        }

        var markerEnd: Int?
        for i in 0..<(b.count - 1) {
            if b[i] == 0x24 && b[i + 1] == 0x01 {
                var start = i + 2
                if start < b.count && b[start] == 0x1B && (b.count - (start + 1)) == 27 {
                    start += 1
                }
                markerEnd = start
                break
            }
        }

        let scanStart = markerEnd ?? 0
        guard scanStart <= b.count - 12 else { return .unparseable }

        var candidates: [APTA8RealtimeSample] = []
        for off in scanStart...(b.count - 12) {
            for le in [false, true] {
                if let sample = decodeCandidate(b, off: off, le: le) {
                    candidates.append(sample)
                }
            }
        }
        guard !candidates.isEmpty else { return .unparseable }

        let fullOnly = candidates.filter { $0.offset + 27 <= b.count }
        let domain = fullOnly.isEmpty ? candidates : fullOnly

        if domain.count == 1, let unique = domain.first {
            return .resolved(unique)
        }
        if let firstOff = domain.first?.offset,
           domain.allSatisfy({ $0.offset == firstOff }),
           let beFirst = domain.first(where: { !$0.isLittleEndian }) {
            return .ambiguousSameOffsetTie(bigEndianFallback: beFirst)
        }
        return .unparseable
    }

    /// Decodes an A8 binary realtime payload.
    /// - Skips the optional `0x1B` length byte right after `24 01` when exactly 27 payload bytes follow.
    /// - When `confirmedLayout` is supplied (already locked for the session), decodes directly at that layout.
    /// - Withholds cold-start ambiguous BE/LE ties unless `allowDefaultBigEndianOnTie` is true (after 3+ parked frames).
    public static func parseRealtimePayload(
        _ b: [UInt8],
        confirmedLayout: APTA8Layout? = nil,
        allowDefaultBigEndianOnTie: Bool = false
    ) -> APTA8RealtimeSample? {
        switch resolveRealtimePayload(b, confirmedLayout: confirmedLayout) {
        case .resolved(let sample):
            return sample
        case .ambiguousSameOffsetTie(let beFallback):
            return allowDefaultBigEndianOnTie ? beFallback : nil
        case .unparseable:
            return nil
        }
    }

    private static func decodeCandidate(_ b: [UInt8], off: Int, le: Bool) -> APTA8RealtimeSample? {
        guard off >= 0, off + 12 <= b.count else { return nil }
        let voltage = Double(rd16(b, off, le)) / 10.0
        let busCurrent = Double(rdS16(b, off + 2, le)) / 10.0
        let rpm = Int(rdS16(b, off + 4, le))
        let rawMosByte = b[off + 6]
        let rawMotByte = b[off + 7]
        let mosT = Int(rawMosByte) - 55
        let motT = Int(rawMotByte) - 55
        let peak = Double(rd16(b, off + 8, le)) / 10.0
        let thrV = Double(rd16(b, off + 10, le)) / 100.0

        guard rawMosByte != 0xFF,
              rawMotByte != 0xFF,
              voltage >= 10.0 && voltage <= 320.0,
              busCurrent >= -100.0 && busCurrent <= 1000.0,
              rpm >= -8000 && rpm <= 8000,
              mosT >= -45 && mosT <= 165,
              motT >= -45 && motT <= 199,
              peak >= 0.0 && peak <= 3200.0,
              thrV >= 0.0 && thrV <= 6.5 else {
            return nil
        }

        let hasEnd: (Int) -> Bool = { end in end <= b.count }
        let gearByte: UInt8? = hasEnd(off + 13) ? b[off + 12] : nil
        let statusBits: UInt16 = hasEnd(off + 15) ? rd16(b, off + 13, le) : 0
        let faultBits: UInt16 = hasEnd(off + 17) ? rd16(b, off + 15, le) : 0
        let portBits: UInt16 = hasEnd(off + 19) ? rd16(b, off + 17, le) : 0
        let iqRefRaw: Int = hasEnd(off + 21) ? Int(rdS16(b, off + 19, le)) : 0
        let iqActRaw: Int = hasEnd(off + 23) ? Int(rdS16(b, off + 21, le)) : 0
        let idRefRaw: Int = hasEnd(off + 25) ? Int(rdS16(b, off + 23, le)) : 0
        let idActRaw: Int = hasEnd(off + 27) ? Int(rdS16(b, off + 25, le)) : 0
        let brake = ((statusBits & (1 << 4)) != 0)
            || ((portBits & (1 << 5)) != 0)
            || ((portBits & (1 << 6)) != 0)

        let fallbackIqAmps: Double
        if iqActRaw == Int(Int16.min) || iqActRaw == Int(Int16.max) {
            fallbackIqAmps = 0.0
        } else {
            fallbackIqAmps = Double(abs(iqActRaw)) / 10.0
        }
        let phaseAmps = peak > 0.0 ? peak : fallbackIqAmps
        if phaseAmps > 0.0 && abs(busCurrent) > phaseAmps * 2.0 + 20.0 {
            return nil
        }
        if phaseAmps == 0.0 && hasEnd(off + 23) && abs(busCurrent) > 40.0 {
            return nil
        }

        let validPhaseAmps: Double? = (phaseAmps.isFinite && phaseAmps >= 0.0 && phaseAmps <= 3200.0) ? phaseAmps : nil

        return APTA8RealtimeSample(
            offset: off,
            isLittleEndian: le,
            voltageVolts: voltage,
            busCurrentAmps: busCurrent,
            rawRpm: rpm,
            mosfetTempC: mosT,
            motorTempC: motT,
            phaseCurrentPeakAmps: peak,
            throttleVoltageVolts: thrV,
            gear: gearByte.map { Int($0 & 0x0F) },
            statusBits: statusBits,
            faultBits: faultBits,
            portBits: portBits,
            iqRefRaw: iqRefRaw,
            iqActRaw: iqActRaw,
            idRefRaw: idRefRaw,
            idActRaw: idActRaw,
            brakeActive: brake,
            phaseCurrentAmps: validPhaseAmps
        )
    }

    private static func rd16(_ b: [UInt8], _ i: Int, _ le: Bool) -> UInt16 {
        guard i >= 0, i + 1 < b.count else { return 0 }
        return le
            ? (UInt16(b[i]) | (UInt16(b[i + 1]) << 8))
            : ((UInt16(b[i]) << 8) | UInt16(b[i + 1]))
    }

    private static func rdS16(_ b: [UInt8], _ i: Int, _ le: Bool) -> Int16 {
        Int16(bitPattern: rd16(b, i, le))
    }
}

/// Dual-format `[UInt8]` streaming extractor for APT A8 BLE notifications:
/// - Primary: real-hardware binary `0xA8` frames verified with `SUM_R` / `SUM_T` substitution tables
/// - Fallback: chunk-boundary-invariant ASCII CSV `A8,...` extractor.
public struct APTA8FrameAccumulator: Sendable {
    private enum LockedMode: Sendable {
        case binary
        case csv
    }

    private var lockedMode: LockedMode?
    private var binaryBuffer: [UInt8] = []
    private var csvBuffer: [UInt8] = []
    private let maxBufferBytes: Int
    public private(set) var validFrames: Int = 0
    public private(set) var droppedBytes: Int = 0
    public private(set) var checksumErrors: Int = 0

    public init(maxBufferBytes: Int = 4096) {
        self.maxBufferBytes = max(256, maxBufferBytes)
    }

    public mutating func reset() {
        lockedMode = nil
        binaryBuffer.removeAll(keepingCapacity: true)
        csvBuffer.removeAll(keepingCapacity: true)
    }

    public mutating func feed(_ chunk: Data) -> (frames: [APTA8Frame], droppedBytes: Int) {
        let incoming = [UInt8](chunk)
        guard !incoming.isEmpty else { return ([], 0) }

        switch lockedMode {
        case .binary:
            let res = feedBinary(incoming)
            validFrames += res.frames.count
            droppedBytes += res.droppedBytes
            checksumErrors += res.checksumErrors
            return (res.frames, res.droppedBytes)
        case .csv:
            let res = feedCSV(incoming)
            validFrames += res.frames.count
            droppedBytes += res.droppedBytes
            checksumErrors += res.checksumErrors
            return (res.frames, res.droppedBytes)
        case .none:
            let binRes = feedBinary(incoming)
            if !binRes.frames.isEmpty {
                lockedMode = .binary
                csvBuffer.removeAll(keepingCapacity: true)
                validFrames += binRes.frames.count
                droppedBytes += binRes.droppedBytes
                checksumErrors += binRes.checksumErrors
                return (binRes.frames, binRes.droppedBytes)
            }
            let csvRes = feedCSV(incoming)
            if !csvRes.frames.isEmpty {
                lockedMode = .csv
                binaryBuffer.removeAll(keepingCapacity: true)
                validFrames += csvRes.frames.count
                droppedBytes += csvRes.droppedBytes
                checksumErrors += csvRes.checksumErrors
                return (csvRes.frames, csvRes.droppedBytes)
            }
            let minDropped = min(binRes.droppedBytes, csvRes.droppedBytes)
            droppedBytes += minDropped
            checksumErrors += min(binRes.checksumErrors, csvRes.checksumErrors)
            return ([], minDropped)
        }
    }

    // MARK: - Binary 0xA8 Stream Extractor

    private mutating func feedBinary(_ incoming: [UInt8]) -> (frames: [APTA8Frame], droppedBytes: Int, checksumErrors: Int) {
        binaryBuffer.append(contentsOf: incoming)
        var dropped = 0
        var badChecksums = 0
        if binaryBuffer.count > maxBufferBytes {
            let excess = binaryBuffer.count - maxBufferBytes
            binaryBuffer.removeFirst(excess)
            dropped += excess
        }

        var frames: [APTA8Frame] = []
        var i = 0

        while binaryBuffer.count - i >= 9 {
            guard binaryBuffer[i] == APTProtocol.a8FrameMagic else {
                dropped += 1
                i += 1
                continue
            }

            let avail = binaryBuffer.count - i
            let maxCheckLen = min(64, avail)

            var markerRelOffset: Int?
            var has1BLengthByte = false
            let headerScanEnd = min(i + 7, binaryBuffer.count - 1)
            if i + 1 < headerScanEnd {
                for pos in (i + 1)..<headerScanEnd {
                    if binaryBuffer[pos] == 0x24 && binaryBuffer[pos + 1] == 0x01 {
                        markerRelOffset = pos - i
                        if pos + 2 < binaryBuffer.count && binaryBuffer[pos + 2] == 0x1B {
                            has1BLengthByte = true
                        }
                        break
                    }
                }
            }

            let minValidLen: Int
            let preferredExactLen: Int?
            if let mRel = markerRelOffset {
                if has1BLengthByte {
                    minValidLen = mRel + 3 + 17 + 2
                    preferredExactLen = mRel + 3 + 27 + 2
                } else {
                    minValidLen = mRel + 2 + 17 + 2
                    preferredExactLen = mRel + 2 + 27 + 2
                }
            } else {
                minValidLen = 9
                preferredExactLen = nil
            }

            if avail < minValidLen {
                break
            }

            var matchedLen: Int?
            if let pref = preferredExactLen, pref >= minValidLen, pref <= maxCheckLen {
                if APTA8Codec.matchesBinaryFrameChecksum(in: binaryBuffer, start: i, length: pref) {
                    matchedLen = pref
                }
            }

            if matchedLen == nil {
                if let pref = preferredExactLen, has1BLengthByte, avail < pref {
                    break
                }
                if minValidLen <= maxCheckLen {
                    for candLen in minValidLen...maxCheckLen {
                        if APTA8Codec.matchesBinaryFrameChecksum(in: binaryBuffer, start: i, length: candLen) {
                            matchedLen = candLen
                            break
                        }
                    }
                }
            }

            if let hitLen = matchedLen,
               let parsed = APTA8Codec.parseBinaryFrame(Array(binaryBuffer[i..<(i + hitLen)])) {
                frames.append(parsed)
                i += hitLen
                continue
            }

            if avail < 40 {
                break
            }

            badChecksums += 1
            dropped += 1
            i += 1
        }

        if i > 0 {
            binaryBuffer.removeFirst(i)
        }
        if binaryBuffer.count < 9 {
            if let sync = binaryBuffer.firstIndex(of: APTProtocol.a8FrameMagic) {
                if sync > 0 {
                    dropped += sync
                    binaryBuffer.removeFirst(sync)
                }
            } else if !binaryBuffer.isEmpty {
                dropped += binaryBuffer.count
                binaryBuffer.removeAll(keepingCapacity: true)
            }
        }
        return (frames, dropped, badChecksums)
    }

    // MARK: - ASCII CSV Fallback Extractor

    private mutating func feedCSV(_ incoming: [UInt8]) -> (frames: [APTA8Frame], droppedBytes: Int, checksumErrors: Int) {
        var dropped = 0
        var badChecksums = 0
        for raw in incoming {
            if (raw >= 48 && raw <= 57) || (raw >= 65 && raw <= 70) || raw == 44 {
                csvBuffer.append(raw)
            } else if raw >= 97 && raw <= 102 {
                csvBuffer.append(raw - 32)
            } else if raw == 10 || raw == 13 {
                if csvBuffer.last != 10 {
                    csvBuffer.append(10)
                }
            } else {
                dropped += 1
            }
        }
        if csvBuffer.count > maxBufferBytes {
            let excess = csvBuffer.count - maxBufferBytes
            csvBuffer.removeFirst(excess)
            dropped += excess
        }

        var frames: [APTA8Frame] = []

        while let nlIdx = csvBuffer.firstIndex(of: 10) {
            let lineBytes = Array(csvBuffer[0..<nlIdx])
            csvBuffer.removeFirst(nlIdx + 1)
            if lineBytes.isEmpty { continue }
            let lineStr = String(decoding: lineBytes, as: UTF8.self)
            let (lineFrames, lineDropped, lineBadChecksums) = extractFromTerminatedLine(lineStr)
            frames.append(contentsOf: lineFrames)
            dropped += lineDropped
            badChecksums += lineBadChecksums
        }

        if !csvBuffer.isEmpty {
            let tailStr = String(decoding: csvBuffer, as: UTF8.self)
            let (tailFrames, consumedPrefixLen, tailDropped, tailBadChecksums) = extractClosedPrefixesFromTail(tailStr)
            if !tailFrames.isEmpty || consumedPrefixLen > 0 {
                frames.append(contentsOf: tailFrames)
                dropped += tailDropped
                badChecksums += tailBadChecksums
                if consumedPrefixLen > 0 {
                    csvBuffer.removeFirst(min(consumedPrefixLen, csvBuffer.count))
                }
            }
        }

        return (frames, dropped, badChecksums)
    }

    private func findAllA8HeaderOffsets(in bytes: [UInt8]) -> [Int] {
        guard bytes.count >= 3 else { return [] }
        var offsets: [Int] = []
        var i = 0
        while i <= bytes.count - 3 {
            if bytes[i] == 65 && bytes[i + 1] == 56 && bytes[i + 2] == 44 {
                offsets.append(i)
                i += 3
            } else {
                i += 1
            }
        }
        return offsets
    }

    /// Maximum valid CSV line span (64 binary bytes -> ~195 CSV chars; 256 leaves ample margin
    /// while preventing quadratic worst-case scans on malformed newline-less streams).
    private static let maxCSVFrameChars: Int = 256

    private func extractFromTerminatedLine(_ line: String) -> (frames: [APTA8Frame], dropped: Int, checksumErrors: Int) {
        let bytes = Array(line.utf8)
        let headers = findAllA8HeaderOffsets(in: bytes)
        guard !headers.isEmpty else {
            return ([], bytes.count, 0)
        }

        var frames: [APTA8Frame] = []
        var dropped = headers[0]
        var badChecksums = 0
        var hIdx = 0

        while hIdx < headers.count {
            let start = headers[hIdx]
            if bytes.count - start <= Self.maxCSVFrameChars {
                let fullSlice = String(decoding: bytes[start..<bytes.count], as: UTF8.self)
                if let parsed = APTA8Codec.parseCSVFrame(fullSlice) {
                    frames.append(parsed)
                    return (frames, dropped, badChecksums)
                }
            }

            var matchedNextIdx: Int?
            if hIdx + 1 < headers.count {
                for nextIdx in (hIdx + 1)..<headers.count {
                    let end = headers[nextIdx]
                    if end - start > Self.maxCSVFrameChars { break }
                    let slice = String(decoding: bytes[start..<end], as: UTF8.self)
                    if let parsed = APTA8Codec.parseCSVFrame(slice) {
                        frames.append(parsed)
                        matchedNextIdx = nextIdx
                        break
                    }
                }
            }

            if let next = matchedNextIdx {
                hIdx = next
            } else if hIdx + 1 < headers.count {
                badChecksums += 1
                dropped += headers[hIdx + 1] - start
                hIdx += 1
            } else {
                badChecksums += 1
                dropped += bytes.count - start
                break
            }
        }

        return (frames, dropped, badChecksums)
    }

    private func extractClosedPrefixesFromTail(_ tail: String) -> (frames: [APTA8Frame], consumed: Int, dropped: Int, checksumErrors: Int) {
        let bytes = Array(tail.utf8)
        let headers = findAllA8HeaderOffsets(in: bytes)
        if headers.isEmpty {
            if bytes.count >= 2 && bytes[bytes.count - 2] == 65 && bytes[bytes.count - 1] == 56 {
                let dropCount = bytes.count - 2
                return ([], dropCount, dropCount, 0)
            }
            if bytes.last == 65 {
                let dropCount = bytes.count - 1
                return ([], dropCount, dropCount, 0)
            }
            return ([], bytes.count, bytes.count, 0)
        }

        var frames: [APTA8Frame] = []
        var consumed = headers[0]
        var dropped = headers[0]
        var badChecksums = 0
        var hIdx = 0

        while hIdx + 1 < headers.count {
            let start = headers[hIdx]
            var matchedNextIdx: Int?
            for nextIdx in (hIdx + 1)..<headers.count {
                let end = headers[nextIdx]
                if end - start > Self.maxCSVFrameChars { break }
                if end > start && bytes[end - 1] == 44 { continue }
                let slice = String(decoding: bytes[start..<end], as: UTF8.self)
                if let parsed = APTA8Codec.parseCSVFrame(slice) {
                    frames.append(parsed)
                    matchedNextIdx = nextIdx
                    break
                }
            }
            if let next = matchedNextIdx {
                consumed = headers[next]
                hIdx = next
                continue
            }

            var recovered: (startIdx: Int, endIdx: Int, frame: APTA8Frame)?
            if hIdx + 2 < headers.count {
                outer: for candStartIdx in (hIdx + 1)..<(headers.count - 1) {
                    let candStart = headers[candStartIdx]
                    for candEndIdx in (candStartIdx + 1)..<headers.count {
                        let candEnd = headers[candEndIdx]
                        if candEnd - candStart > Self.maxCSVFrameChars { break }
                        if candEnd > candStart && bytes[candEnd - 1] == 44 { continue }
                        let slice = String(decoding: bytes[candStart..<candEnd], as: UTF8.self)
                        if let parsed = APTA8Codec.parseCSVFrame(slice) {
                            recovered = (candStartIdx, candEndIdx, parsed)
                            break outer
                        }
                    }
                }
            }
            if let rec = recovered {
                badChecksums += max(1, rec.startIdx - hIdx)
                dropped += headers[rec.startIdx] - start
                frames.append(rec.frame)
                consumed = headers[rec.endIdx]
                hIdx = rec.endIdx
            } else {
                // If the leading unclosed header has already exceeded maxCSVFrameChars without matching,
                // evict it so corrupted newline-less prefixes never accumulate unboundedly.
                let nextHeaderStart = headers[hIdx + 1]
                if bytes.count - start > Self.maxCSVFrameChars {
                    badChecksums += 1
                    dropped += nextHeaderStart - start
                    consumed = nextHeaderStart
                    hIdx += 1
                    continue
                }
                break
            }
        }

        return (frames, consumed, dropped, badChecksums)
    }
}

// MARK: - Fail-Closed Outbound Command Guard Policy

/// Fail-closed outbound command guard allowing ONLY the 5 whitelisted read-only APT queries under `.readOnlyTelemetry`:
/// - `FD 48 55` (Legacy V5 realtime query)
/// - `FD 48 60` (Legacy V6 realtime query)
/// - `FD 48 56` (APT AUSI realtime query)
/// - `A8 02 01 22 0A 2A 95 8A` (A8 controller-info init query)
/// - `A8 02 01 24 01 1B 8C 95` (A8 realtime telemetry poll)
public struct APTCommandGuardPolicy: CommandGuardPolicy, Equatable, Sendable {
    public let policyID: String = "guard.controller.apt"

    public init() {}

    public func validateOutbound(_ frame: Data, permission: BLELinkPermission) -> CommandValidationResult {
        guard permission == .readOnlyTelemetry else {
            return .rejected(reason: "APT outbound commands are permitted only under readOnlyTelemetry")
        }
        let bytes = [UInt8](frame)
        guard !bytes.isEmpty else {
            return .rejected(reason: "APT outbound frame is empty")
        }
        if APTProtocol.allowedReadOnlyCommands.contains(bytes) {
            return .allowed
        }
        return .rejected(reason: "Blocked non-whitelisted APT outbound frame (\(bytes.count)B)")
    }
}
