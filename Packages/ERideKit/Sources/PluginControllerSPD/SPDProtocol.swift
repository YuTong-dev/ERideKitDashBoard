// SPDX-License-Identifier: GPL-3.0-or-later
// Clean-room SPD (Hobbywing) 0A 55 + CRC-16/MODBUS read-only protocol codec,
// streaming frame accumulator, and fail-closed outbound command guard.

import ERideDomain
import Foundation

/// Decoded SPD realtime core register block (`cmd = 0x01`, `featureId = 0x01`, registers `0x01...0x06`).
public struct SPDRealtimeCoreReading: Equatable, Sendable {
    public var rawRPM: Int
    public var controllerSpeedKmh: Int
    public var busVoltageVolts: Double
    public var busCurrentAmps: Double
    public var phaseCurrentAmps: Double?
    public var mosTempC: Double

    public init(
        rawRPM: Int,
        controllerSpeedKmh: Int,
        busVoltageVolts: Double,
        busCurrentAmps: Double,
        phaseCurrentAmps: Double? = nil,
        mosTempC: Double
    ) {
        self.rawRPM = rawRPM
        self.controllerSpeedKmh = controllerSpeedKmh
        self.busVoltageVolts = busVoltageVolts
        self.busCurrentAmps = busCurrentAmps
        self.phaseCurrentAmps = phaseCurrentAmps
        self.mosTempC = mosTempC
    }

    public var powerWatts: Double? {
        let watts = busVoltageVolts * busCurrentAmps
        return watts.isFinite ? watts : nil
    }
}

/// Decoded SPD motor temperature & 32-bit fault bitmap block (`cmd = 0x01`, `featureId = 0x07`, registers `0x07...0x09`).
public struct SPDRealtimeFaultTempReading: Equatable, Sendable {
    public var motorTempC: Double?
    public var faultFlags: UInt32

    public init(motorTempC: Double? = nil, faultFlags: UInt32 = 0) {
        self.motorTempC = motorTempC
        self.faultFlags = faultFlags
    }
}

/// Decoded SPD mileage block (`cmd = 0x01`, `featureId = 0x0A`, registers `0x0A...0x0B`).
public struct SPDRealtimeMileageReading: Equatable, Sendable {
    public var tripRaw: UInt16
    public var totalRaw: UInt16

    public init(tripRaw: UInt16, totalRaw: UInt16) {
        self.tripRaw = tripRaw
        self.totalRaw = totalRaw
    }
}

/// Decoded SPD vehicle status, gear, and throttle block (`cmd = 0x01`, `featureId = 0x0C`, registers `0x0C...0x0E`).
public struct SPDRealtimeStatusGearReading: Equatable, Sendable {
    public var statusBits: UInt16
    public var brakeActive: Bool
    public var gear: Int?
    public var throttlePercent: Int?

    public init(
        statusBits: UInt16,
        brakeActive: Bool,
        gear: Int? = nil,
        throttlePercent: Int? = nil
    ) {
        self.statusBits = statusBits
        self.brakeActive = brakeActive
        self.gear = gear
        self.throttlePercent = throttlePercent
    }
}

/// Classified decoded payload from a checksum-verified SPD reply frame (`0A 55 10 ...`).
public enum SPDDecodedPacket: Equatable, Sendable {
    case realtimeCore(SPDRealtimeCoreReading)
    case realtimeFaultTemp(SPDRealtimeFaultTempReading)
    case realtimeMileage(SPDRealtimeMileageReading)
    case realtimeStatusGear(SPDRealtimeStatusGearReading)
    case infoModel(String)
    case infoSoftwareVersion(String)
    case controlNotice(command: UInt8, featureID: UInt8)
    case other(command: UInt8, featureID: UInt8)
}

/// Verified SPD upstream reply frame envelope.
public struct SPDReplyFrame: Equatable, Sendable {
    public var command: UInt8
    public var featureID: UInt8
    public var content: [UInt8]
    public var rawHex: String

    public init(command: UInt8, featureID: UInt8, content: [UInt8], rawHex: String) {
        self.command = command
        self.featureID = featureID
        self.content = content
        self.rawHex = rawHex
    }
}

/// Pure `[UInt8]`-backed SPD (`0A 55` + `CRC-16/MODBUS`) protocol codec and constants.
public enum SPDProtocol {
    // MARK: - BLE GATT UUIDs

    public static let primaryServiceUUIDString = "0000F1F0-0000-1000-8000-00805F9B34FB"
    public static let notifyF1F2UUIDString = "0000F1F2-0000-1000-8000-00805F9B34FB"
    public static let writeF1F1UUIDString = "0000F1F1-0000-1000-8000-00805F9B34FB"

    public static let ffe0ServiceUUIDString = "0000FFE0-0000-1000-8000-00805F9B34FB"
    public static let ffe1CharacteristicUUIDString = "0000FFE1-0000-1000-8000-00805F9B34FB"
    public static let ffe2CharacteristicUUIDString = "0000FFE2-0000-1000-8000-00805F9B34FB"

    public static let fff0ServiceUUIDString = "0000FFF0-0000-1000-8000-00805F9B34FB"
    public static let fff1CharacteristicUUIDString = "0000FFF1-0000-1000-8000-00805F9B34FB"
    public static let fff2CharacteristicUUIDString = "0000FFF2-0000-1000-8000-00805F9B34FB"

    public static let ff00ServiceUUIDString = "0000FF00-0000-1000-8000-00805F9B34FB"
    public static let ff01CharacteristicUUIDString = "0000FF01-0000-1000-8000-00805F9B34FB"
    public static let ff02CharacteristicUUIDString = "0000FF02-0000-1000-8000-00805F9B34FB"

    public static let excludedNordicNUSServiceUUID = "6E400001-B5A3-F393-E0A9-E50E24DCCA9E"
    public static let excludedNinebotNUSServiceUUID = "6E400001-0000-0000-006E-696E65626F74"

    // MARK: - Framing Constants

    public static let headerByte0: UInt8 = 0x0A
    public static let headerByte1: UInt8 = 0x55
    public static let requestDirection: UInt8 = 0x01
    public static let replyDirection: UInt8 = 0x10

    public static let cmdReadRealtime: UInt8 = 0x01
    public static let cmdReadInfo: UInt8 = 0x06
    public static let cmdError05: UInt8 = 0x05
    public static let cmdErrorA5: UInt8 = 0xA5
    public static let cmdPasswordDeleteNotice: UInt8 = 0x0C

    public static let minimumReplyFrameLength: Int = 8
    public static let maxPayloadLength: Int = 128

    public static let defaultTickIntervalMs: Int = 50
    public static let activePollIntervalMs: Int = 100
    public static let idlePollIntervalMs: Int = 250
    public static let initialPollGraceSeconds: TimeInterval = 0.25
    public static let idleSpeedThresholdKmh: Double = 3.0

    public static let protocolLabel: String = "SPD (0A55)"

    // MARK: - Strictly Read-Only Command Vectors

    /// Reads realtime registers `0x01...0x06` (RPM, speed km/h, bus V, bus A, phase A, MOS °C).
    public static let cmdRealtimeCoreBytes: [UInt8] = [0x0A, 0x55, 0x01, 0x01, 0x02, 0x01, 0x06, 0x38, 0x6E]
    /// Reads realtime registers `0x07...0x09` (motor °C, 32-bit fault lo/hi).
    public static let cmdRealtimeFaultTempBytes: [UInt8] = [0x0A, 0x55, 0x01, 0x01, 0x02, 0x07, 0x03, 0xFB, 0xCD]
    /// Reads realtime registers `0x0A...0x0B` (trip / total mileage).
    public static let cmdRealtimeMileageBytes: [UInt8] = [0x0A, 0x55, 0x01, 0x01, 0x02, 0x0A, 0x02, 0x3E, 0x9D]
    /// Reads realtime registers `0x0C...0x0E` (status bits / EBS brake, gear, throttle).
    public static let cmdRealtimeStatusGearBytes: [UInt8] = [0x0A, 0x55, 0x01, 0x01, 0x02, 0x0C, 0x03, 0xFC, 0xFD]
    /// Reads controller model string (`cmd = 0x06`, `featureId = 0x01`).
    public static let cmdInfoModelBytes: [UInt8] = [0x0A, 0x55, 0x01, 0x06, 0x0C, 0x01, 0x25, 0x19]
    /// Reads controller software version (`cmd = 0x06`, `featureId = 0x04`).
    public static let cmdInfoSoftVersionBytes: [UInt8] = [0x0A, 0x55, 0x01, 0x06, 0x08, 0x04, 0xE7, 0xDA]

    public static let cmdRealtimeCore = Data(cmdRealtimeCoreBytes)
    public static let cmdRealtimeFaultTemp = Data(cmdRealtimeFaultTempBytes)
    public static let cmdRealtimeMileage = Data(cmdRealtimeMileageBytes)
    public static let cmdRealtimeStatusGear = Data(cmdRealtimeStatusGearBytes)
    public static let cmdInfoModel = Data(cmdInfoModelBytes)
    public static let cmdInfoSoftVersion = Data(cmdInfoSoftVersionBytes)

    public static let allowedRealtimeReadCommands: [[UInt8]] = [
        cmdRealtimeCoreBytes,
        cmdRealtimeFaultTempBytes,
        cmdRealtimeMileageBytes,
        cmdRealtimeStatusGearBytes
    ]

    public static let allowedInfoReadCommands: [[UInt8]] = [
        cmdInfoModelBytes,
        cmdInfoSoftVersionBytes
    ]

    // MARK: - CRC-16/MODBUS & Frame Builders

    /// Standard reflected CRC-16/MODBUS (`init = 0xFFFF`, `poly = 0xA001`) over `bytes[offset ..< offset + length]`.
    public static func crc16Modbus(_ bytes: [UInt8], offset: Int = 0, length: Int? = nil) -> UInt16 {
        guard offset >= 0, offset < bytes.count else { return 0xFFFF }
        let available = bytes.count - offset
        let requestedLength = length ?? available
        guard requestedLength > 0 else { return 0xFFFF }
        let end = offset + min(available, requestedLength)
        guard offset < end else { return 0xFFFF }

        var crc: UInt16 = 0xFFFF
        for idx in offset..<end {
            crc ^= UInt16(bytes[idx])
            for _ in 0..<8 {
                if (crc & 0x0001) != 0 {
                    crc = (crc >> 1) ^ 0xA001
                } else {
                    crc >>= 1
                }
            }
        }
        return crc
    }

    public static func crc16Modbus(_ data: Data) -> UInt16 {
        let bytes = [UInt8](data)
        return crc16Modbus(bytes, offset: 0, length: bytes.count)
    }

    /// Wraps `body` into `0A 55 | body... | CRC16_MODBUS_LE`.
    public static func buildFrame(body: [UInt8]) -> Data {
        let crc = crc16Modbus(body, offset: 0, length: body.count)
        let crcLo = UInt8(crc & 0xFF)
        let crcHi = UInt8((crc >> 8) & 0xFF)
        var raw: [UInt8] = [headerByte0, headerByte1]
        raw.reserveCapacity(body.count + 4)
        raw.append(contentsOf: body)
        raw.append(crcLo)
        raw.append(crcHi)
        return Data(raw)
    }

    /// Validates an upstream controller reply frame (`0A 55 10 <cmd> <len> <payload[len]> <crcLo> <crcHi>`).
    public static func isValidReplyFrame(_ data: Data) -> Bool {
        isValidReplyFrame([UInt8](data))
    }

    public static func isValidReplyFrame(_ bytes: [UInt8]) -> Bool {
        guard bytes.count >= minimumReplyFrameLength else { return false }
        guard bytes[0] == headerByte0,
              bytes[1] == headerByte1,
              bytes[2] == replyDirection else {
            return false
        }
        let payloadLen = Int(bytes[4])
        guard payloadLen >= 1, payloadLen <= maxPayloadLength, bytes.count == payloadLen + 7 else {
            return false
        }
        let expected = crc16Modbus(bytes, offset: 2, length: bytes.count - 4)
        let crcLo = UInt16(bytes[bytes.count - 2])
        let crcHi = UInt16(bytes[bytes.count - 1]) << 8
        let actual = crcLo | crcHi
        return expected == actual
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

    // MARK: - Reply Frame Parsing

    /// Validates and decodes a single upstream SPD reply frame (`0A 55 10 ...`).
    /// Returns `nil` if framing/CRC is invalid or if a core realtime payload fails physical bounds checks.
    public static func parseReplyFrame(_ data: Data) -> (frame: SPDReplyFrame, packet: SPDDecodedPacket)? {
        parseReplyFrame([UInt8](data))
    }

    public static func parseReplyFrame(_ bytes: [UInt8]) -> (frame: SPDReplyFrame, packet: SPDDecodedPacket)? {
        guard isValidReplyFrame(bytes) else { return nil }

        let cmd = bytes[3]
        let featureID = bytes[5]
        let content = Array(bytes[6..<(bytes.count - 2)])
        let rawHex = hexString(of: bytes)
        let envelope = SPDReplyFrame(command: cmd, featureID: featureID, content: content, rawHex: rawHex)

        if cmd == cmdError05 || cmd == cmdErrorA5 || cmd == cmdPasswordDeleteNotice {
            return (envelope, .controlNotice(command: cmd, featureID: featureID))
        }

        switch cmd {
        case cmdReadInfo:
            if featureID == 0x01, let model = formatControllerModel(content) {
                return (envelope, .infoModel(model))
            }
            if featureID == 0x04, let fw = sanitizeASCII(content) {
                return (envelope, .infoSoftwareVersion(fw))
            }
            return (envelope, .other(command: cmd, featureID: featureID))

        case cmdReadRealtime:
            let regCount = content.count / 2
            guard regCount >= 1 else {
                return (envelope, .other(command: cmd, featureID: featureID))
            }

            if featureID == 0x01 && regCount >= 6 {
                guard let core = decodeRealtimeCore(content) else { return nil }
                return (envelope, .realtimeCore(core))
            }
            if featureID == 0x07 && regCount >= 3 {
                return (envelope, .realtimeFaultTemp(decodeRealtimeFaultTemp(content)))
            }
            if featureID == 0x0C && regCount >= 3 {
                return (envelope, .realtimeStatusGear(decodeRealtimeStatusGear(content)))
            }
            if featureID == 0x0A && regCount >= 2 {
                let tripRaw = u16LE(content, offset: 0)
                let totalRaw = u16LE(content, offset: 2)
                return (envelope, .realtimeMileage(SPDRealtimeMileageReading(tripRaw: tripRaw, totalRaw: totalRaw)))
            }
            return (envelope, .other(command: cmd, featureID: featureID))

        default:
            return (envelope, .other(command: cmd, featureID: featureID))
        }
    }

    // MARK: - Hybrid Speed Computation & Formatting

    /// Hybrid speed calculation:
    /// - Uses SPD's native speed register (`0x02`) scaled by `speedCalibrationFactor` by default.
    /// - Falls back to RPM-derived speed when user manually overrides wheel circumference or gear ratio,
    ///   or when the controller's internal speed table reports `0` while `|rawRPM| >= 60`.
    public static func computeSpeed(
        rawRPM: Int,
        controllerSpeedKmh: Int?,
        calibration: CalibrationSpec
    ) -> (motorRPM: Int, speedKmh: Double) {
        let magnitude = rawRPM.magnitude
        let motorRPM: Int = magnitude > 25_000 ? 25_000 : Int(magnitude)

        let gearRatio = (calibration.gearRatio.isFinite && calibration.gearRatio >= 0.2)
            ? min(20.0, calibration.gearRatio)
            : CalibrationSpec.defaultGearRatio
        let circumference = (calibration.circumferenceMeters.isFinite
            && calibration.circumferenceMeters >= 0.20
            && calibration.circumferenceMeters <= 3.50)
            ? calibration.circumferenceMeters
            : CalibrationSpec.defaultCircumferenceMeters
        let speedFactor = calibration.speedCalibrationFactor.isFinite
            ? max(
                CalibrationSpec.minSpeedCalibrationFactor,
                min(CalibrationSpec.maxSpeedCalibrationFactor, calibration.speedCalibrationFactor)
            )
            : CalibrationSpec.defaultSpeedCalibrationFactor

        let wheelRPM = Double(motorRPM) / gearRatio
        let rawRPMSpeed = (wheelRPM * circumference * 60.0 / 1000.0) * speedFactor
        let rpmSpeedKmh = rawRPMSpeed.isFinite ? max(0.0, min(350.0, rawRPMSpeed)) : 0.0

        let manualGeometry = calibration.manualOverrideCircumference || calibration.manualOverrideGearRatio
        if !manualGeometry, let ctrlKmh = controllerSpeedKmh, ctrlKmh >= 0 {
            if ctrlKmh > 0 || motorRPM < 60 {
                let scaled = Double(ctrlKmh) * speedFactor
                let nativeSpeedKmh = scaled.isFinite ? max(0.0, min(350.0, scaled)) : 0.0
                return (motorRPM, nativeSpeedKmh)
            }
        }
        return (motorRPM, rpmSpeedKmh)
    }

    /// Formats controller model ASCII payload; inserts hyphens (`XXX-XXXXXXX-XX`) when length `>= 11` without `-`.
    public static func formatControllerModel(_ bytes: [UInt8]) -> String? {
        var printable: [UInt8] = []
        printable.reserveCapacity(bytes.count)
        for byte in bytes {
            if byte == 0x00 { break }
            if byte >= 0x20 && byte <= 0x7E {
                printable.append(byte)
            }
        }
        while printable.first == 0x20 {
            printable.removeFirst()
        }
        while printable.last == 0x20 {
            printable.removeLast()
        }
        guard printable.count >= 3 else { return nil }
        if printable.count >= 11 && !printable.contains(0x2D) {
            printable.insert(0x2D, at: 3)
            if printable.count >= 11 {
                printable.insert(0x2D, at: 11)
            }
        }
        let text = String(decoding: printable, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return text.count >= 3 ? String(text.prefix(24)) : nil
    }

    public static func sanitizeASCII(_ bytes: [UInt8]) -> String? {
        var printable: [UInt8] = []
        printable.reserveCapacity(bytes.count)
        for byte in bytes {
            if byte == 0x00 { break }
            if byte >= 0x20 && byte <= 0x7E {
                printable.append(byte)
            }
        }
        let text = String(decoding: printable, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : String(text.prefix(32))
    }

    public static func formatFaultSummary(_ faultFlags: UInt32?) -> String? {
        guard let flags = faultFlags, flags != 0 else { return nil }
        return String(format: "SPD 故障告警 (0x%08X)", flags)
    }

    // MARK: - Register Block Decoders

    private static func decodeRealtimeCore(_ content: [UInt8]) -> SPDRealtimeCoreReading? {
        let rawRPM = Int(i16LE(content, offset: 0))
        let controllerSpeedKmh = Int(u16LE(content, offset: 2))
        let busVoltageVolts = Double(u16LE(content, offset: 4)) / 10.0
        let busCurrentAmps = Double(i16LE(content, offset: 6)) / 10.0
        let rawPhaseAmps = Double(u16LE(content, offset: 8)) / 10.0
        let mosTempC = Double(i16LE(content, offset: 10))

        guard busVoltageVolts.isFinite, busVoltageVolts >= 10.0, busVoltageVolts <= 320.0,
              busCurrentAmps.isFinite, abs(busCurrentAmps) <= 1500.0,
              rawRPM.magnitude <= 25_000,
              controllerSpeedKmh >= 0, controllerSpeedKmh <= 300,
              mosTempC.isFinite, mosTempC >= -50.0, mosTempC <= 220.0 else {
            return nil
        }

        let phaseCurrentAmps: Double? = (rawPhaseAmps.isFinite && rawPhaseAmps <= 3200.0) ? rawPhaseAmps : nil
        return SPDRealtimeCoreReading(
            rawRPM: rawRPM,
            controllerSpeedKmh: controllerSpeedKmh,
            busVoltageVolts: busVoltageVolts,
            busCurrentAmps: busCurrentAmps,
            phaseCurrentAmps: phaseCurrentAmps,
            mosTempC: mosTempC
        )
    }

    private static func decodeRealtimeFaultTemp(_ content: [UInt8]) -> SPDRealtimeFaultTempReading {
        let rawMotorTemp = Int(i16LE(content, offset: 0))
        let motorTempC: Double? = (rawMotorTemp >= -50 && rawMotorTemp <= 260) ? Double(rawMotorTemp) : nil
        let faultLo = UInt32(u16LE(content, offset: 2))
        let faultHi = UInt32(u16LE(content, offset: 4)) << 16
        let faultFlags = faultLo | faultHi
        return SPDRealtimeFaultTempReading(motorTempC: motorTempC, faultFlags: faultFlags)
    }

    private static func decodeRealtimeStatusGear(_ content: [UInt8]) -> SPDRealtimeStatusGearReading {
        let statusBits = u16LE(content, offset: 0)
        let brakeActive = (statusBits & (1 << 4)) != 0
        let rawGear = Int(u16LE(content, offset: 2))
        let gear: Int? = (0...15).contains(rawGear) ? rawGear : nil
        let rawThrottle = Int(u16LE(content, offset: 4))
        let throttlePercent: Int? = (0...100).contains(rawThrottle) ? rawThrottle : nil
        return SPDRealtimeStatusGearReading(
            statusBits: statusBits,
            brakeActive: brakeActive,
            gear: gear,
            throttlePercent: throttlePercent
        )
    }

    private static func u16LE(_ bytes: [UInt8], offset: Int) -> UInt16 {
        let lo = UInt16(bytes[offset])
        let hi = UInt16(bytes[offset + 1]) << 8
        return lo | hi
    }

    private static func i16LE(_ bytes: [UInt8], offset: Int) -> Int16 {
        Int16(bitPattern: u16LE(bytes, offset: offset))
    }
}

/// `[UInt8]`-backed streaming resynchronizer for SPD `0A 55 10 <cmd> <len> ... <CRC16_LE>` notifications.
/// Handles MTU splits, coalesced frames, embedded `0A 55` payload bytes, non-zero `Data` slices, and 1024B bounding.
public struct SPDFrameAccumulator: Sendable {
    private var buffer: [UInt8] = []
    public let maxBufferBytes: Int
    public private(set) var validFrames: Int = 0
    public private(set) var checksumErrors: Int = 0
    public private(set) var droppedBytes: Int = 0

    public init(maxBufferBytes: Int = 1024) {
        self.maxBufferBytes = max(128, maxBufferBytes)
    }

    public mutating func resetBuffer() {
        buffer.removeAll(keepingCapacity: true)
    }

    public mutating func reset() {
        buffer.removeAll(keepingCapacity: true)
        validFrames = 0
        checksumErrors = 0
        droppedBytes = 0
    }

    public mutating func feed(_ chunk: Data) -> (frames: [[UInt8]], droppedBytes: Int) {
        let incoming = [UInt8](chunk)
        guard !incoming.isEmpty else { return ([], 0) }
        buffer.append(contentsOf: incoming)

        var dropped = 0
        if buffer.count > maxBufferBytes {
            let excess = buffer.count - maxBufferBytes
            buffer.removeFirst(excess)
            dropped += excess
        }

        var frames: [[UInt8]] = []
        var idx = 0
        while buffer.count - idx >= SPDProtocol.minimumReplyFrameLength {
            if buffer[idx] == SPDProtocol.headerByte0,
               buffer[idx + 1] == SPDProtocol.headerByte1,
               buffer[idx + 2] == SPDProtocol.replyDirection {
                let payloadLen = Int(buffer[idx + 4])
                if payloadLen >= 1 && payloadLen <= SPDProtocol.maxPayloadLength {
                    let totalLen = payloadLen + 7
                    if buffer.count - idx < totalLen {
                        break // wait for remaining bytes of split notification
                    }
                    let candidate = Array(buffer[idx..<(idx + totalLen)])
                    if SPDProtocol.isValidReplyFrame(candidate) {
                        frames.append(candidate)
                        validFrames += 1
                        idx += totalLen
                        continue
                    } else {
                        checksumErrors += 1
                    }
                }
            }
            dropped += 1
            idx += 1
        }

        if idx > 0 {
            buffer.removeFirst(idx)
        }
        if buffer.count < SPDProtocol.minimumReplyFrameLength {
            if let sync = buffer.firstIndex(of: SPDProtocol.headerByte0) {
                if sync > 0 {
                    dropped += sync
                    buffer.removeFirst(sync)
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

/// Fail-closed outbound command guard for SPD controllers.
/// Allows ONLY exact checksum-valid read-only `0x01` (realtime read) and `0x06` (info read) queries
/// under `.readOnlyTelemetry`. Strictly rejects `0x03`, `0x08`, write/password/OTA commands, wrong direction, or bad CRC.
public struct SPDCommandGuardPolicy: CommandGuardPolicy, Equatable, Sendable {
    public let policyID: String = "guard.controller.spd"

    public init() {}

    public func validateOutbound(_ frame: Data, permission: BLELinkPermission) -> CommandValidationResult {
        guard permission == .readOnlyTelemetry else {
            return .rejected(reason: "SPD outbound queries are permitted only under readOnlyTelemetry")
        }

        let bytes = [UInt8](frame)
        guard bytes.count >= 8 && bytes.count <= 16 else {
            return .rejected(reason: "Invalid SPD outbound frame length (\(bytes.count)B)")
        }
        guard bytes[0] == SPDProtocol.headerByte0, bytes[1] == SPDProtocol.headerByte1 else {
            return .rejected(reason: "Missing SPD 0A 55 frame header")
        }
        guard bytes[2] == SPDProtocol.requestDirection else {
            return .rejected(reason: String(format: "Invalid SPD outbound direction 0x%02X (expected 0x01)", bytes[2]))
        }

        let expectedCRC = SPDProtocol.crc16Modbus(bytes, offset: 2, length: bytes.count - 4)
        let crcLo = UInt16(bytes[bytes.count - 2])
        let crcHi = UInt16(bytes[bytes.count - 1]) << 8
        let actualCRC = crcLo | crcHi
        guard expectedCRC == actualCRC else {
            return .rejected(reason: "Invalid SPD CRC-16/MODBUS checksum")
        }

        let cmd = bytes[3]
        switch cmd {
        case SPDProtocol.cmdReadRealtime:
            if SPDProtocol.allowedRealtimeReadCommands.contains(bytes) {
                return .allowed
            }
            return .rejected(reason: "Blocked unsupported SPD realtime read sub-command")

        case SPDProtocol.cmdReadInfo:
            if SPDProtocol.allowedInfoReadCommands.contains(bytes) {
                return .allowed
            }
            return .rejected(reason: "Blocked unsupported SPD info read sub-command")

        default:
            return .rejected(reason: String(format: "Blocked non-read-only SPD command 0x%02X", cmd))
        }
    }
}
