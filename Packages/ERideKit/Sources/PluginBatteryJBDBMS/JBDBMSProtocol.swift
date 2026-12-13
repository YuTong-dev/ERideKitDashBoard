// SPDX-License-Identifier: GPL-3.0-or-later
// Clean-room JBD / Jiabaida / Xiaoxiang / LLT Power / Overkill Solar Smart BMS
// (`FF00`/`FF01`/`FF02`, `0xDD 0xA5`) BLE wire codec, MTU accumulator, and fail-closed command guard.
// Derived strictly from publicly documented wire specifications (`syssi/esphome-jbd-bms`, Apache-2.0 /
// `patman15/aiobmsble`, Apache-2.0).

import ERideDomain
import Foundation

/// Whitelisted read-only JBD BMS request command identifiers (`DD A5 <cmd> 00 <crcHi> <crcLo> 77`).
public enum JBDBMSReadOnlyCommand: UInt8, CaseIterable, Equatable, Sendable {
    case basicInfo = 0x03
    case cellVoltages = 0x04
    case hardwareVersion = 0x05
}

/// Decoded JBD `0x03` basic pack info, capacity, MOSFET, temperature, and protection flags frame.
///
/// Polarity Convention:
/// - `rawCurrentAmps`: JBD wire polarity (`+` = charging, `-` = discharging).
/// - `dischargeCurrentAmps` / `dischargePowerWatts`: ERideKit `TelemetryObservation` polarity
///   (`+` = discharging/propulsion, `-` = charging/regen, flipped when `invertCurrentPolarity == true`).
public struct JBDBMSBasicInfoReading: Equatable, Sendable {
    public var packVoltageVolts: Double?
    public var rawCurrentAmps: Double?
    public var dischargeCurrentAmps: Double?
    public var dischargePowerWatts: Double?
    public var remainingCapacityAh: Double?
    public var designCapacityAh: Double?
    public var cycleCount: Int?
    public var productionDate: String?
    public var balanceMask: UInt32
    public var balancingActive: Bool
    public var protectionCode: UInt16
    public var activeFaults: [String]
    public var faultSummary: String?
    public var softwareVersion: String
    public var socPercent: Double?
    public var chargeMosfetOn: Bool
    public var dischargeMosfetOn: Bool
    public var cellCount: Int?
    public var tempSensorCount: Int
    public var temperaturesC: [Double]
    public var isHighCurrentScale: Bool
    public var rawHex: String

    public init(
        packVoltageVolts: Double? = nil,
        rawCurrentAmps: Double? = nil,
        dischargeCurrentAmps: Double? = nil,
        dischargePowerWatts: Double? = nil,
        remainingCapacityAh: Double? = nil,
        designCapacityAh: Double? = nil,
        cycleCount: Int? = nil,
        productionDate: String? = nil,
        balanceMask: UInt32 = 0,
        balancingActive: Bool = false,
        protectionCode: UInt16 = 0,
        activeFaults: [String] = [],
        faultSummary: String? = nil,
        softwareVersion: String = "",
        socPercent: Double? = nil,
        chargeMosfetOn: Bool = false,
        dischargeMosfetOn: Bool = false,
        cellCount: Int? = nil,
        tempSensorCount: Int = 0,
        temperaturesC: [Double] = [],
        isHighCurrentScale: Bool = false,
        rawHex: String = ""
    ) {
        self.packVoltageVolts = packVoltageVolts
        self.rawCurrentAmps = rawCurrentAmps
        self.dischargeCurrentAmps = dischargeCurrentAmps
        self.dischargePowerWatts = dischargePowerWatts
        self.remainingCapacityAh = remainingCapacityAh
        self.designCapacityAh = designCapacityAh
        self.cycleCount = cycleCount
        self.productionDate = productionDate
        self.balanceMask = balanceMask
        self.balancingActive = balancingActive
        self.protectionCode = protectionCode
        self.activeFaults = activeFaults
        self.faultSummary = faultSummary
        self.softwareVersion = softwareVersion
        self.socPercent = socPercent
        self.chargeMosfetOn = chargeMosfetOn
        self.dischargeMosfetOn = dischargeMosfetOn
        self.cellCount = cellCount
        self.tempSensorCount = tempSensorCount
        self.temperaturesC = temperaturesC
        self.isHighCurrentScale = isHighCurrentScale
        self.rawHex = rawHex
    }
}

/// Decoded JBD `0x04` per-cell voltages frame (16-bit BE millivolts per cell, up to 32S).
public struct JBDBMSCellVoltagesReading: Equatable, Sendable {
    public var cellVoltagesVolts: [Double]
    public var minCellVoltageVolts: Double?
    public var maxCellVoltageVolts: Double?
    public var minCellIndex: Int?
    public var maxCellIndex: Int?
    public var averageCellVoltageVolts: Double?
    public var deltaCellMillivolts: Int?
    public var rawHex: String

    public init(
        cellVoltagesVolts: [Double] = [],
        minCellVoltageVolts: Double? = nil,
        maxCellVoltageVolts: Double? = nil,
        minCellIndex: Int? = nil,
        maxCellIndex: Int? = nil,
        averageCellVoltageVolts: Double? = nil,
        deltaCellMillivolts: Int? = nil,
        rawHex: String = ""
    ) {
        self.cellVoltagesVolts = cellVoltagesVolts
        self.minCellVoltageVolts = minCellVoltageVolts
        self.maxCellVoltageVolts = maxCellVoltageVolts
        self.minCellIndex = minCellIndex
        self.maxCellIndex = maxCellIndex
        self.averageCellVoltageVolts = averageCellVoltageVolts
        self.deltaCellMillivolts = deltaCellMillivolts
        self.rawHex = rawHex
    }
}

/// Decoded JBD `0x05` ASCII hardware version / model identifier frame.
public struct JBDBMSHardwareVersionReading: Equatable, Sendable {
    public var hardwareModel: String
    public var rawHex: String

    public init(hardwareModel: String = "", rawHex: String = "") {
        self.hardwareModel = hardwareModel
        self.rawHex = rawHex
    }
}

/// Structurally valid JBD response frame with `0x80` error status (no telemetry payload).
public struct JBDBMSErrorReply: Equatable, Sendable {
    public var command: JBDBMSReadOnlyCommand
    public var statusByte: UInt8
    public var rawHex: String

    public init(command: JBDBMSReadOnlyCommand, statusByte: UInt8, rawHex: String = "") {
        self.command = command
        self.statusByte = statusByte
        self.rawHex = rawHex
    }
}

/// Unified decoded JBD BMS response frame.
public enum JBDBMSDecodedFrame: Equatable, Sendable {
    case basicInfo(JBDBMSBasicInfoReading)
    case cellVoltages(JBDBMSCellVoltagesReading)
    case hardwareVersion(JBDBMSHardwareVersionReading)
    case commandError(JBDBMSErrorReply)
}

/// Pure `[UInt8]`-backed JBD Smart BMS wire protocol codec and checksum helpers.
public enum JBDBMSProtocol {
    public static let serviceUUIDString = "0000FF00-0000-1000-8000-00805F9B34FB"
    public static let notifyCharacteristicUUIDString = "0000FF01-0000-1000-8000-00805F9B34FB"
    public static let writeCharacteristicUUIDString = "0000FF02-0000-1000-8000-00805F9B34FB"

    public static let ffe0ServiceUUIDString = "0000FFE0-0000-1000-8000-00805F9B34FB"
    public static let fff0ServiceUUIDString = "0000FFF0-0000-1000-8000-00805F9B34FB"
    public static let excludedNordicNUSServiceUUID = "6E400001-B5A3-F393-E0A9-E50E24DCCA9E"
    public static let excludedNinebotNUSServiceUUID = "6E400001-0000-0000-006E-696E65626F74"

    public static let startByte: UInt8 = 0xDD
    public static let readModeByte: UInt8 = 0xA5
    public static let writeModeByte: UInt8 = 0x5A
    public static let endByte: UInt8 = 0x77
    public static let statusOKByte: UInt8 = 0x00
    public static let statusErrorByte: UInt8 = 0x80

    public static let requestFrameLength = 7
    public static let minResponseFrameLength = 7
    public static let minBasicInfoPayloadLength = 23

    /// `DD A5 03 00 FF FD 77` — read-only Basic Info query.
    public static let queryBasicInfo: Data = buildReadRequest(command: .basicInfo)
    /// `DD A5 04 00 FF FC 77` — read-only Cell Voltages query.
    public static let queryCellVoltages: Data = buildReadRequest(command: .cellVoltages)
    /// `DD A5 05 00 FF FB 77` — read-only Hardware Version query.
    public static let queryHardwareVersion: Data = buildReadRequest(command: .hardwareVersion)

    /// 13 documented JBD 16-bit protection status bits (bit 0...12).
    public static let protectionFlagDescriptions: [(bit: Int, code: String, label: String)] = [
        (0, "OVP", "单体过压"),
        (1, "UVP", "单体欠压"),
        (2, "Pack OVP", "总压过压"),
        (3, "Pack UVP", "总压欠压"),
        (4, "Chg OTP", "充电过温"),
        (5, "Chg UTP", "充电低温"),
        (6, "Dsg OTP", "放电过温"),
        (7, "Dsg UTP", "放电低温"),
        (8, "Chg OCP", "充电过流"),
        (9, "Dsg OCP", "放电过流"),
        (10, "Short Circuit", "短路保护"),
        (11, "AFE Fault", "前端采样异常"),
        (12, "MOS Lock", "MOS 软件锁定")
    ]

    /// Builds a 7-byte read-only JBD request frame: `DD A5 <cmd> 00 <crcHi> <crcLo> 77`.
    public static func buildReadRequest(command: JBDBMSReadOnlyCommand) -> Data {
        let crc = computeChecksum([command.rawValue, 0x00])
        return Data([
            startByte,
            readModeByte,
            command.rawValue,
            0x00,
            UInt8((crc >> 8) & 0xFF),
            UInt8(crc & 0xFF),
            endByte
        ])
    }

    /// 16-bit two's complement JBD checksum: `(0x10000 - sum(bytes)) & 0xFFFF`.
    public static func computeChecksum(_ bytes: [UInt8]) -> UInt16 {
        var sum: UInt32 = 0
        for byte in bytes {
            sum = (sum &+ UInt32(byte)) & 0xFFFF
        }
        return UInt16((0x10000 &- sum) & 0xFFFF)
    }

    public static func verifyReadRequest(_ data: Data) -> Bool {
        verifyReadRequest([UInt8](data))
    }

    public static func verifyReadRequest(_ bytes: [UInt8]) -> Bool {
        guard bytes.count == requestFrameLength,
              bytes[0] == startByte,
              bytes[1] == readModeByte,
              JBDBMSReadOnlyCommand(rawValue: bytes[2]) != nil,
              bytes[3] == 0x00,
              bytes[6] == endByte else {
            return false
        }
        return computeChecksum([bytes[2], bytes[3]]) == u16BE(bytes, offset: 4)
    }

    public static func verifyResponseFrame(_ data: Data) -> Bool {
        verifyResponseFrame([UInt8](data))
    }

    public static func verifyResponseFrame(_ bytes: [UInt8]) -> Bool {
        guard bytes.count >= minResponseFrameLength,
              bytes[0] == startByte,
              JBDBMSReadOnlyCommand(rawValue: bytes[1]) != nil,
              (bytes[2] == statusOKByte || bytes[2] == statusErrorByte) else {
            return false
        }
        let dataLen = Int(bytes[3])
        let totalLen = dataLen + 7
        guard bytes.count == totalLen, bytes[totalLen - 1] == endByte else {
            return false
        }
        let expectedCRC = computeChecksum(Array(bytes[2..<(4 + dataLen)]))
        let actualCRC = u16BE(bytes, offset: 4 + dataLen)
        return expectedCRC == actualCRC
    }

    public static func decodeProtectionFaults(_ code: UInt16) -> (tags: [String], summary: String?) {
        guard code != 0 else { return ([], nil) }
        var tags: [String] = []
        var labels: [String] = []
        for entry in protectionFlagDescriptions {
            if (code & (UInt16(1) << entry.bit)) != 0 {
                tags.append(entry.code)
                labels.append(entry.label)
            }
        }
        if labels.isEmpty {
            let fallback = String(format: "保护状态 0x%04X", code)
            return ([String(format: "0x%04X", code)], fallback)
        }
        return (tags, labels.joined(separator: " / "))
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

    /// Parses and validates a complete JBD response frame (`0x03`, `0x04`, `0x05`, or `0x80` error reply).
    public static func parseFrame(
        _ data: Data,
        invertCurrentPolarity: Bool = false
    ) -> JBDBMSDecodedFrame? {
        let bytes = [UInt8](data)
        guard verifyResponseFrame(bytes),
              let cmd = JBDBMSReadOnlyCommand(rawValue: bytes[1]) else {
            return nil
        }

        let status = bytes[2]
        let dataLen = Int(bytes[3])
        let rawHex = bytes.map { String(format: "%02X", $0) }.joined(separator: " ")

        if (status & statusErrorByte) != 0 {
            return .commandError(JBDBMSErrorReply(command: cmd, statusByte: status, rawHex: rawHex))
        }

        switch cmd {
        case .basicInfo:
            return decodeBasicInfo(
                bytes,
                dataLen: dataLen,
                invertCurrentPolarity: invertCurrentPolarity,
                rawHex: rawHex
            ).map { .basicInfo($0) }
        case .cellVoltages:
            return decodeCellVoltages(bytes, dataLen: dataLen, rawHex: rawHex)
                .map { .cellVoltages($0) }
        case .hardwareVersion:
            return .hardwareVersion(decodeHardwareVersion(bytes, dataLen: dataLen, rawHex: rawHex))
        }
    }

    private static func decodeBasicInfo(
        _ frame: [UInt8],
        dataLen: Int,
        invertCurrentPolarity: Bool,
        rawHex: String
    ) -> JBDBMSBasicInfoReading? {
        guard dataLen >= minBasicInfoPayloadLength,
              frame.count >= 27 + 3 else {
            return nil
        }
        let payloadEnd = 4 + dataLen

        // High-current /10 scale flag: byte at `27 + 2 * tempCount` bit 7 (`0x80`).
        let tempCount = Int(frame[26])
        let ctrlPos = 27 + tempCount * 2
        let isHighCurrentScale = (ctrlPos < payloadEnd) && ((frame[ctrlPos] & 0x80) != 0)
        let currentDivider: Double = isHighCurrentScale ? 10.0 : 100.0

        let rawVoltage = u16BE(frame, offset: 4)
        let voltageCandidate = Double(rawVoltage) / 100.0
        let packVoltageVolts: Double? = (rawVoltage != 0xFFFF
            && voltageCandidate.isFinite
            && (0.5...200.0).contains(voltageCandidate)) ? voltageCandidate : nil

        let rawCurrentInt16 = i16BE(frame, offset: 6)
        let rawCurrentAmps: Double?
        if rawCurrentInt16 != Int16.min {
            let candidate = Double(rawCurrentInt16) / currentDivider
            if candidate.isFinite && abs(candidate) <= 1000.0 {
                rawCurrentAmps = normalizeZero(candidate)
            } else {
                rawCurrentAmps = nil
            }
        } else {
            rawCurrentAmps = nil
        }

        let dischargeCurrentAmps = applyPolarity(rawCurrentAmps, invertPolarity: invertCurrentPolarity)
        let dischargePowerWatts = computeDischargePower(
            packVoltageVolts: packVoltageVolts,
            dischargeCurrentAmps: dischargeCurrentAmps
        )

        let rawRem = u16BE(frame, offset: 8)
        let remainingCapacityAh: Double? = (rawRem != 0xFFFF)
            ? sanitizeCapacityAh(Double(rawRem) / currentDivider)
            : nil

        let rawDesign = u16BE(frame, offset: 10)
        let designCapacityAh: Double? = (rawDesign != 0xFFFF)
            ? sanitizeCapacityAh(Double(rawDesign) / currentDivider)
            : nil

        let rawCycles = u16BE(frame, offset: 12)
        let cycleCount: Int? = (rawCycles != 0xFFFF) ? Int(rawCycles) : nil

        let rawDate = u16BE(frame, offset: 14)
        let productionDate = decodeProductionDate(rawDate)

        // Balance status: cells 1..16 in bytes 16..17 (BE), cells 17..32 in bytes 18..19 (BE).
        let balanceLow = UInt32(u16BE(frame, offset: 16))
        let balanceHigh = UInt32(u16BE(frame, offset: 18))
        let balanceMask: UInt32 = balanceLow | (balanceHigh << 16)
        let balancingActive = balanceMask != 0

        let protectionCode = u16BE(frame, offset: 20)
        let decodedFaults = decodeProtectionFaults(protectionCode)

        let swRaw = frame[22]
        let softwareVersion = "\(swRaw >> 4).\(swRaw & 0x0F)"

        let rawSoc = frame[23]
        let socPercent: Double? = rawSoc <= 100 ? Double(rawSoc) : nil

        let fetByte = frame[24]
        let chargeMosfetOn = (fetByte & 0x01) != 0
        let dischargeMosfetOn = (fetByte & 0x02) != 0

        let rawCellCount = Int(frame[25])
        let cellCount: Int? = (1...32).contains(rawCellCount) ? rawCellCount : nil

        var temps: [Double] = []
        let cappedTempCount = min(tempCount, 8)
        temps.reserveCapacity(cappedTempCount)
        for i in 0..<cappedTempCount {
            let pos = 27 + i * 2
            guard pos + 2 <= payloadEnd else { break }
            let raw = u16BE(frame, offset: pos)
            guard raw > 0 && raw != 0xFFFF else { continue }
            let tempC = (Double(raw) - 2731.0) / 10.0
            if tempC.isFinite && (-45.0...130.0).contains(tempC) {
                temps.append(tempC)
            }
        }

        return JBDBMSBasicInfoReading(
            packVoltageVolts: packVoltageVolts,
            rawCurrentAmps: rawCurrentAmps,
            dischargeCurrentAmps: dischargeCurrentAmps,
            dischargePowerWatts: dischargePowerWatts,
            remainingCapacityAh: remainingCapacityAh,
            designCapacityAh: designCapacityAh,
            cycleCount: cycleCount,
            productionDate: productionDate,
            balanceMask: balanceMask,
            balancingActive: balancingActive,
            protectionCode: protectionCode,
            activeFaults: decodedFaults.tags,
            faultSummary: decodedFaults.summary,
            softwareVersion: softwareVersion,
            socPercent: socPercent,
            chargeMosfetOn: chargeMosfetOn,
            dischargeMosfetOn: dischargeMosfetOn,
            cellCount: cellCount,
            tempSensorCount: tempCount,
            temperaturesC: temps,
            isHighCurrentScale: isHighCurrentScale,
            rawHex: rawHex
        )
    }

    private static func decodeCellVoltages(
        _ frame: [UInt8],
        dataLen: Int,
        rawHex: String
    ) -> JBDBMSCellVoltagesReading? {
        guard dataLen >= 2, dataLen % 2 == 0 else { return nil }
        let count = min(32, dataLen / 2)
        var cells: [Double] = []
        cells.reserveCapacity(count)

        var minMv: Int?
        var maxMv: Int?
        var minIdx: Int?
        var maxIdx: Int?

        for i in 0..<count {
            let mv = Int(u16BE(frame, offset: 4 + i * 2))
            guard (500...5500).contains(mv) else { continue }
            let volts = Double(mv) * 0.001
            guard volts.isFinite else { continue }
            cells.append(volts)
            let cellNumber = i + 1
            if let curMin = minMv {
                if mv < curMin {
                    minMv = mv
                    minIdx = cellNumber
                }
            } else {
                minMv = mv
                minIdx = cellNumber
            }
            if let curMax = maxMv {
                if mv > curMax {
                    maxMv = mv
                    maxIdx = cellNumber
                }
            } else {
                maxMv = mv
                maxIdx = cellNumber
            }
        }

        guard !cells.isEmpty else { return nil }
        let mean = cells.reduce(0.0, +) / Double(cells.count)
        let avgVolts = mean.isFinite ? mean : nil
        let deltaMv: Int?
        if let minMv, let maxMv, maxMv >= minMv {
            deltaMv = maxMv - minMv
        } else {
            deltaMv = nil
        }

        return JBDBMSCellVoltagesReading(
            cellVoltagesVolts: cells,
            minCellVoltageVolts: minMv.map { Double($0) * 0.001 },
            maxCellVoltageVolts: maxMv.map { Double($0) * 0.001 },
            minCellIndex: minIdx,
            maxCellIndex: maxIdx,
            averageCellVoltageVolts: avgVolts,
            deltaCellMillivolts: deltaMv,
            rawHex: rawHex
        )
    }

    private static func decodeHardwareVersion(
        _ frame: [UInt8],
        dataLen: Int,
        rawHex: String
    ) -> JBDBMSHardwareVersionReading {
        guard dataLen > 0, 4 + dataLen <= frame.count else {
            return JBDBMSHardwareVersionReading(hardwareModel: "", rawHex: rawHex)
        }
        let slice = Array(frame[4..<(4 + dataLen)])
        let ascii = extractPrintableASCII(slice)
        return JBDBMSHardwareVersionReading(hardwareModel: ascii, rawHex: rawHex)
    }

    private static func decodeProductionDate(_ raw: UInt16) -> String? {
        guard raw != 0, raw != 0xFFFF else { return nil }
        let day = Int(raw & 0x1F)
        let month = Int((raw >> 5) & 0x0F)
        let year = 2000 + Int(raw >> 9)
        guard (1...12).contains(month), (1...31).contains(day), (2000...2127).contains(year) else {
            return nil
        }
        return String(format: "%04d-%02d-%02d", year, month, day)
    }

    private static func extractPrintableASCII(_ bytes: [UInt8]) -> String {
        var filtered: [UInt8] = []
        filtered.reserveCapacity(bytes.count)
        for byte in bytes {
            if byte == 0x00 {
                break
            }
            if byte >= 0x20 && byte <= 0x7E {
                filtered.append(byte)
            }
        }
        return String(decoding: filtered, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Converts JBD wire current (`+` charging, `-` discharging) into ERideKit observation polarity
    /// (`+` discharging, `-` charging; inverted if `invertPolarity == true`).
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

    private static func normalizeZero(_ value: Double) -> Double {
        value == 0.0 ? 0.0 : value
    }

    private static func sanitizeCapacityAh(_ ah: Double) -> Double? {
        (ah.isFinite && (0.0...10_000.0).contains(ah)) ? ah : nil
    }

    public static func u16BE(_ bytes: [UInt8], offset: Int) -> UInt16 {
        guard offset >= 0, offset + 1 < bytes.count else { return 0 }
        return (UInt16(bytes[offset]) << 8) | UInt16(bytes[offset + 1])
    }

    public static func i16BE(_ bytes: [UInt8], offset: Int) -> Int16 {
        Int16(bitPattern: u16BE(bytes, offset: offset))
    }

    public static func u32BE(_ bytes: [UInt8], offset: Int) -> UInt32 {
        guard offset >= 0, offset + 3 < bytes.count else { return 0 }
        return (UInt32(bytes[offset]) << 24)
            | (UInt32(bytes[offset + 1]) << 16)
            | (UInt32(bytes[offset + 2]) << 8)
            | UInt32(bytes[offset + 3])
    }
}

/// Bounded pure `[UInt8]` JBD BMS BLE MTU frame accumulator.
/// Handles 20-byte BLE splits, echoed read requests, `0x80` error replies, and noisy-byte resync.
public struct JBDBMSFrameAccumulator: Sendable {
    private var buffer: [UInt8] = []
    public private(set) var validFrames: Int = 0
    public private(set) var checksumErrors: Int = 0
    public private(set) var errorStatusFrames: Int = 0
    public private(set) var droppedBytes: Int = 0
    private let maxBufferSize = 2048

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
            if buffer[0] != JBDBMSProtocol.startByte {
                if let idx = buffer.firstIndex(of: JBDBMSProtocol.startByte) {
                    buffer.removeFirst(idx)
                    droppedBytes += idx
                } else {
                    droppedBytes += buffer.count
                    buffer.removeAll(keepingCapacity: true)
                    break
                }
            }

            guard buffer.count >= 4 else { break }

            let b1 = buffer[1]
            let b2 = buffer[2]
            let b3 = buffer[3]

            // Skip echoed 7-byte read requests cleanly without counting checksum errors.
            if b1 == JBDBMSProtocol.readModeByte,
               JBDBMSReadOnlyCommand(rawValue: b2) != nil,
               b3 == 0x00 {
                guard buffer.count >= JBDBMSProtocol.requestFrameLength else { break }
                let echoCandidate = Array(buffer[0..<JBDBMSProtocol.requestFrameLength])
                if JBDBMSProtocol.verifyReadRequest(echoCandidate) {
                    buffer.removeFirst(JBDBMSProtocol.requestFrameLength)
                    continue
                }
                buffer.removeFirst(1)
                droppedBytes += 1
                continue
            }

            guard let cmd = JBDBMSReadOnlyCommand(rawValue: b1),
                  (b2 == JBDBMSProtocol.statusOKByte || b2 == JBDBMSProtocol.statusErrorByte) else {
                buffer.removeFirst(1)
                droppedBytes += 1
                continue
            }

            let dataLen = Int(b3)
            if b2 == JBDBMSProtocol.statusOKByte {
                if cmd == .basicInfo && dataLen < JBDBMSProtocol.minBasicInfoPayloadLength {
                    buffer.removeFirst(1)
                    droppedBytes += 1
                    continue
                }
                if cmd == .cellVoltages && (dataLen < 2 || dataLen % 2 != 0 || dataLen > 128) {
                    buffer.removeFirst(1)
                    droppedBytes += 1
                    continue
                }
            } else if dataLen > 64 {
                buffer.removeFirst(1)
                droppedBytes += 1
                continue
            }

            let totalLen = dataLen + 7
            guard buffer.count >= totalLen else { break }

            let candidate = Array(buffer[0..<totalLen])
            if candidate[totalLen - 1] != JBDBMSProtocol.endByte {
                checksumErrors += 1
                droppedBytes += 1
                buffer.removeFirst(1)
                continue
            }

            let expectedCRC = JBDBMSProtocol.computeChecksum(Array(candidate[2..<(4 + dataLen)]))
            let actualCRC = JBDBMSProtocol.u16BE(candidate, offset: 4 + dataLen)
            if expectedCRC != actualCRC {
                checksumErrors += 1
                droppedBytes += 1
                buffer.removeFirst(1)
                continue
            }

            buffer.removeFirst(totalLen)
            validFrames += 1
            if (b2 & JBDBMSProtocol.statusErrorByte) != 0 {
                errorStatusFrames += 1
            }
            frames.append(Data(candidate))
        }

        return frames
    }
}

/// Fail-closed outbound command guard policy for `PluginBatteryJBDBMS`.
/// Permits ONLY 7-byte read-only `0x03`/`0x04`/`0x05` requests under `.readOnlyTelemetry`.
public struct JBDBMSCommandGuardPolicy: CommandGuardPolicy, Equatable, Sendable {
    public let policyID: String = "guard.battery.jbd_bms"

    public init() {}

    public func validateOutbound(_ frame: Data, permission: BLELinkPermission) -> CommandValidationResult {
        guard permission == .readOnlyTelemetry else {
            return .rejected(reason: "JBD BMS commands are permitted only under readOnlyTelemetry")
        }
        let bytes = [UInt8](frame)
        guard bytes.count == JBDBMSProtocol.requestFrameLength else {
            return .rejected(reason: "JBD BMS read command must be 7 bytes (got \(bytes.count)B)")
        }
        guard bytes[0] == JBDBMSProtocol.startByte else {
            return .rejected(reason: String(format: "Invalid JBD start byte 0x%02X", bytes[0]))
        }
        guard bytes[1] == JBDBMSProtocol.readModeByte else {
            return .rejected(reason: String(format: "Blocked non-read JBD mode byte 0x%02X", bytes[1]))
        }
        guard JBDBMSReadOnlyCommand(rawValue: bytes[2]) != nil else {
            return .rejected(reason: String(format: "Blocked non-whitelisted JBD command 0x%02X", bytes[2]))
        }
        guard bytes[3] == 0x00 else {
            return .rejected(reason: String(format: "JBD read command must have zero payload length (got 0x%02X)", bytes[3]))
        }
        guard bytes[6] == JBDBMSProtocol.endByte else {
            return .rejected(reason: String(format: "Invalid JBD trailer byte 0x%02X", bytes[6]))
        }
        let expectedCRC = JBDBMSProtocol.computeChecksum([bytes[2], bytes[3]])
        let actualCRC = JBDBMSProtocol.u16BE(bytes, offset: 4)
        guard expectedCRC == actualCRC else {
            return .rejected(reason: String(format: "Invalid JBD checksum 0x%04X (expected 0x%04X)", actualCRC, expectedCRC))
        }
        return .allowed
    }
}
