// SPDX-License-Identifier: GPL-3.0-or-later
// Pure [UInt8]-backed Suniu (速牛) FOC motor controller read-only wire protocol codec,
// resynchronizing stream accumulator, and fail-closed CommandGuardPolicy.

import ERideDomain
import Foundation

/// Decoded `0x93` subcommand `0xF0` fault bitmap and brake status reply.
public struct SuniuFaultReading: Equatable, Sendable {
    public var faultFlags: UInt16
    public var brakeActive: Bool
    public var rawBytes: [UInt8]
    public var rawHex: String

    public init(
        faultFlags: UInt16,
        brakeActive: Bool,
        rawBytes: [UInt8] = [],
        rawHex: String = ""
    ) {
        self.faultFlags = faultFlags
        self.brakeActive = brakeActive
        self.rawBytes = rawBytes
        self.rawHex = rawHex
    }

    public var faultSummary: String? {
        SuniuProtocol.formatFaultSummary(faultFlags)
    }
}

/// Decoded `0x93` subcommand `0xF1` function/gear status reply (`(p & 0x07) + 1`).
public struct SuniuFuncGearReading: Equatable, Sendable {
    /// 1-based gear index (`0=L->1`, `1=M->2`, `2=H->3`, `3=S->4`, up to `8`).
    public var gear: Int
    public var rawFlagByte: UInt8
    public var rawHex: String

    public init(
        gear: Int,
        rawFlagByte: UInt8,
        rawHex: String = ""
    ) {
        self.gear = gear
        self.rawFlagByte = rawFlagByte
        self.rawHex = rawHex
    }
}

/// Decoded `0x93` subcommand `0xF3` realtime powertrain telemetry reply (Big-Endian `Int16` fields).
public struct SuniuRunRealtimeReading: Equatable, Sendable {
    public var busVoltageVolts: Double
    public var busCurrentAmps: Double
    public var phaseCurrentAmps: Double?
    public var mosTempC: Double
    public var motorTempC: Double
    public var rawRpm: Int
    public var motorRPM: Int
    public var rawHex: String

    public init(
        busVoltageVolts: Double,
        busCurrentAmps: Double,
        phaseCurrentAmps: Double?,
        mosTempC: Double,
        motorTempC: Double,
        rawRpm: Int,
        motorRPM: Int,
        rawHex: String = ""
    ) {
        self.busVoltageVolts = busVoltageVolts
        self.busCurrentAmps = busCurrentAmps
        self.phaseCurrentAmps = phaseCurrentAmps
        self.mosTempC = mosTempC
        self.motorTempC = motorTempC
        self.rawRpm = rawRpm
        self.motorRPM = motorRPM
        self.rawHex = rawHex
    }

    /// Bus-side electrical power (W); negative values represent regenerative braking.
    public var powerWatts: Double? {
        let product = busVoltageVolts * busCurrentAmps
        return product.isFinite ? product : nil
    }
}

/// Classified decoded content from a validated Suniu `0x28 ... 0x29` frame.
public enum SuniuDecodedFrame: Equatable, Sendable {
    case connectAck(payload: [UInt8], rawHex: String)
    case faults(SuniuFaultReading)
    case funcGear(SuniuFuncGearReading)
    case runRealtime(SuniuRunRealtimeReading)
    case unknown(cmd: UInt8, payload: [UInt8], rawHex: String)
}

/// Pure `[UInt8]`-backed wire constants, XOR framing, and decoders for Suniu (速牛) FOC controllers.
/// Framing: `0x28 | len | cmd | data... | XOR | 0x29` (`len = 1 + data.count`, `1...64`, `totalLen = len + 4`,
/// `XOR = len ^ cmd ^ data...`).
public enum SuniuProtocol {
    // MARK: - BLE Service & Characteristic UUIDs

    public static let primaryServiceUUIDString = "0000FF00-0000-1000-8000-00805F9B34FB"
    public static let ffe0ServiceUUIDString = "0000FFE0-0000-1000-8000-00805F9B34FB"
    public static let fff0ServiceUUIDString = "0000FFF0-0000-1000-8000-00805F9B34FB"
    public static let fe40ServiceUUIDString = "FE400001-B5A3-F393-E0A9-E50E24DCCA9E"

    public static let ff01CharacteristicUUIDString = "0000FF01-0000-1000-8000-00805F9B34FB"
    public static let ff02CharacteristicUUIDString = "0000FF02-0000-1000-8000-00805F9B34FB"
    public static let ffe1CharacteristicUUIDString = "0000FFE1-0000-1000-8000-00805F9B34FB"
    public static let ffe2CharacteristicUUIDString = "0000FFE2-0000-1000-8000-00805F9B34FB"
    public static let fff1CharacteristicUUIDString = "0000FFF1-0000-1000-8000-00805F9B34FB"
    public static let fff2CharacteristicUUIDString = "0000FFF2-0000-1000-8000-00805F9B34FB"
    public static let fe40WriteCharacteristicUUIDString = "FE400002-B5A3-F393-E0A9-E50E24DCCA9E"
    public static let fe40NotifyCharacteristicUUIDString = "FE400003-B5A3-F393-E0A9-E50E24DCCA9E"

    public static let excludedNordicNUSServiceUUID = "6E400001-B5A3-F393-E0A9-E50E24DCCA9E"
    public static let excludedNinebotNUSServiceUUID = "6E400001-0000-0000-006E-696E65626F74"

    public static let knownServiceUUIDs: [String] = [
        primaryServiceUUIDString,
        ffe0ServiceUUIDString,
        fff0ServiceUUIDString,
        fe40ServiceUUIDString
    ]

    // MARK: - Protocol Constants & Closed Read-Only Command Set

    public static let protocolLabel = "速牛 (28..29)"

    public static let frameHead: UInt8 = 0x28
    public static let frameTail: UInt8 = 0x29
    public static let minPayloadLength: Int = 1
    public static let maxPayloadLength: Int = 64
    public static let minFrameLength: Int = 5

    public static let txCmdConnect: UInt8 = 0xD0
    public static let txCmdData: UInt8 = 0xD3
    public static let replyCmdConnect: UInt8 = 0x90
    public static let replyCmdData: UInt8 = 0x93

    public static let subFaults: UInt8 = 0xF0
    public static let subFuncGear: UInt8 = 0xF1
    public static let subRunRealtime: UInt8 = 0xF3

    public static let connectIntervalSeconds: TimeInterval = 0.30
    public static let baseAlternateIntervalSeconds: TimeInterval = 0.12
    public static let runActiveIntervalSeconds: TimeInterval = 0.08
    public static let runIdleIntervalSeconds: TimeInterval = 0.24
    public static let idleSpeedThresholdKmh: Double = 3.0
    public static let scheduleToleranceSeconds: TimeInterval = 0.005
    public static let handshakeInterFrameDelayMs: Int = 25
    public static let batchInterFrameDelayMs: Int = 20

    /// Strictly read-only connect/heartbeat command (`28 01 D0 D1 29`, 300 ms cadence).
    public static let cmdConnectBytes: [UInt8] = [0x28, 0x01, 0xD0, 0xD1, 0x29]
    /// Strictly read-only fault status query (`28 02 D3 F0 21 29`, alternates with `F1` @ 120 ms).
    public static let cmdFaultsBytes: [UInt8] = [0x28, 0x02, 0xD3, 0xF0, 0x21, 0x29]
    /// Strictly read-only function/gear query (`28 02 D3 F1 20 29`, alternates with `F0` @ 120 ms).
    public static let cmdFuncGearBytes: [UInt8] = [0x28, 0x02, 0xD3, 0xF1, 0x20, 0x29]
    /// Strictly read-only realtime run query (`28 02 D3 F3 22 29`, 80 ms active / 240 ms idle).
    public static let cmdRunRealtimeBytes: [UInt8] = [0x28, 0x02, 0xD3, 0xF3, 0x22, 0x29]

    public static let cmdConnect = Data(cmdConnectBytes)
    public static let cmdFaults = Data(cmdFaultsBytes)
    public static let cmdFuncGear = Data(cmdFuncGearBytes)
    public static let cmdRunRealtime = Data(cmdRunRealtimeBytes)

    /// Closed compile-time whitelist of strictly read-only Suniu outbound commands.
    public static let allowedReadOnlyCommands: [[UInt8]] = [
        cmdConnectBytes,
        cmdFaultsBytes,
        cmdFuncGearBytes,
        cmdRunRealtimeBytes
    ]

    // MARK: - Framing & Checksum

    /// Computes XOR over `bytes[start..<endExclusive]` with safe bounds guards.
    public static func computeXor(_ bytes: [UInt8], start: Int, endExclusive: Int) -> UInt8 {
        guard start >= 0, endExclusive <= bytes.count, start < endExclusive else { return 0 }
        var acc: UInt8 = 0
        for index in start..<endExclusive {
            acc ^= bytes[index]
        }
        return acc
    }

    /// Builds a valid Suniu wire frame (`0x28 | len | cmd | data... | XOR | 0x29`).
    /// Returns `nil` when `1 + data.count` falls outside `1...64`.
    public static func buildFrame(cmd: UInt8, data: [UInt8] = []) -> Data? {
        let len = 1 + data.count
        guard len >= minPayloadLength, len <= maxPayloadLength else { return nil }
        let lenByte = UInt8(len)
        var body: [UInt8] = [lenByte, cmd]
        body.reserveCapacity(len + 1)
        body.append(contentsOf: data)
        let xorByte = computeXor(body, start: 0, endExclusive: body.count)

        var raw: [UInt8] = [frameHead]
        raw.reserveCapacity(len + 4)
        raw.append(contentsOf: body)
        raw.append(xorByte)
        raw.append(frameTail)
        return Data(raw)
    }

    /// Validates Suniu wire framing (`0x28`, `len` in `1...64`, `totalLen == len + 4`, XOR, `0x29`).
    public static func isValidFrame(_ frame: [UInt8]) -> Bool {
        guard frame.count >= minFrameLength,
              frame[0] == frameHead,
              frame[frame.count - 1] == frameTail else {
            return false
        }
        let len = Int(frame[1])
        guard len >= minPayloadLength, len <= maxPayloadLength, frame.count == len + 4 else {
            return false
        }
        let expectedXor = computeXor(frame, start: 1, endExclusive: 2 + len)
        return frame[2 + len] == expectedXor
    }

    /// Slice-safe `Data` overload of `isValidFrame(_:)`.
    public static func isValidFrame(_ data: Data) -> Bool {
        isValidFrame([UInt8](data))
    }

    /// Safe signed 16-bit Big-Endian integer extraction from `[UInt8]`.
    public static func s16BE(_ bytes: [UInt8], _ offset: Int) -> Int16 {
        guard offset >= 0, offset + 1 < bytes.count else { return 0 }
        let hi = UInt16(bytes[offset]) << 8
        let lo = UInt16(bytes[offset + 1])
        return Int16(bitPattern: hi | lo)
    }

    /// Decodes a validated Suniu wire frame into a typed reply (`0x90`, `0x93 F0/F1/F3`, or `.unknown`).
    /// Returns `nil` when framing/checksum fails or a recognized reply fails length/plausibility bounds.
    public static func decodeFrame(_ data: Data) -> SuniuDecodedFrame? {
        decodeFrame([UInt8](data))
    }

    public static func decodeFrame(_ frame: [UInt8]) -> SuniuDecodedFrame? {
        guard isValidFrame(frame) else { return nil }
        let len = Int(frame[1])
        let cmd = frame[2]
        let payload: [UInt8] = len > 1 ? Array(frame[3..<(2 + len)]) : []
        let rawHex = hexString(of: frame)

        if cmd == replyCmdConnect {
            return .connectAck(payload: payload, rawHex: rawHex)
        }

        guard cmd == replyCmdData, let sub = payload.first else {
            return .unknown(cmd: cmd, payload: payload, rawHex: rawHex)
        }

        switch sub {
        case subFaults:
            guard payload.count >= 5 else { return nil }
            let bits0 = UInt16(payload[1] & 0x0F)
            let bits1 = UInt16(payload[2] & 0xFE) << 3
            let bits2 = UInt16(payload[3] & 0x03) << 11
            let bits3 = UInt16(payload[4] & 0x03) << 13
            let faultFlags: UInt16 = bits0 | bits1 | bits2 | bits3
            let brakeHigh = (payload[2] & 0x40) != 0
            let brakeLow = (payload[4] & 0x02) != 0
            return .faults(SuniuFaultReading(
                faultFlags: faultFlags,
                brakeActive: brakeHigh || brakeLow,
                rawBytes: Array(payload[1..<5]),
                rawHex: rawHex
            ))

        case subFuncGear:
            guard payload.count >= 5 else { return nil }
            let flagByte = payload[2]
            let gear = Int(flagByte & 0x07) + 1
            return .funcGear(SuniuFuncGearReading(
                gear: gear,
                rawFlagByte: flagByte,
                rawHex: rawHex
            ))

        case subRunRealtime:
            guard payload.count >= 15 else { return nil }
            let voltageVolts = Double(s16BE(payload, 1)) * 0.1
            let busCurrentAmps = Double(s16BE(payload, 3)) * 0.1
            let rawPhaseAmps = Double(s16BE(payload, 5)) * 0.1
            let mosTempC = Double(s16BE(payload, 7)) * 0.1
            let motorTempC = Double(s16BE(payload, 9)) * 0.1
            let rawRpm = Int(s16BE(payload, 11))

            guard voltageVolts.isFinite, voltageVolts >= 10.0, voltageVolts <= 320.0,
                  busCurrentAmps.isFinite, abs(busCurrentAmps) <= 1500.0,
                  abs(rawRpm) <= 15_000,
                  mosTempC.isFinite, mosTempC >= -50.0, mosTempC <= 220.0,
                  motorTempC.isFinite, motorTempC >= -50.0, motorTempC <= 260.0 else {
                return nil
            }

            let phaseCurrentAmps: Double? = (rawPhaseAmps.isFinite && abs(rawPhaseAmps) <= 3200.0)
                ? abs(rawPhaseAmps)
                : nil
            return .runRealtime(SuniuRunRealtimeReading(
                busVoltageVolts: voltageVolts,
                busCurrentAmps: busCurrentAmps,
                phaseCurrentAmps: phaseCurrentAmps,
                mosTempC: mosTempC,
                motorTempC: motorTempC,
                rawRpm: rawRpm,
                motorRPM: abs(rawRpm),
                rawHex: rawHex
            ))

        default:
            return .unknown(cmd: cmd, payload: payload, rawHex: rawHex)
        }
    }

    // MARK: - Derived Speed & Formatting

    /// Computes road speed (km/h) from Suniu direct mechanical RPM using `CalibrationSpec` parameters.
    public static func computeSpeedKmh(
        rawRpm: Int,
        circumferenceMeters: Double,
        gearRatio: Double = CalibrationSpec.defaultGearRatio,
        speedCalibrationFactor: Double = CalibrationSpec.defaultSpeedCalibrationFactor
    ) -> Double? {
        guard circumferenceMeters.isFinite, circumferenceMeters >= 0.20, circumferenceMeters <= 3.50,
              gearRatio.isFinite, gearRatio > 0,
              speedCalibrationFactor.isFinite, speedCalibrationFactor > 0 else {
            return nil
        }
        let safeGearRatio = max(0.2, min(20.0, gearRatio))
        let safeCalFactor = max(
            CalibrationSpec.minSpeedCalibrationFactor,
            min(CalibrationSpec.maxSpeedCalibrationFactor, speedCalibrationFactor)
        )
        let motorRpm = abs(Double(rawRpm))
        let wheelRpm = motorRpm / safeGearRatio
        let kmh = (wheelRpm * circumferenceMeters * 60.0 / 1000.0) * safeCalFactor
        guard kmh.isFinite, kmh >= 0, kmh <= 350.0 else { return nil }
        return kmh
    }

    /// Formats a non-zero Suniu fault bitmap into a concise Chinese summary (`nil` when no faults).
    public static func formatFaultSummary(_ faultFlags: UInt16) -> String? {
        guard faultFlags != 0 else { return nil }
        return String(format: "故障码 0x%04X", faultFlags)
    }

    public static func hexString(of bytes: [UInt8]) -> String {
        bytes.map { String(format: "%02X", $0) }.joined(separator: " ")
    }

    public static func hexString(of data: Data) -> String {
        hexString(of: [UInt8](data))
    }
}

// MARK: - Stream Accumulator

/// Resynchronizing `[UInt8]` stream frame extractor for Suniu `0x28 ... 0x29` frames.
/// Handles arbitrary BLE ATT/MTU splits, coalesced multi-frame notifications, embedded `0x28`/`0x29`
/// payload bytes, noisy prefixes, and bounded buffer capacity (2048 B default).
public struct SuniuFrameAccumulator: Sendable {
    private var buffer: [UInt8] = []
    public let maxBufferBytes: Int
    public private(set) var validFrames: Int = 0
    public private(set) var checksumErrors: Int = 0
    public private(set) var droppedBytes: Int = 0

    public init(maxBufferBytes: Int = 2048) {
        self.maxBufferBytes = max(128, maxBufferBytes)
    }

    public mutating func reset(resetCounters: Bool = true) {
        buffer.removeAll(keepingCapacity: true)
        if resetCounters {
            validFrames = 0
            checksumErrors = 0
            droppedBytes = 0
        }
    }

    public mutating func feed(_ chunk: Data) -> (frames: [[UInt8]], droppedBytes: Int) {
        feed([UInt8](chunk))
    }

    public mutating func feed(_ incoming: [UInt8]) -> (frames: [[UInt8]], droppedBytes: Int) {
        guard !incoming.isEmpty else { return ([], 0) }
        buffer.append(contentsOf: incoming)
        var dropped = 0

        if buffer.count > maxBufferBytes {
            let excess = buffer.count - maxBufferBytes
            buffer.removeFirst(excess)
            dropped += excess
        }

        var frames: [[UInt8]] = []
        var i = 0

        while buffer.count - i >= SuniuProtocol.minFrameLength {
            if buffer[i] == SuniuProtocol.frameHead {
                let len = Int(buffer[i + 1])
                if len >= SuniuProtocol.minPayloadLength && len <= SuniuProtocol.maxPayloadLength {
                    let totalLen = len + 4
                    if buffer.count - i < totalLen {
                        break // Wait for remaining bytes of this frame across MTU splits
                    }
                    let candidate = Array(buffer[i..<(i + totalLen)])
                    if SuniuProtocol.isValidFrame(candidate) {
                        frames.append(candidate)
                        validFrames += 1
                        i += totalLen
                        continue
                    }
                    if candidate[totalLen - 1] == SuniuProtocol.frameTail {
                        checksumErrors += 1
                    }
                }
            }
            dropped += 1
            i += 1
        }

        if i > 0 {
            buffer.removeFirst(i)
        }

        if buffer.count < SuniuProtocol.minFrameLength {
            if let syncIdx = buffer.firstIndex(of: SuniuProtocol.frameHead) {
                if syncIdx > 0 {
                    dropped += syncIdx
                    buffer.removeFirst(syncIdx)
                }
            } else if !buffer.isEmpty {
                dropped += buffer.count
                buffer.removeAll(keepingCapacity: true)
            }
        }

        droppedBytes += dropped
        return (frames, dropped)
    }
}

// MARK: - Fail-Closed Outbound Command Guard Policy

/// Fail-closed outbound command guard allowing ONLY exact byte matches to Suniu's 4 read-only
/// telemetry commands under `.readOnlyTelemetry`:
/// - `28 01 D0 D1 29` (`cmdConnect`)
/// - `28 02 D3 F0 21 29` (`cmdFaults`)
/// - `28 02 D3 F1 20 29` (`cmdFuncGear`)
/// - `28 02 D3 F3 22 29` (`cmdRunRealtime`)
public struct SuniuCommandGuardPolicy: CommandGuardPolicy, Equatable, Sendable {
    public let policyID: String = "guard.controller.suniu"

    public init() {}

    public func validateOutbound(_ frame: Data, permission: BLELinkPermission) -> CommandValidationResult {
        guard permission == .readOnlyTelemetry else {
            return .rejected(reason: "Suniu outbound commands are permitted only under readOnlyTelemetry")
        }
        let bytes = [UInt8](frame)
        guard !bytes.isEmpty else {
            return .rejected(reason: "Suniu outbound frame is empty")
        }
        if SuniuProtocol.allowedReadOnlyCommands.contains(bytes) {
            return .allowed
        }
        return .rejected(reason: "Blocked non-whitelisted Suniu outbound frame (\(bytes.count)B)")
    }
}
