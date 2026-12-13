// SPDX-License-Identifier: GPL-3.0-or-later
// Clean-room Lanbao FA50 dual-table metering module BLE wire codec, MTU accumulator,
// and fail-closed read-only command guard for ERideKitDashBoard.
// Protocol layout references open-source MIT `maibms` (`LanBaoProtocol`) and `xmz28/CarWithin` read-only specs.

import ERideDomain
import Foundation

/// Strictly read-only Lanbao FA50 table poll commands (`0x01` main realtime, `0x02` auxiliary info).
public enum LanbaoReadOnlyCommand: UInt8, CaseIterable, Equatable, Sendable {
    case mainRealtime = 0x01
    case auxInfo = 0x02

    public var expectedPayloadLength: UInt8 {
        switch self {
        case .mainRealtime: return LanbaoBMSProtocol.mainDataLength
        case .auxInfo: return LanbaoBMSProtocol.auxDataLength
        }
    }
}

/// Decoded Lanbao FA50 main realtime frame (130B wire frame, 111B payload, `cmd = 0x01`).
///
/// Polarity Convention:
/// - `rawCurrentAmps`: wire sign (`+` charging, `-` discharging).
/// - `dischargeCurrentAmps` / `dischargePowerWatts`: ERideKit normalized sign (`+` discharging, `-` charging/regen),
///   or inverted when `LanbaoBMSConfig.invertCurrentPolarity == true`.
public struct LanbaoMainReading: Equatable, Sendable {
    public var packVoltageVolts: Double
    public var rawCurrentAmps: Double?
    public var dischargeCurrentAmps: Double?
    public var dischargePowerWatts: Double?
    public var socPercent: Double
    public var temperatureC: Double?
    public var remainingCapacityAh: Double?
    public var relayBrandCode: UInt8
    public var relayBrandName: String?
    public var relayName: String?
    public var maxCellVolts: Double?
    public var minCellVolts: Double?
    public var deltaCellMillivolts: Int?

    public init(
        packVoltageVolts: Double,
        rawCurrentAmps: Double? = nil,
        dischargeCurrentAmps: Double? = nil,
        dischargePowerWatts: Double? = nil,
        socPercent: Double,
        temperatureC: Double? = nil,
        remainingCapacityAh: Double? = nil,
        relayBrandCode: UInt8 = 0,
        relayBrandName: String? = nil,
        relayName: String? = nil,
        maxCellVolts: Double? = nil,
        minCellVolts: Double? = nil,
        deltaCellMillivolts: Int? = nil
    ) {
        self.packVoltageVolts = packVoltageVolts
        self.rawCurrentAmps = rawCurrentAmps
        self.dischargeCurrentAmps = dischargeCurrentAmps
        self.dischargePowerWatts = dischargePowerWatts
        self.socPercent = socPercent
        self.temperatureC = temperatureC
        self.remainingCapacityAh = remainingCapacityAh
        self.relayBrandCode = relayBrandCode
        self.relayBrandName = relayBrandName
        self.relayName = relayName
        self.maxCellVolts = maxCellVolts
        self.minCellVolts = minCellVolts
        self.deltaCellMillivolts = deltaCellMillivolts
    }
}

/// Decoded Lanbao FA50 auxiliary info frame (153B wire frame, 134B payload, `cmd = 0x02`).
public struct LanbaoAuxReading: Equatable, Sendable {
    public var serialNumber: String?
    public var hardwareVersion: String?
    public var softwareVersion: String?
    public var cellCount: Int?
    public var designCapacityAh: Double?
    public var cycleCount: Int?

    public init(
        serialNumber: String? = nil,
        hardwareVersion: String? = nil,
        softwareVersion: String? = nil,
        cellCount: Int? = nil,
        designCapacityAh: Double? = nil,
        cycleCount: Int? = nil
    ) {
        self.serialNumber = serialNumber
        self.hardwareVersion = hardwareVersion
        self.softwareVersion = softwareVersion
        self.cellCount = cellCount
        self.designCapacityAh = designCapacityAh
        self.cycleCount = cycleCount
    }
}

/// Unified decoded Lanbao FA50 frame.
public enum LanbaoBMSDecodedFrame: Equatable, Sendable {
    case main(LanbaoMainReading)
    case aux(LanbaoAuxReading)
}

/// Pure `[UInt8]`-backed Lanbao FA50 BLE wire codec and validator.
public enum LanbaoBMSProtocol {
    public static let serviceUUIDString = "0000FFE0-0000-1000-8000-00805F9B34FB"
    public static let notifyUUIDString = "0000FFE1-0000-1000-8000-00805F9B34FB"
    public static let writeUUIDString = "0000FFE2-0000-1000-8000-00805F9B34FB"
    public static let fff0ServiceUUIDString = "0000FFF0-0000-1000-8000-00805F9B34FB"
    public static let ff00ServiceUUIDString = "0000FF00-0000-1000-8000-00805F9B34FB"
    public static let excludedNordicNUSServiceUUID = "6E400001-B5A3-F393-E0A9-E50E24DCCA9E"
    public static let excludedNinebotNUSServiceUUID = "6E400001-0000-0000-006E-696E65626F74"

    public static let crcPolynomial: UInt16 = 0xC328
    public static let crcInitialValue: UInt16 = 0xFFFF
    public static let defaultMatchCodeBytes: [UInt8] = [6, 6, 6, 6, 6, 6]
    public static let requestHeaderPrefix: [UInt8] = [0xFA, 0x50, 0x28, 0xA0, 0x15, 0x00, 0x09]
    public static let requestLength: Int = 19
    public static let mainCommandCode: UInt8 = 0x01
    public static let auxCommandCode: UInt8 = 0x02
    public static let mainDataLength: UInt8 = 111
    public static let auxDataLength: UInt8 = 134
    public static let mainFrameLength: Int = 130
    public static let auxFrameLength: Int = 153
    public static let frameHeaderLength: Int = 16
    public static let frameTail: UInt8 = 0xE5

    /// Factory-default 19-byte FA50 main realtime read command (`cmd = 0x01`, `len = 111`).
    public static let defaultMainCommand: Data = buildReadCommand(command: .mainRealtime)

    /// Factory-default 19-byte FA50 auxiliary info read command (`cmd = 0x02`, `len = 134`).
    public static let defaultAuxCommand: Data = buildReadCommand(command: .auxInfo)

    /// Reflected LSB-first CRC-16 with configurable polynomial (init `0xFFFF`).
    /// Lanbao FA50 uses polynomial `0xC328` appended Big-Endian before tail `0xE5`.
    public static func crc16Reflected(
        _ bytes: ArraySlice<UInt8>,
        polynomial: UInt16 = crcPolynomial
    ) -> UInt16 {
        var crc: UInt16 = crcInitialValue
        for byte in bytes {
            crc ^= UInt16(byte)
            for _ in 0..<8 {
                if (crc & 0x0001) != 0 {
                    crc = (crc >> 1) ^ polynomial
                } else {
                    crc >>= 1
                }
            }
        }
        return crc
    }

    public static func crc16Reflected(
        _ bytes: [UInt8],
        polynomial: UInt16 = crcPolynomial
    ) -> UInt16 {
        crc16Reflected(bytes[...], polynomial: polynomial)
    }

    /// Parses user-supplied match code into 6 wire bytes.
    /// Accepts:
    /// - 6 ASCII decimal digits (e.g. `"666666"` -> `[6, 6, 6, 6, 6, 6]`, `"123456"` -> `[1, 2, 3, 4, 5, 6]`)
    /// - 12 hex characters (optionally separated by spaces/`:`/`-`, e.g. `"0A 1B 2C 3D 4E 5F"`)
    /// Falls back safely to factory default `[6, 6, 6, 6, 6, 6]` when blank or malformed.
    public static func parseMatchCode(_ raw: String?) -> [UInt8] {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return defaultMatchCodeBytes
        }
        let utf8 = Array(trimmed.utf8)
        if utf8.count == 6, utf8.allSatisfy({ (48...57).contains($0) }) {
            return utf8.map { $0 - 48 }
        }
        let compact = trimmed
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: ":", with: "")
            .replacingOccurrences(of: "-", with: "")
        if let hex = parseHexBytes(compact), hex.count == 6 {
            return hex
        }
        return defaultMatchCodeBytes
    }

    /// Returns `true` when `raw` is blank (factory default) or a valid 6-digit / 12-hex-char match code.
    public static func isValidMatchCodeInput(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return true }
        let utf8 = Array(trimmed.utf8)
        if utf8.count == 6, utf8.allSatisfy({ (48...57).contains($0) }) {
            return true
        }
        let compact = trimmed
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: ":", with: "")
            .replacingOccurrences(of: "-", with: "")
        return parseHexBytes(compact)?.count == 6
    }

    /// Strictly read-only 19-byte FA50 request builder (`0x01` main or `0x02` aux only).
    public static func buildReadCommand(
        command: LanbaoReadOnlyCommand,
        matchCodeBytes: [UInt8] = defaultMatchCodeBytes
    ) -> Data {
        makeReadCommand(command: command.rawValue, matchCodeBytes: matchCodeBytes)
    }

    /// Strictly read-only 19-byte FA50 request builder (`0x01` main or `0x02` aux only).
    public static func makeReadCommand(
        command: UInt8,
        matchCodeBytes: [UInt8] = defaultMatchCodeBytes
    ) -> Data {
        let safeCmd: UInt8 = (command == auxCommandCode) ? auxCommandCode : mainCommandCode
        let expectedLen: UInt8 = (safeCmd == auxCommandCode) ? auxDataLength : mainDataLength
        let safeMatch = (matchCodeBytes.count == 6) ? matchCodeBytes : defaultMatchCodeBytes

        var frame = requestHeaderPrefix
        frame.reserveCapacity(requestLength)
        frame.append(contentsOf: safeMatch)
        frame.append(safeCmd)
        frame.append(0x00)
        frame.append(expectedLen)

        let crc = crc16Reflected(frame[...], polynomial: crcPolynomial)
        frame.append(UInt8((crc >> 8) & 0xFF))
        frame.append(UInt8(crc & 0xFF))
        frame.append(frameTail)
        return Data(frame)
    }

    /// Verifies that `data` is a strictly read-only 19-byte FA50 poll command (`cmd 0x01/111` or `cmd 0x02/134`).
    public static func verifyReadOnlyCommand(_ data: Data) -> Bool {
        verifyReadOnlyCommand([UInt8](data))
    }

    public static func verifyReadOnlyCommand(_ bytes: [UInt8]) -> Bool {
        guard bytes.count == requestLength else { return false }
        guard Array(bytes[0..<7]) == requestHeaderPrefix else { return false }
        guard bytes[14] == 0x00 else { return false }
        let validCmdLen = (bytes[13] == mainCommandCode && bytes[15] == mainDataLength)
            || (bytes[13] == auxCommandCode && bytes[15] == auxDataLength)
        guard validCmdLen else { return false }
        guard bytes[18] == frameTail else { return false }
        let expectedCrc = crc16Reflected(bytes[0..<16], polynomial: crcPolynomial)
        let actualCrc = u16BE(bytes, offset: 16)
        return expectedCrc == actualCrc
    }

    /// Maps Lanbao's relayed BMS brand byte (`d[50]`) to a concise brand label.
    public static func relayBrandName(for code: UInt8) -> String? {
        switch code {
        case 1: return "ANT"
        case 2: return "彦阳"
        case 3: return "极空"
        case 4: return "JBD"
        default: return nil
        }
    }

    /// Returns the valid FA50 frame size (`130` or `153`) starting at `offset` if header, tail, and CRC match.
    public static func matchValidFrameSize(in bytes: [UInt8], at offset: Int) -> Int? {
        guard offset >= 0 else { return nil }
        let available = bytes.count - offset
        guard available >= mainFrameLength else { return nil }
        guard bytes[offset] == 0xFA,
              bytes[offset + 1] == 0x50,
              bytes[offset + 4] == 0x15 else {
            return nil
        }
        for size in [mainFrameLength, auxFrameLength] {
            guard available >= size else { continue }
            guard bytes[offset + size - 1] == frameTail else { continue }
            let expectedCrc = crc16Reflected(bytes[offset..<(offset + size - 3)], polynomial: crcPolynomial)
            let actualCrc = u16BE(bytes, offset: offset + size - 3)
            if expectedCrc == actualCrc {
                return size
            }
        }
        return nil
    }

    /// Scans after index `0` for an embedded complete CRC-verified 130B or 153B FA50 frame.
    /// Prevents a truncated or corrupt `FA 50 ... 15` prefix ahead of a complete valid frame from stalling resync.
    public static func findEmbeddedValidFrameStart(in bytes: [UInt8]) -> Int? {
        guard bytes.count > mainFrameLength else { return nil }
        let maxStart = bytes.count - mainFrameLength
        for idx in 1...maxStart {
            if bytes[idx] == 0xFA && matchValidFrameSize(in: bytes, at: idx) != nil {
                return idx
            }
        }
        return nil
    }

    /// Parses a complete, CRC-verified 130B main or 153B aux FA50 frame.
    public static func parseFrame(
        _ data: Data,
        invertCurrentPolarity: Bool = false
    ) -> LanbaoBMSDecodedFrame? {
        parseFrame([UInt8](data), invertCurrentPolarity: invertCurrentPolarity)
    }

    public static func parseFrame(
        _ bytes: [UInt8],
        invertCurrentPolarity: Bool = false
    ) -> LanbaoBMSDecodedFrame? {
        guard let matchedSize = matchValidFrameSize(in: bytes, at: 0),
              matchedSize == bytes.count else {
            return nil
        }
        let payload = Array(bytes[frameHeaderLength..<(matchedSize - 3)])
        if matchedSize == auxFrameLength {
            return decodeAuxPayload(payload).map { .aux($0) }
        }
        return decodeMainPayload(payload, invertCurrentPolarity: invertCurrentPolarity).map { .main($0) }
    }

    /// Decodes the 111-byte payload of a 130-byte main realtime frame (`cmd = 0x01`).
    public static func decodeMainPayload(
        _ d: [UInt8],
        invertCurrentPolarity: Bool = false
    ) -> LanbaoMainReading? {
        guard d.count >= Int(mainDataLength) else { return nil }

        let voltageVolts = Double(u16BE(d, offset: 0)) / 100.0
        let rawSocDeci = Int(u16BE(d, offset: 6))
        guard voltageVolts.isFinite, voltageVolts > 0.0, voltageVolts <= 650.0,
              rawSocDeci <= 1009, (rawSocDeci / 10) <= 100 else {
            return nil
        }
        let socPercent = min(100.0, max(0.0, Double(rawSocDeci) / 10.0))

        let rawCurrentCentiA = i32BE(d, offset: 2)
        let rawCurrentCandidate: Double = (rawCurrentCentiA == 0) ? 0.0 : (Double(rawCurrentCentiA) / 100.0)
        let rawCurrentAmps: Double? = (rawCurrentCandidate.isFinite && abs(rawCurrentCandidate) <= 2000.0)
            ? normalizeZero(rawCurrentCandidate)
            : nil
        let dischargeCurrentAmps = applyPolarity(rawCurrentAmps, invertPolarity: invertCurrentPolarity)
        let dischargePowerWatts = computeDischargePower(
            packVoltageVolts: voltageVolts,
            dischargeCurrentAmps: dischargeCurrentAmps
        )

        let tempCandidate = Double(Int8(bitPattern: d[14]))
        let temperatureC: Double? = (-40.0...120.0).contains(tempCandidate) ? tempCandidate : nil

        let rawRemaining = u32BE(d, offset: 15)
        let remainingCandidate = Double(rawRemaining) / 100_000.0
        let remainingCapacityAh: Double? = (rawRemaining != 0xFFFF_FFFF
            && remainingCandidate.isFinite
            && remainingCandidate >= 0.0
            && remainingCandidate <= 2000.0)
            ? remainingCandidate
            : nil

        let relayBrandCode = d[50]
        let relayBrandName = relayBrandName(for: relayBrandCode)
        let cleanedRelayName = cleanAscii(d, start: 57, count: 25)
        let relayName: String? = cleanedRelayName.isEmpty ? nil : cleanedRelayName

        let maxCellCandidate = Double(u16BE(d, offset: 82)) / 1000.0
        let minCellCandidate = Double(u16BE(d, offset: 84)) / 1000.0
        let rawDeltaMv = Int(u16BE(d, offset: 86))

        let maxCellVolts: Double?
        let minCellVolts: Double?
        let deltaCellMillivolts: Int?
        if maxCellCandidate >= 0.5 && maxCellCandidate <= 5.5
            && minCellCandidate >= 0.5 && minCellCandidate <= 5.5
            && maxCellCandidate >= minCellCandidate {
            maxCellVolts = maxCellCandidate
            minCellVolts = minCellCandidate
            if (0...5000).contains(rawDeltaMv) {
                deltaCellMillivolts = rawDeltaMv
            } else {
                deltaCellMillivolts = max(0, Int(((maxCellCandidate - minCellCandidate) * 1000.0).rounded()))
            }
        } else {
            maxCellVolts = nil
            minCellVolts = nil
            deltaCellMillivolts = (rawDeltaMv > 0 && rawDeltaMv <= 5000) ? rawDeltaMv : nil
        }

        return LanbaoMainReading(
            packVoltageVolts: voltageVolts,
            rawCurrentAmps: rawCurrentAmps,
            dischargeCurrentAmps: dischargeCurrentAmps,
            dischargePowerWatts: dischargePowerWatts,
            socPercent: socPercent,
            temperatureC: temperatureC,
            remainingCapacityAh: remainingCapacityAh,
            relayBrandCode: relayBrandCode,
            relayBrandName: relayBrandName,
            relayName: relayName,
            maxCellVolts: maxCellVolts,
            minCellVolts: minCellVolts,
            deltaCellMillivolts: deltaCellMillivolts
        )
    }

    /// Decodes the 134-byte payload of a 153-byte auxiliary info frame (`cmd = 0x02`).
    public static func decodeAuxPayload(_ d: [UInt8]) -> LanbaoAuxReading? {
        guard d.count >= Int(auxDataLength) else { return nil }

        let serial = cleanAscii(d, start: 0, count: 16)
        let hwVer = cleanAscii(d, start: 16, count: 8)
        let swVer = cleanAscii(d, start: 24, count: 8)
        let rawCellCount = Int(d[47])
        let rawDesign = u32BE(d, offset: 48)
        let designCandidate = Double(rawDesign) / 1000.0
        let rawCycles = Int(u16BE(d, offset: 57))

        return LanbaoAuxReading(
            serialNumber: serial.isEmpty ? nil : serial,
            hardwareVersion: hwVer.isEmpty ? nil : hwVer,
            softwareVersion: swVer.isEmpty ? nil : swVer,
            cellCount: (1...48).contains(rawCellCount) ? rawCellCount : nil,
            designCapacityAh: (rawDesign != 0xFFFF_FFFF && designCandidate.isFinite && designCandidate > 0.0 && designCandidate <= 2000.0)
                ? designCandidate
                : nil,
            cycleCount: (rawCycles > 0 && rawCycles < 65_535) ? rawCycles : nil
        )
    }

    /// Converts wire current (`+` charging / `-` discharging) into ERideKit sign (`+` discharging / `-` charging),
    /// unless `invertPolarity == true` (for reversed shunt installations).
    public static func applyPolarity(_ rawAmps: Double?, invertPolarity: Bool) -> Double? {
        rawAmps.map { normalizeZero(invertPolarity ? $0 : -$0) }
    }

    public static func computeDischargePower(
        packVoltageVolts: Double?,
        dischargeCurrentAmps: Double?
    ) -> Double? {
        guard let v = packVoltageVolts, let i = dischargeCurrentAmps else { return nil }
        let power = v * i
        return power.isFinite ? normalizeZero(power) : nil
    }

    public static func data(fromHex hexString: String) -> Data? {
        let cleaned = hexString
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "\n", with: "")
            .replacingOccurrences(of: "\r", with: "")
            .replacingOccurrences(of: "\t", with: "")
        guard let bytes = parseHexBytes(cleaned, maxHexChars: 4096) else { return nil }
        return Data(bytes)
    }

    public static func u16BE(_ bytes: [UInt8], offset: Int) -> UInt16 {
        (UInt16(bytes[offset]) << 8) | UInt16(bytes[offset + 1])
    }

    public static func u32BE(_ bytes: [UInt8], offset: Int) -> UInt32 {
        (UInt32(bytes[offset]) << 24)
            | (UInt32(bytes[offset + 1]) << 16)
            | (UInt32(bytes[offset + 2]) << 8)
            | UInt32(bytes[offset + 3])
    }

    public static func i32BE(_ bytes: [UInt8], offset: Int) -> Int32 {
        Int32(bitPattern: u32BE(bytes, offset: offset))
    }

    private static func normalizeZero(_ value: Double) -> Double {
        value == 0.0 ? 0.0 : value
    }

    private static func cleanAscii(_ bytes: [UInt8], start: Int, count: Int) -> String {
        guard start >= 0, start < bytes.count, count > 0 else { return "" }
        let end = min(bytes.count, start + count)
        var out: [UInt8] = []
        out.reserveCapacity(end - start)
        for idx in start..<end {
            let v = bytes[idx]
            if v == 0 { break }
            if (0x20...0x7E).contains(v) {
                out.append(v)
            }
        }
        return String(bytes: out, encoding: .ascii)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    private static func parseHexBytes(_ s: String, maxHexChars: Int = 64) -> [UInt8]? {
        let chars = Array(s.utf8)
        guard !chars.isEmpty, chars.count % 2 == 0, chars.count <= maxHexChars else { return nil }
        var out: [UInt8] = []
        out.reserveCapacity(chars.count / 2)
        func nibble(_ b: UInt8) -> UInt8? {
            switch b {
            case 48...57: return b - 48
            case 65...70: return b - 55
            case 97...102: return b - 87
            default: return nil
            }
        }
        var idx = 0
        while idx < chars.count {
            guard let hi = nibble(chars[idx]), let lo = nibble(chars[idx + 1]) else { return nil }
            out.append((hi << 4) | lo)
            idx += 2
        }
        return out
    }
}

/// Bounded pure `[UInt8]` BLE MTU frame accumulator for Lanbao FA50 (130B main / 153B aux).
/// Uses `findEmbeddedValidFrameStart` so a corrupt `FA 50` prefix ahead of a complete valid frame never stalls resync.
public struct LanbaoBMSFrameAccumulator: Sendable {
    private var buffer: [UInt8] = []
    public private(set) var validFrames: Int = 0
    public private(set) var checksumErrors: Int = 0
    public private(set) var droppedBytes: Int = 0

    private let maxIngressBufferSize = 4096
    private let maxRetainedBufferSize = 1024
    private let retainTailSize = 256

    public init() {}

    public mutating func reset() {
        buffer.removeAll(keepingCapacity: true)
    }

    public mutating func feed(_ chunk: Data) -> [Data] {
        let incoming = [UInt8](chunk)
        guard !incoming.isEmpty else { return [] }

        buffer.append(contentsOf: incoming)
        if buffer.count > maxIngressBufferSize {
            let drop = buffer.count - maxIngressBufferSize
            buffer.removeFirst(drop)
            droppedBytes += drop
        }

        var frames: [Data] = []
        while !buffer.isEmpty {
            if buffer[0] != 0xFA {
                if let nextStart = buffer.firstIndex(of: 0xFA) {
                    buffer.removeFirst(nextStart)
                    droppedBytes += nextStart
                    continue
                } else {
                    droppedBytes += buffer.count
                    buffer.removeAll(keepingCapacity: true)
                    break
                }
            }

            guard buffer.count >= 5 else { break }
            guard buffer[1] == 0x50 && buffer[4] == 0x15 else {
                buffer.removeFirst()
                droppedBytes += 1
                continue
            }

            guard buffer.count >= LanbaoBMSProtocol.mainFrameLength else { break }

            if let matchedSize = LanbaoBMSProtocol.matchValidFrameSize(in: buffer, at: 0) {
                let frame = Array(buffer[0..<matchedSize])
                buffer.removeFirst(matchedSize)
                validFrames += 1
                frames.append(Data(frame))
                continue
            }

            // If a truncated/corrupt FA50 prefix sits ahead of a complete CRC-verified frame
            // (for example, total buffer 131..152 bytes), drop the invalid prefix immediately.
            if let embeddedIdx = LanbaoBMSProtocol.findEmbeddedValidFrameStart(in: buffer) {
                buffer.removeFirst(embeddedIdx)
                droppedBytes += embeddedIdx
                checksumErrors += 1
                continue
            }

            // Buffer already holds >= 153 bytes and matched neither 130B nor 153B CRC: advance past false header.
            if buffer.count >= LanbaoBMSProtocol.auxFrameLength {
                buffer.removeFirst()
                droppedBytes += 1
                checksumErrors += 1
                continue
            }

            // 130 <= count < 153: may still be an in-flight 153-byte auxiliary frame waiting for tail chunks.
            break
        }

        if buffer.count > maxRetainedBufferSize {
            let drop = buffer.count - retainTailSize
            buffer.removeFirst(drop)
            droppedBytes += drop
        }

        return frames
    }
}

/// Fail-closed outbound command guard policy for `PluginBatteryLanbaoBMS`.
/// Permits ONLY `.readOnlyTelemetry` with a valid 19-byte FA50 read request (`cmd 0x01 len 111` or `cmd 0x02 len 134`),
/// verified against CRC-16 (`0xC328`) and tail `0xE5`.
public struct LanbaoBMSCommandGuardPolicy: CommandGuardPolicy, Equatable, Sendable {
    public let policyID: String = "guard.battery.lanbao_bms"

    public init() {}

    public func validateOutbound(_ frame: Data, permission: BLELinkPermission) -> CommandValidationResult {
        guard permission == .readOnlyTelemetry else {
            return .rejected(reason: "Lanbao FA50 commands are permitted only under readOnlyTelemetry")
        }
        let bytes = [UInt8](frame)
        guard !bytes.isEmpty else {
            return .rejected(reason: "Empty Lanbao FA50 command")
        }
        guard bytes.count == LanbaoBMSProtocol.requestLength else {
            return .rejected(reason: "Lanbao FA50 read command must be 19 bytes (got \(bytes.count)B)")
        }
        guard Array(bytes[0..<7]) == LanbaoBMSProtocol.requestHeaderPrefix else {
            return .rejected(reason: "Invalid Lanbao FA50 request header prefix")
        }
        guard bytes[14] == 0x00 else {
            return .rejected(reason: String(format: "Invalid Lanbao FA50 reserved byte 0x%02X", bytes[14]))
        }
        let cmd = bytes[13]
        let length = bytes[15]
        let isReadOnlyCmd = (cmd == LanbaoBMSProtocol.mainCommandCode && length == LanbaoBMSProtocol.mainDataLength)
            || (cmd == LanbaoBMSProtocol.auxCommandCode && length == LanbaoBMSProtocol.auxDataLength)
        guard isReadOnlyCmd else {
            return .rejected(reason: String(format: "Blocked non-read-only Lanbao FA50 command 0x%02X len %u", cmd, length))
        }
        guard bytes[18] == LanbaoBMSProtocol.frameTail else {
            return .rejected(reason: String(format: "Invalid Lanbao FA50 frame tail 0x%02X", bytes[18]))
        }
        let expectedCrc = LanbaoBMSProtocol.crc16Reflected(bytes[0..<16], polynomial: LanbaoBMSProtocol.crcPolynomial)
        let actualCrc = LanbaoBMSProtocol.u16BE(bytes, offset: 16)
        guard expectedCrc == actualCrc else {
            return .rejected(reason: "Invalid Lanbao FA50 CRC-16/0xC328 checksum")
        }
        return .allowed
    }
}
