// SPDX-License-Identifier: GPL-3.0-or-later
// Pure [UInt8]-backed standalone AUSI (Yucheng Tech / 玉铖科技) read-only wire protocol codec,
// multi-fragment stream accumulator, and fail-closed CommandGuardPolicy.

import ERideDomain
import Foundation

/// Decoded AUSI error response (`cmd == 0x00`).
public struct AUSIErrorResponse: Equatable, Sendable {
    public var command: UInt8
    public var code: UInt8
    public var message: String

    public init(command: UInt8, code: UInt8, message: String? = nil) {
        self.command = command
        self.code = code
        self.message = message ?? String(format: "AUSI 控制器返回错误响应（cmd=0x%02X, code=%d）", command, code)
    }
}

/// Decoded standalone AUSI realtime telemetry payload (`cmd == 0x01`, `>= 40` bytes).
public struct AUSIRealtimeSample: Equatable, Sendable {
    public var address: UInt8
    public var event: UInt8
    public var faultState: UInt32
    public var voltageVolts: Double
    public var busCurrentAmps: Double
    public var rawRpm: Int
    public var phaseCurrentRawAmps: Double
    public var iqActRawAmps: Double
    public var phaseCurrentAmps: Double?
    public var mosfetTempC: Double
    public var motorTempC: Double
    public var runState: UInt32
    public var gear: Int
    public var brakeActive: Bool
    public var faultSummary: String?

    public init(
        address: UInt8,
        event: UInt8,
        faultState: UInt32,
        voltageVolts: Double,
        busCurrentAmps: Double,
        rawRpm: Int,
        phaseCurrentRawAmps: Double,
        iqActRawAmps: Double,
        phaseCurrentAmps: Double?,
        mosfetTempC: Double,
        motorTempC: Double,
        runState: UInt32,
        gear: Int,
        brakeActive: Bool,
        faultSummary: String? = nil
    ) {
        self.address = address
        self.event = event
        self.faultState = faultState
        self.voltageVolts = voltageVolts
        self.busCurrentAmps = busCurrentAmps
        self.rawRpm = rawRpm
        self.phaseCurrentRawAmps = phaseCurrentRawAmps
        self.iqActRawAmps = iqActRawAmps
        self.phaseCurrentAmps = phaseCurrentAmps
        self.mosfetTempC = mosfetTempC
        self.motorTempC = motorTempC
        self.runState = runState
        self.gear = gear
        self.brakeActive = brakeActive
        self.faultSummary = faultSummary
    }
}

/// Decoded application-layer AUSI packet produced after `0x33 -> 0x31` fragment reassembly.
public enum AUSIPacket: Equatable, Sendable {
    case realtime(AUSIRealtimeSample)
    case handshakeAck(command: UInt8)
    case error(AUSIErrorResponse)
    case unknown(command: UInt8, byteCount: Int)
}

/// Normalized standalone AUSI controller telemetry snapshot.
public struct AUSITelemetry: Equatable, Sendable {
    public var rawRpm: Int
    public var motorRPM: Int
    public var speedKmh: Double?
    public var busVoltageVolts: Double
    public var lineCurrentAmps: Double
    public var phaseCurrentAmps: Double?
    public var controllerTempC: Double
    public var motorTempC: Double
    public var gear: Int
    public var brakeActive: Bool
    public var faultState: UInt32
    public var faultSummary: String?
    public var runState: UInt32
    public var updatedAt: TimeInterval
    public var uptime: TimeInterval
    public var rawFrameHex: String

    public init(
        rawRpm: Int,
        motorRPM: Int,
        speedKmh: Double? = nil,
        busVoltageVolts: Double,
        lineCurrentAmps: Double,
        phaseCurrentAmps: Double? = nil,
        controllerTempC: Double,
        motorTempC: Double,
        gear: Int,
        brakeActive: Bool,
        faultState: UInt32,
        faultSummary: String? = nil,
        runState: UInt32,
        updatedAt: TimeInterval = 0,
        uptime: TimeInterval = 0,
        rawFrameHex: String = ""
    ) {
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
        self.faultState = faultState
        self.faultSummary = faultSummary
        self.runState = runState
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

/// Wire constants, CRC-16/MODBUS framing, and payload codecs for standalone AUSI (玉铖科技) controllers.
public enum AUSIProtocol {
    // MARK: - BLE Service & Characteristic UUIDs

    public static let ffe0ServiceUUIDString = "0000FFE0-0000-1000-8000-00805F9B34FB"
    public static let fff0ServiceUUIDString = "0000FFF0-0000-1000-8000-00805F9B34FB"
    public static let fe40ServiceUUIDString = "FE400001-B5A3-F393-E0A9-E50E24DCCA9E"
    public static let ff00ServiceUUIDString = "0000FF00-0000-1000-8000-00805F9B34FB"

    public static let ffe1CharacteristicUUIDString = "0000FFE1-0000-1000-8000-00805F9B34FB"
    public static let ffe2CharacteristicUUIDString = "0000FFE2-0000-1000-8000-00805F9B34FB"
    public static let fff1CharacteristicUUIDString = "0000FFF1-0000-1000-8000-00805F9B34FB"
    public static let fff2CharacteristicUUIDString = "0000FFF2-0000-1000-8000-00805F9B34FB"
    public static let fe40WriteCharacteristicUUIDString = "FE400002-B5A3-F393-E0A9-E50E24DCCA9E"
    public static let fe40NotifyCharacteristicUUIDString = "FE400003-B5A3-F393-E0A9-E50E24DCCA9E"
    public static let ff01CharacteristicUUIDString = "0000FF01-0000-1000-8000-00805F9B34FB"
    public static let ff02CharacteristicUUIDString = "0000FF02-0000-1000-8000-00805F9B34FB"

    public static let excludedNordicNUSServiceUUID = "6E400001-B5A3-F393-E0A9-E50E24DCCA9E"
    public static let excludedNinebotNUSServiceUUID = "6E400001-0000-0000-006E-696E65626F74"

    public static let candidateServiceUUIDs: [String] = [
        ffe0ServiceUUIDString,
        fff0ServiceUUIDString,
        fe40ServiceUUIDString,
        ff00ServiceUUIDString
    ]

    public static let acceptedNotifyUUIDs: [String] = [
        ffe1CharacteristicUUIDString,
        ffe2CharacteristicUUIDString,
        fff1CharacteristicUUIDString,
        fe40NotifyCharacteristicUUIDString,
        ff01CharacteristicUUIDString
    ]

    public static let infrastructureCharacteristicUUIDs: Set<String> = [
        "00002A00-0000-1000-8000-00805F9B34FB",
        "00002A01-0000-1000-8000-00805F9B34FB",
        "00002A05-0000-1000-8000-00805F9B34FB",
        "00002B29-0000-1000-8000-00805F9B34FB"
    ]

    // MARK: - Framing & Timing Constants

    public static let protocolLabel = "AUSI 玉铖"

    public static let frameMagic: UInt8 = 0xAA
    public static let typeSingleOrLast: UInt8 = 0x31
    public static let typeMoreFragments: UInt8 = 0x33
    public static let minFrameLengthField: Int = 4
    public static let maxFrameLengthField: Int = 72
    public static let minWireFrameBytes: Int = 6
    public static let maxChunkPayloadBytes: Int = 18
    public static let minRealtimePayloadBytes: Int = 40

    public static let readOnlyOutboundLengthField: UInt8 = 0x0C
    public static let readOnlyOutboundFrameLength: Int = 14
    public static let deviceAddress: UInt8 = 0x01

    public static let cmdError: UInt8 = 0x00
    public static let cmdRealtime: UInt8 = 0x01
    public static let cmdHandshakeAckAlt: UInt8 = 0x0F
    public static let cmdHandshake: UInt8 = 0x1F

    public static let handshakeQuietWindowSeconds: TimeInterval = 0.20
    public static let handshakeQuietWindowMs: Int = 200
    public static let heartbeatIntervalSeconds: TimeInterval = 0.12
    public static let handshakeRetryDelaySeconds: TimeInterval = 2.0

    /// Strictly read-only session handshake payload (`[0x01, 0x1F, 0x01, "A", "U", 0x02, 0x00, 0x07]`).
    public static let handshakePayloadBytes: [UInt8] = [0x01, 0x1F, 0x01, 0x41, 0x55, 0x02, 0x00, 0x07]

    /// Strictly read-only session handshake frame (`AA 0C 00 31 01 1F 01 41 55 02 00 07 83 38`).
    public static let handshakeBytes: [UInt8] = [
        0xAA, 0x0C, 0x00, 0x31, 0x01, 0x1F, 0x01, 0x41, 0x55, 0x02, 0x00, 0x07, 0x83, 0x38
    ]
    public static let handshakePacket = Data(handshakeBytes)

    /// Zero-seq reference heartbeat (`AA 0C 00 31 01 01 00 00 00 00 00 00 B1 29`).
    public static let zeroSeqHeartbeatBytes: [UInt8] = [
        0xAA, 0x0C, 0x00, 0x31, 0x01, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0xB1, 0x29
    ]
    public static let zeroSeqHeartbeatPacket = Data(zeroSeqHeartbeatBytes)

    // MARK: - CRC-16/MODBUS & Wire Framing

    /// Standard reflected CRC-16/MODBUS (`init = 0xFFFF`, `poly = 0xA001`, no final XOR).
    public static func crc16Modbus<S: Sequence>(_ bytes: S) -> UInt16 where S.Element == UInt8 {
        var crc: UInt16 = 0xFFFF
        for b in bytes {
            crc ^= UInt16(b)
            for _ in 0..<8 {
                if (crc & 1) != 0 {
                    crc = (crc >> 1) ^ 0xA001
                } else {
                    crc >>= 1
                }
            }
        }
        return crc
    }

    /// Encodes a single wire frame `0xAA | LEN | SEQ | TYPE | payload | CRC16_MODBUS_LE`.
    public static func buildSingleFrame(
        seq: UInt8,
        frameType: UInt8,
        payload: [UInt8]
    ) -> Data {
        let lenByte = UInt8((payload.count + 4) & 0xFF)
        var body: [UInt8] = [lenByte, seq, frameType]
        body.reserveCapacity(payload.count + 3)
        body.append(contentsOf: payload)
        let crc = crc16Modbus(body)
        var raw: [UInt8] = [frameMagic]
        raw.reserveCapacity(payload.count + 6)
        raw.append(contentsOf: body)
        raw.append(UInt8(crc & 0xFF))
        raw.append(UInt8((crc >> 8) & 0xFF))
        return Data(raw)
    }

    /// Splits an application payload into `<= 18`-byte AUSI wire frames (`0x33` continuation, `0x31` final).
    public static func buildFrames(payload: [UInt8]) -> [Data] {
        guard !payload.isEmpty else {
            return [buildSingleFrame(seq: 0, frameType: typeSingleOrLast, payload: [])]
        }

        var frames: [Data] = []
        var offset = 0
        var seq: UInt8 = 0
        while offset < payload.count {
            let remaining = payload.count - offset
            let take = min(remaining, maxChunkPayloadBytes)
            let frameType: UInt8 = remaining > maxChunkPayloadBytes
                ? typeMoreFragments
                : typeSingleOrLast
            let slice = Array(payload[offset..<(offset + take)])
            frames.append(buildSingleFrame(seq: seq, frameType: frameType, payload: slice))
            offset += take
            seq &+= 1
        }
        return frames
    }

    /// Builds a strictly read-only AUSI realtime heartbeat/poll packet (`[0x01, 0x01, seq, ack, 0, 0, 0, 0]`).
    public static func makeHeartbeatPacket(seq: UInt8, ack: UInt8) -> Data {
        buildSingleFrame(
            seq: 0,
            frameType: typeSingleOrLast,
            payload: [deviceAddress, cmdRealtime, seq, ack, 0x00, 0x00, 0x00, 0x00]
        )
    }

    /// Validates wire framing (`0xAA`, `LEN in 4...72`, `totalLen == LEN + 2`) and CRC-16/MODBUS LE.
    public static func isValidFrame(_ bytes: [UInt8]) -> Bool {
        guard bytes.count >= minWireFrameBytes, bytes[0] == frameMagic else {
            return false
        }
        let len = Int(bytes[1])
        guard len >= minFrameLengthField, len <= maxFrameLengthField, bytes.count == len + 2 else {
            return false
        }
        let expected = crc16Modbus(bytes[1..<len])
        let actualLo = UInt16(bytes[len])
        let actualHi = UInt16(bytes[len + 1]) << 8
        let actual = actualLo | actualHi
        return expected == actual
    }

    /// Slice-safe `Data` overload for wire frame validation.
    public static func isValidFrame(_ data: Data) -> Bool {
        isValidFrame([UInt8](data))
    }

    // MARK: - Application Payload Decoding

    /// Decodes a reassembled AUSI application payload (`0x00` error, `0x1F`/`0x0F` handshake ACK, `0x01` realtime).
    public static func decodePacket(_ bytes: [UInt8]) -> AUSIPacket? {
        guard bytes.count >= 2 else { return nil }
        let cmd = bytes[1]

        if cmd == cmdError {
            let errCmd: UInt8 = bytes.count > 2 ? bytes[2] : 0
            let errCode: UInt8 = bytes.count > 3 ? bytes[3] : 0
            return .error(AUSIErrorResponse(command: errCmd, code: errCode))
        }

        if cmd == cmdHandshake || cmd == cmdHandshakeAckAlt {
            // Ignore exact TX echo of our own outbound handshake payload on half-duplex UART modules.
            if bytes == handshakePayloadBytes {
                return nil
            }
            return .handshakeAck(command: cmd)
        }

        if cmd == cmdRealtime {
            guard let sample = decodeRealtimePayload(bytes) else {
                return nil
            }
            return .realtime(sample)
        }

        return .unknown(command: cmd, byteCount: bytes.count)
    }

    /// Slice-safe `Data` overload for application packet decoding.
    public static func decodePacket(_ data: Data) -> AUSIPacket? {
        decodePacket([UInt8](data))
    }

    /// Decodes a reassembled AUSI realtime payload (`cmd == 0x01`, `>= 40` bytes) with physical plausibility guards.
    public static func decodeRealtimePayload(_ bytes: [UInt8]) -> AUSIRealtimeSample? {
        guard bytes.count >= minRealtimePayloadBytes, bytes[1] == cmdRealtime else {
            return nil
        }

        let addr = bytes[0]
        let event = bytes[2]
        let faultState = u32LE(bytes, 4)
        let voltageVolts = Double(u16LE(bytes, 8)) * 0.1
        let busCurrentAmps = Double(u16LE(bytes, 10)) * 0.1 - 1500.0
        let rawRpm = Int(u16LE(bytes, 12)) - 20_000
        let phaseCurrentRawAmps = Double(u16LE(bytes, 14)) * 0.1 - 3000.0
        let iqActRawAmps = Double(u16LE(bytes, 16)) * 0.1 - 3000.0
        let mosfetTempC = Double(u16LE(bytes, 18)) * 0.1 - 60.0
        let motorTempC = Double(u16LE(bytes, 20)) * 0.1 - 60.0
        let runState = u32LE(bytes, 24)

        // Whole-frame physical plausibility bounds (also rejects 0xFFFF sentinels).
        guard voltageVolts.isFinite, voltageVolts >= 10.0, voltageVolts <= 320.0,
              busCurrentAmps.isFinite, abs(busCurrentAmps) <= 1500.0,
              abs(rawRpm) <= 20_000,
              mosfetTempC.isFinite, mosfetTempC >= -60.0, mosfetTempC <= 220.0,
              motorTempC.isFinite, motorTempC >= -60.0, motorTempC <= 260.0 else {
            return nil
        }

        let validPhase: Double? = (phaseCurrentRawAmps.isFinite && abs(phaseCurrentRawAmps) <= 3000.0)
            ? abs(phaseCurrentRawAmps)
            : nil
        let validIq: Double? = (iqActRawAmps.isFinite && abs(iqActRawAmps) <= 3000.0)
            ? abs(iqActRawAmps)
            : nil
        let resolvedPhaseCurrentAmps: Double?
        if let vp = validPhase, vp > 0.05 {
            resolvedPhaseCurrentAmps = vp
        } else if let vi = validIq {
            resolvedPhaseCurrentAmps = vi
        } else {
            resolvedPhaseCurrentAmps = validPhase
        }

        let lowRun = UInt16(runState & 0xFFFF)
        let highRun = UInt16((runState >> 16) & 0xFFFF)
        let gear = Int(lowRun & 0x0F)
        let brakeLow = (lowRun & (1 << 7)) != 0
        let brakeHigh = (highRun & (1 << 15)) != 0
        let brakeActive = brakeLow || brakeHigh
        let faultSummary: String? = faultState != 0
            ? String(format: "故障码 0x%08X", faultState)
            : nil

        return AUSIRealtimeSample(
            address: addr,
            event: event,
            faultState: faultState,
            voltageVolts: voltageVolts,
            busCurrentAmps: busCurrentAmps,
            rawRpm: rawRpm,
            phaseCurrentRawAmps: phaseCurrentRawAmps,
            iqActRawAmps: iqActRawAmps,
            phaseCurrentAmps: resolvedPhaseCurrentAmps,
            mosfetTempC: mosfetTempC,
            motorTempC: motorTempC,
            runState: runState,
            gear: gear,
            brakeActive: brakeActive,
            faultSummary: faultSummary
        )
    }

    /// Slice-safe `Data` overload for realtime payload decoding.
    public static func decodeRealtimePayload(_ data: Data) -> AUSIRealtimeSample? {
        decodeRealtimePayload([UInt8](data))
    }

    /// Computes road speed (km/h) from AUSI's direct mechanical RPM (`u16LE - 20000`).
    /// Negative RPM (reverse / reversed hall phase) reports positive speed magnitude.
    public static func computeSpeedKmh(
        rawRpm: Int,
        circumferenceMeters: Double,
        gearRatio: Double = CalibrationSpec.defaultGearRatio,
        speedCalibrationFactor: Double = CalibrationSpec.defaultSpeedCalibrationFactor
    ) -> Double? {
        guard circumferenceMeters.isFinite, circumferenceMeters > 0,
              gearRatio.isFinite, gearRatio > 0,
              speedCalibrationFactor.isFinite, speedCalibrationFactor > 0 else {
            return nil
        }
        let motorRpm = Double(rawRpm.magnitude)
        let wheelRpm = motorRpm / max(0.2, gearRatio)
        let kmh = (wheelRpm * circumferenceMeters * 60.0 / 1000.0) * speedCalibrationFactor
        guard kmh.isFinite, kmh >= 0, kmh <= 350.0 else {
            return nil
        }
        return kmh
    }

    // MARK: - Byte Helpers

    public static func u16LE(_ bytes: [UInt8], _ offset: Int) -> UInt16 {
        guard offset >= 0, offset + 1 < bytes.count else { return 0 }
        let lo = UInt16(bytes[offset])
        let hi = UInt16(bytes[offset + 1]) << 8
        return lo | hi
    }

    public static func u32LE(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
        guard offset >= 0, offset + 3 < bytes.count else { return 0 }
        let b0 = UInt32(bytes[offset])
        let b1 = UInt32(bytes[offset + 1]) << 8
        let b2 = UInt32(bytes[offset + 2]) << 16
        let b3 = UInt32(bytes[offset + 3]) << 24
        return b0 | b1 | b2 | b3
    }

    public static func hexString(of bytes: [UInt8]) -> String {
        bytes.map { String(format: "%02X", $0) }.joined(separator: " ")
    }

    public static func hexString(of data: Data) -> String {
        hexString(of: [UInt8](data))
    }
}

// MARK: - Resynchronizing Multi-Fragment Stream Accumulator

/// Result of feeding a BLE notification chunk into `AUSIFrameAccumulator`.
public struct AUSIAccumulatorResult: Equatable, Sendable {
    public var packets: [[UInt8]]
    public var rawWireHexes: [String]
    public var validFrames: Int
    public var checksumErrors: Int
    public var droppedBytes: Int

    public init(
        packets: [[UInt8]] = [],
        rawWireHexes: [String] = [],
        validFrames: Int = 0,
        checksumErrors: Int = 0,
        droppedBytes: Int = 0
    ) {
        self.packets = packets
        self.rawWireHexes = rawWireHexes
        self.validFrames = validFrames
        self.checksumErrors = checksumErrors
        self.droppedBytes = droppedBytes
    }
}

/// Pure `[UInt8]` resynchronizing byte-stream extractor and `0x33 -> 0x31` multi-fragment assembler for AUSI frames.
public struct AUSIFrameAccumulator: Sendable {
    private var buffer: [UInt8] = []
    private var pending: [UInt8] = []
    private var pendingWireBytes: [UInt8] = []
    private var expectSeq: Int = 0
    public let maxBufferBytes: Int
    public let maxPendingBytes: Int

    public private(set) var validFrames: Int = 0
    public private(set) var checksumErrors: Int = 0
    public private(set) var droppedBytes: Int = 0

    public init(maxBufferBytes: Int = 2048, maxPendingBytes: Int = 512) {
        self.maxBufferBytes = max(128, maxBufferBytes)
        self.maxPendingBytes = max(64, maxPendingBytes)
    }

    public mutating func reset() {
        buffer.removeAll(keepingCapacity: true)
        pending.removeAll(keepingCapacity: true)
        pendingWireBytes.removeAll(keepingCapacity: true)
        expectSeq = 0
        validFrames = 0
        checksumErrors = 0
        droppedBytes = 0
    }

    /// Slice-safe `Data` entry point converting immediately to `[UInt8]`.
    public mutating func feed(_ chunk: Data) -> AUSIAccumulatorResult {
        feed([UInt8](chunk))
    }

    public mutating func feed(_ incoming: [UInt8]) -> AUSIAccumulatorResult {
        guard !incoming.isEmpty else { return AUSIAccumulatorResult() }
        buffer.append(contentsOf: incoming)

        var dropped = 0
        if buffer.count > maxBufferBytes {
            let excess = buffer.count - maxBufferBytes
            buffer.removeFirst(excess)
            dropped += excess
            clearPending()
        }

        var packets: [[UInt8]] = []
        var rawWireHexes: [String] = []
        var chunkValidFrames = 0
        var chunkChecksumErrors = 0
        var i = 0

        while buffer.count - i >= AUSIProtocol.minWireFrameBytes {
            if buffer[i] == AUSIProtocol.frameMagic {
                let len = Int(buffer[i + 1])
                if len >= AUSIProtocol.minFrameLengthField && len <= AUSIProtocol.maxFrameLengthField {
                    let totalLen = len + 2
                    if buffer.count - i < totalLen {
                        break // Wait for remaining bytes of this candidate wire frame
                    }
                    let candidate = Array(buffer[i..<(i + totalLen)])
                    if AUSIProtocol.isValidFrame(candidate) {
                        chunkValidFrames += 1
                        let seq = Int(candidate[2])
                        let frameType = candidate[3]
                        let more = (frameType & 0x02) != 0
                        let frag = Array(candidate[4..<len])

                        if seq == 0 {
                            if more {
                                if frag.count <= maxPendingBytes {
                                    pending = frag
                                    pendingWireBytes = candidate
                                    expectSeq = 1
                                } else {
                                    clearPending()
                                }
                            } else {
                                clearPending()
                                packets.append(frag)
                                rawWireHexes.append(AUSIProtocol.hexString(of: candidate))
                            }
                        } else if seq == expectSeq && !pending.isEmpty {
                            pending.append(contentsOf: frag)
                            if pending.count > maxPendingBytes {
                                clearPending()
                            } else {
                                pendingWireBytes.append(contentsOf: candidate)
                                if more {
                                    expectSeq = (seq + 1) & 0xFF
                                } else {
                                    packets.append(pending)
                                    rawWireHexes.append(AUSIProtocol.hexString(of: pendingWireBytes))
                                    clearPending()
                                }
                            }
                        } else {
                            clearPending()
                        }

                        i += totalLen
                        continue
                    } else {
                        chunkChecksumErrors += 1
                    }
                }
            }
            dropped += 1
            i += 1
        }

        if i > 0 {
            buffer.removeFirst(i)
        }

        // Trim leading non-0xAA garbage when remaining tail is shorter than the minimum wire frame.
        if buffer.count < AUSIProtocol.minWireFrameBytes {
            if let syncIdx = buffer.firstIndex(of: AUSIProtocol.frameMagic) {
                if syncIdx > 0 {
                    dropped += syncIdx
                    buffer.removeFirst(syncIdx)
                }
            } else if !buffer.isEmpty {
                dropped += buffer.count
                buffer.removeAll(keepingCapacity: true)
            }
        }

        validFrames += chunkValidFrames
        checksumErrors += chunkChecksumErrors
        droppedBytes += dropped

        return AUSIAccumulatorResult(
            packets: packets,
            rawWireHexes: rawWireHexes,
            validFrames: chunkValidFrames,
            checksumErrors: chunkChecksumErrors,
            droppedBytes: dropped
        )
    }

    private mutating func clearPending() {
        pending.removeAll(keepingCapacity: true)
        pendingWireBytes.removeAll(keepingCapacity: true)
        expectSeq = 0
    }
}

// MARK: - Fail-Closed Outbound Command Guard Policy

/// Fail-closed outbound command guard for standalone AUSI motor controllers.
/// Permits ONLY under `.readOnlyTelemetry`:
/// 1. Exact `AUSIProtocol.handshakePacket` (`AA 0C 00 31 01 1F 01 41 55 02 00 07 83 38`), OR
/// 2. Validly framed single-frame CRC-16/MODBUS `[0x01, 0x01, seq, ack, 0, 0, 0, 0]` heartbeat packets.
/// All parameter-write, configuration, calibration-write, multi-fragment, and OTA opcodes are strictly rejected.
public struct AUSICommandGuardPolicy: CommandGuardPolicy, Equatable, Sendable {
    public let policyID: String = "guard.controller.ausi"

    public init() {}

    public func validateOutbound(_ frame: Data, permission: BLELinkPermission) -> CommandValidationResult {
        guard permission == .readOnlyTelemetry else {
            return .rejected(reason: "AUSI outbound commands are permitted only under readOnlyTelemetry")
        }

        let bytes = [UInt8](frame)
        guard bytes.count == AUSIProtocol.readOnlyOutboundFrameLength else {
            return .rejected(reason: "AUSI outbound frame length must be \(AUSIProtocol.readOnlyOutboundFrameLength)B (got \(bytes.count)B)")
        }
        guard bytes[0] == AUSIProtocol.frameMagic else {
            return .rejected(reason: "AUSI outbound frame missing 0xAA header")
        }
        guard bytes[1] == AUSIProtocol.readOnlyOutboundLengthField else {
            return .rejected(reason: String(format: "AUSI outbound LEN must be 0x0C (got 0x%02X)", bytes[1]))
        }
        guard bytes[2] == 0x00 else {
            return .rejected(reason: String(format: "AUSI outbound SEQ must be 0x00 (got 0x%02X)", bytes[2]))
        }
        guard bytes[3] == AUSIProtocol.typeSingleOrLast else {
            return .rejected(reason: String(format: "AUSI outbound TYPE must be 0x31 (got 0x%02X)", bytes[3]))
        }
        guard AUSIProtocol.isValidFrame(bytes) else {
            return .rejected(reason: "AUSI outbound frame failed CRC16/MODBUS verification")
        }
        guard bytes[4] == AUSIProtocol.deviceAddress else {
            return .rejected(reason: String(format: "AUSI outbound deviceID must be 0x01 (got 0x%02X)", bytes[4]))
        }

        if bytes == AUSIProtocol.handshakeBytes {
            return .allowed
        }

        if bytes[5] == AUSIProtocol.cmdRealtime,
           bytes[8] == 0x00,
           bytes[9] == 0x00,
           bytes[10] == 0x00,
           bytes[11] == 0x00 {
            return .allowed
        }

        return .rejected(reason: String(format: "Blocked non-whitelisted AUSI outbound opcode 0x%02X", bytes[5]))
    }
}
