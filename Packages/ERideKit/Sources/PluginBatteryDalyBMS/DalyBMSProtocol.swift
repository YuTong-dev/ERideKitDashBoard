// SPDX-License-Identifier: GPL-3.0-or-later
// Clean-room Daly / 100Balance Smart BMS (`0xA5` 13B UART + `0xD2 0x03` Modbus-RTU + `0x81`/`0x51` 48S Modbus-RTU)
// BLE wire codec, MTU accumulator, and fail-closed command guard.
// Derived strictly from publicly documented wire specifications (`syssi/esphome-daly-bms`, GPL-3.0; `patman15/aiobmsble`, Apache-2.0).

import ERideDomain
import Foundation

/// Read-only Daly `0xA5` command identifiers (`0x90`–`0x98`).
public enum DalyReadOnlyCommand: UInt8, CaseIterable, Equatable, Sendable {
    case packStatus = 0x90
    case cellExtreme = 0x91
    case tempExtreme = 0x92
    case mosAndCapacity = 0x93
    case systemCounts = 0x94
    case cellVoltages = 0x95
    case temperatures = 0x96
    case cellBalancing = 0x97
    case faultFlags = 0x98
}

/// 1-based indexed numeric measurement (used for multi-frame cell voltages and temperatures).
public struct DalyIndexedValue: Equatable, Sendable {
    public var index: Int
    public var value: Double
    public init(index: Int, value: Double) { self.index = index; self.value = value }
}

/// Decoded `0xA5 0x90` pack voltage, current, and SOC reading.
public struct DalyA5PackStatus: Equatable, Sendable {
    public var packVoltageVolts: Double?
    public var acquisitionVoltageVolts: Double?
    public var rawCurrentAmps: Double?
    public var dischargeCurrentAmps: Double?
    public var dischargePowerWatts: Double?
    public var socPercent: Double?

    public init(
        packVoltageVolts: Double? = nil, acquisitionVoltageVolts: Double? = nil,
        rawCurrentAmps: Double? = nil, dischargeCurrentAmps: Double? = nil,
        dischargePowerWatts: Double? = nil, socPercent: Double? = nil
    ) {
        self.packVoltageVolts = packVoltageVolts; self.acquisitionVoltageVolts = acquisitionVoltageVolts
        self.rawCurrentAmps = rawCurrentAmps; self.dischargeCurrentAmps = dischargeCurrentAmps
        self.dischargePowerWatts = dischargePowerWatts; self.socPercent = socPercent
    }
}

/// Decoded `0xA5 0x91` max/min cell voltage and cell indices.
public struct DalyA5CellExtreme: Equatable, Sendable {
    public var maxCellVoltageVolts: Double?
    public var maxCellIndex: Int?
    public var minCellVoltageVolts: Double?
    public var minCellIndex: Int?
    public var deltaCellMv: Double?

    public init(
        maxCellVoltageVolts: Double? = nil, maxCellIndex: Int? = nil,
        minCellVoltageVolts: Double? = nil, minCellIndex: Int? = nil, deltaCellMv: Double? = nil
    ) {
        self.maxCellVoltageVolts = maxCellVoltageVolts; self.maxCellIndex = maxCellIndex
        self.minCellVoltageVolts = minCellVoltageVolts; self.minCellIndex = minCellIndex; self.deltaCellMv = deltaCellMv
    }
}

/// Decoded `0xA5 0x92` max/min temperature and sensor indices.
public struct DalyA5TempExtreme: Equatable, Sendable {
    public var maxTempC: Double?
    public var maxTempIndex: Int?
    public var minTempC: Double?
    public var minTempIndex: Int?

    public init(maxTempC: Double? = nil, maxTempIndex: Int? = nil, minTempC: Double? = nil, minTempIndex: Int? = nil) {
        self.maxTempC = maxTempC; self.maxTempIndex = maxTempIndex
        self.minTempC = minTempC; self.minTempIndex = minTempIndex
    }
}

/// Decoded `0xA5 0x93` state, MOSFET status, heartbeat life, and remaining capacity.
public struct DalyA5MOSStatus: Equatable, Sendable {
    public var bmsState: UInt8
    public var chargingMOSFET: Bool
    public var dischargingMOSFET: Bool
    public var bmsLife: UInt8
    public var remainingCapacityAh: Double?

    public init(bmsState: UInt8, chargingMOSFET: Bool, dischargingMOSFET: Bool, bmsLife: UInt8, remainingCapacityAh: Double? = nil) {
        self.bmsState = bmsState; self.chargingMOSFET = chargingMOSFET
        self.dischargingMOSFET = dischargingMOSFET; self.bmsLife = bmsLife; self.remainingCapacityAh = remainingCapacityAh
    }
}

/// Decoded `0xA5 0x94` counts, charger/load presence, I/O state, and cycles.
public struct DalyA5SystemCounts: Equatable, Sendable {
    public var cellCount: Int?
    public var tempSensorCount: Int?
    public var chargerConnected: Bool
    public var loadConnected: Bool
    public var ioState: UInt8
    public var cycles: Int?

    public init(
        cellCount: Int? = nil, tempSensorCount: Int? = nil,
        chargerConnected: Bool = false, loadConnected: Bool = false, ioState: UInt8 = 0, cycles: Int? = nil
    ) {
        self.cellCount = cellCount; self.tempSensorCount = tempSensorCount
        self.chargerConnected = chargerConnected; self.loadConnected = loadConnected
        self.ioState = ioState; self.cycles = cycles
    }
}

/// Decoded `0xA5 0x95` multi-frame cell voltages (up to 3 cells per frame).
public struct DalyA5CellVoltages: Equatable, Sendable {
    public var frameIndex: Int
    public var cells: [DalyIndexedValue]
    public init(frameIndex: Int, cells: [DalyIndexedValue]) { self.frameIndex = frameIndex; self.cells = cells }
}

/// Decoded `0xA5 0x96` multi-frame individual temperatures (up to 7 sensors per frame).
public struct DalyA5Temperatures: Equatable, Sendable {
    public var frameIndex: Int
    public var temperatures: [DalyIndexedValue]
    public init(frameIndex: Int, temperatures: [DalyIndexedValue]) { self.frameIndex = frameIndex; self.temperatures = temperatures }
}

/// Decoded `0xA5 0x97` 48-bit cell balancing bitmap.
public struct DalyA5Balancing: Equatable, Sendable {
    public var maskBytes: [UInt8]
    public var activeCellIndices: [Int]
    public init(maskBytes: [UInt8], activeCellIndices: [Int]) { self.maskBytes = maskBytes; self.activeCellIndices = activeCellIndices }
}

/// Decoded `0xA5 0x98` 64-bit failure/fault flags.
public struct DalyA5Faults: Equatable, Sendable {
    public var rawMaskHex: String
    public var rawBytes: [UInt8]
    public var activeFaults: [String]
    public var faultCode: UInt64

    public init(rawMaskHex: String, rawBytes: [UInt8], activeFaults: [String], faultCode: UInt64 = 0) {
        self.rawMaskHex = rawMaskHex
        self.rawBytes = rawBytes
        self.activeFaults = activeFaults
        self.faultCode = faultCode
    }
}

/// Decoded `0xD2 0x03` or `0x51 0x03` (`0x81` 48S) Modbus-RTU register block.
public struct DalyModbusReading: Equatable, Sendable {
    public var cells: [DalyIndexedValue]
    public var temperatures: [DalyIndexedValue]
    public var packVoltageVolts: Double?
    public var rawCurrentAmps: Double?
    public var dischargeCurrentAmps: Double?
    public var dischargePowerWatts: Double?
    public var socPercent: Double?
    public var maxCellVoltageVolts: Double?
    public var maxCellIndex: Int?
    public var minCellVoltageVolts: Double?
    public var minCellIndex: Int?
    public var deltaCellMv: Double?
    public var avgCellVoltageVolts: Double?
    public var maxTempC: Double?
    public var minTempC: Double?
    public var errorWords: [UInt16]
    public var statusWord: UInt16?
    public var rawHex: String
    public var protocolVariant: DalyBMSProtocolVariant
    public var cellCount: Int?
    public var tempSensorCount: Int?
    public var remainingCapacityAh: Double?
    public var cycles: Int?
    public var balancingActive: Bool?
    public var chargeMosfetOn: Bool?
    public var dischargeMosfetOn: Bool?
    public var faultCode: UInt64
    public var faultSummary: String?

    public init(
        cells: [DalyIndexedValue] = [], temperatures: [DalyIndexedValue] = [],
        packVoltageVolts: Double? = nil, rawCurrentAmps: Double? = nil,
        dischargeCurrentAmps: Double? = nil, dischargePowerWatts: Double? = nil,
        socPercent: Double? = nil, maxCellVoltageVolts: Double? = nil, maxCellIndex: Int? = nil,
        minCellVoltageVolts: Double? = nil, minCellIndex: Int? = nil, deltaCellMv: Double? = nil,
        avgCellVoltageVolts: Double? = nil, maxTempC: Double? = nil, minTempC: Double? = nil,
        errorWords: [UInt16] = [], statusWord: UInt16? = nil, rawHex: String = "",
        protocolVariant: DalyBMSProtocolVariant = .modbusD2,
        cellCount: Int? = nil, tempSensorCount: Int? = nil,
        remainingCapacityAh: Double? = nil, cycles: Int? = nil,
        balancingActive: Bool? = nil, chargeMosfetOn: Bool? = nil,
        dischargeMosfetOn: Bool? = nil, faultCode: UInt64 = 0, faultSummary: String? = nil
    ) {
        self.cells = cells; self.temperatures = temperatures
        self.packVoltageVolts = packVoltageVolts; self.rawCurrentAmps = rawCurrentAmps
        self.dischargeCurrentAmps = dischargeCurrentAmps; self.dischargePowerWatts = dischargePowerWatts
        self.socPercent = socPercent; self.maxCellVoltageVolts = maxCellVoltageVolts; self.maxCellIndex = maxCellIndex
        self.minCellVoltageVolts = minCellVoltageVolts; self.minCellIndex = minCellIndex; self.deltaCellMv = deltaCellMv
        self.avgCellVoltageVolts = avgCellVoltageVolts; self.maxTempC = maxTempC; self.minTempC = minTempC
        self.errorWords = errorWords; self.statusWord = statusWord; self.rawHex = rawHex
        self.protocolVariant = protocolVariant
        self.cellCount = cellCount; self.tempSensorCount = tempSensorCount
        self.remainingCapacityAh = remainingCapacityAh; self.cycles = cycles
        self.balancingActive = balancingActive; self.chargeMosfetOn = chargeMosfetOn
        self.dischargeMosfetOn = dischargeMosfetOn; self.faultCode = faultCode; self.faultSummary = faultSummary
    }
}

/// Unified decoded Daly BMS frame across `0xA5`, `0xD2 0x03`, and `0x51 0x03` (`0x81`).
public enum DalyBMSDecodedFrame: Equatable, Sendable {
    case a5PackStatus(DalyA5PackStatus)
    case a5CellExtreme(DalyA5CellExtreme)
    case a5TempExtreme(DalyA5TempExtreme)
    case a5MOSStatus(DalyA5MOSStatus)
    case a5SystemCounts(DalyA5SystemCounts)
    case a5CellVoltages(DalyA5CellVoltages)
    case a5Temperatures(DalyA5Temperatures)
    case a5Balancing(DalyA5Balancing)
    case a5Faults(DalyA5Faults)
    case modbusStatus(DalyModbusReading)
}

/// Pure `[UInt8]`-backed Daly / 100Balance Smart BMS wire codec (`0xA5` 13B + `0xD2 0x03` + `0x81`/`0x51` 48S Modbus-RTU).
public enum DalyBMSProtocol {
    public static let serviceUUIDString = "0000FFF0-0000-1000-8000-00805F9B34FB"
    public static let notifyUUIDString = "0000FFF1-0000-1000-8000-00805F9B34FB"
    public static let writeUUIDString = "0000FFF2-0000-1000-8000-00805F9B34FB"
    public static let ffe0ServiceUUIDString = "0000FFE0-0000-1000-8000-00805F9B34FB"
    public static let ffe1CharacteristicUUIDString = "0000FFE1-0000-1000-8000-00805F9B34FB"
    public static let ff00ServiceUUIDString = "0000FF00-0000-1000-8000-00805F9B34FB"
    public static let excludedNordicNUSServiceUUID = "6E400001-B5A3-F393-E0A9-E50E24DCCA9E"
    public static let excludedNinebotNUSServiceUUID = "6E400001-0000-0000-006E-696E65626F74"

    /// Known Bluetooth SIG little-endian 16-bit manufacturer IDs advertised by Daly / 100Balance BLE dongles.
    public static let manufacturerCompanyIDs: [UInt16] = [
        0x0102, 0x0104, 0x0107, 0x0302, 0x0303, 0x0402
    ]

    public static let a5FrameLength = 13
    public static let a5StartByte: UInt8 = 0xA5
    public static let a5SlaveAddress: UInt8 = 0x01
    public static let a5HostPCAddress: UInt8 = 0x40
    public static let a5HostBLEAddress: UInt8 = 0x80
    public static let a5DataLength: UInt8 = 0x08

    public static let modbusDeviceAddress: UInt8 = 0xD2
    public static let modbus81RequestAddress: UInt8 = 0x81
    public static let modbus81ResponseAddress: UInt8 = 0x51
    public static let modbusReadHoldingFunction: UInt8 = 0x03
    public static let modbusRequestLength = 8
    public static let modbusBulkStartRegister: UInt16 = 0x0000
    public static let modbusBulkRegisterCount: UInt16 = 0x003E
    public static let modbus81BulkStartRegister: UInt16 = 0x0000
    public static let modbus81BulkRegisterCount: UInt16 = 0x0040
    public static let modbus81MinBulkByteCount = 124

    /// `D2 03 00 00 00 3E D7 B9` (62 holding registers starting at `0x0000`).
    public static let queryModbusBulk = buildModbusReadRequest(
        startRegister: modbusBulkStartRegister,
        registerCount: modbusBulkRegisterCount
    )

    /// `81 03 00 00 00 40 5B FA` (64 holding registers starting at `0x0000` for 48S Daly / 100Balance boards).
    public static let queryModbus81Bulk = buildModbus81ReadRequest(
        startRegister: modbus81BulkStartRegister,
        registerCount: modbus81BulkRegisterCount
    )

    /// Extracts the 2-byte little-endian Bluetooth manufacturer company ID using a pure `[UInt8]` copy.
    public static func extractManufacturerCompanyID(from data: Data?) -> UInt16? {
        guard let data else { return nil }
        let bytes = [UInt8](data)
        guard bytes.count >= 2 else { return nil }
        return u16LE(bytes, offset: 0)
    }

    public static func buildA5ReadRequest(command: DalyReadOnlyCommand, hostAddress: UInt8 = a5HostBLEAddress) -> Data {
        let addr = (hostAddress == a5HostPCAddress || hostAddress == a5HostBLEAddress) ? hostAddress : a5HostBLEAddress
        var bytes: [UInt8] = [a5StartByte, addr, command.rawValue, a5DataLength, 0, 0, 0, 0, 0, 0, 0, 0]
        bytes.append(computeSum8(bytes))
        return Data(bytes)
    }

    public static func buildModbusReadRequest(startRegister: UInt16, registerCount: UInt16) -> Data {
        buildModbusReadRequestFrame(deviceAddress: modbusDeviceAddress, startRegister: startRegister, registerCount: registerCount)
    }

    public static func buildModbus81ReadRequest(
        startRegister: UInt16 = modbus81BulkStartRegister,
        registerCount: UInt16 = modbus81BulkRegisterCount
    ) -> Data {
        buildModbusReadRequestFrame(deviceAddress: modbus81RequestAddress, startRegister: startRegister, registerCount: registerCount)
    }

    private static func buildModbusReadRequestFrame(deviceAddress: UInt8, startRegister: UInt16, registerCount: UInt16) -> Data {
        let clampedCount = max(UInt16(1), min(UInt16(125), registerCount))
        let body: [UInt8] = [
            deviceAddress, modbusReadHoldingFunction,
            UInt8(startRegister >> 8), UInt8(startRegister & 0xFF),
            UInt8(clampedCount >> 8), UInt8(clampedCount & 0xFF)
        ]
        let crc = crc16Modbus(body)
        return Data(body + [UInt8(crc & 0xFF), UInt8(crc >> 8)])
    }

    public static func computeSum8(_ bytes: [UInt8]) -> UInt8 {
        UInt8(bytes.reduce(0) { ($0 + Int($1)) & 0xFF })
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

    public static func verifyA5Checksum(_ data: Data) -> Bool { verifyA5Checksum([UInt8](data)) }

    public static func verifyA5Checksum(_ bytes: [UInt8]) -> Bool {
        bytes.count == a5FrameLength && bytes[0] == a5StartByte && bytes[3] == a5DataLength
            && computeSum8(Array(bytes[0..<12])) == bytes[12]
    }

    public static func verifyA5Response(_ bytes: [UInt8]) -> Bool {
        verifyA5Checksum(bytes) && bytes[1] == a5SlaveAddress && DalyReadOnlyCommand(rawValue: bytes[2]) != nil
    }

    public static func verifyA5ReadRequest(_ data: Data) -> Bool { verifyA5ReadRequest([UInt8](data)) }

    public static func verifyA5ReadRequest(_ bytes: [UInt8]) -> Bool {
        verifyA5Checksum(bytes)
            && (bytes[1] == a5HostPCAddress || bytes[1] == a5HostBLEAddress)
            && DalyReadOnlyCommand(rawValue: bytes[2]) != nil
            && bytes[4..<12].allSatisfy { $0 == 0x00 }
    }

    public static func verifyModbusReadRequest(_ data: Data) -> Bool { verifyModbusReadRequest([UInt8](data)) }

    public static func verifyModbusReadRequest(_ bytes: [UInt8]) -> Bool {
        guard bytes.count == modbusRequestLength,
              (bytes[0] == modbusDeviceAddress || bytes[0] == modbus81RequestAddress),
              bytes[1] == modbusReadHoldingFunction else { return false }
        let qty = u16BE(bytes, offset: 4)
        guard (1...125).contains(qty) else { return false }
        return crc16Modbus(Array(bytes[0..<6])) == u16LE(bytes, offset: 6)
    }

    public static func verifyModbus81ReadRequest(_ data: Data) -> Bool { verifyModbus81ReadRequest([UInt8](data)) }

    public static func verifyModbus81ReadRequest(_ bytes: [UInt8]) -> Bool {
        guard bytes.count == modbusRequestLength,
              bytes[0] == modbus81RequestAddress,
              bytes[1] == modbusReadHoldingFunction else { return false }
        let qty = u16BE(bytes, offset: 4)
        guard (1...125).contains(qty) else { return false }
        return crc16Modbus(Array(bytes[0..<6])) == u16LE(bytes, offset: 6)
    }

    public static func verifyModbusResponse(_ data: Data) -> Bool { verifyModbusResponse([UInt8](data)) }

    public static func verifyModbusResponse(_ bytes: [UInt8]) -> Bool {
        guard bytes.count >= 7,
              (bytes[0] == modbusDeviceAddress || bytes[0] == modbus81ResponseAddress),
              bytes[1] == modbusReadHoldingFunction else { return false }
        let byteCount = Int(bytes[2])
        guard byteCount >= 2, byteCount % 2 == 0, byteCount <= 250 else { return false }
        let expectedLen = 5 + byteCount
        guard bytes.count == expectedLen else { return false }
        return crc16Modbus(Array(bytes[0..<(expectedLen - 2)])) == u16LE(bytes, offset: expectedLen - 2)
    }

    public static func verifyModbus81Response(_ data: Data) -> Bool { verifyModbus81Response([UInt8](data)) }

    public static func verifyModbus81Response(_ bytes: [UInt8]) -> Bool {
        guard bytes.count >= 7,
              bytes[0] == modbus81ResponseAddress,
              bytes[1] == modbusReadHoldingFunction else { return false }
        let byteCount = Int(bytes[2])
        guard byteCount >= 2, byteCount % 2 == 0, byteCount <= 250 else { return false }
        let expectedLen = 5 + byteCount
        guard bytes.count == expectedLen else { return false }
        return crc16Modbus(Array(bytes[0..<(expectedLen - 2)])) == u16LE(bytes, offset: expectedLen - 2)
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

    public static func parseFrame(
        _ data: Data,
        variant: DalyBMSProtocolVariant = .auto,
        invertCurrentPolarity: Bool = false,
        modbusStartRegister: UInt16 = modbusBulkStartRegister
    ) -> DalyBMSDecodedFrame? {
        let bytes = [UInt8](data)
        guard !bytes.isEmpty else { return nil }

        if bytes[0] == a5StartByte {
            guard (variant == .auto || variant == .classicA5),
                  verifyA5Response(bytes),
                  let cmd = DalyReadOnlyCommand(rawValue: bytes[2]) else { return nil }
            return decodeA5Response(bytes, command: cmd, invertCurrentPolarity: invertCurrentPolarity)
        }
        if bytes[0] == modbusDeviceAddress {
            guard (variant == .auto || variant == .modbusD2), verifyModbusResponse(bytes) else { return nil }
            return decodeModbusResponse(bytes, startRegister: modbusStartRegister, invertCurrentPolarity: invertCurrentPolarity)
                .map { .modbusStatus($0) }
        }
        if bytes[0] == modbus81ResponseAddress {
            guard (variant == .auto || variant == .modbus81), verifyModbus81Response(bytes) else { return nil }
            return decodeModbus81Response(bytes, invertCurrentPolarity: invertCurrentPolarity)
                .map { .modbusStatus($0) }
        }
        return nil
    }

    private static func decodeA5Response(_ bytes: [UInt8], command: DalyReadOnlyCommand, invertCurrentPolarity: Bool) -> DalyBMSDecodedFrame {
        switch command {
        case .packStatus:
            let rawPack = u16BE(bytes, offset: 4)
            let rawAcq = u16BE(bytes, offset: 6)
            let cumV: Double? = (rawPack != 0xFFFF && Double(rawPack) * 0.1 <= 200.0) ? Double(rawPack) * 0.1 : nil
            let acqV: Double? = (rawAcq != 0xFFFF && Double(rawAcq) * 0.1 <= 200.0) ? Double(rawAcq) * 0.1 : nil
            let packV: Double? = (cumV ?? 0.0) > 0.0 ? cumV : ((acqV ?? 0.0) > 0.0 ? acqV : cumV)
            let rawCurrentU16 = u16BE(bytes, offset: 8)
            var rawCurrentAmps: Double?
            if rawCurrentU16 != 0xFFFF {
                let candidate = (Double(rawCurrentU16) - 30_000.0) * 0.1
                if candidate.isFinite && abs(candidate) <= 1000.0 { rawCurrentAmps = normalizeZero(candidate) }
            }
            let dischargeCurrent = applyPolarity(rawCurrentAmps, invertPolarity: invertCurrentPolarity)
            let dischargePower = computeDischargePower(packVoltageVolts: packV, dischargeCurrentAmps: dischargeCurrent)
            let rawSOC = u16BE(bytes, offset: 10)
            let soc: Double? = (rawSOC != 0xFFFF && rawSOC <= 1050) ? min(100.0, Double(rawSOC) * 0.1) : nil
            return .a5PackStatus(DalyA5PackStatus(
                packVoltageVolts: packV, acquisitionVoltageVolts: acqV, rawCurrentAmps: rawCurrentAmps,
                dischargeCurrentAmps: dischargeCurrent, dischargePowerWatts: dischargePower, socPercent: soc
            ))

        case .cellExtreme:
            let maxMv = u16BE(bytes, offset: 4), maxIdx = Int(bytes[6])
            let minMv = u16BE(bytes, offset: 7), minIdx = Int(bytes[9])
            let maxV = sanitizeCellVolts(maxMv), minV = sanitizeCellVolts(minMv)
            let delta: Double? = (maxV != nil && minV != nil && maxMv >= minMv) ? Double(maxMv - minMv) : nil
            return .a5CellExtreme(DalyA5CellExtreme(
                maxCellVoltageVolts: maxV, maxCellIndex: (1...48).contains(maxIdx) ? maxIdx : nil,
                minCellVoltageVolts: minV, minCellIndex: (1...48).contains(minIdx) ? minIdx : nil, deltaCellMv: delta
            ))

        case .tempExtreme:
            let maxIdx = Int(bytes[5]), minIdx = Int(bytes[7])
            return .a5TempExtreme(DalyA5TempExtreme(
                maxTempC: decodeTempByte(bytes[4]), maxTempIndex: (1...16).contains(maxIdx) ? maxIdx : nil,
                minTempC: decodeTempByte(bytes[6]), minTempIndex: (1...16).contains(minIdx) ? minIdx : nil
            ))

        case .mosAndCapacity:
            let rawRem = u32BE(bytes, offset: 8)
            let remAh: Double? = (rawRem != 0xFFFF_FFFF) ? sanitizeCapacityAh(Double(rawRem) / 1000.0) : nil
            return .a5MOSStatus(DalyA5MOSStatus(
                bmsState: bytes[4], chargingMOSFET: bytes[5] != 0, dischargingMOSFET: bytes[6] != 0,
                bmsLife: bytes[7], remainingCapacityAh: remAh
            ))

        case .systemCounts:
            let rawCells = Int(bytes[4]), rawTemps = Int(bytes[5]), rawCycles = u16BE(bytes, offset: 9)
            return .a5SystemCounts(DalyA5SystemCounts(
                cellCount: (1...48).contains(rawCells) ? rawCells : nil,
                tempSensorCount: (0...16).contains(rawTemps) ? rawTemps : nil,
                chargerConnected: bytes[6] != 0, loadConnected: bytes[7] != 0, ioState: bytes[8],
                cycles: rawCycles != 0xFFFF ? Int(rawCycles) : nil
            ))

        case .cellVoltages:
            let frameIdx = Int(bytes[4])
            guard (1...16).contains(frameIdx) else { return .a5CellVoltages(DalyA5CellVoltages(frameIndex: frameIdx, cells: [])) }
            var cells: [DalyIndexedValue] = []
            for slot in 0..<3 {
                if let volts = sanitizeCellVolts(u16BE(bytes, offset: 5 + slot * 2)) {
                    let cellNumber = (frameIdx - 1) * 3 + slot + 1
                    if cellNumber <= 48 { cells.append(DalyIndexedValue(index: cellNumber, value: volts)) }
                }
            }
            return .a5CellVoltages(DalyA5CellVoltages(frameIndex: frameIdx, cells: cells))

        case .temperatures:
            let frameIdx = Int(bytes[4])
            guard (1...3).contains(frameIdx) else { return .a5Temperatures(DalyA5Temperatures(frameIndex: frameIdx, temperatures: [])) }
            var temps: [DalyIndexedValue] = []
            for slot in 0..<7 {
                if let tempC = decodeTempByte(bytes[5 + slot]) {
                    let sensorNumber = (frameIdx - 1) * 7 + slot + 1
                    if sensorNumber <= 16 { temps.append(DalyIndexedValue(index: sensorNumber, value: tempC)) }
                }
            }
            return .a5Temperatures(DalyA5Temperatures(frameIndex: frameIdx, temperatures: temps))

        case .cellBalancing:
            let mask = Array(bytes[4..<10])
            let active = (0..<48).compactMap { bit -> Int? in
                (mask[bit / 8] & (1 << (bit % 8))) != 0 ? (bit + 1) : nil
            }
            return .a5Balancing(DalyA5Balancing(maskBytes: mask, activeCellIndices: active))

        case .faultFlags:
            let rawBytes = Array(bytes[4..<12])
            let hex = "0x" + rawBytes.map { String(format: "%02X", $0) }.joined()
            let faultCode = (UInt64(u32BE(rawBytes, offset: 0)) << 32) | UInt64(u32BE(rawBytes, offset: 4))
            return .a5Faults(DalyA5Faults(
                rawMaskHex: hex,
                rawBytes: rawBytes,
                activeFaults: decodeA5FaultDescriptions(rawBytes),
                faultCode: faultCode
            ))
        }
    }

    private static func decodeModbusResponse(_ bytes: [UInt8], startRegister: UInt16, invertCurrentPolarity: Bool) -> DalyModbusReading? {
        let regCount = Int(bytes[2]) / 2
        guard regCount >= 1 else { return nil }

        var cells: [DalyIndexedValue] = []
        var temps: [DalyIndexedValue] = []
        var packVoltageVolts: Double?
        var rawCurrentAmps: Double?
        var socPercent: Double?
        var fallbackMaxCellV: Double?
        var fallbackMinCellV: Double?
        var remainingCapacityAh: Double?
        var reportedCellCount: Int?
        var reportedTempCount: Int?
        var cycles: Int?
        var balancingActive: Bool?
        var chargeMosfetOn: Bool?
        var dischargeMosfetOn: Bool?
        var reportedDeltaCellMv: Int?
        var errWords: [UInt16] = []
        var statusWord: UInt16?
        var faultWord3A: UInt16?
        var faultWord3B: UInt16?
        var faultWord3C: UInt16?
        var faultWord3D: UInt16?

        for idx in 0..<regCount {
            let regAddr = Int(startRegister) + idx
            let raw = u16BE(bytes, offset: 3 + idx * 2)
            switch regAddr {
            case 0x0000...0x001F:
                if let volts = sanitizeCellVolts(raw) { cells.append(DalyIndexedValue(index: regAddr + 1, value: volts)) }
            case 0x0020...0x0027:
                if raw <= 0x00FF, let tempC = decodeTempByte(UInt8(raw)) {
                    temps.append(DalyIndexedValue(index: regAddr - 0x0020 + 1, value: tempC))
                }
            case 0x0028:
                if raw != 0xFFFF {
                    let v = Double(raw) * 0.1
                    if v.isFinite, (5.0...200.0).contains(v) { packVoltageVolts = v }
                }
            case 0x0029:
                if raw != 0xFFFF {
                    let amps = (Double(raw) - 30_000.0) * 0.1
                    if amps.isFinite, abs(amps) <= 1000.0 { rawCurrentAmps = normalizeZero(amps) }
                }
            case 0x002A:
                if raw != 0xFFFF, raw <= 1050 { socPercent = min(100.0, Double(raw) * 0.1) }
            case 0x002B:
                fallbackMaxCellV = sanitizeCellVolts(raw)
            case 0x002C:
                fallbackMinCellV = sanitizeCellVolts(raw)
            case 0x0030:
                if raw != 0xFFFF { remainingCapacityAh = sanitizeCapacityAh(Double(raw) * 0.1) }
            case 0x0031:
                if raw != 0xFFFF, raw > 0 { reportedCellCount = min(32, Int(raw)) }
            case 0x0032:
                if raw != 0xFFFF, raw > 0 { reportedTempCount = min(8, Int(raw)) }
            case 0x0033:
                if raw != 0xFFFF { cycles = Int(raw) }
            case 0x0034:
                if raw != 0xFFFF { balancingActive = (raw != 0) }
            case 0x0035:
                if raw != 0xFFFF { chargeMosfetOn = (raw != 0) }
            case 0x0036:
                if raw != 0xFFFF { dischargeMosfetOn = (raw != 0) }
            case 0x0038:
                if raw != 0xFFFF, raw <= 5500 { reportedDeltaCellMv = Int(raw) }
            case 0x003A:
                errWords.append(raw)
                faultWord3A = raw
            case 0x003B:
                errWords.append(raw)
                faultWord3B = raw
            case 0x003C:
                errWords.append(raw)
                faultWord3C = raw
            case 0x003D:
                statusWord = raw
                faultWord3D = raw
            default:
                break
            }
        }

        if let maxCells = reportedCellCount {
            cells = cells.filter { $0.index <= maxCells }
        }
        if let maxTemps = reportedTempCount {
            temps = temps.filter { $0.index <= maxTemps }
        }

        let resolvedCellCount = reportedCellCount ?? (cells.isEmpty ? nil : cells.count)
        let resolvedTempCount = reportedTempCount ?? (temps.isEmpty ? nil : temps.count)

        let dischargeCurrent = applyPolarity(rawCurrentAmps, invertPolarity: invertCurrentPolarity)
        let dischargePower = computeDischargePower(packVoltageVolts: packVoltageVolts, dischargeCurrentAmps: dischargeCurrent)
        let maxEntry = cells.max(by: { $0.value < $1.value })
        let minEntry = cells.min(by: { $0.value < $1.value })
        let maxCellV = maxEntry?.value ?? fallbackMaxCellV
        let minCellV = minEntry?.value ?? fallbackMinCellV
        let avgCellV: Double? = cells.isEmpty ? nil : {
            let m = cells.reduce(0.0) { $0 + $1.value } / Double(cells.count)
            return m.isFinite ? m : nil
        }()
        let computedDeltaMv: Double? = {
            guard let minV = minCellV, let maxV = maxCellV, maxV >= minV else { return nil }
            let diff = (maxV - minV) * 1000.0
            return diff.isFinite ? diff : nil
        }()
        let deltaMv: Double? = {
            if let reported = reportedDeltaCellMv, reported > 0 {
                return Double(reported)
            }
            if let computed = computedDeltaMv {
                return computed
            }
            return reportedDeltaCellMv.map(Double.init)
        }()

        let faultCode: UInt64
        if faultWord3A != nil || faultWord3B != nil || faultWord3C != nil || faultWord3D != nil {
            let wordA = UInt64(faultWord3A ?? 0) << 48
            let wordB = UInt64(faultWord3B ?? 0) << 32
            let wordC = UInt64(faultWord3C ?? 0) << 16
            let wordD = UInt64(faultWord3D ?? 0)
            faultCode = (wordA | wordB) | (wordC | wordD)
        } else {
            faultCode = 0
        }
        let faultSummary: String? = faultCode == 0 ? nil : String(format: "达锂告警 0x%llX", faultCode)

        return DalyModbusReading(
            cells: cells, temperatures: temps, packVoltageVolts: packVoltageVolts,
            rawCurrentAmps: rawCurrentAmps, dischargeCurrentAmps: dischargeCurrent,
            dischargePowerWatts: dischargePower, socPercent: socPercent,
            maxCellVoltageVolts: maxCellV, maxCellIndex: maxEntry?.index,
            minCellVoltageVolts: minCellV, minCellIndex: minEntry?.index,
            deltaCellMv: deltaMv, avgCellVoltageVolts: avgCellV,
            maxTempC: temps.map(\.value).max(), minTempC: temps.map(\.value).min(),
            errorWords: errWords, statusWord: statusWord,
            rawHex: bytes.map { String(format: "%02X", $0) }.joined(separator: " "),
            protocolVariant: .modbusD2,
            cellCount: resolvedCellCount,
            tempSensorCount: resolvedTempCount,
            remainingCapacityAh: remainingCapacityAh,
            cycles: cycles,
            balancingActive: balancingActive,
            chargeMosfetOn: chargeMosfetOn,
            dischargeMosfetOn: dischargeMosfetOn,
            faultCode: faultCode,
            faultSummary: faultSummary
        )
    }

    private static func decodeModbus81Response(_ bytes: [UInt8], invertCurrentPolarity: Bool) -> DalyModbusReading? {
        let head = 3
        let byteCount = Int(bytes[2])
        guard byteCount >= modbus81MinBulkByteCount, bytes.count >= head + modbus81MinBulkByteCount + 2 else {
            return nil
        }

        let rawVoltage = u16BE(bytes, offset: head + 112)
        var packVoltageVolts: Double?
        if rawVoltage != 0xFFFF {
            let v = Double(rawVoltage) * 0.1
            if v.isFinite, (5.0...250.0).contains(v) { packVoltageVolts = v }
        }

        let rawCurrentU16 = u16BE(bytes, offset: head + 114)
        var rawCurrentAmps: Double?
        if rawCurrentU16 != 0xFFFF {
            let amps = (Double(rawCurrentU16) - 30_000.0) * 0.1
            if amps.isFinite, abs(amps) <= 1000.0 { rawCurrentAmps = normalizeZero(amps) }
        }

        let rawSOC = u16BE(bytes, offset: head + 116)
        let socPercent: Double? = (rawSOC != 0xFFFF && rawSOC <= 1050) ? min(100.0, Double(rawSOC) * 0.1) : nil

        let rawCellCount = u16BE(bytes, offset: head + 120)
        let reportedCellCount: Int? = (rawCellCount != 0xFFFF && rawCellCount > 0) ? min(48, Int(rawCellCount)) : nil

        let rawTempCount = u16BE(bytes, offset: head + 122)
        let reportedTempCount: Int? = (rawTempCount != 0xFFFF && rawTempCount > 0) ? min(8, Int(rawTempCount)) : nil

        let maxCellSlots = reportedCellCount ?? 48
        var cells: [DalyIndexedValue] = []
        cells.reserveCapacity(maxCellSlots)
        for i in 0..<maxCellSlots {
            let mv = u16BE(bytes, offset: head + i * 2)
            if let volts = sanitizeCellVolts(mv) {
                cells.append(DalyIndexedValue(index: i + 1, value: volts))
            }
        }

        let maxTempSlots = reportedTempCount ?? 8
        var temps: [DalyIndexedValue] = []
        temps.reserveCapacity(maxTempSlots)
        let tempBase = head + 48 * 2
        for i in 0..<maxTempSlots {
            let pos = tempBase + i * 2
            guard pos + 2 <= head + 112 else { break }
            let raw = u16BE(bytes, offset: pos)
            if raw > 0, raw <= 170 {
                let c = Double(raw) - 40.0
                if c >= -40.0 && c <= 130.0 {
                    temps.append(DalyIndexedValue(index: i + 1, value: c))
                }
            }
        }

        let resolvedCellCount = reportedCellCount ?? (cells.isEmpty ? nil : cells.count)
        let resolvedTempCount = reportedTempCount ?? (temps.isEmpty ? nil : temps.count)

        let dischargeCurrent = applyPolarity(rawCurrentAmps, invertPolarity: invertCurrentPolarity)
        let dischargePower = computeDischargePower(packVoltageVolts: packVoltageVolts, dischargeCurrentAmps: dischargeCurrent)
        let maxEntry = cells.max(by: { $0.value < $1.value })
        let minEntry = cells.min(by: { $0.value < $1.value })
        let maxCellV = maxEntry?.value
        let minCellV = minEntry?.value
        let avgCellV: Double? = cells.isEmpty ? nil : {
            let m = cells.reduce(0.0) { $0 + $1.value } / Double(cells.count)
            return m.isFinite ? m : nil
        }()
        let deltaMv: Double? = {
            guard let minV = minCellV, let maxV = maxCellV, maxV >= minV else { return nil }
            let diff = (maxV - minV) * 1000.0
            return diff.isFinite ? diff : nil
        }()

        return DalyModbusReading(
            cells: cells, temperatures: temps, packVoltageVolts: packVoltageVolts,
            rawCurrentAmps: rawCurrentAmps, dischargeCurrentAmps: dischargeCurrent,
            dischargePowerWatts: dischargePower, socPercent: socPercent,
            maxCellVoltageVolts: maxCellV, maxCellIndex: maxEntry?.index,
            minCellVoltageVolts: minCellV, minCellIndex: minEntry?.index,
            deltaCellMv: deltaMv, avgCellVoltageVolts: avgCellV,
            maxTempC: temps.map(\.value).max(), minTempC: temps.map(\.value).min(),
            errorWords: [], statusWord: nil,
            rawHex: bytes.map { String(format: "%02X", $0) }.joined(separator: " "),
            protocolVariant: .modbus81,
            cellCount: resolvedCellCount,
            tempSensorCount: resolvedTempCount
        )
    }

    private static func decodeA5FaultDescriptions(_ d: [UInt8]) -> [String] {
        guard d.count == 8 else { return [] }
        let labels: [(Int, UInt8, String)] = [
            (0, 0x01, "Cell OVP L1"), (0, 0x02, "Cell OVP L2"), (0, 0x04, "Cell UVP L1"), (0, 0x08, "Cell UVP L2"),
            (0, 0x10, "Pack OVP L1"), (0, 0x20, "Pack OVP L2"), (0, 0x40, "Pack UVP L1"), (0, 0x80, "Pack UVP L2"),
            (1, 0x01, "Charge OTP L1"), (1, 0x02, "Charge OTP L2"), (1, 0x04, "Charge UTP L1"), (1, 0x08, "Charge UTP L2"),
            (1, 0x10, "Discharge OTP L1"), (1, 0x20, "Discharge OTP L2"), (1, 0x40, "Discharge UTP L1"), (1, 0x80, "Discharge UTP L2"),
            (2, 0x01, "Charge OCP L1"), (2, 0x02, "Charge OCP L2"), (2, 0x04, "Discharge OCP L1"), (2, 0x08, "Discharge OCP L2"),
            (2, 0x10, "SOC High L1"), (2, 0x20, "SOC High L2"), (2, 0x40, "SOC Low L1"), (2, 0x80, "SOC Low L2"),
            (3, 0x01, "Cell Diff High"), (3, 0x02, "Temp Diff High"),
            (4, 0x01, "Charge MOS OTP"), (4, 0x02, "Discharge MOS OTP"),
            (4, 0x04, "Charge MOS Sensor Fault"), (4, 0x08, "Discharge MOS Sensor Fault"),
            (4, 0x10, "Charge MOS Adhesion"), (4, 0x20, "Discharge MOS Adhesion"),
            (4, 0x40, "Charge MOS Open"), (4, 0x80, "Discharge MOS Open"),
            (5, 0x01, "AFE Collect Chip Fault"), (5, 0x02, "Voltage Collect Drop"),
            (5, 0x04, "Cell Temp Sensor Fault"), (5, 0x08, "EEPROM Fault")
        ]
        var result = labels.compactMap { (b, m, title) in (d[b] & m) != 0 ? title : nil }
        if result.isEmpty && d.contains(where: { $0 != 0 }) { result.append("Hardware Fault") }
        return result
    }

    public static func applyPolarity(_ rawAmps: Double?, invertPolarity: Bool) -> Double? {
        rawAmps.map { normalizeZero(invertPolarity ? $0 : -$0) }
    }

    public static func computeDischargePower(packVoltageVolts: Double?, dischargeCurrentAmps: Double?) -> Double? {
        guard let v = packVoltageVolts, let i = dischargeCurrentAmps else { return nil }
        let p = v * i
        return p.isFinite ? normalizeZero(p) : nil
    }

    private static func normalizeZero(_ value: Double) -> Double { value == 0.0 ? 0.0 : value }
    private static func decodeTempByte(_ raw: UInt8) -> Double? { (1...190).contains(raw) ? Double(raw) - 40.0 : nil }
    private static func sanitizeCellVolts(_ mv: UInt16) -> Double? { (500...5500).contains(mv) ? Double(mv) * 0.001 : nil }
    private static func sanitizeCapacityAh(_ ah: Double) -> Double? { (ah.isFinite && (0.0...10_000.0).contains(ah)) ? ah : nil }
    public static func u16LE(_ bytes: [UInt8], offset: Int) -> UInt16 { UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8) }
    public static func u16BE(_ bytes: [UInt8], offset: Int) -> UInt16 { (UInt16(bytes[offset]) << 8) | UInt16(bytes[offset + 1]) }
    public static func u32BE(_ bytes: [UInt8], offset: Int) -> UInt32 {
        (UInt32(bytes[offset]) << 24) | (UInt32(bytes[offset + 1]) << 16) | (UInt32(bytes[offset + 2]) << 8) | UInt32(bytes[offset + 3])
    }
}

/// Bounded `[UInt8]`-backed tri-protocol (`0xA5`, `0xD2`, `0x81`/`0x51`) Daly BMS BLE MTU frame accumulator.
public struct DalyBMSFrameAccumulator: Sendable {
    private var buffer: [UInt8] = []
    public private(set) var validFrames: Int = 0
    public private(set) var checksumErrors: Int = 0
    private let maxBufferSize = 4096

    public init() {}

    public mutating func reset() { buffer.removeAll(keepingCapacity: true) }

    public mutating func feed(_ chunk: Data, variant: DalyBMSProtocolVariant = .auto) -> [Data] {
        let incoming = [UInt8](chunk)
        guard !incoming.isEmpty else { return [] }
        buffer.append(contentsOf: incoming)
        if buffer.count > maxBufferSize { buffer.removeFirst(buffer.count - maxBufferSize) }

        let allowA5 = (variant == .auto || variant == .classicA5)
        let allowD2 = (variant == .auto || variant == .modbusD2)
        let allow81 = (variant == .auto || variant == .modbus81)
        var frames: [Data] = []

        while !buffer.isEmpty {
            guard let startIdx = buffer.firstIndex(where: {
                (allowA5 && $0 == DalyBMSProtocol.a5StartByte)
                    || (allowD2 && $0 == DalyBMSProtocol.modbusDeviceAddress)
                    || (allow81 && ($0 == DalyBMSProtocol.modbus81ResponseAddress || $0 == DalyBMSProtocol.modbus81RequestAddress))
            }) else {
                buffer.removeAll(keepingCapacity: true)
                break
            }
            if startIdx > 0 { buffer.removeFirst(startIdx) }

            let header = buffer[0]
            if header == DalyBMSProtocol.a5StartByte {
                guard buffer.count >= 4 else { return frames }
                let addr = buffer[1], cmd = buffer[2], dlen = buffer[3]
                let isHost = (addr == DalyBMSProtocol.a5HostPCAddress || addr == DalyBMSProtocol.a5HostBLEAddress)
                let isSlave = (addr == DalyBMSProtocol.a5SlaveAddress)
                guard (isSlave || isHost), DalyReadOnlyCommand(rawValue: cmd) != nil, dlen == DalyBMSProtocol.a5DataLength else {
                    buffer.removeFirst(1); continue
                }
                guard buffer.count >= DalyBMSProtocol.a5FrameLength else { return frames }
                let candidate = Array(buffer[0..<DalyBMSProtocol.a5FrameLength])
                if isHost && DalyBMSProtocol.verifyA5ReadRequest(candidate) {
                    buffer.removeFirst(DalyBMSProtocol.a5FrameLength); continue
                }
                if isSlave && DalyBMSProtocol.verifyA5Response(candidate) {
                    buffer.removeFirst(DalyBMSProtocol.a5FrameLength); validFrames += 1; frames.append(Data(candidate))
                } else {
                    checksumErrors += 1; buffer.removeFirst(1)
                }
            } else if header == DalyBMSProtocol.modbus81RequestAddress {
                guard buffer.count >= 2 else { return frames }
                guard buffer[1] == DalyBMSProtocol.modbusReadHoldingFunction else { buffer.removeFirst(1); continue }
                guard buffer.count >= DalyBMSProtocol.modbusRequestLength else { return frames }
                if DalyBMSProtocol.verifyModbus81ReadRequest(Array(buffer[0..<DalyBMSProtocol.modbusRequestLength])) {
                    buffer.removeFirst(DalyBMSProtocol.modbusRequestLength)
                } else {
                    buffer.removeFirst(1)
                }
            } else if header == DalyBMSProtocol.modbus81ResponseAddress {
                guard buffer.count >= 3 else { return frames }
                guard buffer[1] == DalyBMSProtocol.modbusReadHoldingFunction else { buffer.removeFirst(1); continue }
                let byteCount = Int(buffer[2])
                guard byteCount >= 2 && byteCount % 2 == 0 && byteCount <= 250 else {
                    buffer.removeFirst(1); continue
                }
                let expectedLen = 5 + byteCount
                guard buffer.count >= expectedLen else { return frames }
                let candidate = Array(buffer[0..<expectedLen])
                if DalyBMSProtocol.verifyModbus81Response(candidate) {
                    buffer.removeFirst(expectedLen); validFrames += 1; frames.append(Data(candidate))
                } else {
                    checksumErrors += 1; buffer.removeFirst(1)
                }
            } else {
                guard buffer.count >= 3 else { return frames }
                guard buffer[1] == DalyBMSProtocol.modbusReadHoldingFunction else { buffer.removeFirst(1); continue }
                let byteCount = Int(buffer[2])
                if byteCount >= 2 && byteCount % 2 == 0 && byteCount <= 250 {
                    let expectedLen = 5 + byteCount
                    if buffer.count < expectedLen {
                        if buffer.count >= DalyBMSProtocol.modbusRequestLength,
                           DalyBMSProtocol.verifyModbusReadRequest(Array(buffer[0..<DalyBMSProtocol.modbusRequestLength])) {
                            buffer.removeFirst(DalyBMSProtocol.modbusRequestLength); continue
                        }
                        return frames
                    }
                    let candidate = Array(buffer[0..<expectedLen])
                    if DalyBMSProtocol.verifyModbusResponse(candidate) {
                        buffer.removeFirst(expectedLen); validFrames += 1; frames.append(Data(candidate))
                    } else if buffer.count < DalyBMSProtocol.modbusRequestLength {
                        return frames
                    } else if DalyBMSProtocol.verifyModbusReadRequest(Array(buffer[0..<DalyBMSProtocol.modbusRequestLength])) {
                        buffer.removeFirst(DalyBMSProtocol.modbusRequestLength)
                    } else {
                        checksumErrors += 1; buffer.removeFirst(1)
                    }
                } else {
                    guard buffer.count >= DalyBMSProtocol.modbusRequestLength else {
                        return frames
                    }
                    if DalyBMSProtocol.verifyModbusReadRequest(Array(buffer[0..<DalyBMSProtocol.modbusRequestLength])) {
                        buffer.removeFirst(DalyBMSProtocol.modbusRequestLength)
                    } else {
                        checksumErrors += 1; buffer.removeFirst(1)
                    }
                }
            }
        }
        return frames
    }
}

/// Fail-closed outbound command guard policy for `PluginBatteryDalyBMS`.
public struct DalyBMSCommandGuardPolicy: CommandGuardPolicy, Equatable, Sendable {
    public let policyID: String = "guard.battery.daly_bms"
    public init() {}

    public func validateOutbound(_ frame: Data, permission: BLELinkPermission) -> CommandValidationResult {
        guard permission == .readOnlyTelemetry else {
            return .rejected(reason: "Daly BMS commands are permitted only under readOnlyTelemetry")
        }
        let bytes = [UInt8](frame)
        guard !bytes.isEmpty else { return .rejected(reason: "Empty Daly BMS command") }

        if bytes[0] == DalyBMSProtocol.a5StartByte {
            guard bytes.count == DalyBMSProtocol.a5FrameLength else {
                return .rejected(reason: "Daly 0xA5 request must be 13 bytes (got \(bytes.count)B)")
            }
            guard bytes[1] == DalyBMSProtocol.a5HostPCAddress || bytes[1] == DalyBMSProtocol.a5HostBLEAddress else {
                return .rejected(reason: String(format: "Invalid Daly 0xA5 host address 0x%02X", bytes[1]))
            }
            guard DalyReadOnlyCommand(rawValue: bytes[2]) != nil else {
                return .rejected(reason: String(format: "Blocked non-read-only Daly 0xA5 command 0x%02X", bytes[2]))
            }
            guard bytes[3] == DalyBMSProtocol.a5DataLength else {
                return .rejected(reason: String(format: "Invalid Daly 0xA5 data length 0x%02X", bytes[3]))
            }
            guard bytes[4..<12].allSatisfy({ $0 == 0x00 }) else {
                return .rejected(reason: "Daly 0xA5 read request payload must be all zeros")
            }
            guard DalyBMSProtocol.verifyA5Checksum(bytes) else {
                return .rejected(reason: "Invalid Daly 0xA5 sum8 checksum")
            }
            return .allowed
        }

        if bytes[0] == DalyBMSProtocol.modbusDeviceAddress || bytes[0] == DalyBMSProtocol.modbus81RequestAddress {
            let addrHex = String(format: "0x%02X", bytes[0])
            guard bytes.count == DalyBMSProtocol.modbusRequestLength else {
                return .rejected(reason: "Daly \(addrHex) Modbus request must be 8 bytes (got \(bytes.count)B)")
            }
            guard bytes[1] == DalyBMSProtocol.modbusReadHoldingFunction else {
                return .rejected(reason: String(format: "Blocked non-read-only Daly \(addrHex) Modbus function 0x%02X", bytes[1]))
            }
            let qty = DalyBMSProtocol.u16BE(bytes, offset: 4)
            guard (1...125).contains(qty) else {
                return .rejected(reason: "Daly \(addrHex) Modbus read count \(qty) outside 1...125")
            }
            guard DalyBMSProtocol.verifyModbusReadRequest(bytes) else {
                return .rejected(reason: "Invalid Daly \(addrHex) Modbus CRC-16/MODBUS checksum")
            }
            return .allowed
        }

        return .rejected(reason: String(format: "Unsupported Daly BMS command header 0x%02X", bytes[0]))
    }
}
