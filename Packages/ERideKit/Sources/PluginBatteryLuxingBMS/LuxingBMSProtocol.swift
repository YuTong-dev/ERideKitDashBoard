// SPDX-License-Identifier: GPL-3.0-or-later
// Clean-room LuXing (陆行) EM02 / EM2APP Modbus-RTU FC03 BLE wire codec,
// pending-aware `[UInt8]` accumulator, and fail-closed command guard.
// Protocol layout follows the MIT-licensed `lswlc33/maibms` (`LuXingProtocol`) read-only specification.

import ERideDomain
import Foundation

/// Strictly read-only Modbus RTU FC `0x03` register blocks supported by LuXing EM02 / EM2APP.
public enum LuxingBMSReadOnlyCommand: String, CaseIterable, Equatable, Sendable {
    case info
    case realtime
    case relay
    case cycles

    public var startAddress: UInt16 {
        switch self {
        case .info: return LuxingBMSProtocol.infoStartAddr
        case .realtime: return LuxingBMSProtocol.realtimeStartAddr
        case .relay: return LuxingBMSProtocol.relayStartAddr
        case .cycles: return LuxingBMSProtocol.cyclesStartAddr
        }
    }

    public var registerCount: UInt16 {
        switch self {
        case .info: return LuxingBMSProtocol.infoRegCount
        case .realtime: return LuxingBMSProtocol.realtimeRegCount
        case .relay: return LuxingBMSProtocol.relayRegCount
        case .cycles: return LuxingBMSProtocol.cyclesRegCount
        }
    }

    public var expectedByteCount: Int {
        switch self {
        case .info: return LuxingBMSProtocol.infoByteCount
        case .realtime: return LuxingBMSProtocol.realtimeByteCount
        case .relay: return LuxingBMSProtocol.relayByteCount
        case .cycles: return LuxingBMSProtocol.cyclesByteCount
        }
    }

    public var commandData: Data {
        switch self {
        case .info: return LuxingBMSProtocol.infoCommand
        case .realtime: return LuxingBMSProtocol.realtimeCommand
        case .relay: return LuxingBMSProtocol.relayCommand
        case .cycles: return LuxingBMSProtocol.cyclesCommand
        }
    }
}

/// Decoded realtime block (`0x0FFC` x54 regs, 108B payload).
///
/// Polarity Convention:
/// - `rawCurrentAmps`: EM02 hardware wire polarity (`+` = discharging, `-` = charging/regen).
/// - `dischargeCurrentAmps` / `dischargePowerWatts`: ERideKit `TelemetryObservation` polarity
///   (`+` = discharging/propulsion, `-` = charging/regen), inverted only when `invertCurrentPolarity == true`.
public struct LuxingBMSRealtimeReading: Equatable, Sendable {
    public var cellCount: Int?
    public var cellVoltagesVolts: [Double]
    public var explicitMinCellVoltageVolts: Double?
    public var explicitMaxCellVoltageVolts: Double?
    public var minCellVoltageVolts: Double?
    public var maxCellVoltageVolts: Double?
    public var deltaCellMillivolts: Int?
    public var packVoltageVolts: Double?
    public var rawCurrentAmps: Double?
    public var dischargeCurrentAmps: Double?
    public var dischargePowerWatts: Double?
    public var socPercent: Double?
    public var designCapacityAh: Double?
    public var remainingCapacityAh: Double?
    public var cellTemperaturesC: [Double]
    public var mosfetTempC: Double?
    public var hasPlausibleVoltage: Bool
    public var hasLiveElectricalReading: Bool
    public var rawHex: String

    public init(
        cellCount: Int? = nil, cellVoltagesVolts: [Double] = [],
        explicitMinCellVoltageVolts: Double? = nil, explicitMaxCellVoltageVolts: Double? = nil,
        minCellVoltageVolts: Double? = nil, maxCellVoltageVolts: Double? = nil, deltaCellMillivolts: Int? = nil,
        packVoltageVolts: Double? = nil, rawCurrentAmps: Double? = nil,
        dischargeCurrentAmps: Double? = nil, dischargePowerWatts: Double? = nil,
        socPercent: Double? = nil, designCapacityAh: Double? = nil, remainingCapacityAh: Double? = nil,
        cellTemperaturesC: [Double] = [], mosfetTempC: Double? = nil,
        hasPlausibleVoltage: Bool = false, hasLiveElectricalReading: Bool = false, rawHex: String = ""
    ) {
        self.cellCount = cellCount; self.cellVoltagesVolts = cellVoltagesVolts
        self.explicitMinCellVoltageVolts = explicitMinCellVoltageVolts
        self.explicitMaxCellVoltageVolts = explicitMaxCellVoltageVolts
        self.minCellVoltageVolts = minCellVoltageVolts; self.maxCellVoltageVolts = maxCellVoltageVolts
        self.deltaCellMillivolts = deltaCellMillivolts; self.packVoltageVolts = packVoltageVolts
        self.rawCurrentAmps = rawCurrentAmps; self.dischargeCurrentAmps = dischargeCurrentAmps
        self.dischargePowerWatts = dischargePowerWatts; self.socPercent = socPercent
        self.designCapacityAh = designCapacityAh; self.remainingCapacityAh = remainingCapacityAh
        self.cellTemperaturesC = cellTemperaturesC; self.mosfetTempC = mosfetTempC
        self.hasPlausibleVoltage = hasPlausibleVoltage
        self.hasLiveElectricalReading = hasLiveElectricalReading; self.rawHex = rawHex
    }
}

/// Decoded relay metadata block (`0x1068` x45 regs, 90B payload).
/// Note: Relayed board voltage at `d[18..21]` is deliberately excluded and never merged into pack voltage.
public struct LuxingBMSRelayReading: Equatable, Sendable {
    public var brandCode: UInt8
    public var brandName: String?
    public var relayName: String?
    public var rawHex: String

    public init(brandCode: UInt8 = 0, brandName: String? = nil, relayName: String? = nil, rawHex: String = "") {
        self.brandCode = brandCode; self.brandName = brandName; self.relayName = relayName; self.rawHex = rawHex
    }
}

/// Decoded charge cycles metadata block (`0x1038` x48 regs, 96B payload).
public struct LuxingBMSCyclesReading: Equatable, Sendable {
    public var cycleCount: Int?
    public var rawHex: String

    public init(cycleCount: Int? = nil, rawHex: String = "") {
        self.cycleCount = cycleCount
        self.rawHex = rawHex
    }
}

/// Unified decoded LuXing Modbus RTU response frame.
public enum LuxingBMSDecodedFrame: Equatable, Sendable {
    case realtime(LuxingBMSRealtimeReading)
    case relay(LuxingBMSRelayReading)
    case cycles(LuxingBMSCyclesReading)
    case info(byteCount: Int)
    case modbusException(code: UInt8)
}

/// Pure `[UInt8]`-backed LuXing EM02 / EM2APP Modbus RTU wire protocol codec and helpers.
public enum LuxingBMSProtocol {
    public static let serviceUUIDString = "0000FFE0-0000-1000-8000-00805F9B34FB"
    public static let notifyCharacteristicUUIDString = "0000FFE1-0000-1000-8000-00805F9B34FB"
    public static let writeCharacteristicUUIDString = "0000FFE2-0000-1000-8000-00805F9B34FB"
    public static let fallbackWriteCharacteristicUUIDString = "0000FFE1-0000-1000-8000-00805F9B34FB"

    public static let excludedNordicNUSServiceUUID = "6E400001-B5A3-F393-E0A9-E50E24DCCA9E"
    public static let excludedNinebotNUSServiceUUID = "6E400001-0000-0000-006E-696E65626F74"

    public static let defaultSlaveID: UInt8 = 0x01
    public static let functionReadHoldingRegisters: UInt8 = 0x03
    public static let functionReadHoldingException: UInt8 = 0x83
    public static let requestFrameLength: Int = 8
    public static let exceptionFrameLength: Int = 5

    // Register blocks (start address, register count, expected response byteCount).
    public static let infoStartAddr: UInt16 = 0x0FA0
    public static let infoRegCount: UInt16 = 89
    public static let infoByteCount: Int = 178

    public static let realtimeStartAddr: UInt16 = 0x0FFC
    public static let realtimeRegCount: UInt16 = 54
    public static let realtimeByteCount: Int = 108

    public static let relayStartAddr: UInt16 = 0x1068
    public static let relayRegCount: UInt16 = 45
    public static let relayByteCount: Int = 90

    public static let cyclesStartAddr: UInt16 = 0x1038
    public static let cyclesRegCount: UInt16 = 48
    public static let cyclesByteCount: Int = 96

    public static let infoCommandBytes: [UInt8] = buildReadCommandBytes(
        startAddr: infoStartAddr,
        regCount: infoRegCount
    )
    public static let realtimeCommandBytes: [UInt8] = buildReadCommandBytes(
        startAddr: realtimeStartAddr,
        regCount: realtimeRegCount
    )
    public static let relayCommandBytes: [UInt8] = buildReadCommandBytes(
        startAddr: relayStartAddr,
        regCount: relayRegCount
    )
    public static let cyclesCommandBytes: [UInt8] = buildReadCommandBytes(
        startAddr: cyclesStartAddr,
        regCount: cyclesRegCount
    )

    /// `01 03 0F A0 00 59 86 C6`
    public static let infoCommand: Data = Data(infoCommandBytes)
    /// `01 03 0F FC 00 36 06 F8`
    public static let realtimeCommand: Data = Data(realtimeCommandBytes)
    /// `01 03 10 68 00 2D 00 CB`
    public static let relayCommand: Data = Data(relayCommandBytes)
    /// `01 03 10 38 00 30 C0 D3`
    public static let cyclesCommand: Data = Data(cyclesCommandBytes)

    public static let allPermittedCommandBytes: [[UInt8]] = [
        infoCommandBytes,
        realtimeCommandBytes,
        relayCommandBytes,
        cyclesCommandBytes
    ]

    public static let allPermittedCommands: [Data] = [
        infoCommand,
        realtimeCommand,
        relayCommand,
        cyclesCommand
    ]

    /// Strictly read-only Modbus RTU function code `0x03` (Read Holding Registers) request builder.
    private static func buildReadCommandBytes(startAddr: UInt16, regCount: UInt16) -> [UInt8] {
        var frame: [UInt8] = [
            defaultSlaveID,
            functionReadHoldingRegisters,
            UInt8((startAddr >> 8) & 0xFF),
            UInt8(startAddr & 0xFF),
            UInt8((regCount >> 8) & 0xFF),
            UInt8(regCount & 0xFF)
        ]
        let crc = crc16Modbus(frame)
        frame.append(UInt8(crc & 0xFF))
        frame.append(UInt8((crc >> 8) & 0xFF))
        return frame
    }

    /// Byte-exact read-only whitelist verifying `data` matches one of the four FC03 commands.
    public static func isPermittedReadOnlyCommand(_ data: Data) -> Bool {
        isPermittedReadOnlyCommand([UInt8](data))
    }

    public static func isPermittedReadOnlyCommand(_ bytes: [UInt8]) -> Bool {
        guard bytes.count == requestFrameLength else { return false }
        return allPermittedCommandBytes.contains(bytes)
    }

    public static func isKnownResponseByteCount(_ byteCount: Int) -> Bool {
        byteCount == infoByteCount
            || byteCount == realtimeByteCount
            || byteCount == relayByteCount
            || byteCount == cyclesByteCount
    }

    /// Best-effort LuXing EM02 / EM2APP BLE name prefix matcher.
    /// Explicitly excludes `CJ01` which shares the `FFE0` bridge with an incompatible register map.
    public static func looksLikeLuxingDeviceName(_ rawName: String) -> Bool {
        let upper = rawName.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if upper.hasPrefix("CJ01") { return false }
        return upper.hasPrefix("EM2APP") || upper.hasPrefix("EM02")
    }

    /// Returns `true` for known incompatible `CJ01` devices.
    public static func isExcludedDeviceName(_ rawName: String) -> Bool {
        rawName.trimmingCharacters(in: .whitespacesAndNewlines).uppercased().hasPrefix("CJ01")
    }

    /// Maps LuXing's relayed BMS vendor code (`d[50]` in the 90B relay block) to its Chinese brand label.
    public static func relayBrandName(for code: UInt8) -> String? {
        relayBrandTable[code]
    }

    private static let relayBrandTable: [UInt8: String] = [
        1: "彦阳", 2: "蚂蚁", 3: "嘉佰达", 4: "极空", 5: "超力源", 6: "达锂",
        7: "小哈", 8: "陆行电量计", 9: "蓝宝", 10: "蓝宝（带天线）", 11: "黑蛇精灵", 12: "明唐",
        13: "小哈换电", 14: "电岭", 15: "锋锐", 16: "比亚迪", 17: "亿纬", 18: "超威",
        19: "天能", 20: "闪充", 21: "佰铭城", 22: "黄金锂电", 23: "华集源", 24: "弗铭",
        25: "星恒", 26: "新途", 28: "优旦", 29: "中船海为", 30: "克林", 31: "乐充",
        32: "澄芯", 33: "新能安", 34: "美顺"
    ]

    /// Temperature register encoding: signed `Int8 - 40`.
    /// `0x00` and `0xFF` are unconnected/invalid sentinels; negative `Int8` (`0x80...0xFE`)
    /// produces values below `-39°C` and is strictly rejected (clamp `-39...87°C`).
    public static func decodeOffsetTemp(_ raw: UInt8) -> Double? {
        guard raw != 0x00 && raw != 0xFF else { return nil }
        let celsius = Int(Int8(bitPattern: raw)) - 40
        guard celsius >= -39 && celsius <= 87 else { return nil }
        return Double(celsius)
    }

    /// CRC-16/MODBUS (`init = 0xFFFF`, reflected polynomial `0xA001`).
    public static func crc16Modbus(_ bytes: [UInt8]) -> UInt16 {
        var crc: UInt16 = 0xFFFF
        for byte in bytes {
            crc ^= UInt16(byte)
            for _ in 0..<8 {
                crc = (crc & 0x0001) != 0 ? ((crc >> 1) ^ 0xA001) : (crc >> 1)
            }
        }
        return crc
    }

    public static func verifyModbusResponse(_ data: Data) -> Bool {
        verifyModbusResponse([UInt8](data))
    }

    public static func verifyModbusResponse(_ bytes: [UInt8]) -> Bool {
        guard bytes.count >= exceptionFrameLength, bytes[0] == defaultSlaveID else {
            return false
        }
        if bytes[1] == functionReadHoldingException {
            guard bytes.count == exceptionFrameLength else { return false }
            return crc16Modbus(Array(bytes[0..<3])) == u16LE(bytes, offset: 3)
        }
        guard bytes[1] == functionReadHoldingRegisters else { return false }
        let byteCount = Int(bytes[2])
        guard isKnownResponseByteCount(byteCount), bytes.count == byteCount + 5 else {
            return false
        }
        return crc16Modbus(Array(bytes[0..<(byteCount + 3)])) == u16LE(bytes, offset: byteCount + 3)
    }

    /// Parses a complete validated LuXing Modbus RTU response (FC `0x03` or exception `0x83`).
    public static func parseFrame(
        _ data: Data,
        invertCurrentPolarity: Bool = false
    ) -> LuxingBMSDecodedFrame? {
        let bytes = [UInt8](data)
        guard verifyModbusResponse(bytes) else { return nil }

        if bytes[1] == functionReadHoldingException {
            return .modbusException(code: bytes[2])
        }

        let byteCount = Int(bytes[2])
        let payload = Array(bytes[3..<(3 + byteCount)])
        let hex = hexString(of: bytes)

        switch byteCount {
        case realtimeByteCount:
            return decodeRealtime(
                payload,
                invertCurrentPolarity: invertCurrentPolarity,
                rawHex: hex
            ).map { .realtime($0) }
        case relayByteCount:
            return .relay(decodeRelay(payload, rawHex: hex))
        case cyclesByteCount:
            return .cycles(decodeCycles(payload, rawHex: hex))
        case infoByteCount:
            return .info(byteCount: byteCount)
        default:
            return nil
        }
    }

    /// Applies ERideKit polarity (`+` discharge / `-` charge) to hardware discharge-positive EM02 current.
    public static func applyPolarity(_ rawAmps: Double?, invertPolarity: Bool) -> Double? {
        rawAmps.map { normalizeZero(invertPolarity ? -$0 : $0) }
    }

    public static func computeDischargePower(
        packVoltageVolts: Double?,
        dischargeCurrentAmps: Double?
    ) -> Double? {
        guard let v = packVoltageVolts, let i = dischargeCurrentAmps else { return nil }
        let p = v * i
        return p.isFinite ? normalizeZero(p) : nil
    }

    public static func hexString(of data: Data) -> String {
        hexString(of: [UInt8](data))
    }

    public static func hexString(of bytes: [UInt8]) -> String {
        bytes.map { String(format: "%02X", $0) }.joined(separator: " ")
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

    public static func u16LE(_ bytes: [UInt8], offset: Int) -> UInt16 {
        UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
    }

    public static func u32LE(_ bytes: [UInt8], offset: Int) -> UInt32 {
        UInt32(bytes[offset])
            | (UInt32(bytes[offset + 1]) << 8)
            | (UInt32(bytes[offset + 2]) << 16)
            | (UInt32(bytes[offset + 3]) << 24)
    }

    public static func i32LE(_ bytes: [UInt8], offset: Int) -> Int32 {
        Int32(bitPattern: u32LE(bytes, offset: offset))
    }

    // MARK: - Block Decoders

    private static func decodeRealtime(
        _ d: [UInt8],
        invertCurrentPolarity: Bool,
        rawHex: String
    ) -> LuxingBMSRealtimeReading? {
        guard d.count >= realtimeByteCount else { return nil }

        let rawCellCount = Int(d[0])
        guard rawCellCount <= 30 else { return nil }
        let mosSensorCount = Int(d[2])
        let balaSensorCount = Int(d[4])
        let ntcCount = Int(d[7])
        guard mosSensorCount <= 8 && balaSensorCount <= 8 && ntcCount <= 16 else { return nil }

        var mosCandidates: [Double] = []
        if mosSensorCount > 0, let mosC = decodeOffsetTemp(d[3]) {
            mosCandidates.append(mosC)
        }
        if balaSensorCount > 0, let balaC = decodeOffsetTemp(d[5]) {
            mosCandidates.append(balaC)
        }
        let mosTemp = mosCandidates.max()

        var cellTemps: [Double] = []
        let clampedNtc = min(ntcCount, 8)
        for idx in 0..<clampedNtc {
            if let tempC = decodeOffsetTemp(d[8 + idx]) {
                cellTemps.append(tempC)
            }
        }

        let rawVoltageMv = u32LE(d, offset: 22)
        let packVoltageVolts: Double?
        if rawVoltageMv == 0xFFFF_FFFF || rawVoltageMv == 0 || rawVoltageMv > 650_000 {
            packVoltageVolts = nil
        } else {
            packVoltageVolts = Double(rawVoltageMv) / 1000.0
        }

        let rawCurrentCentiA = i32LE(d, offset: 26)
        let rawCurrentAmps: Double?
        if rawCurrentCentiA == Int32.max
            || rawCurrentCentiA == Int32.min
            || abs(Int64(rawCurrentCentiA)) > 1_000_000 {
            rawCurrentAmps = nil
        } else if rawCurrentCentiA == 0 {
            rawCurrentAmps = 0.0
        } else {
            rawCurrentAmps = normalizeZero(Double(rawCurrentCentiA) / 100.0)
        }

        let dischargeCurrentAmps = applyPolarity(rawCurrentAmps, invertPolarity: invertCurrentPolarity)
        let dischargePowerWatts = computeDischargePower(
            packVoltageVolts: packVoltageVolts,
            dischargeCurrentAmps: dischargeCurrentAmps
        )

        var cells: [Double] = []
        cells.reserveCapacity(rawCellCount)
        for idx in 0..<rawCellCount {
            let mv = u16LE(d, offset: 30 + idx * 2)
            if mv >= 501 && mv <= 5499 {
                cells.append(Double(mv) / 1000.0)
            }
        }

        let rawMaxCellMv = u16LE(d, offset: 92)
        let rawMinCellMv = u16LE(d, offset: 94)
        let rawMaxValid = (501...5499).contains(rawMaxCellMv)
        let rawMinValid = (501...5499).contains(rawMinCellMv)
        let explicitConsistent = !(rawMinValid && rawMaxValid && rawMinCellMv > rawMaxCellMv)
        let explicitMaxVolts: Double? = (explicitConsistent && rawMaxValid) ? (Double(rawMaxCellMv) / 1000.0) : nil
        let explicitMinVolts: Double? = (explicitConsistent && rawMinValid) ? (Double(rawMinCellMv) / 1000.0) : nil

        var minCellVolts = cells.min()
        var maxCellVolts = cells.max()
        if let explicitMin = explicitMinVolts {
            minCellVolts = minCellVolts.map { min($0, explicitMin) } ?? explicitMin
        }
        if let explicitMax = explicitMaxVolts {
            maxCellVolts = maxCellVolts.map { max($0, explicitMax) } ?? explicitMax
        }

        let deltaCellMillivolts: Int?
        if let lo = minCellVolts, let hi = maxCellVolts, hi >= lo {
            let diffMv = (hi - lo) * 1000.0
            deltaCellMillivolts = diffMv.isFinite ? max(0, Int(diffMv.rounded())) : nil
        } else {
            deltaCellMillivolts = nil
        }

        let rawDesignDeciAh = u16LE(d, offset: 102)
        let designCapacityAh: Double?
        if rawDesignDeciAh == 0xFFFF || rawDesignDeciAh == 0 {
            designCapacityAh = nil
        } else {
            let ah = Double(rawDesignDeciAh) / 10.0
            designCapacityAh = (ah <= 2000.0) ? ah : nil
        }

        let socRaw = Int(d[106])
        let socPercent: Double? = (socRaw <= 100) ? Double(socRaw) : nil

        let remainingCapacityAh: Double?
        if let design = designCapacityAh, let soc = socPercent {
            let rem = design * soc / 100.0
            remainingCapacityAh = rem.isFinite ? rem : nil
        } else {
            remainingCapacityAh = nil
        }

        let hasPlausibleVoltage = (packVoltageVolts ?? 0.0) >= 5.0
        let hasLiveElectricalReading = packVoltageVolts != nil
            || !cells.isEmpty
            || explicitMinVolts != nil
            || explicitMaxVolts != nil
            || (rawCurrentAmps != nil && rawCurrentAmps != 0.0)
            || (socPercent != nil && socPercent != 0.0)

        return LuxingBMSRealtimeReading(
            cellCount: (1...30).contains(rawCellCount) ? rawCellCount : nil,
            cellVoltagesVolts: cells,
            explicitMinCellVoltageVolts: explicitMinVolts,
            explicitMaxCellVoltageVolts: explicitMaxVolts,
            minCellVoltageVolts: minCellVolts,
            maxCellVoltageVolts: maxCellVolts,
            deltaCellMillivolts: deltaCellMillivolts,
            packVoltageVolts: packVoltageVolts,
            rawCurrentAmps: rawCurrentAmps,
            dischargeCurrentAmps: dischargeCurrentAmps,
            dischargePowerWatts: dischargePowerWatts,
            socPercent: socPercent,
            designCapacityAh: designCapacityAh,
            remainingCapacityAh: remainingCapacityAh,
            cellTemperaturesC: cellTemps,
            mosfetTempC: mosTemp,
            hasPlausibleVoltage: hasPlausibleVoltage,
            hasLiveElectricalReading: hasLiveElectricalReading,
            rawHex: rawHex
        )
    }

    private static func decodeRelay(_ d: [UInt8], rawHex: String) -> LuxingBMSRelayReading {
        // d[18..21] is the relayed board's own voltage — deliberately ignored so it never merges
        // into the metering module's pack voltage.
        let brandCode = d[50]
        let brandName = relayBrandName(for: brandCode)
        let ascii = extractASCII(Array(d[51..<84]))
        return LuxingBMSRelayReading(
            brandCode: brandCode,
            brandName: brandName,
            relayName: ascii.isEmpty ? nil : ascii,
            rawHex: rawHex
        )
    }

    private static func decodeCycles(_ d: [UInt8], rawHex: String) -> LuxingBMSCyclesReading {
        let rawCycles = Int(u16LE(d, offset: 0))
        let cycleCount: Int? = (rawCycles <= 65_534) ? rawCycles : nil
        return LuxingBMSCyclesReading(cycleCount: cycleCount, rawHex: rawHex)
    }

    private static func extractASCII(_ bytes: [UInt8]) -> String {
        var chars: [Character] = []
        for byte in bytes {
            if byte == 0x00 {
                break
            }
            if (0x20...0x7E).contains(byte) {
                chars.append(Character(UnicodeScalar(byte)))
            }
        }
        return String(chars).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func normalizeZero(_ value: Double) -> Double {
        value == 0.0 ? 0.0 : value
    }
}

/// Bounded pure `[UInt8]`-backed LuXing Modbus RTU BLE MTU frame accumulator.
/// Supports 20B MTU fragmentation, pending-aware embedded-frame resync, Modbus `0x83` exceptions,
/// echoed FC03 request skipping, and non-zero `startIndex` `Data` slices.
public struct LuxingBMSFrameAccumulator: Sendable {
    private var buffer: [UInt8] = []
    public private(set) var validFrames: Int = 0
    public private(set) var exceptionFrames: Int = 0
    public private(set) var checksumErrors: Int = 0
    public private(set) var droppedBytes: Int = 0

    private let maxIngressBufferSize = 4096
    private let maxRetainedBufferSize = 1024
    private let retainedTailOnTrim = 256

    public init() {}

    public var bufferedByteCount: Int {
        buffer.count
    }

    public mutating func reset() {
        buffer.removeAll(keepingCapacity: true)
    }

    public mutating func feed(_ chunk: Data, expectedByteCount: Int? = nil) -> [Data] {
        let incoming = [UInt8](chunk)
        guard !incoming.isEmpty else { return [] }

        buffer.append(contentsOf: incoming)
        if buffer.count > maxIngressBufferSize {
            let overflow = buffer.count - maxIngressBufferSize
            buffer.removeFirst(overflow)
            droppedBytes += overflow
        }

        var frames: [Data] = []
        while !buffer.isEmpty {
            if buffer[0] != LuxingBMSProtocol.defaultSlaveID {
                buffer.removeFirst()
                droppedBytes += 1
                continue
            }
            guard buffer.count >= 2 else { break }
            let fc = buffer[1]

            // 1. Normal Modbus RTU FC03 reply: `[0x01, 0x03, byteCount, payload..., crcLo, crcHi]`
            if fc == LuxingBMSProtocol.functionReadHoldingRegisters {
                guard buffer.count >= 3 else { break }
                let byteCount = Int(buffer[2])
                guard LuxingBMSProtocol.isKnownResponseByteCount(byteCount) else {
                    buffer.removeFirst()
                    droppedBytes += 1
                    continue
                }
                let totalLen = byteCount + 5
                if buffer.count < totalLen {
                    // Only scan ahead for an embedded complete FC03 frame when the leading header's length
                    // does NOT match our in-flight request (e.g. corrupt `01 03 B2` ahead of a 108B reply).
                    // If it matches the expected response length, let the fragmented frame finish arriving
                    // (or expire on the 1.5s timeout) so payload bytes cannot prematurely truncate it.
                    let matchesPending = (expectedByteCount == byteCount)
                    if !matchesPending, let embeddedIdx = Self.findEmbeddedValidFC03FrameStart(in: buffer) {
                        buffer.removeFirst(embeddedIdx)
                        droppedBytes += embeddedIdx
                        continue
                    }
                    break
                }

                let candidate = Array(buffer[0..<totalLen])
                let expectedCrc = LuxingBMSProtocol.crc16Modbus(Array(candidate[0..<(totalLen - 2)]))
                let actualCrc = LuxingBMSProtocol.u16LE(candidate, offset: totalLen - 2)
                if expectedCrc != actualCrc {
                    buffer.removeFirst()
                    checksumErrors += 1
                    droppedBytes += 1
                    continue
                }

                buffer.removeFirst(totalLen)
                validFrames += 1
                frames.append(Data(candidate))
                continue
            }

            // 2. Modbus Exception reply: `[0x01, 0x83, exCode, crcLo, crcHi]` (fixed 5 bytes)
            if fc == LuxingBMSProtocol.functionReadHoldingException {
                guard buffer.count >= LuxingBMSProtocol.exceptionFrameLength else { break }
                let candidate = Array(buffer[0..<LuxingBMSProtocol.exceptionFrameLength])
                let expectedCrc = LuxingBMSProtocol.crc16Modbus(Array(candidate[0..<3]))
                let actualCrc = LuxingBMSProtocol.u16LE(candidate, offset: 3)
                if expectedCrc != actualCrc {
                    buffer.removeFirst()
                    checksumErrors += 1
                    droppedBytes += 1
                    continue
                }

                buffer.removeFirst(LuxingBMSProtocol.exceptionFrameLength)
                exceptionFrames += 1
                frames.append(Data(candidate))
                continue
            }

            // 3. Resync to next plausible `[0x01, 0x03|0x83]` header.
            if let nextIdx = Self.findNextHeader(in: buffer, from: 1) {
                buffer.removeFirst(nextIdx)
                droppedBytes += nextIdx
            } else {
                let keep = min(1, buffer.count)
                let drop = buffer.count - keep
                if drop > 0 {
                    buffer.removeFirst(drop)
                    droppedBytes += drop
                }
                break
            }
        }

        if buffer.count > maxRetainedBufferSize {
            let drop = buffer.count - retainedTailOnTrim
            buffer.removeFirst(drop)
            droppedBytes += drop
        }

        return frames
    }

    private static func findEmbeddedValidFC03FrameStart(in buf: [UInt8]) -> Int? {
        let minFrameLen = LuxingBMSProtocol.relayByteCount + 5 // shortest valid FC03 frame (95B)
        guard buf.count > minFrameLen else { return nil }
        let maxStart = buf.count - minFrameLen
        guard maxStart >= 1 else { return nil }
        for idx in 1...maxStart {
            guard buf[idx] == LuxingBMSProtocol.defaultSlaveID,
                  buf[idx + 1] == LuxingBMSProtocol.functionReadHoldingRegisters else {
                continue
            }
            let bc = Int(buf[idx + 2])
            guard LuxingBMSProtocol.isKnownResponseByteCount(bc) else { continue }
            let totalLen = bc + 5
            guard idx + totalLen <= buf.count else { continue }
            let expectedCrc = LuxingBMSProtocol.crc16Modbus(Array(buf[idx..<(idx + totalLen - 2)]))
            let actualCrc = LuxingBMSProtocol.u16LE(buf, offset: idx + totalLen - 2)
            if expectedCrc == actualCrc {
                return idx
            }
        }
        return nil
    }

    private static func findNextHeader(in buf: [UInt8], from start: Int) -> Int? {
        guard start < buf.count else { return nil }
        for idx in start..<buf.count {
            if idx + 1 < buf.count
                && buf[idx] == LuxingBMSProtocol.defaultSlaveID
                && (buf[idx + 1] == LuxingBMSProtocol.functionReadHoldingRegisters
                    || buf[idx + 1] == LuxingBMSProtocol.functionReadHoldingException) {
                return idx
            }
        }
        return nil
    }
}

/// Fail-closed outbound command guard policy for `PluginBatteryLuxingBMS`.
/// Permits ONLY byte-exact matches of the four read-only Modbus FC03 commands
/// (`info`, `realtime`, `relay`, `cycles`) under `BLELinkPermission.readOnlyTelemetry`.
public struct LuxingBMSCommandGuardPolicy: CommandGuardPolicy, Equatable, Sendable {
    public let policyID: String = "guard.battery.luxing_bms"

    public init() {}

    public func validateOutbound(_ frame: Data, permission: BLELinkPermission) -> CommandValidationResult {
        guard permission == .readOnlyTelemetry else {
            return .rejected(reason: "LuXing BMS commands are permitted only under readOnlyTelemetry")
        }

        let bytes = [UInt8](frame)
        guard bytes.count == LuxingBMSProtocol.requestFrameLength else {
            return .rejected(reason: "LuXing BMS Modbus request must be exactly 8 bytes (got \(bytes.count)B)")
        }
        guard bytes[0] == LuxingBMSProtocol.defaultSlaveID else {
            return .rejected(reason: String(format: "Blocked LuXing BMS request for slave address 0x%02X", bytes[0]))
        }
        guard bytes[1] == LuxingBMSProtocol.functionReadHoldingRegisters else {
            return .rejected(reason: String(format: "Blocked non-read-only LuXing Modbus function 0x%02X", bytes[1]))
        }
        guard LuxingBMSProtocol.isPermittedReadOnlyCommand(bytes) else {
            return .rejected(reason: "Blocked non-whitelisted or bad-CRC LuXing BMS FC03 request")
        }
        return .allowed
    }
}
