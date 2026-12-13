// SPDX-License-Identifier: GPL-3.0-or-later
// Clean-room Yanyang / Heltec Modbus-RTU Smart BMS (`FFE0`/`FFE1`/`FFE2` + `FFF0`/`FF00`)
// BLE wire codec, pure `[UInt8]` accumulator, and fail-closed read-only command guard.
// Derived from publicly documented Modbus-RTU register maps (`gunnicom/NIUyy`, `mr-manuel/venus-os_dbus-serialbattery`).

import ERideDomain
import Foundation

/// Logical read-only Modbus-RTU register block query for Yanyang Smart BMS.
public enum YanyangQueryKind: Equatable, Hashable, Sendable {
    case pack, socTempCap, tempsOnly, capSocOnly, cells(Int)
    case statusFault, runStateOnly, warningsOnly, balancing, hwType

    public var expectedByteCount: Int {
        switch self {
        case .pack, .statusFault: return 12
        case .socTempCap: return 18
        case .tempsOnly, .runStateOnly, .warningsOnly, .balancing: return 4
        case .capSocOnly: return 6
        case .cells(let count): return min(32, max(3, count)) * 2
        case .hwType: return 26
        }
    }

    public var commandData: Data {
        switch self {
        case .pack: return YanyangBMSProtocol.packCommand
        case .socTempCap: return YanyangBMSProtocol.socTempCapCommand
        case .tempsOnly: return YanyangBMSProtocol.tempsOnlyCommand
        case .capSocOnly: return YanyangBMSProtocol.capSocOnlyCommand
        case .cells(let count): return YanyangBMSProtocol.makeCellsCommand(cellCount: count)
        case .statusFault: return YanyangBMSProtocol.statusFaultCommand
        case .runStateOnly: return YanyangBMSProtocol.runStateOnlyCommand
        case .warningsOnly: return YanyangBMSProtocol.warningsOnlyCommand
        case .balancing: return YanyangBMSProtocol.balancingCommand
        case .hwType: return YanyangBMSProtocol.hwTypeCommand
        }
    }

    public var frameTag: String {
        switch self {
        case .pack: return "pack_75_80"
        case .socTempCap: return "soc_temp_cap_112_120"
        case .tempsOnly: return "temps_112_113"
        case .capSocOnly: return "cap_soc_118_120"
        case .cells: return "cells_81"
        case .statusFault: return "status_fault_152_157"
        case .runStateOnly: return "run_state_152_153"
        case .warningsOnly: return "warnings_156_157"
        case .balancing: return "balancing_139_140"
        case .hwType: return "hw_type_7_19"
        }
    }
}

/// Decoded pack registers `75..80` (6 regs / 12B): cell count, battery type, voltage, current, power.
public struct YanyangPackReading: Equatable, Sendable {
    public var cellCount: Int
    public var batteryType: UInt8
    public var packVoltageVolts: Double
    /// Raw hardware wire current (discharge-positive / charge-negative, in Amps).
    public var rawCurrentAmps: Double?
    /// Normalized ERideKit line current (`+discharge / -charge` unless `invertCurrentPolarity == true`).
    public var dischargeCurrentAmps: Double?
    /// Signed discharge power (`packVoltageVolts * dischargeCurrentAmps`, in Watts).
    public var dischargePowerWatts: Double?
    /// Hardware-reported unsigned power magnitude from register `80` (in Watts).
    public var reportedPowerWatts: Double?

    public init(
        cellCount: Int, batteryType: UInt8, packVoltageVolts: Double,
        rawCurrentAmps: Double? = nil, dischargeCurrentAmps: Double? = nil,
        dischargePowerWatts: Double? = nil, reportedPowerWatts: Double? = nil
    ) {
        self.cellCount = cellCount; self.batteryType = batteryType; self.packVoltageVolts = packVoltageVolts
        self.rawCurrentAmps = rawCurrentAmps; self.dischargeCurrentAmps = dischargeCurrentAmps
        self.dischargePowerWatts = dischargePowerWatts; self.reportedPowerWatts = reportedPowerWatts
    }
}

/// Decoded temperature registers `112..113` (2 regs / 4B): balancer, MOS, and cell T1/T2 sensors.
public struct YanyangTempReading: Equatable, Sendable {
    public var balancerTempC: Double?
    public var mosRawTempC: Double?
    public var mosfetTempC: Double?
    public var cellTemperaturesC: [Double]

    public init(
        balancerTempC: Double? = nil, mosRawTempC: Double? = nil,
        mosfetTempC: Double? = nil, cellTemperaturesC: [Double] = []
    ) {
        self.balancerTempC = balancerTempC; self.mosRawTempC = mosRawTempC
        self.mosfetTempC = mosfetTempC; self.cellTemperaturesC = cellTemperaturesC
    }
}

/// Decoded capacity & SOC registers `118..120` (3 regs / 6B).
public struct YanyangCapSocReading: Equatable, Sendable {
    public var designCapacityAh: Double?
    public var remainingCapacityAh: Double?
    public var socPercent: Double
    public var sohPercent: Double

    public init(designCapacityAh: Double? = nil, remainingCapacityAh: Double? = nil, socPercent: Double, sohPercent: Double) {
        self.designCapacityAh = designCapacityAh; self.remainingCapacityAh = remainingCapacityAh
        self.socPercent = socPercent; self.sohPercent = sohPercent
    }
}

/// Decoded combined SOC / temperature / capacity block `112..120` (9 regs / 18B).
public struct YanyangSocTempCapReading: Equatable, Sendable {
    public var temperatures: YanyangTempReading
    public var capacityAndSoc: YanyangCapSocReading
    public init(temperatures: YanyangTempReading, capacityAndSoc: YanyangCapSocReading) {
        self.temperatures = temperatures; self.capacityAndSoc = capacityAndSoc
    }
}

/// Decoded per-cell voltage block `81..(81+N-1)` (`3...32` cells, u16LE mV).
public struct YanyangCellsReading: Equatable, Sendable {
    public var cellVoltagesVolts: [Double]
    public var minCellVolts: Double
    public var maxCellVolts: Double
    public var deltaCellMillivolts: Int

    public init(cellVoltagesVolts: [Double], minCellVolts: Double, maxCellVolts: Double, deltaCellMillivolts: Int) {
        self.cellVoltagesVolts = cellVoltagesVolts; self.minCellVolts = minCellVolts
        self.maxCellVolts = maxCellVolts; self.deltaCellMillivolts = deltaCellMillivolts
    }
}

/// Decoded MOS runState1 registers `152..153` (2 regs / 4B).
public struct YanyangRunStateReading: Equatable, Sendable {
    public var runState1: UInt32
    public var chargeMosfetOn: Bool
    public var dischargeMosfetOn: Bool
    public init(runState1: UInt32, chargeMosfetOn: Bool, dischargeMosfetOn: Bool) {
        self.runState1 = runState1; self.chargeMosfetOn = chargeMosfetOn; self.dischargeMosfetOn = dischargeMosfetOn
    }
}

/// Decoded warnings & protection registers `156..157` (2 regs / 4B).
public struct YanyangWarningsReading: Equatable, Sendable {
    public var warningsRaw: UInt32
    /// Fault bitmask after ignoring informational bit 15 (full-charge protection).
    public var effectiveFaultCode: UInt64
    public var faultSummary: String?
    public init(warningsRaw: UInt32, effectiveFaultCode: UInt64, faultSummary: String?) {
        self.warningsRaw = warningsRaw; self.effectiveFaultCode = effectiveFaultCode; self.faultSummary = faultSummary
    }
}

/// Decoded combined status & fault registers `152..157` (6 regs / 12B).
public struct YanyangStatusFaultReading: Equatable, Sendable {
    public var runState: YanyangRunStateReading
    public var warnings: YanyangWarningsReading
    public init(runState: YanyangRunStateReading, warnings: YanyangWarningsReading) {
        self.runState = runState; self.warnings = warnings
    }
}

/// Decoded active cell balancing bitmask `139..140` (2 regs / 4B).
public struct YanyangBalancingReading: Equatable, Sendable {
    public var mask: UInt32
    public var balancingActive: Bool
    public init(mask: UInt32, balancingActive: Bool) { self.mask = mask; self.balancingActive = balancingActive }
}

/// Decoded hardware type ASCII string `7..19` (13 regs / 26B).
public struct YanyangHwTypeReading: Equatable, Sendable {
    public var deviceModel: String
    public init(deviceModel: String) { self.deviceModel = deviceModel }
}

/// Validated Modbus-RTU frame extracted from the BLE notification byte stream.
public enum YanyangRawFrame: Equatable, Sendable {
    case holdingRegisters(payload: [UInt8], rawData: Data)
    case modbusException(code: UInt8, rawData: Data)
}

/// Pure `[UInt8]`-backed Yanyang / Heltec Modbus-RTU wire codec.
public enum YanyangBMSProtocol {
    public static let serviceUUIDString = "0000FFE0-0000-1000-8000-00805F9B34FB"
    public static let notifyUUIDString = "0000FFE1-0000-1000-8000-00805F9B34FB"
    public static let writeUUIDString = "0000FFE2-0000-1000-8000-00805F9B34FB"

    public static let fff0ServiceUUIDString = "0000FFF0-0000-1000-8000-00805F9B34FB"
    public static let fff1NotifyUUIDString = "0000FFF1-0000-1000-8000-00805F9B34FB"
    public static let fff2WriteUUIDString = "0000FFF2-0000-1000-8000-00805F9B34FB"

    public static let ff00ServiceUUIDString = "0000FF00-0000-1000-8000-00805F9B34FB"
    public static let ff01NotifyUUIDString = "0000FF01-0000-1000-8000-00805F9B34FB"
    public static let ff02WriteUUIDString = "0000FF02-0000-1000-8000-00805F9B34FB"

    public static let excludedNordicNUSServiceUUID = "6E400001-B5A3-F393-E0A9-E50E24DCCA9E"
    public static let excludedNinebotNUSServiceUUID = "6E400001-0000-0000-006E-696E65626F74"

    public static let defaultSlaveID: UInt8 = 0x01
    public static let readHoldingFunction: UInt8 = 0x03
    public static let exceptionReadHoldingFunction: UInt8 = 0x83
    public static let modbusRequestLength = 8
    public static let modbusExceptionLength = 5
    public static let maxResponsePayloadBytes = 64

    /// Scheduler tick interval (ms) for advancing sequential single-in-flight steps cleanly.
    public static let pollTickIntervalMs = 500
    /// In-flight timeout before retrying/advancing so 9600-bps UART bridges never collide.
    public static let inFlightTimeoutSeconds: TimeInterval = 1.5
    /// Minimum spacing between sequential Modbus requests on the half-duplex UART bus.
    public static let minInterStepSpacingSeconds: TimeInterval = 0.15

    /// Closed whitelist of read-only holding register start addresses and their maximum safe quantities.
    public static let whitelistedReadRanges: [UInt16: UInt16] = [
        7: 13,   // HW type ASCII string (7..19)
        75: 6,   // Pack voltage / current / cellCount / batteryType / power (75..80)
        81: 32,  // Dynamic cell voltages (81..112, 3...32 cells)
        112: 9,  // Combined SOC/Temp/Cap (112..120) or split Temps (112..113)
        118: 3,  // Split Capacity / SOC / SOH (118..120)
        139: 2,  // Active balancing bitmask (139..140)
        152: 6,  // Combined Status/Faults (152..157) or split runState1 (152..153)
        156: 2   // Split Warnings (156..157)
    ]

    /// Builds a strictly read-only Modbus-RTU FC `0x03` (Read Holding Registers) 8-byte frame.
    public static func makeModbusReadCommand(
        slaveID: UInt8 = defaultSlaveID,
        startAddr: UInt16,
        regCount: UInt16
    ) -> Data {
        let body: [UInt8] = [
            slaveID, readHoldingFunction,
            UInt8((startAddr >> 8) & 0xFF), UInt8(startAddr & 0xFF),
            UInt8((regCount >> 8) & 0xFF), UInt8(regCount & 0xFF)
        ]
        let crc = crc16Modbus(body)
        return Data(body + [UInt8(crc & 0xFF), UInt8((crc >> 8) & 0xFF)])
    }

    public static let packCommand: Data = makeModbusReadCommand(startAddr: 75, regCount: 6)
    public static let socTempCapCommand: Data = makeModbusReadCommand(startAddr: 112, regCount: 9)
    public static let tempsOnlyCommand: Data = makeModbusReadCommand(startAddr: 112, regCount: 2)
    public static let capSocOnlyCommand: Data = makeModbusReadCommand(startAddr: 118, regCount: 3)
    public static let statusFaultCommand: Data = makeModbusReadCommand(startAddr: 152, regCount: 6)
    public static let runStateOnlyCommand: Data = makeModbusReadCommand(startAddr: 152, regCount: 2)
    public static let warningsOnlyCommand: Data = makeModbusReadCommand(startAddr: 156, regCount: 2)
    public static let balancingCommand: Data = makeModbusReadCommand(startAddr: 139, regCount: 2)
    public static let hwTypeCommand: Data = makeModbusReadCommand(startAddr: 7, regCount: 13)

    /// Dynamic strictly read-only cell voltage query `81..(81+N-1)` (clamped to `3...32` cells).
    public static func makeCellsCommand(cellCount: Int) -> Data {
        makeModbusReadCommand(startAddr: 81, regCount: UInt16(min(32, max(3, cellCount))))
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

    public static func verifyModbusReadRequest(_ data: Data) -> Bool { verifyModbusReadRequest([UInt8](data)) }

    public static func verifyModbusReadRequest(_ bytes: [UInt8]) -> Bool {
        guard bytes.count == modbusRequestLength, bytes[0] == defaultSlaveID, bytes[1] == readHoldingFunction else {
            return false
        }
        let startAddr = u16BE(bytes, offset: 2)
        let qty = u16BE(bytes, offset: 4)
        guard (1...32).contains(qty), let maxQty = whitelistedReadRanges[startAddr], qty <= maxQty else {
            return false
        }
        return crc16Modbus(Array(bytes[0..<6])) == u16LE(bytes, offset: 6)
    }

    public static func verifyModbusResponse(_ data: Data) -> Bool { verifyModbusResponse([UInt8](data)) }

    public static func verifyModbusResponse(_ bytes: [UInt8]) -> Bool {
        guard bytes.count >= 7, bytes[0] == defaultSlaveID, bytes[1] == readHoldingFunction else { return false }
        let byteCount = Int(bytes[2])
        guard byteCount >= 2, byteCount <= maxResponsePayloadBytes, (byteCount % 2) == 0 else { return false }
        let expectedLen = byteCount + 5
        guard bytes.count == expectedLen else { return false }
        return crc16Modbus(Array(bytes[0..<(expectedLen - 2)])) == u16LE(bytes, offset: expectedLen - 2)
    }

    public static func verifyModbusException(_ data: Data) -> Bool { verifyModbusException([UInt8](data)) }

    public static func verifyModbusException(_ bytes: [UInt8]) -> Bool {
        guard bytes.count == modbusExceptionLength, bytes[0] == defaultSlaveID, bytes[1] == exceptionReadHoldingFunction else {
            return false
        }
        return crc16Modbus(Array(bytes[0..<3])) == u16LE(bytes, offset: 3)
    }

    public static func data(fromHex hexString: String) -> Data? {
        let cleaned = hexString
            .replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "\n", with: "")
            .replacingOccurrences(of: "\r", with: "").replacingOccurrences(of: "\t", with: "")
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

    // MARK: - Register Block Decoders

    public static func decodePack(_ payload: [UInt8], invertCurrentPolarity: Bool = false) -> YanyangPackReading? {
        guard payload.count >= 12 else { return nil }
        let cellCount = Int(payload[0])
        let batteryType = payload[1]
        let voltageVolts = Double(u32LE(payload, offset: 2)) / 1000.0
        guard (3...32).contains(cellCount), batteryType <= 5, voltageVolts.isFinite, (5.0...150.0).contains(voltageVolts) else {
            return nil
        }

        // Hardware wire current (reg 78..79, i32LE 0.01A) is discharge-positive,
        // matching ERideKit `+discharge / -charge` natively unless `invertCurrentPolarity == true`.
        let rawCurrentCentiA = i32LE(payload, offset: 6)
        let rawCurrentAmps: Double?
        if rawCurrentCentiA != Int32.max && rawCurrentCentiA != Int32.min {
            let amps = Double(rawCurrentCentiA) / 100.0
            rawCurrentAmps = (amps.isFinite && abs(amps) <= 1000.0) ? normalizeZero(amps) : nil
        } else {
            rawCurrentAmps = nil
        }

        let dischargeCurrent = applyPolarity(rawCurrentAmps, invertPolarity: invertCurrentPolarity)
        let dischargePower = computeDischargePower(packVoltageVolts: voltageVolts, dischargeCurrentAmps: dischargeCurrent)
        let rawPower = u16LE(payload, offset: 10)
        return YanyangPackReading(
            cellCount: cellCount, batteryType: batteryType, packVoltageVolts: voltageVolts,
            rawCurrentAmps: rawCurrentAmps, dischargeCurrentAmps: dischargeCurrent,
            dischargePowerWatts: dischargePower, reportedPowerWatts: rawPower != 0xFFFF ? Double(rawPower) : nil
        )
    }

    public static func decodeSocTempCap(_ payload: [UInt8]) -> YanyangSocTempCapReading? {
        guard payload.count >= 18 else { return nil }
        let socRaw = Int(payload[16]), sohRaw = Int(payload[17])
        guard socRaw <= 100, sohRaw <= 100 else { return nil }
        let temps = decodeTemperatureBytes(reg112B0: payload[0], reg112B1: payload[1], reg113B0: payload[2], reg113B1: payload[3])
        let capSoc = decodeCapacityAndSoc(designRaw: u16LE(payload, offset: 12), actualRaw: u16LE(payload, offset: 14), socRaw: socRaw, sohRaw: sohRaw)
        return YanyangSocTempCapReading(temperatures: temps, capacityAndSoc: capSoc)
    }

    public static func decodeTempsOnly(_ payload: [UInt8]) -> YanyangTempReading? {
        guard payload.count >= 4 else { return nil }
        return decodeTemperatureBytes(reg112B0: payload[0], reg112B1: payload[1], reg113B0: payload[2], reg113B1: payload[3])
    }

    public static func decodeCapSocOnly(_ payload: [UInt8]) -> YanyangCapSocReading? {
        guard payload.count >= 6 else { return nil }
        let socRaw = Int(payload[4]), sohRaw = Int(payload[5])
        guard socRaw <= 100, sohRaw <= 100 else { return nil }
        return decodeCapacityAndSoc(designRaw: u16LE(payload, offset: 0), actualRaw: u16LE(payload, offset: 2), socRaw: socRaw, sohRaw: sohRaw)
    }

    public static func decodeCells(_ payload: [UInt8], expectedCount: Int) -> YanyangCellsReading? {
        let count = min(min(32, max(0, expectedCount)), payload.count / 2)
        guard count >= 3 else { return nil }
        var cells: [Double] = []
        cells.reserveCapacity(count)
        for i in 0..<count {
            let mv = u16LE(payload, offset: i * 2)
            if (500...5500).contains(mv) { cells.append(Double(mv) / 1000.0) }
        }
        guard let minV = cells.min(), let maxV = cells.max() else { return nil }
        return YanyangCellsReading(
            cellVoltagesVolts: cells, minCellVolts: minV, maxCellVolts: maxV,
            deltaCellMillivolts: max(0, Int(((maxV - minV) * 1000.0).rounded()))
        )
    }

    public static func decodeStatusFault(_ payload: [UInt8]) -> YanyangStatusFaultReading? {
        guard payload.count >= 12 else { return nil }
        return YanyangStatusFaultReading(runState: decodeRunState(u32LE(payload, offset: 0)), warnings: decodeWarnings(u32LE(payload, offset: 8)))
    }

    public static func decodeRunStateOnly(_ payload: [UInt8]) -> YanyangRunStateReading? {
        payload.count >= 4 ? decodeRunState(u32LE(payload, offset: 0)) : nil
    }

    public static func decodeWarningsOnly(_ payload: [UInt8]) -> YanyangWarningsReading? {
        payload.count >= 4 ? decodeWarnings(u32LE(payload, offset: 0)) : nil
    }

    public static func decodeBalancing(_ payload: [UInt8]) -> YanyangBalancingReading? {
        guard payload.count >= 4 else { return nil }
        let mask = u32LE(payload, offset: 0)
        return YanyangBalancingReading(mask: mask, balancingActive: mask != 0)
    }

    public static func decodeHwType(_ payload: [UInt8]) -> YanyangHwTypeReading? {
        payload.count >= 2 ? YanyangHwTypeReading(deviceModel: decodeASCIIPrintable(payload)) : nil
    }

    // MARK: - Field Helpers

    public static func applyPolarity(_ rawDischargePositiveAmps: Double?, invertPolarity: Bool) -> Double? {
        rawDischargePositiveAmps.map { normalizeZero(invertPolarity ? -$0 : $0) }
    }

    public static func computeDischargePower(packVoltageVolts: Double?, dischargeCurrentAmps: Double?) -> Double? {
        guard let v = packVoltageVolts, let i = dischargeCurrentAmps else { return nil }
        let p = v * i
        return p.isFinite ? normalizeZero(p) : nil
    }

    public static func decodeOffsetTemp(_ raw: UInt8) -> Double? {
        guard raw > 0 && raw < 0xFF else { return nil }
        let c = Double(raw) - 40.0
        return (c >= -39.0 && c <= 130.0) ? c : nil
    }

    public static func looksLikeCellVoltages(_ payload: [UInt8]) -> Bool {
        let count = payload.count / 2
        guard count >= 3, payload.count == count * 2 else { return false }
        var valid = 0
        for i in 0..<count {
            let mv = u16LE(payload, offset: i * 2)
            if mv >= 1000 && mv <= 5000 { valid += 1 }
        }
        return valid >= count - 1
    }

    public static func effectiveFaultCode(from warnings: UInt32) -> UInt64 {
        // Ignore bit 15 (full-charge informational protection) so 100% charged packs read healthy.
        UInt64(warnings & ~(UInt32(1) << 15))
    }

    public static func formatFaultSummary(_ warnings: UInt32) -> String? {
        let masked = warnings & ~(UInt32(1) << 15)
        guard masked != 0 else { return nil }
        var tags: [String] = []
        if (masked & (1 << 0)) != 0 { tags.append("单体过压") }
        if (masked & (1 << 1)) != 0 { tags.append("单体欠压") }
        if (masked & (1 << 3)) != 0 { tags.append("总压过压") }
        if (masked & (1 << 4)) != 0 { tags.append("总压欠压") }
        if (masked & (1 << 5)) != 0 { tags.append("充电过流") }
        if (masked & ((1 << 6) | (1 << 7))) != 0 { tags.append("放电过流") }
        if (masked & (1 << 8)) != 0 { tags.append("短路保护") }
        if (masked & (1 << 9)) != 0 { tags.append("充电过温") }
        if (masked & (1 << 10)) != 0 { tags.append("充电低温") }
        if (masked & (1 << 11)) != 0 { tags.append("放电过温") }
        if (masked & (1 << 12)) != 0 { tags.append("放电低温") }
        if (masked & (1 << 13)) != 0 { tags.append("MOS 过温") }
        if (masked & (1 << 14)) != 0 { tags.append("低电量告警") }
        if (masked & 0xFFFF_0000) != 0 { tags.append("内部故障") }
        return tags.isEmpty ? String(format: "彦阳告警 0x%X", masked) : tags.joined(separator: " / ")
    }

    public static func decodeASCIIPrintable(_ bytes: [UInt8]) -> String {
        var chars: [UInt8] = []
        for b in bytes {
            if b == 0x00 { if !chars.isEmpty { break }; continue }
            if b >= 0x20 && b <= 0x7E { chars.append(b) }
        }
        return String(bytes: chars, encoding: .ascii)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    public static func u16LE(_ bytes: [UInt8], offset: Int) -> UInt16 {
        guard offset >= 0, offset + 1 < bytes.count else { return 0 }
        return UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
    }

    public static func u16BE(_ bytes: [UInt8], offset: Int) -> UInt16 {
        guard offset >= 0, offset + 1 < bytes.count else { return 0 }
        return (UInt16(bytes[offset]) << 8) | UInt16(bytes[offset + 1])
    }

    public static func u32LE(_ bytes: [UInt8], offset: Int) -> UInt32 {
        guard offset >= 0, offset + 3 < bytes.count else { return 0 }
        return UInt32(bytes[offset]) | (UInt32(bytes[offset + 1]) << 8)
            | (UInt32(bytes[offset + 2]) << 16) | (UInt32(bytes[offset + 3]) << 24)
    }

    public static func i32LE(_ bytes: [UInt8], offset: Int) -> Int32 {
        Int32(bitPattern: u32LE(bytes, offset: offset))
    }

    private static func decodeTemperatureBytes(reg112B0: UInt8, reg112B1: UInt8, reg113B0: UInt8, reg113B1: UInt8) -> YanyangTempReading {
        // Reg 112: B0 = balancer temp + 40, B1 = MOS temp + 40 (take max valid as mosfetTempC)
        let balC = decodeOffsetTemp(reg112B0)
        let mosRawC = decodeOffsetTemp(reg112B1)
        var cellTemps: [Double] = []
        // Reg 113: B1 = T1 + 40, B0 = T2 + 40
        if let t1 = decodeOffsetTemp(reg113B1) { cellTemps.append(t1) }
        if let t2 = decodeOffsetTemp(reg113B0) { cellTemps.append(t2) }
        return YanyangTempReading(balancerTempC: balC, mosRawTempC: mosRawC, mosfetTempC: [balC, mosRawC].compactMap { $0 }.max(), cellTemperaturesC: cellTemps)
    }

    private static func decodeCapacityAndSoc(designRaw: UInt16, actualRaw: UInt16, socRaw: Int, sohRaw: Int) -> YanyangCapSocReading {
        let clampedSoc = min(100, max(0, socRaw))
        let clampedSoh = min(100, max(0, sohRaw))
        let designAh: Double? = (designRaw != 0xFFFF && designRaw > 0 && designRaw <= 20_000) ? Double(designRaw) / 10.0 : nil
        let actualAh: Double? = (actualRaw != 0xFFFF && actualRaw > 0 && actualRaw <= 20_000) ? Double(actualRaw) / 10.0 : nil
        return YanyangCapSocReading(
            designCapacityAh: designAh,
            remainingCapacityAh: actualAh ?? designAh.map { $0 * Double(clampedSoc) / 100.0 },
            socPercent: Double(clampedSoc),
            sohPercent: Double(clampedSoh)
        )
    }

    private static func decodeRunState(_ runState1: UInt32) -> YanyangRunStateReading {
        // bit 28: charge protection active (0 = charge MOS ON); bit 29: discharge protection active (0 = discharge MOS ON)
        YanyangRunStateReading(runState1: runState1, chargeMosfetOn: (runState1 & 0x1000_0000) == 0, dischargeMosfetOn: (runState1 & 0x2000_0000) == 0)
    }

    private static func decodeWarnings(_ warnings: UInt32) -> YanyangWarningsReading {
        YanyangWarningsReading(warningsRaw: warnings, effectiveFaultCode: effectiveFaultCode(from: warnings), faultSummary: formatFaultSummary(warnings))
    }

    private static func normalizeZero(_ value: Double) -> Double { value == 0.0 ? 0.0 : value }
}

/// Pure `[UInt8]` bounded BLE MTU stream accumulator for Yanyang Modbus-RTU FC `0x03` replies and `0x83` exceptions.
public struct YanyangBMSFrameAccumulator: Sendable {
    private var buffer: [UInt8] = []
    public private(set) var validFrames: Int = 0
    public private(set) var validExceptionFrames: Int = 0
    public private(set) var checksumErrors: Int = 0
    public private(set) var droppedBytes: Int = 0
    private let maxBufferSize = 512
    private let trimRetainSize = 160

    public init() {}

    public mutating func reset() { buffer.removeAll(keepingCapacity: true) }

    public mutating func feed(_ chunk: Data) -> [YanyangRawFrame] {
        let incoming = [UInt8](chunk)
        guard !incoming.isEmpty else { return [] }
        buffer.append(contentsOf: incoming)

        var frames: [YanyangRawFrame] = []
        while !buffer.isEmpty {
            if buffer.count < 2 {
                if buffer[0] != YanyangBMSProtocol.defaultSlaveID {
                    buffer.removeAll(keepingCapacity: true); droppedBytes += 1
                }
                break
            }

            // 1. Standard Modbus-RTU Read Holding Registers reply: `[0x01, 0x03, byteCount, payload..., crcLo, crcHi]`
            if buffer[0] == YanyangBMSProtocol.defaultSlaveID && buffer[1] == YanyangBMSProtocol.readHoldingFunction {
                guard buffer.count >= 3 else { break }

                // Skip echoed 8-byte FC 0x03 read requests on single-characteristic UART bridges (including split chunks).
                if buffer[2] == 0x00 {
                    if buffer.count < YanyangBMSProtocol.modbusRequestLength {
                        if buffer.count < 4 || YanyangBMSProtocol.whitelistedReadRanges[UInt16(buffer[3])] != nil {
                            break
                        }
                    } else if YanyangBMSProtocol.verifyModbusReadRequest(Array(buffer[0..<YanyangBMSProtocol.modbusRequestLength])) {
                        buffer.removeFirst(YanyangBMSProtocol.modbusRequestLength)
                        continue
                    }
                }

                let byteCount = Int(buffer[2])
                guard byteCount >= 2 && byteCount <= YanyangBMSProtocol.maxResponsePayloadBytes && (byteCount % 2) == 0 else {
                    buffer.removeFirst(1); droppedBytes += 1; continue
                }
                let totalLen = byteCount + 5
                guard buffer.count >= totalLen else { break }

                let candidate = Array(buffer[0..<totalLen])
                if YanyangBMSProtocol.crc16Modbus(Array(candidate[0..<(totalLen - 2)])) != YanyangBMSProtocol.u16LE(candidate, offset: totalLen - 2) {
                    checksumErrors += 1; buffer.removeFirst(1); droppedBytes += 1; continue
                }

                buffer.removeFirst(totalLen)
                validFrames += 1
                frames.append(.holdingRegisters(payload: Array(candidate[3..<(3 + byteCount)]), rawData: Data(candidate)))
                continue
            }

            // 2. Modbus-RTU Exception reply: `[0x01, 0x83, exCode, crcLo, crcHi]` (fixed 5 bytes)
            if buffer[0] == YanyangBMSProtocol.defaultSlaveID && buffer[1] == YanyangBMSProtocol.exceptionReadHoldingFunction {
                guard buffer.count >= YanyangBMSProtocol.modbusExceptionLength else { break }
                let candidate = Array(buffer[0..<YanyangBMSProtocol.modbusExceptionLength])
                if YanyangBMSProtocol.crc16Modbus(Array(candidate[0..<3])) != YanyangBMSProtocol.u16LE(candidate, offset: 3) {
                    checksumErrors += 1; buffer.removeFirst(1); droppedBytes += 1; continue
                }
                buffer.removeFirst(YanyangBMSProtocol.modbusExceptionLength)
                validExceptionFrames += 1
                frames.append(.modbusException(code: candidate[2], rawData: Data(candidate)))
                continue
            }

            // 3. Resync to the next `[0x01, 0x03]` or `[0x01, 0x83]` candidate header.
            if let nextIdx = findNextHeader(in: buffer, from: 1) {
                buffer.removeFirst(nextIdx); droppedBytes += nextIdx
            } else {
                let keep = (buffer.last == YanyangBMSProtocol.defaultSlaveID) ? 1 : 0
                let drop = buffer.count - keep
                if drop > 0 { buffer.removeFirst(drop); droppedBytes += drop }
                break
            }
        }

        if buffer.count > maxBufferSize {
            let drop = buffer.count - trimRetainSize
            buffer.removeFirst(drop); droppedBytes += drop
        }
        return frames
    }

    private func findNextHeader(in buf: [UInt8], from start: Int) -> Int? {
        guard start < buf.count else { return nil }
        for i in start..<buf.count where i + 1 < buf.count && buf[i] == YanyangBMSProtocol.defaultSlaveID {
            if buf[i + 1] == YanyangBMSProtocol.readHoldingFunction || buf[i + 1] == YanyangBMSProtocol.exceptionReadHoldingFunction {
                return i
            }
        }
        return nil
    }
}

/// Fail-closed outbound command guard policy for `PluginBatteryYanyangBMS`.
/// Permits ONLY read-only 8-byte Modbus-RTU FC `0x03` queries for whitelisted register ranges under `.readOnlyTelemetry`.
public struct YanyangBMSCommandGuardPolicy: CommandGuardPolicy, Equatable, Sendable {
    public let policyID: String = "guard.battery.yanyang_bms"
    public init() {}

    public func validateOutbound(_ frame: Data, permission: BLELinkPermission) -> CommandValidationResult {
        guard permission == .readOnlyTelemetry else {
            return .rejected(reason: "Yanyang BMS commands are permitted only under readOnlyTelemetry")
        }
        let bytes = [UInt8](frame)
        guard bytes.count == YanyangBMSProtocol.modbusRequestLength else {
            return .rejected(reason: "Yanyang Modbus request must be 8 bytes (got \(bytes.count)B)")
        }
        guard bytes[0] == YanyangBMSProtocol.defaultSlaveID else {
            return .rejected(reason: String(format: "Blocked Yanyang Modbus slave ID 0x%02X (expected 0x01)", bytes[0]))
        }
        guard bytes[1] == YanyangBMSProtocol.readHoldingFunction else {
            return .rejected(reason: String(format: "Blocked non-read-only Yanyang Modbus function 0x%02X", bytes[1]))
        }
        let startAddr = YanyangBMSProtocol.u16BE(bytes, offset: 2)
        let qty = YanyangBMSProtocol.u16BE(bytes, offset: 4)
        guard (1...32).contains(qty) else {
            return .rejected(reason: "Yanyang Modbus register quantity \(qty) outside 1...32")
        }
        guard let maxQty = YanyangBMSProtocol.whitelistedReadRanges[startAddr] else {
            return .rejected(reason: "Yanyang Modbus start register \(startAddr) is outside whitelisted read-only ranges")
        }
        guard qty <= maxQty else {
            return .rejected(reason: "Yanyang Modbus register quantity \(qty) exceeds max \(maxQty) for start register \(startAddr)")
        }
        guard YanyangBMSProtocol.crc16Modbus(Array(bytes[0..<6])) == YanyangBMSProtocol.u16LE(bytes, offset: 6) else {
            return .rejected(reason: "Invalid Yanyang Modbus CRC-16/MODBUS checksum")
        }
        return .allowed
    }
}
