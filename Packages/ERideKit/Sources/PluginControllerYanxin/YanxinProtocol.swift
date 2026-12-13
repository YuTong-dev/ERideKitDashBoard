// SPDX-License-Identifier: GPL-3.0-or-later
// Clean-room Yanxin (VIT MCU) 0xAA wire protocol codec, CRC-16/MODBUS validator,
// streaming multi-fragment reassembler, and fail-closed read-only command guard.

import ERideDomain
import Foundation

/// Decoded error response (`cmd == 0x00`) returned by a Yanxin VIT MCU controller.
public struct YanxinErrorReply: Equatable, Sendable {
    public var errCmd: UInt8
    public var errCode: UInt8
    public var errDetail: UInt32
    public init(errCmd: UInt8, errCode: UInt8, errDetail: UInt32 = 0) {
        self.errCmd = errCmd; self.errCode = errCode; self.errDetail = errDetail
    }
}

/// Decoded realtime heartbeat telemetry frame (`cmd == 0x01`) from a Yanxin VIT MCU controller.
public struct YanxinHeartbeatReading: Equatable, Sendable {
    public var busVoltageVolts: Double
    public var busCurrentAmps: Double
    public var rawRpm: Int
    public var phaseCurrentAmps: Double?
    public var mosTempC: Double?
    public var motorTempC: Double?
    public var throttleVolts: Double?
    public var runState: UInt32
    public var chipIoState: UInt32
    public var powerStageEnabled: Bool
    public var brakeActive: Bool
    public var gear: Int?
    public var faultState32: UInt32

    public init(
        busVoltageVolts: Double, busCurrentAmps: Double, rawRpm: Int,
        phaseCurrentAmps: Double? = nil, mosTempC: Double? = nil, motorTempC: Double? = nil,
        throttleVolts: Double? = nil, runState: UInt32 = 0, chipIoState: UInt32 = 0,
        powerStageEnabled: Bool = true, brakeActive: Bool = false, gear: Int? = nil,
        faultState32: UInt32 = 0
    ) {
        self.busVoltageVolts = busVoltageVolts; self.busCurrentAmps = busCurrentAmps; self.rawRpm = rawRpm
        self.phaseCurrentAmps = phaseCurrentAmps; self.mosTempC = mosTempC; self.motorTempC = motorTempC
        self.throttleVolts = throttleVolts; self.runState = runState; self.chipIoState = chipIoState
        self.powerStageEnabled = powerStageEnabled; self.brakeActive = brakeActive
        self.gear = gear; self.faultState32 = faultState32
    }

    public var powerWatts: Double {
        let watts = busVoltageVolts * busCurrentAmps
        return watts.isFinite ? watts : 0.0
    }
}

/// Decoded protocol message reassembled from one or more `0xAA` Yanxin wire frames.
public enum YanxinDecodedMessage: Equatable, Sendable {
    case error(YanxinErrorReply)
    case handshakeAck(commandByte: UInt8)
    case heartbeat(YanxinHeartbeatReading)
    case multiRead(words: [UInt16])
    case readReply(address: UInt16, payload: [UInt8])
    case unknown(commandByte: UInt8)
}

/// Pure `[UInt8]`-backed Yanxin (VIT MCU) wire protocol codec, CRC-16/MODBUS helper, and classifiers.
public enum YanxinProtocol {
    // MARK: - BLE GATT UUIDs

    public static let primaryServiceUUID = "0000FFE0-0000-1000-8000-00805F9B34FB"
    public static let fallbackFFF0ServiceUUID = "0000FFF0-0000-1000-8000-00805F9B34FB"
    public static let fallbackFF00ServiceUUID = "0000FF00-0000-1000-8000-00805F9B34FB"

    public static let notifyFFE1UUID = "0000FFE1-0000-1000-8000-00805F9B34FB"
    public static let writeFFE2UUID = "0000FFE2-0000-1000-8000-00805F9B34FB"
    public static let notifyFFF1UUID = "0000FFF1-0000-1000-8000-00805F9B34FB"
    public static let writeFFF2UUID = "0000FFF2-0000-1000-8000-00805F9B34FB"
    public static let notifyFF01UUID = "0000FF01-0000-1000-8000-00805F9B34FB"
    public static let writeFF02UUID = "0000FF02-0000-1000-8000-00805F9B34FB"

    public static let excludedNordicNUSServiceUUID = "6E400001-B5A3-F393-E0A9-E50E24DCCA9E"
    public static let excludedNinebotNUSServiceUUID = "6E400001-0000-0000-006E-696E65626F74"

    // MARK: - Wire Framing, Command & Register Constants

    public static let headerByte: UInt8 = 0xAA
    public static let deviceID: UInt8 = 0x01
    public static let txProtocolVersion: UInt8 = 3
    public static let maxTxFragmentPayload: Int = 18
    public static let minFrameLengthField: Int = 4
    public static let maxFrameLengthField: Int = 240

    public static let cmdError: UInt8 = 0x00
    public static let cmdHeartbeat: UInt8 = 0x01
    public static let cmdRead: UInt8 = 0x04
    public static let cmdMultiRead: UInt8 = 0x05
    public static let cmdHandshakeLegacy: UInt8 = 0x0F
    public static let cmdHandshakeModern: UInt8 = 0x1F

    /// Strictly read-only outbound commands permitted by `YanxinCommandGuardPolicy`.
    public static let allowedReadOnlyCommands: Set<UInt8> = [
        cmdHandshakeModern, cmdHandshakeLegacy, cmdHeartbeat, cmdRead, cmdMultiRead
    ]

    public static let errCodeInvalidAddr: UInt8 = 2
    public static let errCodeIncompatibleHandshake: UInt8 = 5
    public static let errCodeAuthOrSessionRequired: UInt8 = 6

    public static let regMotorPolePairs: UInt16 = 9
    public static let regWheelCircumferenceMm: UInt16 = 16
    public static let regGearRatioRaw: UInt16 = 17
    public static let regRatedVoltage: UInt16 = 32
    public static let regMaxBusCurrentRaw: UInt16 = 38
    public static let regControllerModel: UInt16 = 0xF800
    public static let regFirmwareVersion: UInt16 = 0xF830

    /// 5 registers = 12B inner payload = 18B wire frame (fits in one default MTU=23 BLE write).
    public static let autoReadParamAddresses: [UInt16] = [
        regMotorPolePairs, regWheelCircumferenceMm, regGearRatioRaw, regRatedVoltage, regMaxBusCurrentRaw
    ]

    /// Fallback single-register read order prioritizing speed-critical wheel circumference and gear ratio.
    public static let singleFallbackOrder: [UInt16] = [
        regWheelCircumferenceMm, regGearRatioRaw, regMotorPolePairs, regRatedVoltage, regMaxBusCurrentRaw
    ]

    public static let activePollIntervalSec: TimeInterval = 0.20
    public static let idlePollIntervalSec: TimeInterval = 0.40
    public static let handshakeProbeTimeoutSec: TimeInterval = 0.55
    public static let passwordRejectedRetryIntervalSec: TimeInterval = 2.50
    public static let metaQueryTimeoutSec: TimeInterval = 0.90

    // MARK: - Manufacturer Data & Device Name Detection

    /// ASCII `"VIT"` (`0x56 0x49 0x54`) signature embedded in manufacturer advertisement payload.
    public static let manufacturerSignatureBytes: [UInt8] = [0x56, 0x49, 0x54]

    /// Known Yanxin customer tag markers inside manufacturer advertisement bytes.
    public static let customerTagMarkers: [(tag: [UInt8], customerId: UInt16)] = [
        ([0x59, 0x58, 0x5A, 0x4E], 2), // YXZN
        ([0x59, 0x58, 0x41, 0x50], 2), // YXAP
        ([0x59, 0x58, 0x4D, 0x56], 3), // YXMV
        ([0x53, 0x4B, 0x46, 0x5A], 4)  // SKFZ
    ]

    public static let excludedNameKeywords: [String] = [
        "NINEBOT", "SEGWAY", "YUANQU", "YUNQU", "FARDRIVER", "CONTROLDM", "FD-", "FD_",
        "LINGBO", "LBMC", "凌博", "SUNIU", "速牛", "HW_", "HOBBYWING", "好盈",
        "AUSI", "玉铖", "APT", "ANPEI", "安沛", "NEOPOLO", "BST-", "BST_", "蓝石", "SPD",
        "ANT@", "ANT-", "ANT_", "ANTBLE", "JK-", "JK_", "JIKONG", "JBD", "XIAOXIANG",
        "DALY", "DL-", "DL_", "DLBMS", "LANBAO", "BLUEBABE", "蓝宝", "LUXING",
        "TIANPOWER", "TIANPWR", "YANYANG", "YY-", "YY_", "YYBMS", "XIAOHA",
        "HBB", "LEDDMX", "LEDLIKE", "YADEA", "YD_", "AIMA", "NIU", "ZEEHO",
        "APPLE", "AIRPOD", "HUAWEI", "HONOR"
    ]

    /// Validates and trims an optional 4-character printable ASCII (`0x21...0x7E`) Yanxin BLE password.
    public static func sanitizePassword(_ raw: String?) -> String {
        guard let raw else { return "" }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let scalars = Array(trimmed.unicodeScalars)
        guard scalars.count == 4,
              scalars.allSatisfy({ $0.value >= 0x21 && $0.value <= 0x7E }) else {
            return ""
        }
        return trimmed
    }

    /// Returns `true` when manufacturer data contains the ASCII `"VIT"` (`56 49 54`) byte signature.
    public static func hasManufacturerSignature(_ manufacturerData: Data?) -> Bool {
        guard let manufacturerData else { return false }
        return containsSubsequence([UInt8](manufacturerData), manufacturerSignatureBytes)
    }

    /// Detects customer ID from manufacturer data when `"VIT"` is present (`YXZN`/`YXAP`->2, `YXMV`->3, `SKFZ`->4, else 0).
    public static func detectCustomerID(fromManufacturerData manufacturerData: Data?) -> UInt16? {
        guard let manufacturerData else { return nil }
        let bytes = [UInt8](manufacturerData)
        guard containsSubsequence(bytes, manufacturerSignatureBytes) else { return nil }
        for marker in customerTagMarkers where containsSubsequence(bytes, marker.tag) {
            return marker.customerId
        }
        return 0
    }

    /// Returns `true` if `rawName` contains any excluded non-Yanxin vendor/BMS keyword or `^LB\d` prefix.
    public static func isExcludedDeviceName(_ rawName: String) -> Bool {
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let upper = trimmed.uppercased()
        if excludedNameKeywords.contains(where: { upper.contains($0) }) { return true }
        let scalars = Array(upper.unicodeScalars)
        if scalars.count >= 3,
           scalars[0].value == 0x4C, scalars[1].value == 0x42,
           scalars[2].value >= 0x30 && scalars[2].value <= 0x39 {
            return true
        }
        return false
    }

    /// Matches official Yanxin BLE name patterns (`<= 16` UTF-8 bytes, exclusions applied):
    /// `VITMC\d+`, `[XY]\d+[A-Z]{0,2}([_-].*)?`, `YX*`, `BLE_VIT*`, `YANXIN*`, `雁鑫*`.
    public static func looksLikeYanxinDeviceName(_ rawName: String) -> Bool {
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf8.count <= 16, !isExcludedDeviceName(trimmed) else { return false }

        let upper = trimmed.uppercased()
        if upper.hasPrefix("YX") || upper.hasPrefix("BLE_VIT") || upper.hasPrefix("YANXIN") || trimmed.hasPrefix("雁鑫") {
            return true
        }

        let scalars = Array(upper.unicodeScalars)
        if upper.hasPrefix("VITMC") {
            guard scalars.count > 5 else { return false }
            for idx in 5..<scalars.count {
                let v = scalars[idx].value
                if v < 0x30 || v > 0x39 { return false }
            }
            return true
        }

        // `[XY]\d+[A-Z]{0,2}(?:[_-].*)?`
        guard let first = scalars.first, first.value == 0x58 || first.value == 0x59 else { return false }
        var idx = 1
        var digitCount = 0
        while idx < scalars.count, scalars[idx].value >= 0x30 && scalars[idx].value <= 0x39 {
            digitCount += 1
            idx += 1
        }
        guard digitCount >= 1 else { return false }

        var letterCount = 0
        while idx < scalars.count, scalars[idx].value >= 0x41 && scalars[idx].value <= 0x5A {
            letterCount += 1
            idx += 1
        }
        guard letterCount <= 2 else { return false }
        if idx == scalars.count { return true }
        let sep = scalars[idx].value
        return sep == 0x5F || sep == 0x2D
    }

    // MARK: - CRC-16/MODBUS & Wire Frame Builders

    /// Standard reflected CRC-16/MODBUS (`init = 0xFFFF`, `poly = 0xA001`) over `bytes[offset ..< offset + length]`.
    public static func crc16Modbus(_ bytes: [UInt8], offset: Int = 0, length: Int? = nil) -> UInt16 {
        guard offset >= 0, offset < bytes.count else { return 0xFFFF }
        let maxAvail = bytes.count - offset
        let take = length.map { max(0, min(maxAvail, $0)) } ?? maxAvail
        guard take > 0 else { return 0xFFFF }
        var crc: UInt16 = 0xFFFF
        for idx in offset..<(offset + take) {
            crc ^= UInt16(bytes[idx])
            for _ in 0..<8 {
                crc = (crc & 1) != 0 ? ((crc >> 1) ^ 0xA001) : (crc >> 1)
            }
        }
        return crc
    }

    /// Wraps an inner payload into one or more `0xAA` wire frames with CRC-16/MODBUS LE.
    public static func buildFrames(
        payload: [UInt8],
        maxFragmentPayload: Int = maxTxFragmentPayload,
        protocolVersion: UInt8 = txProtocolVersion
    ) -> [Data] {
        guard !payload.isEmpty else { return [] }
        let chunkLimit = max(1, min(230, maxFragmentPayload))
        var result: [Data] = []
        var offset = 0
        var frameIdx: UInt8 = 0

        while offset < payload.count {
            let remaining = payload.count - offset
            let take = min(remaining, chunkLimit)
            let hasMore = remaining > take
            let ctrl: UInt8 = ((protocolVersion & 0x0F) << 4) | (hasMore ? 0x03 : 0x01)
            let lengthField = UInt8((take + 4) & 0xFF)

            var frame: [UInt8] = [headerByte, lengthField, frameIdx, ctrl]
            frame.append(contentsOf: payload[offset..<(offset + take)])
            let crc = crc16Modbus(frame, offset: 1, length: frame.count - 1)
            frame.append(UInt8(crc & 0xFF))
            frame.append(UInt8((crc >> 8) & 0xFF))
            result.append(Data(frame))

            offset += take
            if hasMore && frameIdx == UInt8.max { break }
            frameIdx &+= 1
        }
        return result
    }

    public static func buildHandshakeFrame(
        password: String = "",
        customerId: UInt16 = 2,
        commandByte: UInt8 = cmdHandshakeModern
    ) -> Data {
        let cmd: UInt8 = (commandByte == cmdHandshakeLegacy) ? cmdHandshakeLegacy : cmdHandshakeModern
        let cleanPw = sanitizePassword(password)
        var pwBytes: [UInt8] = [0, 0, 0, 0]
        let scalars = Array(cleanPw.unicodeScalars)
        if scalars.count == 4 {
            for idx in 0..<4 {
                pwBytes[idx] = UInt8(scalars[idx].value & 0xFF)
            }
        }
        let cidHi = UInt8((customerId >> 8) & 0xFF)
        let cidLo = UInt8(customerId & 0xFF)
        let payload: [UInt8] = [deviceID, cmd, pwBytes[0], pwBytes[1], pwBytes[2], pwBytes[3], cidHi, cidLo]
        return buildFrames(payload: payload).first ?? Data()
    }

    public static func buildHeartbeatFrame(seq: UInt8, prevSeq: UInt8) -> Data {
        let payload: [UInt8] = [deviceID, cmdHeartbeat, seq, prevSeq, 0x00, 0x00, 0x00, 0x00]
        return buildFrames(payload: payload).first ?? Data()
    }

    public static func buildReadFrame(address: UInt16) -> Data {
        let payload: [UInt8] = [deviceID, cmdRead, UInt8(address & 0xFF), UInt8((address >> 8) & 0xFF), 0x00, 0x00]
        return buildFrames(payload: payload).first ?? Data()
    }

    public static func buildMultiReadFrame(addresses: [UInt16]) -> Data {
        var payload: [UInt8] = [deviceID, cmdMultiRead]
        for addr in addresses {
            payload.append(UInt8(addr & 0xFF))
            payload.append(UInt8((addr >> 8) & 0xFF))
        }
        return buildFrames(payload: payload).first ?? Data()
    }

    public static func isValidWireFrame(_ data: Data) -> Bool {
        isValidWireFrame([UInt8](data))
    }

    public static func isValidWireFrame(_ frame: [UInt8]) -> Bool {
        guard frame.count >= 6, frame[0] == headerByte else { return false }
        let len = Int(frame[1])
        guard len >= minFrameLengthField, len <= maxFrameLengthField, frame.count == len + 2 else { return false }
        let expected = crc16Modbus(frame, offset: 1, length: len - 1)
        let actualLo = UInt16(frame[len])
        let actualHi = UInt16(frame[len + 1]) << 8
        return expected == (actualLo | actualHi)
    }

    // MARK: - Reassembled Message Decoding

    /// Decodes a reassembled inner protocol payload (`[deviceID, cmd, ...]`).
    public static func parseMessage(_ msg: [UInt8]) -> YanxinDecodedMessage? {
        guard msg.count >= 2 else { return nil }
        let cmd = msg[1]
        switch cmd {
        case cmdError:
            guard msg.count >= 8 else { return nil }
            return .error(YanxinErrorReply(errCmd: msg[2], errCode: msg[3], errDetail: u32LE(msg, offset: 4)))
        case cmdHandshakeLegacy, cmdHandshakeModern:
            guard msg.count >= 8 else { return nil }
            return .handshakeAck(commandByte: cmd)
        case cmdHeartbeat:
            guard let reading = parseHeartbeatPayload(msg) else { return nil }
            return .heartbeat(reading)
        case cmdMultiRead:
            guard msg.count >= 4 else { return nil }
            var words: [UInt16] = []
            var offset = 2
            while offset + 1 < msg.count {
                words.append(u16LE(msg, offset: offset))
                offset += 2
            }
            return .multiRead(words: words)
        case cmdRead:
            guard msg.count >= 6 else { return nil }
            return .readReply(address: u16LE(msg, offset: 2), payload: Array(msg[4..<msg.count]))
        default:
            return .unknown(commandByte: cmd)
        }
    }

    public static func parseHeartbeatPayload(_ msg: [UInt8]) -> YanxinHeartbeatReading? {
        guard msg.count >= 32, msg[1] == cmdHeartbeat else { return nil }

        let fault32 = u32LE(msg, offset: 4)
        let busVoltage = Double(u16LE(msg, offset: 8)) * 0.1
        var busCurrent = Double(u16LE(msg, offset: 10)) * 0.1 - 1500.0
        let rawRpm = Int(u16LE(msg, offset: 12)) - 20_000
        var phaseCurrent = Double(u16LE(msg, offset: 14)) * 0.1 - 3000.0
        let mosTemp = Double(u16LE(msg, offset: 18)) * 0.1 - 60.0
        let motorTemp = Double(u16LE(msg, offset: 20)) * 0.1 - 60.0
        let throttleRaw = Double(u16LE(msg, offset: 22)) * 0.01
        let runState = u32LE(msg, offset: 24)
        let chipIoState = u32LE(msg, offset: 28)

        // Power-stage gating on chip_io_state bit 22 eliminates standstill ADC current drift.
        let powerStageEnabled = ((chipIoState >> 22) & 1) != 0
        if !powerStageEnabled {
            busCurrent = 0.0
            phaseCurrent = 0.0
        }

        guard busVoltage.isFinite, busVoltage >= 10.0, busVoltage <= 320.0,
              busCurrent.isFinite, abs(busCurrent) <= 1500.0,
              abs(rawRpm) <= 25_000 else {
            return nil
        }

        let absPhase = abs(phaseCurrent)
        let validPhase: Double? = (absPhase.isFinite && absPhase <= 3200.0) ? absPhase : nil
        let validMosTemp: Double? = (mosTemp.isFinite && mosTemp >= -40.0 && mosTemp <= 180.0) ? mosTemp : nil
        let validMotorTemp: Double? = (motorTemp.isFinite && motorTemp >= -40.0 && motorTemp <= 220.0) ? motorTemp : nil
        let validThrottle: Double? = (throttleRaw.isFinite && throttleRaw >= 0.0 && throttleRaw <= 5.5) ? throttleRaw : nil

        let runW1 = UInt16(runState & 0xFFFF)
        let runW2 = UInt16((runState >> 16) & 0xFFFF)
        let brakeActive = ((runW1 & (1 << 7)) != 0) || ((runW2 & (1 << 15)) != 0)
        let gear = mapGear(rawNibble: Int(runW1 & 0x0F))

        return YanxinHeartbeatReading(
            busVoltageVolts: busVoltage, busCurrentAmps: busCurrent, rawRpm: rawRpm,
            phaseCurrentAmps: validPhase, mosTempC: validMosTemp, motorTempC: validMotorTemp,
            throttleVolts: validThrottle, runState: runState, chipIoState: chipIoState,
            powerStageEnabled: powerStageEnabled, brakeActive: brakeActive, gear: gear, faultState32: fault32
        )
    }

    /// Maps raw Yanxin gear nibble (`0->0(P), 2->1, 3->2, 4->3, 5->4(S), 6->6(R)`).
    public static func mapGear(rawNibble: Int) -> Int? {
        switch rawNibble {
        case 0: return 0
        case 2: return 1
        case 3: return 2
        case 4: return 3
        case 5: return 4
        case 6: return 6
        default: return nil
        }
    }

    /// Computes mechanical motor RPM and road speed (km/h) directly from Yanxin mechanical RPM.
    public static func computeSpeed(
        rawRpm: Int, gearRatio: Double, circumferenceMeters: Double, speedCalibrationFactor: Double
    ) -> (motorRPM: Int, speedKmh: Double) {
        let motorRPM = abs(max(-100_000, min(100_000, rawRpm)))
        let safeGear = (gearRatio.isFinite && gearRatio >= 0.2) ? min(20.0, gearRatio) : 1.0
        let safeCirc = (circumferenceMeters.isFinite && circumferenceMeters >= 0.20 && circumferenceMeters <= 3.50)
            ? circumferenceMeters : CalibrationSpec.defaultCircumferenceMeters
        let safeFactor = speedCalibrationFactor.isFinite
            ? max(CalibrationSpec.minSpeedCalibrationFactor, min(CalibrationSpec.maxSpeedCalibrationFactor, speedCalibrationFactor))
            : CalibrationSpec.defaultSpeedCalibrationFactor
        let kmh = ((Double(motorRPM) / safeGear) * safeCirc * 60.0 / 1000.0) * safeFactor
        return (motorRPM, kmh.isFinite ? max(0.0, min(350.0, kmh)) : 0.0)
    }

    /// Applies a single read-only register value into `AutoSyncedVehicleParams` with physical bounds checks.
    public static func applyRegisterWord(address: UInt16, rawWord: UInt16, into params: inout AutoSyncedVehicleParams) {
        let value = Int(rawWord)
        switch address {
        case regMotorPolePairs:
            if (2...64).contains(value) { params.polePairs = value }
        case regWheelCircumferenceMm:
            let meters = Double(value) / 1000.0
            if meters.isFinite, meters >= 0.50, meters <= 3.00 { params.suggestedCircumferenceMeters = meters }
        case regGearRatioRaw:
            let ratio = Double(value) * 0.0025
            if ratio.isFinite, ratio >= 0.20, ratio <= 20.0 { params.gearRatio = ratio }
        case regRatedVoltage:
            let volts = Double(value)
            if volts.isFinite, volts >= 24.0, volts <= 200.0 { params.ratedVoltageVolts = volts }
        case regMaxBusCurrentRaw:
            let amps = Double(value) * 0.1
            if amps.isFinite, amps >= 1.0, amps <= 2000.0 { params.maxLineCurrentAmps = amps }
        default: break
        }
    }

    public static func sanitizeASCIIString(_ bytes: [UInt8], maxLength: Int = 32) -> String? {
        guard maxLength > 0 else { return nil }
        var raw: [UInt8] = []
        raw.reserveCapacity(min(bytes.count, maxLength))
        for byte in bytes.prefix(maxLength) {
            if byte == 0x00 { break }
            if byte >= 0x20 && byte <= 0x7E { raw.append(byte) }
        }
        let text = String(decoding: raw, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    public static func hexString(of bytes: [UInt8]) -> String {
        bytes.map { String(format: "%02X", $0) }.joined(separator: " ")
    }

    public static func u16LE(_ bytes: [UInt8], offset: Int) -> UInt16 {
        guard offset >= 0, offset + 1 < bytes.count else { return 0 }
        let lo = UInt16(bytes[offset])
        let hi = UInt16(bytes[offset + 1]) << 8
        return lo | hi
    }

    public static func u32LE(_ bytes: [UInt8], offset: Int) -> UInt32 {
        guard offset >= 0, offset + 3 < bytes.count else { return 0 }
        let b0 = UInt32(bytes[offset])
        let b1 = UInt32(bytes[offset + 1]) << 8
        let b2 = UInt32(bytes[offset + 2]) << 16
        let b3 = UInt32(bytes[offset + 3]) << 24
        return b0 | b1 | b2 | b3
    }

    private static func containsSubsequence(_ haystack: [UInt8], _ needle: [UInt8]) -> Bool {
        guard !needle.isEmpty, haystack.count >= needle.count else { return false }
        let limit = haystack.count - needle.count
        for start in 0...limit {
            var matched = true
            for offset in 0..<needle.count where haystack[start + offset] != needle[offset] {
                matched = false
                break
            }
            if matched { return true }
        }
        return false
    }
}

/// `[UInt8]`-backed streaming resynchronizer and multi-fragment reassembler for Yanxin `0xAA` frames.
public struct YanxinFrameAccumulator: Sendable {
    private var buffer: [UInt8] = []
    private var reassembly: [UInt8] = []
    private var expectedFrameIndex: UInt8 = 0
    public let maxBufferBytes: Int
    public let maxReassemblyBytes: Int
    public private(set) var validFrames: Int = 0
    public private(set) var checksumErrors: Int = 0

    public init(maxBufferBytes: Int = 1024, maxReassemblyBytes: Int = 512) {
        self.maxBufferBytes = max(128, maxBufferBytes)
        self.maxReassemblyBytes = max(128, maxReassemblyBytes)
    }

    public mutating func reset(clearStats: Bool = false) {
        buffer.removeAll(keepingCapacity: true)
        reassembly.removeAll(keepingCapacity: true)
        expectedFrameIndex = 0
        if clearStats { validFrames = 0; checksumErrors = 0 }
    }

    public mutating func feed(_ chunk: Data) -> (messages: [[UInt8]], droppedBytes: Int) {
        let incoming = [UInt8](chunk)
        guard !incoming.isEmpty else { return ([], 0) }
        buffer.append(contentsOf: incoming)

        var dropped = 0
        if buffer.count > maxBufferBytes {
            let excess = buffer.count - maxBufferBytes
            buffer.removeFirst(excess)
            dropped += excess
        }

        var messages: [[UInt8]] = []
        var cursor = 0
        while buffer.count - cursor >= 6 {
            if buffer[cursor] == YanxinProtocol.headerByte {
                let len = Int(buffer[cursor + 1])
                if len >= YanxinProtocol.minFrameLengthField && len <= YanxinProtocol.maxFrameLengthField {
                    let totalLen = len + 2
                    if buffer.count - cursor < totalLen { break }
                    let candidate = Array(buffer[cursor..<(cursor + totalLen)])
                    if YanxinProtocol.isValidWireFrame(candidate) {
                        validFrames += 1
                        let frameIdx = candidate[2]
                        let moreFragments = ((candidate[3] >> 1) & 1) != 0
                        let frag = Array(candidate[4..<len])
                        if let completed = appendFragment(frameIdx: frameIdx, moreFragments: moreFragments, frag: frag) {
                            messages.append(completed)
                        }
                        cursor += totalLen
                        continue
                    } else {
                        checksumErrors += 1
                    }
                }
            }
            dropped += 1
            cursor += 1
        }

        if cursor > 0 { buffer.removeFirst(cursor) }
        if buffer.count < 6 {
            if let sync = buffer.firstIndex(of: YanxinProtocol.headerByte) {
                if sync > 0 {
                    dropped += sync
                    buffer.removeFirst(sync)
                }
            } else if !buffer.isEmpty {
                dropped += buffer.count
                buffer.removeAll(keepingCapacity: true)
            }
        }
        return (messages, dropped)
    }

    private mutating func appendFragment(frameIdx: UInt8, moreFragments: Bool, frag: [UInt8]) -> [UInt8]? {
        if frameIdx == 0 {
            reassembly.removeAll(keepingCapacity: true)
            if !moreFragments {
                expectedFrameIndex = 0
                return frag.isEmpty ? nil : frag
            }
            if frag.count <= maxReassemblyBytes {
                reassembly.append(contentsOf: frag)
                expectedFrameIndex = 1
            } else {
                expectedFrameIndex = 0
            }
            return nil
        }

        guard frameIdx == expectedFrameIndex, !reassembly.isEmpty,
              reassembly.count + frag.count <= maxReassemblyBytes else {
            reassembly.removeAll(keepingCapacity: true)
            expectedFrameIndex = 0
            return nil
        }

        reassembly.append(contentsOf: frag)
        if !moreFragments {
            let completed = reassembly
            reassembly.removeAll(keepingCapacity: true)
            expectedFrameIndex = 0
            return completed
        }
        if expectedFrameIndex < UInt8.max {
            expectedFrameIndex += 1
        } else {
            reassembly.removeAll(keepingCapacity: true)
            expectedFrameIndex = 0
        }
        return nil
    }
}

/// Fail-closed outbound command guard policy for Yanxin VIT MCU controllers.
/// Allows ONLY single-frame CRC-valid read-only commands (`0x1F`, `0x0F`, `0x01`, `0x04`, `0x05`)
/// with `deviceID == 0x01` under `.readOnlyTelemetry`; rejects all write/execute/IAP/malformed frames.
public struct YanxinCommandGuardPolicy: CommandGuardPolicy, Equatable, Sendable {
    public let policyID: String = "guard.controller.yanxin"

    public init() {}

    public func validateOutbound(_ frame: Data, permission: BLELinkPermission) -> CommandValidationResult {
        guard permission == .readOnlyTelemetry else {
            return .rejected(reason: "Yanxin commands are permitted only under readOnlyTelemetry")
        }
        let bytes = [UInt8](frame)
        guard bytes.count >= 8 else { return .rejected(reason: "Yanxin frame too short (\(bytes.count)B)") }
        guard bytes[0] == YanxinProtocol.headerByte else {
            return .rejected(reason: String(format: "Missing Yanxin 0xAA header (got 0x%02X)", bytes[0]))
        }
        let len = Int(bytes[1])
        guard len >= 6, len <= YanxinProtocol.maxFrameLengthField, bytes.count == len + 2 else {
            return .rejected(reason: "Invalid Yanxin wire length (len=\(len), bytes=\(bytes.count))")
        }
        let moreFragments = ((bytes[3] >> 1) & 1) != 0
        guard bytes[2] == 0 && !moreFragments else { return .rejected(reason: "Fragmented outbound Yanxin frames are blocked") }
        guard YanxinProtocol.isValidWireFrame(bytes) else { return .rejected(reason: "Invalid Yanxin CRC16/MODBUS checksum") }
        guard bytes[4] == YanxinProtocol.deviceID else {
            return .rejected(reason: String(format: "Unexpected Yanxin deviceID 0x%02X", bytes[4]))
        }

        let payloadLength = len - 4
        switch bytes[5] {
        case YanxinProtocol.cmdHandshakeModern, YanxinProtocol.cmdHandshakeLegacy:
            return payloadLength == 8 ? .allowed : .rejected(reason: "Invalid Yanxin handshake payload length (\(payloadLength)B)")
        case YanxinProtocol.cmdHeartbeat:
            return payloadLength == 8 ? .allowed : .rejected(reason: "Invalid Yanxin heartbeat payload length (\(payloadLength)B)")
        case YanxinProtocol.cmdRead:
            return payloadLength == 6 ? .allowed : .rejected(reason: "Invalid Yanxin read payload length (\(payloadLength)B)")
        case YanxinProtocol.cmdMultiRead:
            let addrBytes = payloadLength - 2
            return (addrBytes >= 2 && addrBytes <= 16 && addrBytes % 2 == 0)
                ? .allowed : .rejected(reason: "Invalid Yanxin multi-read address list length (\(addrBytes)B)")
        default:
            return .rejected(reason: String(format: "Blocked non-read-only Yanxin command 0x%02X", bytes[5]))
        }
    }
}
