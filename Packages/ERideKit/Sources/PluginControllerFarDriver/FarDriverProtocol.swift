// SPDX-License-Identifier: GPL-3.0-or-later
// Clean-room FarDriver 0xAA wire protocol codec (New CRC-16 LE & Legacy Sum-16 BE),
// stream resynchronizer, and fail-closed read-only command guard.
// Derived strictly from publicly documented FarDriver wire specifications
// and maintainer-authorized protocol documentation.

import ERideDomain
import Foundation

/// Wire format variant detected on a 16-byte FarDriver `0xAA` status frame.
public enum FarDriverFrameFormat: String, Equatable, Sendable {
    /// New CRC-16/MODBUS (seed `0x7F3C`, little-endian checksum) with little-endian payloads.
    case newCRC16
    /// Legacy 16-bit big-endian byte sum over bytes `0..<14` with big-endian payloads.
    case legacySum16

    public var displayLabel: String {
        switch self {
        case .newCRC16: return "新格式(CRC16)"
        case .legacySum16: return "旧格式(Sum16)"
        }
    }
}

/// Decoded `0xE2` (or Legacy index `0`) live speed/gear/fault/brake bucket.
public struct FarDriverE2Reading: Equatable, Sendable {
    public var measureSpeedRaw: Int?
    public var gear: Int?
    public var forward: Bool
    public var reverse: Bool
    public var motion: Bool
    public var brake: Bool
    public var faultFlags: UInt32

    public init(
        measureSpeedRaw: Int? = nil,
        gear: Int? = nil,
        forward: Bool = false,
        reverse: Bool = false,
        motion: Bool = false,
        brake: Bool = false,
        faultFlags: UInt32 = 0
    ) {
        self.measureSpeedRaw = measureSpeedRaw
        self.gear = gear
        self.forward = forward
        self.reverse = reverse
        self.motion = motion
        self.brake = brake
        self.faultFlags = faultFlags
    }
}

/// Decoded `0xE8` (or Legacy index `1`) bus voltage, line current (signed for regen), and throttle depth bucket.
public struct FarDriverE8Reading: Equatable, Sendable {
    public var busVoltageVolts: Double?
    public var lineCurrentAmps: Double?
    public var throttleDepthRaw: Int?

    public init(
        busVoltageVolts: Double? = nil,
        lineCurrentAmps: Double? = nil,
        throttleDepthRaw: Int? = nil
    ) {
        self.busVoltageVolts = busVoltageVolts
        self.lineCurrentAmps = lineCurrentAmps
        self.throttleDepthRaw = throttleDepthRaw
    }

    public var powerWatts: Double? {
        guard let v = busVoltageVolts, let i = lineCurrentAmps else { return nil }
        let product = v * i
        return product.isFinite ? product : nil
    }
}

/// Decoded `0xEE` (or Legacy index `2`) big-endian 24-bit phase current bucket.
public struct FarDriverEEReading: Equatable, Sendable {
    public var phaseACurrentAmps: Double?
    public var phaseCCurrentAmps: Double?

    public init(phaseACurrentAmps: Double? = nil, phaseCCurrentAmps: Double? = nil) {
        self.phaseACurrentAmps = phaseACurrentAmps
        self.phaseCCurrentAmps = phaseCCurrentAmps
    }

    public var peakPhaseCurrentAmps: Double? {
        switch (phaseACurrentAmps, phaseCCurrentAmps) {
        case (.some(let a), .some(let c)): return max(a, c)
        case (.some(let a), .none): return a
        case (.none, .some(let c)): return c
        case (.none, .none): return nil
        }
    }
}

/// Decoded `0xD6` (or Legacy index `4`) MOSFET / controller temperature bucket.
public struct FarDriverD6Reading: Equatable, Sendable {
    public var controllerTempC: Double?

    public init(controllerTempC: Double? = nil) {
        self.controllerTempC = controllerTempC
    }
}

/// Decoded `0xF4` motor temperature and battery SOC bucket.
public struct FarDriverF4Reading: Equatable, Sendable {
    public var motorTempC: Double?
    public var batteryPercent: Double?

    public init(motorTempC: Double? = nil, batteryPercent: Double? = nil) {
        self.motorTempC = motorTempC
        self.batteryPercent = batteryPercent
    }
}

/// Decoded `0x12` motor pole pairs and rated voltage auto-sync bucket.
public struct FarDriver12Reading: Equatable, Sendable {
    public var polePairs: Int?
    public var ratedVoltageVolts: Double?

    public init(polePairs: Int? = nil, ratedVoltageVolts: Double? = nil) {
        self.polePairs = polePairs
        self.ratedVoltageVolts = ratedVoltageVolts
    }
}

/// Decoded `0x18` max line current and rated battery capacity auto-sync bucket.
public struct FarDriver18Reading: Equatable, Sendable {
    public var maxLineCurrentAmps: Double?
    public var ratedBatteryCapacityAh: Double?

    public init(maxLineCurrentAmps: Double? = nil, ratedBatteryCapacityAh: Double? = nil) {
        self.maxLineCurrentAmps = maxLineCurrentAmps
        self.ratedBatteryCapacityAh = ratedBatteryCapacityAh
    }
}

/// Decoded `0xD0` wheel geometry & speed rate-ratio configuration bucket.
public struct FarDriverD0Geometry: Equatable, Sendable {
    public var wheelRatio: UInt8
    public var wheelRadiusInches: UInt8
    public var wheelWidthMm: UInt8
    public var rateRatio: UInt16
    public var outerDiameterMm: Double
    public var wheelDiameterInches: Double?
    public var suggestedCircumferenceMeters: Double?
    public var tireSpecText: String?

    public init(
        wheelRatio: UInt8,
        wheelRadiusInches: UInt8,
        wheelWidthMm: UInt8,
        rateRatio: UInt16,
        outerDiameterMm: Double,
        wheelDiameterInches: Double?,
        suggestedCircumferenceMeters: Double?,
        tireSpecText: String? = nil
    ) {
        self.wheelRatio = wheelRatio
        self.wheelRadiusInches = wheelRadiusInches
        self.wheelWidthMm = wheelWidthMm
        self.rateRatio = rateRatio
        self.outerDiameterMm = outerDiameterMm
        self.wheelDiameterInches = wheelDiameterInches
        self.suggestedCircumferenceMeters = suggestedCircumferenceMeters
        self.tireSpecText = tireSpecText
    }

    public func gearRatio(polePairs: Int) -> Double? {
        guard polePairs >= 1, polePairs <= 64, rateRatio > 0 else { return nil }
        if polePairs < 16 {
            // Mid-drive / low pole-pair motors: rateRatio encodes gearRatio * 1000.
            guard rateRatio >= 1000, rateRatio <= 20_000 else { return nil }
            let computed = Double(rateRatio) / 1000.0
            guard computed.isFinite, computed >= 0.2, computed <= 20.0 else { return nil }
            return computed
        }
        // Hub motors (>= 16 pole pairs): rateRatio = 250 * polePairs * gearRatio.
        let computed = Double(rateRatio) / (250.0 * Double(polePairs))
        guard computed.isFinite, computed >= 0.1, computed <= 20.0 else { return nil }
        return computed
    }
}

/// Classified decoded content from a validated 16-byte FarDriver `0xAA` frame.
public enum FarDriverDecodedPacket: Equatable, Sendable {
    case e2(FarDriverE2Reading)
    case e8(FarDriverE8Reading)
    case ee(FarDriverEEReading)
    case d6(FarDriverD6Reading)
    case f4(FarDriverF4Reading)
    case polePairs(Int)
    case motorParams(FarDriver12Reading)
    case batteryLimits(FarDriver18Reading)
    case firmwareVersion(String)
    case modelPrefix(text: String, hasNullTerminator: Bool)
    case modelSuffix(text: String)
    case wheelGeometry(FarDriverD0Geometry)
    case legacySoc(Double?)
    case legacyMotorTempAndFirmware(motorTempC: Double?, firmwareVersion: String?)
    case other(address: UInt8)
}

/// Parsed 16-byte FarDriver frame envelope.
public struct FarDriverFrame: Equatable, Sendable {
    public var flags: UInt8
    public var id: UInt8
    public var address: UInt8
    public var payload: [UInt8]
    public var rawHex: String
    public var format: FarDriverFrameFormat

    public init(
        flags: UInt8,
        id: UInt8,
        address: UInt8,
        payload: [UInt8],
        rawHex: String,
        format: FarDriverFrameFormat = .newCRC16
    ) {
        self.flags = flags
        self.id = id
        self.address = address
        self.payload = payload
        self.rawHex = rawHex
        self.format = format
    }
}

/// Pure `[UInt8]`-backed FarDriver `0xAA` telemetry codec supporting both New CRC-16 LE and Legacy Sum-16 BE formats.
public enum FarDriverProtocol {
    // Primary BLE service & characteristic UUIDs
    public static let serviceUUIDString = "0000FFE0-0000-1000-8000-00805F9B34FB"
    public static let notifyCharacteristicUUIDString = "0000FFE1-0000-1000-8000-00805F9B34FB"
    public static let ffecCharacteristicUUIDString = "0000FFEC-0000-1000-8000-00805F9B34FB"
    public static let writeCharacteristicUUIDString = "0000FFE1-0000-1000-8000-00805F9B34FB"
    public static let ffe2CharacteristicUUIDString = "0000FFE2-0000-1000-8000-00805F9B34FB"

    // Common fallback BLE pass-through service & characteristic UUIDs (B10 / HM-10 / JDY dongles)
    public static let ff00ServiceUUIDString = "0000FF00-0000-1000-8000-00805F9B34FB"
    public static let fff0ServiceUUIDString = "0000FFF0-0000-1000-8000-00805F9B34FB"
    public static let ff01ServiceUUIDString = "0000FF01-0000-1000-8000-00805F9B34FB"
    public static let ffb0ServiceUUIDString = "0000FFB0-0000-1000-8000-00805F9B34FB"
    public static let ffd0ServiceUUIDString = "0000FFD0-0000-1000-8000-00805F9B34FB"

    public static let ff01CharacteristicUUIDString = "0000FF01-0000-1000-8000-00805F9B34FB"
    public static let ff02CharacteristicUUIDString = "0000FF02-0000-1000-8000-00805F9B34FB"
    public static let fff1CharacteristicUUIDString = "0000FFF1-0000-1000-8000-00805F9B34FB"
    public static let fff2CharacteristicUUIDString = "0000FFF2-0000-1000-8000-00805F9B34FB"

    public static let excludedNordicNUSServiceUUID = "6E400001-B5A3-F393-E0A9-E50E24DCCA9E"
    public static let excludedNinebotNUSServiceUUID = "6E400001-0000-0000-006E-696E65626F74"

    public static let frameLength = 16
    public static let frameMagic: UInt8 = 0xAA
    public static let maxFrameID: UInt8 = 0x37 // 0x00...0x36 (55 buckets)
    public static let defaultPolePairs: Int = 20
    public static let defaultGearRatio: Double = 1.0

    /// Legacy-compatible 8-byte status stream keepalive command: `AA 13 EC 07 01 F1 A2 5D`.
    public static let statusKeepaliveFrame: Data = buildStatusKeepaliveFrame(v1: 0x01, v2: 0xF1)

    /// Official read-only on-demand keepalive command: `AA 13 EC 07 09 5F 18 E7`.
    public static let readOnlyKeepaliveFrame: Data = buildStatusKeepaliveFrame(v1: 0x09, v2: 0x5F)

    /// 55-entry FarDriver flash read base address map indexed by `id = byte1 & 0x3F` (`0x00...0x36`).
    public static let flashReadAddr: [UInt8] = [
        0xE2, 0xE8, 0xEE, 0x00, 0x06, 0x0C, 0x12,
        0xE2, 0xE8, 0xEE, 0x18, 0x1E, 0x24, 0x2A,
        0xE2, 0xE8, 0xEE, 0x30, 0x5D, 0x63, 0x69,
        0xE2, 0xE8, 0xEE, 0x7C, 0x82, 0x88, 0x8E,
        0xE2, 0xE8, 0xEE, 0x94, 0x9A, 0xA0, 0xA6,
        0xE2, 0xE8, 0xEE, 0xAC, 0xB2, 0xB8, 0xBE,
        0xE2, 0xE8, 0xEE, 0xC4, 0xCA, 0xD0,
        0xE2, 0xE8, 0xEE, 0xD6, 0xDC, 0xF4, 0xFA
    ]

    /// Low-byte XOR table for reflected CRC-16/MODBUS (`0xA001`), seeded with `a = 0x3C`, `b = 0x7F`.
    public static let crcTableHi: [UInt8] = [
        0x00, 0xC1, 0x81, 0x40, 0x01, 0xC0, 0x80, 0x41, 0x01, 0xC0, 0x80, 0x41, 0x00, 0xC1, 0x81, 0x40,
        0x01, 0xC0, 0x80, 0x41, 0x00, 0xC1, 0x81, 0x40, 0x00, 0xC1, 0x81, 0x40, 0x01, 0xC0, 0x80, 0x41,
        0x01, 0xC0, 0x80, 0x41, 0x00, 0xC1, 0x81, 0x40, 0x00, 0xC1, 0x81, 0x40, 0x01, 0xC0, 0x80, 0x41,
        0x00, 0xC1, 0x81, 0x40, 0x01, 0xC0, 0x80, 0x41, 0x01, 0xC0, 0x80, 0x41, 0x00, 0xC1, 0x81, 0x40,
        0x01, 0xC0, 0x80, 0x41, 0x00, 0xC1, 0x81, 0x40, 0x00, 0xC1, 0x81, 0x40, 0x01, 0xC0, 0x80, 0x41,
        0x00, 0xC1, 0x81, 0x40, 0x01, 0xC0, 0x80, 0x41, 0x01, 0xC0, 0x80, 0x41, 0x00, 0xC1, 0x81, 0x40,
        0x00, 0xC1, 0x81, 0x40, 0x01, 0xC0, 0x80, 0x41, 0x01, 0xC0, 0x80, 0x41, 0x00, 0xC1, 0x81, 0x40,
        0x01, 0xC0, 0x80, 0x41, 0x00, 0xC1, 0x81, 0x40, 0x00, 0xC1, 0x81, 0x40, 0x01, 0xC0, 0x80, 0x41,
        0x01, 0xC0, 0x80, 0x41, 0x00, 0xC1, 0x81, 0x40, 0x00, 0xC1, 0x81, 0x40, 0x01, 0xC0, 0x80, 0x41,
        0x00, 0xC1, 0x81, 0x40, 0x01, 0xC0, 0x80, 0x41, 0x01, 0xC0, 0x80, 0x41, 0x00, 0xC1, 0x81, 0x40,
        0x00, 0xC1, 0x81, 0x40, 0x01, 0xC0, 0x80, 0x41, 0x01, 0xC0, 0x80, 0x41, 0x00, 0xC1, 0x81, 0x40,
        0x01, 0xC0, 0x80, 0x41, 0x00, 0xC1, 0x81, 0x40, 0x00, 0xC1, 0x81, 0x40, 0x01, 0xC0, 0x80, 0x41,
        0x00, 0xC1, 0x81, 0x40, 0x01, 0xC0, 0x80, 0x41, 0x01, 0xC0, 0x80, 0x41, 0x00, 0xC1, 0x81, 0x40,
        0x01, 0xC0, 0x80, 0x41, 0x00, 0xC1, 0x81, 0x40, 0x00, 0xC1, 0x81, 0x40, 0x01, 0xC0, 0x80, 0x41,
        0x01, 0xC0, 0x80, 0x41, 0x00, 0xC1, 0x81, 0x40, 0x00, 0xC1, 0x81, 0x40, 0x01, 0xC0, 0x80, 0x41,
        0x00, 0xC1, 0x81, 0x40, 0x01, 0xC0, 0x80, 0x41, 0x01, 0xC0, 0x80, 0x41, 0x00, 0xC1, 0x81, 0x40
    ]

    /// High-byte table for reflected CRC-16/MODBUS (`0xA001`), seeded with `a = 0x3C`, `b = 0x7F`.
    public static let crcTableLo: [UInt8] = [
        0x00, 0xC0, 0xC1, 0x01, 0xC3, 0x03, 0x02, 0xC2, 0xC6, 0x06, 0x07, 0xC7, 0x05, 0xC5, 0xC4, 0x04,
        0xCC, 0x0C, 0x0D, 0xCD, 0x0F, 0xCF, 0xCE, 0x0E, 0x0A, 0xCA, 0xCB, 0x0B, 0xC9, 0x09, 0x08, 0xC8,
        0xD8, 0x18, 0x19, 0xD9, 0x1B, 0xDB, 0xDA, 0x1A, 0x1E, 0xDE, 0xDF, 0x1F, 0xDD, 0x1D, 0x1C, 0xDC,
        0x14, 0xD4, 0xD5, 0x15, 0xD7, 0x17, 0x16, 0xD6, 0xD2, 0x12, 0x13, 0xD3, 0x11, 0xD1, 0xD0, 0x10,
        0xF0, 0x30, 0x31, 0xF1, 0x33, 0xF3, 0xF2, 0x32, 0x36, 0xF6, 0xF7, 0x37, 0xF5, 0x35, 0x34, 0xF4,
        0x3C, 0xFC, 0xFD, 0x3D, 0xFF, 0x3F, 0x3E, 0xFE, 0xFA, 0x3A, 0x3B, 0xFB, 0x39, 0xF9, 0xF8, 0x38,
        0x28, 0xE8, 0xE9, 0x29, 0xEB, 0x2B, 0x2A, 0xEA, 0xEE, 0x2E, 0x2F, 0xEF, 0x2D, 0xED, 0xEC, 0x2C,
        0xE4, 0x24, 0x25, 0xE5, 0x27, 0xE7, 0xE6, 0x26, 0x22, 0xE2, 0xE3, 0x23, 0xE1, 0x21, 0x20, 0xE0,
        0xA0, 0x60, 0x61, 0xA1, 0x63, 0xA3, 0xA2, 0x62, 0x66, 0xA6, 0xA7, 0x67, 0xA5, 0x65, 0x64, 0xA4,
        0x6C, 0xAC, 0xAD, 0x6D, 0xAF, 0x6F, 0x6E, 0xAE, 0xAA, 0x6A, 0x6B, 0xAB, 0x69, 0xA9, 0xA8, 0x68,
        0x78, 0xB8, 0xB9, 0x79, 0xBB, 0x7B, 0x7A, 0xBA, 0xBE, 0x7E, 0x7F, 0xBF, 0x7D, 0xBD, 0xBC, 0x7C,
        0xB4, 0x74, 0x75, 0xB5, 0x77, 0xB7, 0xB6, 0x76, 0x72, 0xB2, 0xB3, 0x73, 0xB1, 0x71, 0x70, 0xB0,
        0x50, 0x90, 0x91, 0x51, 0x93, 0x53, 0x52, 0x92, 0x96, 0x56, 0x57, 0x97, 0x55, 0x95, 0x94, 0x54,
        0x9C, 0x5C, 0x5D, 0x9D, 0x5F, 0x9F, 0x9E, 0x5E, 0x5A, 0x9A, 0x9B, 0x5B, 0x99, 0x59, 0x58, 0x98,
        0x88, 0x48, 0x49, 0x89, 0x4B, 0x8B, 0x8A, 0x4A, 0x4E, 0x8E, 0x8F, 0x4F, 0x8D, 0x4D, 0x4C, 0x8C,
        0x44, 0x84, 0x85, 0x45, 0x87, 0x47, 0x46, 0x86, 0x82, 0x42, 0x43, 0x83, 0x41, 0x81, 0x80, 0x40
    ]

    /// Builds an 8-byte status stream keepalive command (`AA 13 EC 07 <v1> <v2> <sum8> <~sum8>`).
    public static func buildStatusKeepaliveFrame(v1: UInt8 = 0x01, v2: UInt8 = 0xF1) -> Data {
        var bytes: [UInt8] = [0xAA, 0x13, 0xEC, 0x07, v1, v2]
        let sum = UInt8(bytes.reduce(0) { ($0 + Int($1)) & 0xFF })
        bytes.append(sum)
        bytes.append(~sum)
        return Data(bytes)
    }

    public static func computeCRC16(_ data: Data) -> (a: UInt8, b: UInt8) {
        computeCRC16([UInt8](data))
    }

    public static func computeCRC16(_ bytes: [UInt8]) -> (a: UInt8, b: UInt8) {
        var a: UInt8 = 0x3C
        var b: UInt8 = 0x7F
        for byte in bytes {
            let idx = Int(a ^ byte)
            a = b ^ crcTableHi[idx]
            b = crcTableLo[idx]
        }
        return (a, b)
    }

    public static func verifyCRC16(_ data: Data) -> Bool {
        verifyCRC16([UInt8](data))
    }

    public static func verifyCRC16(_ bytes: [UInt8]) -> Bool {
        guard bytes.count >= 4 else { return false }
        let body = Array(bytes.dropLast(2))
        let expected = computeCRC16(body)
        return bytes[bytes.count - 2] == expected.a && bytes[bytes.count - 1] == expected.b
    }

    /// 16-bit byte sum over bytes `0..<count` for Legacy-format frames (stored big-endian in `frame[14..15]`).
    public static func computeLegacySum16(_ data: Data) -> UInt16 {
        computeLegacySum16([UInt8](data))
    }

    public static func computeLegacySum16(_ bytes: [UInt8]) -> UInt16 {
        var sum: UInt32 = 0
        for byte in bytes {
            sum &+= UInt32(byte)
        }
        return UInt16(sum & 0xFFFF)
    }

    public static func verifyLegacySum16(_ data: Data) -> Bool {
        verifyLegacySum16([UInt8](data))
    }

    public static func verifyLegacySum16(_ bytes: [UInt8]) -> Bool {
        guard bytes.count == frameLength,
              bytes[0] == frameMagic,
              (bytes[1] & 0x80) == 0x00,
              bytes[1] < maxFrameID else {
            return false
        }
        let body = Array(bytes[0..<14])
        let expected = computeLegacySum16(body)
        let hi = UInt16(bytes[14]) << 8
        let lo = UInt16(bytes[15])
        let actual = hi | lo
        return expected == actual
    }

    /// Auto-detects whether a 16-byte `0xAA` candidate is a valid New CRC-16 LE frame or Legacy Sum-16 BE frame.
    /// - `(byte1 & 0xC0) == 0x80` (`id < 0x37`): strictly New CRC-16 LE format.
    /// - `(byte1 & 0xC0) == 0x00` (`byte1 <= 0x36`): checks New CRC-16 LE first (preserving `flags == 0` CRC16 compatibility),
    ///   then Legacy Sum-16 BE.
    public static func detectValidFormat(_ data: Data) -> FarDriverFrameFormat? {
        detectValidFormat([UInt8](data))
    }

    public static func detectValidFormat(_ bytes: [UInt8]) -> FarDriverFrameFormat? {
        guard bytes.count == frameLength, bytes[0] == frameMagic else { return nil }
        let b1 = bytes[1]
        let flags = (b1 >> 6) & 0x03
        let id = b1 & 0x3F
        guard id < maxFrameID else { return nil }
        if flags == 2 {
            return verifyCRC16(bytes) ? .newCRC16 : nil
        }
        if flags == 0 {
            if verifyCRC16(bytes) {
                return .newCRC16
            }
            if verifyLegacySum16(bytes) {
                return .legacySum16
            }
        }
        return nil
    }

    public static func isValidTelemetryHeaderByte1(_ byte1: UInt8) -> Bool {
        let flags = (byte1 >> 6) & 0x03
        let id = byte1 & 0x3F
        return (flags == 0 || flags == 2) && id < maxFrameID
    }

    /// Detects ASCII `"AT+VERSION"` probe responses returned by non-passthrough BLE serial modules.
    public static func isATVersionProbeReply(_ data: Data) -> Bool {
        isATVersionProbeReply([UInt8](data))
    }

    public static func isATVersionProbeReply(_ bytes: [UInt8]) -> Bool {
        guard bytes.count >= 10, bytes.count <= 64 else { return false }
        guard let text = String(bytes: bytes, encoding: .ascii) else { return false }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed == "AT+VERSION" || trimmed.hasPrefix("AT+VERSION")
    }

    public static func hexString(of data: Data) -> String {
        [UInt8](data).map { String(format: "%02X", $0) }.joined(separator: " ")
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

    /// Parses and validates a single 16-byte `0xAA` FarDriver telemetry/config frame (New CRC-16 or Legacy Sum-16).
    public static func parseFrame(_ data: Data) -> (frame: FarDriverFrame, packet: FarDriverDecodedPacket)? {
        let bytes = [UInt8](data)
        guard let format = detectValidFormat(bytes) else {
            return nil
        }

        let flags = (bytes[1] >> 6) & 0x03
        let id = bytes[1] & 0x3F
        let payload = Array(bytes[2..<14])
        let hex = bytes.map { String(format: "%02X", $0) }.joined(separator: " ")

        switch format {
        case .newCRC16:
            let address = flashReadAddr[Int(id)]
            let frame = FarDriverFrame(
                flags: flags,
                id: id,
                address: address,
                payload: payload,
                rawHex: hex,
                format: .newCRC16
            )
            let decoded = decodePayload(payload, address: address)
            return (frame, decoded)

        case .legacySum16:
            let frame = FarDriverFrame(
                flags: 0,
                id: id,
                address: id,
                payload: payload,
                rawHex: hex,
                format: .legacySum16
            )
            let decoded = decodeLegacyPayload(payload, index: id)
            return (frame, decoded)
        }
    }

    public static func decodePayload(_ p: [UInt8], address: UInt8) -> FarDriverDecodedPacket {
        guard p.count == 12 else { return .other(address: address) }
        switch address {
        case 0xE2:
            return .e2(decodeE2(p))
        case 0xE8:
            return .e8(decodeE8(p))
        case 0xEE:
            return .ee(decodeEE(p))
        case 0xD6:
            return .d6(decodeD6(p))
        case 0xF4:
            return .f4(decodeF4(p))
        case 0x12:
            if let params = decode12(p) {
                return .motorParams(params)
            }
            return .other(address: address)
        case 0x18:
            if let limits = decode18(p) {
                return .batteryLimits(limits)
            }
            return .other(address: address)
        case 0x82:
            if let fw = decode82(p) {
                return .firmwareVersion(fw)
            }
            return .other(address: address)
        case 0xA0:
            let (text, hasNul) = extractASCII(Array(p[2..<12]))
            return .modelPrefix(text: text, hasNullTerminator: hasNul)
        case 0xA6:
            let (text, _) = extractASCII(Array(p[0..<10]))
            return .modelSuffix(text: text)
        case 0xD0:
            if let geom = decodeD0(p) {
                return .wheelGeometry(geom)
            }
            return .other(address: address)
        default:
            return .other(address: address)
        }
    }

    /// Decodes a 12-byte payload (`frame[2..<14]`) from a Legacy Sum-16 Big-Endian FarDriver frame.
    public static func decodeLegacyPayload(_ p: [UInt8], index: UInt8) -> FarDriverDecodedPacket {
        guard p.count == 12 else { return .other(address: index) }
        switch index {
        case 0:
            // f[4] -> p[2], f[6..7] -> p[4..5], f[8] -> p[6], f[9] -> p[7]
            let rawGear = Int(p[2] & 0x03) + 1
            let gear: Int? = (1...4).contains(rawGear) ? rawGear : nil
            let brake = (p[7] & 0x80) != 0
            let faultLow = UInt32(p[6])
            let faultHigh = UInt32(p[7] & 0x7F) << 8
            let faultFlags = faultLow | faultHigh

            let rawSpeedU16 = u16BE(p, offset: 4)
            let rawSpeedI16 = Int16(bitPattern: rawSpeedU16)
            let measureSpeed: Int? = (rawSpeedU16 != 0xFFFF
                && rawSpeedI16 >= 0
                && rawSpeedI16 != Int16.max
                && Int(rawSpeedU16) <= 60_000) ? Int(rawSpeedU16) : nil

            return .e2(FarDriverE2Reading(
                measureSpeedRaw: measureSpeed,
                gear: gear,
                forward: false,
                reverse: false,
                motion: (measureSpeed ?? 0) > 0,
                brake: brake,
                faultFlags: faultFlags
            ))

        case 1:
            // f[2..3] -> p[0..1] (s16BE / 10.0), f[4..5] -> p[2..3] (s16BE / 4.0)
            let rawVoltI16 = i16BE(p, offset: 0)
            let volts = Double(rawVoltI16) / 10.0
            let busVoltage: Double? = (rawVoltI16 != Int16.min
                && rawVoltI16 != Int16.max
                && volts.isFinite
                && volts >= 0.0
                && volts <= 200.0) ? volts : nil

            let rawCurrentI16 = i16BE(p, offset: 2)
            let amps = Double(rawCurrentI16) / 4.0
            let lineCurrent: Double? = (rawCurrentI16 != Int16.min
                && rawCurrentI16 != Int16.max
                && amps.isFinite
                && amps >= -500.0
                && amps <= 1000.0) ? amps : nil

            return .e8(FarDriverE8Reading(
                busVoltageVolts: busVoltage,
                lineCurrentAmps: lineCurrent,
                throttleDepthRaw: nil
            ))

        case 2:
            // f[2..4] -> p[0..2], f[9..11] -> p[7..9]
            let phaseA = decodePhase24BE(p, offset: 0)
            let phaseC = decodePhase24BE(p, offset: 7)
            return .ee(FarDriverEEReading(phaseACurrentAmps: phaseA, phaseCCurrentAmps: phaseC))

        case 4:
            // f[4] -> p[2] (Int8 MOS temp)
            let mos = Double(Int8(bitPattern: p[2]))
            let validTemp: Double? = (mos.isFinite && mos >= -40.0 && mos <= 160.0) ? mos : nil
            return .d6(FarDriverD6Reading(controllerTempC: validTemp))

        case 8:
            // f[10] -> p[8] (pole pairs)
            let poles = Int(p[8])
            if (1...64).contains(poles) {
                return .polePairs(poles)
            }
            return .other(address: index)

        case 10:
            // f[10] -> p[8] (SOC; 0 treated as unavailable/nil)
            let rawSoc = p[8]
            let validSoc: Double? = (rawSoc > 0 && rawSoc <= 100) ? Double(rawSoc) : nil
            return .legacySoc(validSoc)

        case 13:
            // f[2] -> p[0] (Int8 motor temp), f[10] -> p[8] (firmware version)
            let mTemp = Double(Int8(bitPattern: p[0]))
            let validTemp: Double? = (mTemp.isFinite && mTemp >= -40.0 && mTemp <= 220.0) ? mTemp : nil
            let fwRaw = Int(p[8])
            let fw: String? = (fwRaw > 0 && fwRaw < 0xFF) ? "FW \(fwRaw)" : nil
            return .legacyMotorTempAndFirmware(motorTempC: validTemp, firmwareVersion: fw)

        default:
            return .other(address: index)
        }
    }

    /// Computes mechanical motor RPM from FarDriver's raw speed field.
    /// - Hub motors (`polePairs >= 16`): raw RPM is normalized to 4 pole pairs (`raw * 4 / polePairs`).
    /// - Mid-drive / low pole-pair motors (`polePairs < 16`): raw RPM is already mechanical motor RPM.
    public static func computeMotorRPM(measureSpeedRaw: Int, polePairs: Int) -> Int? {
        guard polePairs >= 1, polePairs <= 64, measureSpeedRaw >= 0, measureSpeedRaw <= 60_000 else {
            return nil
        }
        let rpm: Double = polePairs >= 16
            ? (Double(measureSpeedRaw) * 4.0 / Double(polePairs))
            : Double(measureSpeedRaw)
        guard rpm.isFinite, rpm >= 0, rpm <= Double(Int.max / 2) else { return nil }
        return Int(rpm.rounded())
    }

    /// Computes road speed (km/h) from FarDriver's raw speed field, applying hub vs mid-drive RPM scaling,
    /// `gearRatio`, `circumferenceMeters`, and `speedCalibrationFactor`.
    public static func computeSpeedKmh(
        measureSpeedRaw: Int,
        polePairs: Int,
        gearRatio: Double,
        circumferenceMeters: Double,
        speedCalibrationFactor: Double = CalibrationSpec.defaultSpeedCalibrationFactor
    ) -> Double? {
        guard polePairs >= 1, polePairs <= 64,
              gearRatio.isFinite, gearRatio >= 0.1,
              circumferenceMeters.isFinite, circumferenceMeters > 0,
              measureSpeedRaw >= 0, measureSpeedRaw <= 60_000 else {
            return nil
        }
        let clampedFactor = speedCalibrationFactor.isFinite
            ? max(CalibrationSpec.minSpeedCalibrationFactor, min(CalibrationSpec.maxSpeedCalibrationFactor, speedCalibrationFactor))
            : CalibrationSpec.defaultSpeedCalibrationFactor
        let motorRpm: Double = polePairs >= 16
            ? (Double(measureSpeedRaw) * 4.0 / Double(polePairs))
            : Double(measureSpeedRaw)
        let wheelRpm = motorRpm / gearRatio
        let kmh = (wheelRpm * circumferenceMeters * 60.0 / 1000.0) * clampedFactor
        guard kmh.isFinite, kmh >= 0, kmh <= 350.0 else { return nil }
        return kmh
    }

    private static func decodeE2(_ p: [UInt8]) -> FarDriverE2Reading {
        let flagsByte = p[0]
        let forward = (flagsByte & 0x01) != 0
        let reverse = (flagsByte & 0x02) != 0
        let rawGear = Int((flagsByte >> 2) & 0x03) + 1
        let gear: Int? = (1...4).contains(rawGear) ? rawGear : nil
        let motion = (flagsByte & 0x20) != 0

        let brake = (p[3] & 0x80) != 0
        let faultLow = UInt32(p[2])
        let faultHigh = UInt32(p[3] & 0x7F) << 8
        let faultFlags = faultLow | faultHigh

        let rawSpeedU16 = u16LE(p, offset: 6)
        let rawSpeedI16 = Int16(bitPattern: rawSpeedU16)
        let measureSpeed: Int? = (rawSpeedU16 != 0xFFFF
            && rawSpeedI16 >= 0
            && rawSpeedI16 != Int16.max
            && Int(rawSpeedU16) <= 60_000) ? Int(rawSpeedU16) : nil

        return FarDriverE2Reading(
            measureSpeedRaw: measureSpeed,
            gear: gear,
            forward: forward,
            reverse: reverse,
            motion: motion,
            brake: brake,
            faultFlags: faultFlags
        )
    }

    private static func decodeE8(_ p: [UInt8]) -> FarDriverE8Reading {
        let rawVoltageU16 = u16LE(p, offset: 0)
        let rawVoltageI16 = Int16(bitPattern: rawVoltageU16)
        let volts = Double(rawVoltageU16) / 10.0
        let busVoltage: Double? = (rawVoltageU16 != 0xFFFF
            && rawVoltageI16 != Int16.max
            && rawVoltageI16 != Int16.min
            && volts.isFinite
            && volts >= 0.0
            && volts <= 200.0) ? volts : nil

        let rawCurrentI16 = i16LE(p, offset: 4)
        let amps = Double(rawCurrentI16) / 4.0
        let lineCurrent: Double? = (rawCurrentI16 != Int16.min
            && rawCurrentI16 != Int16.max
            && amps.isFinite
            && amps >= -500.0
            && amps <= 1000.0) ? amps : nil

        let rawThrottleI16 = i16LE(p, offset: 10)
        let throttle: Int? = (rawThrottleI16 != Int16.min && rawThrottleI16 != Int16.max)
            ? Int(rawThrottleI16)
            : nil

        return FarDriverE8Reading(
            busVoltageVolts: busVoltage,
            lineCurrentAmps: lineCurrent,
            throttleDepthRaw: throttle
        )
    }

    private static func decodeEE(_ p: [UInt8]) -> FarDriverEEReading {
        let phaseA = decodePhase24BE(p, offset: 4)
        let phaseC = decodePhase24BE(p, offset: 7)
        return FarDriverEEReading(phaseACurrentAmps: phaseA, phaseCCurrentAmps: phaseC)
    }

    private static func decodePhase24BE(_ p: [UInt8], offset: Int) -> Double? {
        let b0 = UInt32(p[offset]) << 16
        let b1 = UInt32(p[offset + 1]) << 8
        let b2 = UInt32(p[offset + 2])
        let raw24 = b0 | b1 | b2
        guard raw24 != 0x00FF_FFFF else { return nil }
        let amps = 1.953125 * sqrt(Double(raw24))
        guard amps.isFinite, amps >= 0.0, amps <= 3200.0 else { return nil }
        return amps
    }

    private static func decodeD6(_ p: [UInt8]) -> FarDriverD6Reading {
        let rawTempU16 = u16LE(p, offset: 10)
        let rawTempI16 = Int16(bitPattern: rawTempU16)
        let tempC = Double(rawTempI16)
        let validTemp: Double? = (rawTempU16 != 0xFFFF
            && rawTempI16 != Int16.min
            && rawTempI16 != Int16.max
            && tempC.isFinite
            && tempC >= -40.0
            && tempC <= 200.0) ? tempC : nil
        return FarDriverD6Reading(controllerTempC: validTemp)
    }

    private static func decodeF4(_ p: [UInt8]) -> FarDriverF4Reading {
        let rawTempU16 = u16LE(p, offset: 0)
        let rawTempI16 = Int16(bitPattern: rawTempU16)
        let tempC = Double(rawTempI16)
        let validTemp: Double? = (rawTempU16 != 0xFFFF
            && rawTempI16 != Int16.min
            && rawTempI16 != Int16.max
            && tempC.isFinite
            && tempC >= -40.0
            && tempC <= 250.0) ? tempC : nil

        let rawSoc = p[3]
        // Treat rawSoc == 0 as unavailable (no BMS linked to controller) so it never overrides voltage-estimated SOC with 0%.
        let validSoc: Double? = (rawSoc > 0 && rawSoc <= 100) ? Double(rawSoc) : nil
        return FarDriverF4Reading(motorTempC: validTemp, batteryPercent: validSoc)
    }

    private static func decode12(_ p: [UInt8]) -> FarDriver12Reading? {
        let rawPolePairs = Int(p[4])
        let polePairs: Int? = (1...64).contains(rawPolePairs) ? rawPolePairs : nil
        let ratedVoltsRaw = Double(u16LE(p, offset: 10)) / 10.0
        let ratedVoltage: Double? = (ratedVoltsRaw.isFinite && ratedVoltsRaw >= 24.0 && ratedVoltsRaw <= 125.0)
            ? ratedVoltsRaw
            : nil
        guard polePairs != nil || ratedVoltage != nil else { return nil }
        return FarDriver12Reading(polePairs: polePairs, ratedVoltageVolts: ratedVoltage)
    }

    private static func decode18(_ p: [UInt8]) -> FarDriver18Reading? {
        let maxLineRaw = Double(u16LE(p, offset: 2)) / 4.0
        let maxLine: Double? = (maxLineRaw.isFinite && maxLineRaw >= 10.0 && maxLineRaw <= 650.0)
            ? maxLineRaw
            : nil
        let capRaw = Double(u16LE(p, offset: 8))
        let capAh: Double? = (capRaw.isFinite && capRaw >= 5.0 && capRaw <= 300.0)
            ? capRaw
            : nil
        guard maxLine != nil || capAh != nil else { return nil }
        return FarDriver18Reading(maxLineCurrentAmps: maxLine, ratedBatteryCapacityAh: capAh)
    }

    private static func decode82(_ p: [UInt8]) -> String? {
        let fw = Int(p[9])
        guard fw > 0, fw < 0xFF else { return nil }
        return "FW \(fw)"
    }

    private static func decodeD0(_ p: [UInt8]) -> FarDriverD0Geometry? {
        let wheelRatio = p[4]
        let wheelRadius = p[5]
        let wheelWidth = p[7]
        let rateRatio = u16LE(p, offset: 8)
        guard wheelRadius > 0, (wheelRatio > 0 || wheelWidth > 0) else {
            return nil
        }
        let outerDiameterMm = (Double(wheelRadius) * 1270.0 + Double(wheelWidth) * Double(wheelRatio)) / 50.0
        guard outerDiameterMm.isFinite, outerDiameterMm > 0 else { return nil }
        let inches = outerDiameterMm / 25.4
        let validInches: Double? = (inches.isFinite && inches >= 4.0 && inches <= 40.0) ? inches : nil
        let circumference = Double.pi * outerDiameterMm / 1000.0
        let validCirc: Double? = (circumference.isFinite && circumference >= 0.20 && circumference <= 3.50) ? circumference : nil
        let validTireDims = (6...26).contains(Int(wheelRadius))
            && (50...220).contains(Int(wheelWidth))
            && (30...110).contains(Int(wheelRatio))
        let tireSpec: String? = (validTireDims && validCirc != nil)
            ? "\(wheelWidth)/\(wheelRatio)-\(wheelRadius)"
            : nil
        guard validInches != nil || validCirc != nil || rateRatio > 0 else {
            return nil
        }
        return FarDriverD0Geometry(
            wheelRatio: wheelRatio,
            wheelRadiusInches: wheelRadius,
            wheelWidthMm: wheelWidth,
            rateRatio: rateRatio,
            outerDiameterMm: outerDiameterMm,
            wheelDiameterInches: validInches,
            suggestedCircumferenceMeters: validCirc,
            tireSpecText: tireSpec
        )
    }

    private static func extractASCII(_ bytes: [UInt8]) -> (text: String, hasNullTerminator: Bool) {
        var chars: [Character] = []
        var hasNul = false
        for byte in bytes {
            if byte == 0x00 {
                hasNul = true
                break
            }
            if (0x20...0x7E).contains(byte) {
                chars.append(Character(UnicodeScalar(byte)))
            }
        }
        let text = String(chars).trimmingCharacters(in: .whitespacesAndNewlines)
        return (text, hasNul)
    }

    private static func u16LE(_ bytes: [UInt8], offset: Int) -> UInt16 {
        let lo = UInt16(bytes[offset])
        let hi = UInt16(bytes[offset + 1]) << 8
        return lo | hi
    }

    private static func i16LE(_ bytes: [UInt8], offset: Int) -> Int16 {
        Int16(bitPattern: u16LE(bytes, offset: offset))
    }

    private static func u16BE(_ bytes: [UInt8], offset: Int) -> UInt16 {
        let hi = UInt16(bytes[offset]) << 8
        let lo = UInt16(bytes[offset + 1])
        return hi | lo
    }

    private static func i16BE(_ bytes: [UInt8], offset: Int) -> Int16 {
        Int16(bitPattern: u16BE(bytes, offset: offset))
    }
}

/// `[UInt8]`-backed 16-byte `0xAA` stream reassembler safe against MTU splits, noise, non-zero `Data` slices,
/// New CRC-16 LE / Legacy Sum-16 BE framing, and `"AT+VERSION"` ASCII probe replies.
public struct FarDriverFrameAccumulator: Sendable {
    private var buffer: [UInt8] = []
    public private(set) var validFrames: Int = 0
    public private(set) var checksumErrors: Int = 0
    public private(set) var detectedATVersionCount: Int = 0
    public private(set) var lastChunkWasATVersion: Bool = false
    private let maxBufferSize = 512

    public init() {}

    public mutating func reset() {
        buffer.removeAll(keepingCapacity: true)
        lastChunkWasATVersion = false
    }

    public mutating func feed(_ chunk: Data) -> [Data] {
        let incoming = [UInt8](chunk)
        lastChunkWasATVersion = false
        guard !incoming.isEmpty else { return [] }

        if FarDriverProtocol.isATVersionProbeReply(incoming) {
            detectedATVersionCount += 1
            lastChunkWasATVersion = true
            return []
        }

        buffer.append(contentsOf: incoming)
        if buffer.count > maxBufferSize {
            buffer.removeFirst(buffer.count - maxBufferSize)
        }

        var frames: [Data] = []
        while !buffer.isEmpty {
            guard let magicIdx = buffer.firstIndex(of: FarDriverProtocol.frameMagic) else {
                buffer.removeAll(keepingCapacity: true)
                break
            }

            if magicIdx > 0 {
                buffer.removeFirst(magicIdx)
            }

            guard buffer.count >= 2 else { break }

            if !FarDriverProtocol.isValidTelemetryHeaderByte1(buffer[1]) {
                buffer.removeFirst(1)
                continue
            }

            guard buffer.count >= FarDriverProtocol.frameLength else { break }

            let candidate = Array(buffer[0..<FarDriverProtocol.frameLength])
            if FarDriverProtocol.detectValidFormat(candidate) != nil {
                buffer.removeFirst(FarDriverProtocol.frameLength)
                validFrames += 1
                frames.append(Data(candidate))
            } else {
                checksumErrors += 1
                buffer.removeFirst(1)
            }
        }
        return frames
    }
}

/// Fail-closed outbound command guard policy for FarDriver.
/// When `allowKeepalive == false`, rejects every outbound frame.
/// When `allowKeepalive == true`, allows ONLY valid 8-byte `AA 13 EC 07 <v1> <v2> <sum8> <~sum8>` read-only keepalive frames under `.readOnlyTelemetry`.
public struct FarDriverCommandGuardPolicy: CommandGuardPolicy, Equatable, Sendable {
    public let policyID: String = "guard.controller.fardriver"
    public let allowKeepalive: Bool

    public init(allowKeepalive: Bool = false) {
        self.allowKeepalive = allowKeepalive
    }

    public func validateOutbound(_ frame: Data, permission: BLELinkPermission) -> CommandValidationResult {
        guard allowKeepalive else {
            return .rejected(reason: "FarDriver outbound writes disabled in passive telemetry mode")
        }
        guard permission == .readOnlyTelemetry else {
            return .rejected(reason: "FarDriver keepalive is permitted only under readOnlyTelemetry")
        }

        let bytes = [UInt8](frame)
        guard bytes.count == 8 else {
            return .rejected(reason: "FarDriver keepalive must be exactly 8 bytes (got \(bytes.count)B)")
        }
        guard bytes[0] == 0xAA else {
            return .rejected(reason: "Missing FarDriver 0xAA header")
        }
        guard bytes[1] == 0x13, bytes[2] == 0xEC, bytes[3] == 0x07 else {
            return .rejected(reason: String(format: "Blocked non-keepalive FarDriver command (b1=0x%02X, b2=0x%02X, b3=0x%02X)", bytes[1], bytes[2], bytes[3]))
        }

        let s0 = Int(bytes[0]) + Int(bytes[1]) + Int(bytes[2])
        let s1 = Int(bytes[3]) + Int(bytes[4]) + Int(bytes[5])
        let sum = UInt8((s0 + s1) & 0xFF)
        let inv = ~sum
        guard bytes[6] == sum && bytes[7] == inv else {
            return .rejected(reason: "Invalid FarDriver keepalive sum8/~sum8 checksum")
        }
        return .allowed
    }
}
