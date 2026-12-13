// SPDX-License-Identifier: GPL-3.0-or-later
// Clean-room BlueStone (BST) FOC motor-controller read-only protocol codec, stream accumulator,
// and fail-closed CommandGuardPolicy.

import ERideDomain
import Foundation

/// Validated BlueStone (BST) realtime telemetry sample decoded from an `0xE0 / 0x02` (`L = 48`) frame.
public struct BSTRealtimeSample: Equatable, Sendable {
    public let motorRpm: Double
    public let roundedRpm: Int
    public let busVoltageVolts: Double
    public let lineCurrentAmps: Double
    public let phaseCurrentAmps: Double
    public let mosTempC: Double
    public let rawControllerSpeedKmh: Double
    public let powerWatts: Double
    public let rawFrameHex: String

    public init(
        motorRpm: Double,
        roundedRpm: Int,
        busVoltageVolts: Double,
        lineCurrentAmps: Double,
        phaseCurrentAmps: Double,
        mosTempC: Double,
        rawControllerSpeedKmh: Double,
        powerWatts: Double,
        rawFrameHex: String
    ) {
        self.motorRpm = motorRpm
        self.roundedRpm = roundedRpm
        self.busVoltageVolts = busVoltageVolts
        self.lineCurrentAmps = lineCurrentAmps
        self.phaseCurrentAmps = phaseCurrentAmps
        self.mosTempC = mosTempC
        self.rawControllerSpeedKmh = rawControllerSpeedKmh
        self.powerWatts = powerWatts
        self.rawFrameHex = rawFrameHex
    }
}

/// Decoded outer-valid BlueStone (BST) reply classification.
public enum BSTDecodedFrame: Equatable, Sendable {
    case handshakeAck(rawFrameHex: String)
    case realtime(BSTRealtimeSample)
    case otherValidReply(family: UInt8, kind: UInt8, payloadLength: Int)
}

/// Result of decoding a candidate BST reply frame.
public enum BSTFrameDecodeOutcome: Equatable, Sendable {
    case decoded(BSTDecodedFrame)
    case invalidOuterFrame
    case invalidInnerCRC
    case invalidFieldValues
}

/// BlueStone (BST) FOC motor-controller read-only BLE wire protocol constants and pure `[UInt8]` codec.
///
/// Outer framing:
/// `0x55 | family | kind | 0x00 0x00 0x00 | L | payload (padded to >= 8 bytes) | SUM8`
/// where `totalLen = 8 + max(8, L)` and `SUM8 = sum(bytes[0..<(totalLen - 1)]) & 0xFF`.
///
/// Realtime payload (`family == 0xE0, kind == 0x02, L == 48`):
/// - `0..<4`: IEEE 802.3 reflected CRC32 (little-endian) over `payload[4..<48]`
/// - `4..<8`: `rpm` (`float32 LE`, valid `0...25_000`)
/// - `8..<12`: `volts` (`float32 LE`, valid `10...320`)
/// - `12..<16`: `amps` (`float32 LE`, valid `-1500...1500`)
/// - `16..<20`: `phaseAmps` (`float32 LE`, valid `-3200...3200`, magnitude stored via `abs`)
/// - `24..<28`: `mosTempC` (`float32 LE`, valid `-50...220`)
/// - `44..<48`: `speedKmh` (`float32 LE`, valid `0...350`, direct controller-reported speed)
public enum BSTProtocol {
    // MARK: - Dedicated 128-bit GATT UUIDs

    public static let serviceUUIDString = "00002760-08C2-11E1-9073-0E8AC72E1001"
    public static let writeCharacteristicUUIDString = "00002760-08C2-11E1-9073-0E8AC72E0001"
    public static let notifyCharacteristicUUIDString = "00002760-08C2-11E1-9073-0E8AC72E0002"

    public static let excludedNordicNUSServiceUUID = "6E400001-B5A3-F393-E0A9-E50E24DCCA9E"
    public static let excludedNinebotNUSServiceUUID = "6E400001-B5A3-F393-E0A9-E50E24DCCA9F"

    // MARK: - Framing & Timing Constants

    public static let frameHead: UInt8 = 0x55
    public static let replyFamilyHandshake: UInt8 = 0x70
    public static let replyKindHandshake: UInt8 = 0x02
    public static let replyFamilyRealtime: UInt8 = 0xE0
    public static let replyKindRealtime: UInt8 = 0x02
    public static let replyKindRealtimeAlt: UInt8 = 0x03

    public static let headerLength: Int = 7
    public static let minimumPaddedPayloadLength: Int = 8
    public static let realtimePayloadLength: Int = 48

    public static let handshakeAckPayload: [UInt8] = [0xA5, 0x19, 0x00]

    public static let protocolLabel = "蓝石 (SUM8/CRC32)"

    public static let defaultTickIntervalMs: Int = 50
    public static let pollIntervalMs: Int = 200
    public static let pollIntervalSeconds: TimeInterval = 0.20
    public static let pollJitterAllowanceSeconds: TimeInterval = 0.005
    public static let handshakeDelayAfterMs: Int = 200
    public static let handshakeRetrySeconds: TimeInterval = 2.0
    public static let extraHandshakeGraceSeconds: TimeInterval = 2.0

    // MARK: - Physical Plausibility Bounds

    public static let validRPMRange: ClosedRange<Double> = 0.0...25_000.0
    public static let validVoltageRange: ClosedRange<Double> = 10.0...320.0
    public static let validBusCurrentRange: ClosedRange<Double> = -1_500.0...1_500.0
    public static let validPhaseCurrentRange: ClosedRange<Double> = -3_200.0...3_200.0
    public static let validMosTempRange: ClosedRange<Double> = -50.0...220.0
    public static let validSpeedKmhRange: ClosedRange<Double> = 0.0...350.0

    // MARK: - Strictly Read-Only Captured Commands (ONLY 2 permitted outbound frames)

    public static let handshakePacketBytes: [UInt8] = [
        0x55, 0x70, 0x06, 0x00, 0x00, 0x00, 0x08,
        0x15, 0x19, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
        0x01
    ]

    public static let readRealtimePacketBytes: [UInt8] = [
        0x55, 0x70, 0x06, 0x00, 0x00, 0x00, 0x08,
        0x40, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
        0x14
    ]

    public static let handshakePacket = Data(handshakePacketBytes)
    public static let readRealtimePacket = Data(readRealtimePacketBytes)

    // MARK: - Checksums & Pure `[UInt8]` Primitives

    /// Computes outer 8-bit wrapping sum over `bytes[0..<min(length ?? bytes.count, bytes.count)]`.
    public static func sum8(_ bytes: [UInt8], length: Int? = nil) -> UInt8 {
        let limit = min(max(0, length ?? bytes.count), bytes.count)
        var acc: UInt8 = 0
        var idx = 0
        while idx < limit {
            acc = acc &+ bytes[idx]
            idx += 1
        }
        return acc
    }

    /// Computes standard reflected IEEE 802.3 CRC32 (poly `0xEDB88320`, init/final XOR `0xFFFFFFFF`).
    public static func crc32(_ bytes: [UInt8], offset: Int = 0, length: Int? = nil) -> UInt32 {
        guard offset >= 0, offset <= bytes.count else { return 0 }
        let available = bytes.count - offset
        let span = min(max(0, length ?? available), available)
        let end = offset + span
        var crc: UInt32 = 0xFFFF_FFFF
        var idx = offset
        while idx < end {
            crc ^= UInt32(bytes[idx])
            var bit = 0
            while bit < 8 {
                let lsb = crc & 1
                crc >>= 1
                if lsb != 0 {
                    crc ^= 0xEDB8_8320
                }
                bit += 1
            }
            idx += 1
        }
        return crc ^ 0xFFFF_FFFF
    }

    /// Reads an unsigned 32-bit little-endian integer safely from a `[UInt8]` buffer.
    public static func readUInt32LE(_ bytes: [UInt8], offset: Int) -> UInt32? {
        guard offset >= 0, bytes.count - offset >= 4 else { return nil }
        let b0 = UInt32(bytes[offset])
        let b1 = UInt32(bytes[offset + 1]) << 8
        let b2 = UInt32(bytes[offset + 2]) << 16
        let b3 = UInt32(bytes[offset + 3]) << 24
        return b0 | b1 | b2 | b3
    }

    /// Reads an IEEE-754 little-endian `float32`, rejecting non-finite values and zeroing subnormal residuals.
    public static func readFloat32LE(_ bytes: [UInt8], offset: Int) -> Double? {
        guard let bits = readUInt32LE(bytes, offset: offset) else { return nil }
        let raw = Float(bitPattern: bits)
        guard raw.isFinite else { return nil }
        if abs(raw) < Float.leastNormalMagnitude {
            return 0.0
        }
        return Double(raw)
    }

    /// Returns total outer frame length `8 + max(8, L)` including 7-byte header, padded payload, and 1-byte SUM8.
    public static func expectedFrameLength(payloadLength: UInt8) -> Int {
        8 + max(minimumPaddedPayloadLength, Int(payloadLength))
    }

    /// Checks whether `bytes[offset...]` begins with a recognized BST reply header
    /// (`0x55`, family/kind in `{(0x70, 0x02), (0xE0, 0x02), (0xE0, 0x03)}`, reserved bytes `00 00 00`).
    public static func isReplyHeader(_ bytes: [UInt8], offset: Int = 0) -> Bool {
        guard offset >= 0, bytes.count - offset >= headerLength else { return false }
        guard bytes[offset] == frameHead else { return false }
        let family = bytes[offset + 1]
        let kind = bytes[offset + 2]
        let validPair = (family == replyFamilyHandshake && kind == replyKindHandshake)
            || (family == replyFamilyRealtime && (kind == replyKindRealtime || kind == replyKindRealtimeAlt))
        guard validPair else { return false }
        return bytes[offset + 3] == 0
            && bytes[offset + 4] == 0
            && bytes[offset + 5] == 0
    }

    /// Validates outer header, exact padded length, and trailing SUM8 (including non-zero padding).
    public static func isValidReplyFrame(_ bytes: [UInt8]) -> Bool {
        guard isReplyHeader(bytes) else { return false }
        let expectedLen = expectedFrameLength(payloadLength: bytes[6])
        guard bytes.count == expectedLen else { return false }
        return sum8(bytes, length: expectedLen - 1) == bytes[expectedLen - 1]
    }

    /// Slice-safe `Data` overload of `isValidReplyFrame(_:)`.
    public static func isValidReplyFrame(_ data: Data) -> Bool {
        isValidReplyFrame([UInt8](data))
    }

    /// Validates the 48-byte inner realtime payload's leading little-endian CRC32 over bytes `4..<48`.
    public static func isValidRealtimePayload(_ payload: [UInt8]) -> Bool {
        guard payload.count == realtimePayloadLength else { return false }
        guard let expectedCRC = readUInt32LE(payload, offset: 0) else { return false }
        let computedCRC = crc32(payload, offset: 4, length: realtimePayloadLength - 4)
        return computedCRC == expectedCRC
    }

    /// Slice-safe `Data` overload of `isValidRealtimePayload(_:)`.
    public static func isValidRealtimePayload(_ data: Data) -> Bool {
        isValidRealtimePayload([UInt8](data))
    }

    // MARK: - Atomic Frame Decoding

    /// Decodes a single candidate BST reply frame with whole-frame atomic validation.
    public static func decodeFrame(_ bytes: [UInt8]) -> BSTFrameDecodeOutcome {
        guard isValidReplyFrame(bytes) else {
            return .invalidOuterFrame
        }
        let family = bytes[1]
        let kind = bytes[2]
        let declaredLength = Int(bytes[6])
        guard headerLength + declaredLength <= bytes.count - 1 else {
            return .invalidOuterFrame
        }
        let payload = Array(bytes[headerLength..<(headerLength + declaredLength)])

        if family == replyFamilyHandshake && kind == replyKindHandshake && payload == handshakeAckPayload {
            return .decoded(.handshakeAck(rawFrameHex: hexString(of: bytes)))
        }

        if family == replyFamilyRealtime
            && kind == replyKindRealtime
            && declaredLength == realtimePayloadLength {
            guard isValidRealtimePayload(payload) else {
                return .invalidInnerCRC
            }
            guard let rpm = readFloat32LE(payload, offset: 4),
                  let volts = readFloat32LE(payload, offset: 8),
                  let amps = readFloat32LE(payload, offset: 12),
                  let phaseAmpsRaw = readFloat32LE(payload, offset: 16),
                  let mosTempC = readFloat32LE(payload, offset: 24),
                  let speedKmh = readFloat32LE(payload, offset: 44) else {
                return .invalidFieldValues
            }

            guard validRPMRange.contains(rpm),
                  validVoltageRange.contains(volts),
                  validBusCurrentRange.contains(amps),
                  validPhaseCurrentRange.contains(phaseAmpsRaw),
                  validMosTempRange.contains(mosTempC),
                  validSpeedKmhRange.contains(speedKmh) else {
                return .invalidFieldValues
            }

            let powerWatts = volts * amps
            guard powerWatts.isFinite else {
                return .invalidFieldValues
            }

            let roundedRpm = Int(rpm.rounded())
            let sample = BSTRealtimeSample(
                motorRpm: rpm,
                roundedRpm: roundedRpm,
                busVoltageVolts: volts,
                lineCurrentAmps: amps,
                phaseCurrentAmps: abs(phaseAmpsRaw),
                mosTempC: mosTempC,
                rawControllerSpeedKmh: speedKmh,
                powerWatts: powerWatts,
                rawFrameHex: hexString(of: bytes)
            )
            return .decoded(.realtime(sample))
        }

        return .decoded(.otherValidReply(family: family, kind: kind, payloadLength: declaredLength))
    }

    /// Slice-safe `Data` overload of `decodeFrame(_:)`.
    public static func decodeFrame(_ data: Data) -> BSTFrameDecodeOutcome {
        decodeFrame([UInt8](data))
    }

    // MARK: - Hex Helpers

    public static func hexString(of bytes: [UInt8]) -> String {
        bytes.map { String(format: "%02X", $0) }.joined(separator: " ")
    }

    public static func hexString(of data: Data) -> String {
        hexString(of: [UInt8](data))
    }

    public static func data(fromHex hex: String) -> Data? {
        let cleaned = hex.filter { !$0.isWhitespace }
        guard !cleaned.isEmpty, cleaned.count % 2 == 0 else { return nil }
        var result: [UInt8] = []
        result.reserveCapacity(cleaned.count / 2)
        var index = cleaned.startIndex
        while index < cleaned.endIndex {
            let next = cleaned.index(index, offsetBy: 2)
            guard let byte = UInt8(cleaned[index..<next], radix: 16) else {
                return nil
            }
            result.append(byte)
            index = next
        }
        return Data(result)
    }
}

// MARK: - Bounded Stream Frame Accumulator

/// Bounded `[UInt8]` stream reassembler handling arbitrary ATT notification splits,
/// coalesced multi-frame payloads, garbage prefixes, and byte-by-byte outer SUM8 resynchronization.
public struct BSTFrameAccumulator: Sendable {
    public static let defaultCapacity: Int = 2048
    public static let minimumCapacity: Int = 263

    public let capacity: Int
    private var buffer: [UInt8] = []
    public private(set) var outerValidFrames: Int = 0
    public private(set) var outerChecksumErrors: Int = 0
    public private(set) var totalDroppedBytes: Int = 0

    public init(maxBufferBytes: Int = BSTFrameAccumulator.defaultCapacity) {
        self.capacity = max(Self.minimumCapacity, maxBufferBytes)
    }

    public mutating func reset() {
        buffer.removeAll(keepingCapacity: true)
        outerValidFrames = 0
        outerChecksumErrors = 0
        totalDroppedBytes = 0
    }

    /// Feeds a `Data` chunk (safe for non-zero `startIndex` slices) and extracts all valid outer frames.
    public mutating func feed(_ chunk: Data) -> (frames: [[UInt8]], droppedBytes: Int, outerChecksumErrors: Int) {
        feedBytes([UInt8](chunk))
    }

    /// Feeds raw bytes and extracts all outer-valid BST reply frames.
    public mutating func feedBytes(_ bytes: [UInt8]) -> (frames: [[UInt8]], droppedBytes: Int, outerChecksumErrors: Int) {
        guard !bytes.isEmpty else { return ([], 0, 0) }
        var dropped = 0

        if bytes.count >= capacity {
            dropped += buffer.count + (bytes.count - capacity)
            buffer = Array(bytes.suffix(capacity))
        } else {
            buffer.append(contentsOf: bytes)
            if buffer.count > capacity {
                let excess = buffer.count - capacity
                buffer.removeFirst(excess)
                dropped += excess
            }
        }

        var frames: [[UInt8]] = []
        var checksumErrors = 0
        var position = 0

        while position < buffer.count {
            if buffer[position] != BSTProtocol.frameHead {
                position += 1
                dropped += 1
                continue
            }
            if buffer.count - position < BSTProtocol.headerLength {
                break
            }
            if !BSTProtocol.isReplyHeader(buffer, offset: position) {
                position += 1
                dropped += 1
                continue
            }
            let totalLen = BSTProtocol.expectedFrameLength(payloadLength: buffer[position + 6])
            if buffer.count - position < totalLen {
                break
            }
            let candidate = Array(buffer[position..<(position + totalLen)])
            if BSTProtocol.isValidReplyFrame(candidate) {
                frames.append(candidate)
                outerValidFrames += 1
                position += totalLen
            } else {
                checksumErrors += 1
                position += 1
                dropped += 1
            }
        }

        if position > 0 {
            buffer.removeFirst(position)
        }

        outerChecksumErrors += checksumErrors
        totalDroppedBytes += dropped
        return (frames, dropped, checksumErrors)
    }
}

// MARK: - Fail-Closed Command Guard Policy

/// Fail-closed read-only command guard for BlueStone (BST) controllers.
/// Allows ONLY exact byte matches to `BSTProtocol.handshakePacket` or `BSTProtocol.readRealtimePacket`
/// under `.readOnlyTelemetry`; rejects every other frame and every other permission level.
public struct BSTCommandGuardPolicy: CommandGuardPolicy, Equatable, Sendable {
    public let policyID: String = "guard.controller.bst.readonly"

    public init() {}

    public func validateOutbound(
        _ frame: Data,
        permission: BLELinkPermission
    ) -> CommandValidationResult {
        guard permission == .readOnlyTelemetry else {
            return .rejected(reason: "BST outbound commands are permitted only under readOnlyTelemetry")
        }
        let bytes = [UInt8](frame)
        guard !bytes.isEmpty else {
            return .rejected(reason: "BST outbound frame is empty")
        }
        if bytes == BSTProtocol.handshakePacketBytes || bytes == BSTProtocol.readRealtimePacketBytes {
            return .allowed
        }
        return .rejected(reason: "Blocked non-whitelisted BST outbound frame (\(bytes.count)B)")
    }
}
