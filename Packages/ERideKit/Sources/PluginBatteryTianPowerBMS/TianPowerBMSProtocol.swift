// SPDX-License-Identifier: GPL-3.0-or-later
// Clean-room TianPower Smart BMS (`FF00`/`FF01`/`FF02`, 20B `0x83`/`0x84`)
// BLE wire codec, MTU accumulator, and fail-closed command guard.
// Derived from publicly documented wire specifications (`patman15/aiobmsble`, Apache-2.0).

import ERideDomain
import Foundation

/// Read-only TianPower Smart BMS command opcodes (`0x83` status & `0x84` capacity/cells/faults).
public enum TianPowerReadOnlyCommand: UInt8, CaseIterable, Equatable, Sendable {
    case status = 0x83
    case capacity = 0x84
}

/// Decoded `0x83` status frame (SOC, pack voltage, ambient/MOSFET temperatures, current).
public struct TianPowerBMSStatusReading: Equatable, Sendable {
    public var socPercent: Double?
    public var packVoltageVolts: Double?
    public var ambientTempC: Double?
    public var mosfetTempC: Double?
    public var rawCurrentAmps: Double?
    public var dischargeCurrentAmps: Double?
    public var dischargePowerWatts: Double?

    public init(
        socPercent: Double? = nil,
        packVoltageVolts: Double? = nil,
        ambientTempC: Double? = nil,
        mosfetTempC: Double? = nil,
        rawCurrentAmps: Double? = nil,
        dischargeCurrentAmps: Double? = nil,
        dischargePowerWatts: Double? = nil
    ) {
        self.socPercent = socPercent
        self.packVoltageVolts = packVoltageVolts
        self.ambientTempC = ambientTempC
        self.mosfetTempC = mosfetTempC
        self.rawCurrentAmps = rawCurrentAmps
        self.dischargeCurrentAmps = dischargeCurrentAmps
        self.dischargePowerWatts = dischargePowerWatts
    }
}

/// Decoded `0x84` capacity, cell count, cycle count, and masked 64-bit fault code frame.
public struct TianPowerBMSCapacityReading: Equatable, Sendable {
    public var cellCount: Int?
    public var designCapacityAh: Double?
    public var remainingCapacityAh: Double?
    public var cycleCount: Int?
    public var faultCode: UInt64
    public var faultSummary: String?

    public init(
        cellCount: Int? = nil,
        designCapacityAh: Double? = nil,
        remainingCapacityAh: Double? = nil,
        cycleCount: Int? = nil,
        faultCode: UInt64 = 0,
        faultSummary: String? = nil
    ) {
        self.cellCount = cellCount
        self.designCapacityAh = designCapacityAh
        self.remainingCapacityAh = remainingCapacityAh
        self.cycleCount = cycleCount
        self.faultCode = faultCode
        self.faultSummary = faultSummary
    }
}

/// Unified decoded TianPower BMS 20-byte response frame.
public enum TianPowerBMSDecodedFrame: Equatable, Sendable {
    case status(TianPowerBMSStatusReading)
    case capacity(TianPowerBMSCapacityReading)
}

/// Pure `[UInt8]`-backed TianPower Smart BMS wire codec (`0x55 ... 0xAA`).
public enum TianPowerBMSProtocol {
    public static let serviceUUIDString = "0000FF00-0000-1000-8000-00805F9B34FB"
    public static let notifyCharacteristicUUIDString = "0000FF01-0000-1000-8000-00805F9B34FB"
    public static let writeCharacteristicUUIDString = "0000FF02-0000-1000-8000-00805F9B34FB"
    public static let ffe0ServiceUUIDString = "0000FFE0-0000-1000-8000-00805F9B34FB"
    public static let fff0ServiceUUIDString = "0000FFF0-0000-1000-8000-00805F9B34FB"
    public static let excludedNordicNUSServiceUUID = "6E400001-B5A3-F393-E0A9-E50E24DCCA9E"
    public static let excludedNinebotNUSServiceUUID = "6E400001-0000-0000-006E-696E65626F74"

    public static let frameStartByte: UInt8 = 0x55
    public static let frameEndByte: UInt8 = 0xAA
    public static let commandLengthByte: UInt8 = 0x04
    public static let commandFrameLength = 4
    public static let responseFrameLength = 20

    /// Masks out non-fault status/mode bits (hi bit 31 and hi bits 1...0) from the 64-bit alarm field.
    public static let faultCodeMask: UInt64 = 0x7FFFFFFC_FFFFFFFF

    public static let statusCommandBytes: [UInt8] = [0x55, 0x04, 0x83, 0xAA]
    public static let capacityCommandBytes: [UInt8] = [0x55, 0x04, 0x84, 0xAA]

    /// Strictly read-only `0x83` status query (`55 04 83 AA`).
    public static let statusCommand = Data(statusCommandBytes)

    /// Strictly read-only `0x84` capacity/cells/faults query (`55 04 84 AA`).
    public static let capacityCommand = Data(capacityCommandBytes)

    public static func buildReadRequest(command: TianPowerReadOnlyCommand) -> Data {
        switch command {
        case .status:
            return statusCommand
        case .capacity:
            return capacityCommand
        }
    }

    public static func verifyReadRequest(_ data: Data) -> Bool {
        verifyReadRequest([UInt8](data))
    }

    public static func verifyReadRequest(_ bytes: [UInt8]) -> Bool {
        bytes == statusCommandBytes || bytes == capacityCommandBytes
    }

    public static func verifyResponseFraming(_ data: Data) -> Bool {
        verifyResponseFraming([UInt8](data))
    }

    public static func verifyResponseFraming(_ bytes: [UInt8]) -> Bool {
        bytes.count == responseFrameLength
            && bytes[0] == frameStartByte
            && bytes[responseFrameLength - 1] == frameEndByte
            && TianPowerReadOnlyCommand(rawValue: bytes[2]) != nil
    }

    public static func parseFrame(
        _ data: Data,
        invertCurrentPolarity: Bool = false
    ) -> TianPowerBMSDecodedFrame? {
        let bytes = [UInt8](data)
        guard verifyResponseFraming(bytes),
              let command = TianPowerReadOnlyCommand(rawValue: bytes[2]) else {
            return nil
        }

        switch command {
        case .status:
            return .status(decodeStatusFrame(bytes, invertCurrentPolarity: invertCurrentPolarity))
        case .capacity:
            return .capacity(decodeCapacityFrame(bytes))
        }
    }

    private static func decodeStatusFrame(
        _ bytes: [UInt8],
        invertCurrentPolarity: Bool
    ) -> TianPowerBMSStatusReading {
        let rawSOC = u16BE(bytes, offset: 3)
        let socPercent: Double? = (0...100).contains(rawSOC) ? Double(rawSOC) : nil

        let rawVoltage = u16BE(bytes, offset: 5)
        let packVoltageVolts: Double? = {
            guard rawVoltage != 0xFFFF else { return nil }
            let volts = Double(rawVoltage) / 100.0
            guard volts.isFinite, (0.5...200.0).contains(volts) else { return nil }
            return volts
        }()

        let ambientTempC = sanitizeTempDeciC(i16BE(bytes, offset: 9))
        let mosfetTempC = sanitizeTempDeciC(i16BE(bytes, offset: 11))

        let rawCurrentInt = i16BE(bytes, offset: 13)
        let rawCurrentAmps: Double? = {
            guard rawCurrentInt != Int16.min, rawCurrentInt != Int16.max else { return nil }
            let amps = Double(rawCurrentInt) / 100.0
            return amps.isFinite ? normalizeZero(amps) : nil
        }()

        let dischargeCurrentAmps = applyPolarity(rawCurrentAmps, invertPolarity: invertCurrentPolarity)
        let dischargePowerWatts = computeDischargePower(
            packVoltageVolts: packVoltageVolts,
            dischargeCurrentAmps: dischargeCurrentAmps
        )

        return TianPowerBMSStatusReading(
            socPercent: socPercent,
            packVoltageVolts: packVoltageVolts,
            ambientTempC: ambientTempC,
            mosfetTempC: mosfetTempC,
            rawCurrentAmps: rawCurrentAmps,
            dischargeCurrentAmps: dischargeCurrentAmps,
            dischargePowerWatts: dischargePowerWatts
        )
    }

    private static func decodeCapacityFrame(_ bytes: [UInt8]) -> TianPowerBMSCapacityReading {
        let rawCellCount = Int(bytes[3])
        let cellCount: Int? = (1...32).contains(rawCellCount) ? rawCellCount : nil

        let rawDesign = u16BE(bytes, offset: 5)
        let designCapacityAh: Double? = (rawDesign != 0xFFFF)
            ? sanitizeCapacityAh(Double(rawDesign) / 100.0)
            : nil

        let rawRemaining = u16BE(bytes, offset: 7)
        let remainingCapacityAh: Double? = (rawRemaining != 0xFFFF)
            ? sanitizeCapacityAh(Double(rawRemaining) / 100.0)
            : nil

        let rawCycles = u16BE(bytes, offset: 9)
        let cycleCount: Int? = (rawCycles != 0xFFFF) ? Int(rawCycles) : nil

        let hi = UInt64(u32BE(bytes, offset: 11))
        let lo = UInt64(u32BE(bytes, offset: 15))
        let faultCode = ((hi << 32) | lo) & faultCodeMask
        let faultSummary = faultCode == 0 ? nil : String(format: "天邦达告警 0x%llX", faultCode)

        return TianPowerBMSCapacityReading(
            cellCount: cellCount,
            designCapacityAh: designCapacityAh,
            remainingCapacityAh: remainingCapacityAh,
            cycleCount: cycleCount,
            faultCode: faultCode,
            faultSummary: faultSummary
        )
    }

    /// Wire convention is `+` charging / `-` discharging; ERideKit convention is `+` discharging / `-` charging.
    public static func applyPolarity(_ rawAmps: Double?, invertPolarity: Bool) -> Double? {
        rawAmps.map { normalizeZero(invertPolarity ? $0 : -$0) }
    }

    public static func computeDischargePower(
        packVoltageVolts: Double?,
        dischargeCurrentAmps: Double?
    ) -> Double? {
        guard let v = packVoltageVolts, let i = dischargeCurrentAmps else { return nil }
        let p = v * i
        return p.isFinite ? normalizeZero(p) : nil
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

    public static func u16BE(_ bytes: [UInt8], offset: Int) -> UInt16 {
        guard offset >= 0, offset + 2 <= bytes.count else { return 0 }
        return (UInt16(bytes[offset]) << 8) | UInt16(bytes[offset + 1])
    }

    public static func i16BE(_ bytes: [UInt8], offset: Int) -> Int16 {
        Int16(bitPattern: u16BE(bytes, offset: offset))
    }

    public static func u32BE(_ bytes: [UInt8], offset: Int) -> UInt32 {
        guard offset >= 0, offset + 4 <= bytes.count else { return 0 }
        return (UInt32(bytes[offset]) << 24)
            | (UInt32(bytes[offset + 1]) << 16)
            | (UInt32(bytes[offset + 2]) << 8)
            | UInt32(bytes[offset + 3])
    }

    private static func sanitizeTempDeciC(_ raw: Int16) -> Double? {
        guard raw != Int16.min, raw != Int16.max else { return nil }
        let tempC = Double(raw) / 10.0
        guard tempC.isFinite, (-45.0...130.0).contains(tempC) else { return nil }
        return normalizeZero(tempC)
    }

    private static func sanitizeCapacityAh(_ ah: Double) -> Double? {
        (ah.isFinite && (0.0...655.34).contains(ah)) ? normalizeZero(ah) : nil
    }

    private static func normalizeZero(_ value: Double) -> Double {
        value == 0.0 ? 0.0 : value
    }
}

/// Bounded pure-`[UInt8]` TianPower BMS BLE MTU frame accumulator handling 20-byte fragmentation and noise resync.
public struct TianPowerBMSFrameAccumulator: Sendable {
    private var buffer: [UInt8] = []
    public private(set) var validFrames: Int = 0
    public private(set) var frameErrors: Int = 0
    public private(set) var droppedBytes: Int = 0
    private let maxBufferSize = 1024

    public init() {}

    public mutating func reset() {
        buffer.removeAll(keepingCapacity: true)
    }

    public mutating func feed(_ chunk: Data) -> [Data] {
        let incoming = [UInt8](chunk)
        guard !incoming.isEmpty else { return [] }

        buffer.append(contentsOf: incoming)
        if buffer.count > maxBufferSize {
            let excess = buffer.count - maxBufferSize
            buffer.removeFirst(excess)
            droppedBytes += excess
        }

        var frames: [Data] = []
        while !buffer.isEmpty {
            guard let startIdx = buffer.firstIndex(of: TianPowerBMSProtocol.frameStartByte) else {
                droppedBytes += buffer.count
                buffer.removeAll(keepingCapacity: true)
                break
            }
            if startIdx > 0 {
                buffer.removeFirst(startIdx)
                droppedBytes += startIdx
            }

            guard buffer.count >= 3 else { return frames }
            let cmd = buffer[2]
            guard TianPowerReadOnlyCommand(rawValue: cmd) != nil else {
                buffer.removeFirst(1)
                droppedBytes += 1
                continue
            }

            guard buffer.count >= TianPowerBMSProtocol.commandFrameLength else { return frames }
            if buffer[1] == TianPowerBMSProtocol.commandLengthByte
                && buffer[3] == TianPowerBMSProtocol.frameEndByte {
                // Consume echoed 4-byte read query cleanly without counting a framing error.
                buffer.removeFirst(TianPowerBMSProtocol.commandFrameLength)
                continue
            }

            guard buffer.count >= TianPowerBMSProtocol.responseFrameLength else { return frames }
            if buffer[TianPowerBMSProtocol.responseFrameLength - 1] != TianPowerBMSProtocol.frameEndByte {
                frameErrors += 1
                droppedBytes += 1
                buffer.removeFirst(1)
                continue
            }

            let candidate = Array(buffer[0..<TianPowerBMSProtocol.responseFrameLength])
            buffer.removeFirst(TianPowerBMSProtocol.responseFrameLength)
            validFrames += 1
            frames.append(Data(candidate))
        }

        return frames
    }
}

/// Fail-closed outbound command guard policy for `PluginBatteryTianPowerBMS`.
/// Permits ONLY exact 4-byte `55 04 83 AA` and `55 04 84 AA` frames under `.readOnlyTelemetry`.
public struct TianPowerBMSCommandGuardPolicy: CommandGuardPolicy, Equatable, Sendable {
    public let policyID: String = "guard.battery.tianpower_bms"

    public init() {}

    public func validateOutbound(_ frame: Data, permission: BLELinkPermission) -> CommandValidationResult {
        guard permission == .readOnlyTelemetry else {
            return .rejected(reason: "TianPower BMS commands are permitted only under readOnlyTelemetry")
        }
        let bytes = [UInt8](frame)
        guard bytes.count == TianPowerBMSProtocol.commandFrameLength else {
            return .rejected(reason: "TianPower BMS command must be 4 bytes (got \(bytes.count)B)")
        }
        guard TianPowerBMSProtocol.verifyReadRequest(bytes) else {
            return .rejected(reason: "Blocked non-whitelisted TianPower BMS command")
        }
        return .allowed
    }
}
