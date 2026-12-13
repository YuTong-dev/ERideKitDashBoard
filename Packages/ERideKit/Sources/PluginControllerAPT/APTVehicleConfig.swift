// SPDX-License-Identifier: GPL-3.0-or-later
// APT / Anpei (APT-F / A8 / Legacy / AUSI) Slot 3 MotorControllerDriver configuration model.

import ERideDomain
import Foundation

/// Protocol selection mode for APT / Anpei motor controllers.
public enum APTProtocolMode: String, Codable, CaseIterable, Equatable, Sendable {
    /// Probes A8 first, then Legacy V5 (`FD 48 55`), Legacy V6 (`FD 48 60`), and AUSI (`FD 48 56`),
    /// locking onto whichever protocol yields valid live telemetry.
    case auto = "auto"
    /// New APT A8 protocol (`0xA8` binary with `SUM_R/SUM_T` tables + CSV fallback).
    case a8 = "a8"
    /// Legacy 32-byte `0xDF` binary protocol (`FD 48 55` V6.0- / `FD 48 60` V6.0+).
    case legacy = "legacy"
    /// APT AUSI custom binary variant (`FD 48 56` with fallback to `FD 48 55` / `FD 48 60`).
    case ausi = "ausi"

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = ((try? container.decode(String.self)) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        self = APTProtocolMode(rawValue: raw) ?? .auto
    }
}

/// GATT service / characteristic preset for APT BLE pass-through modules.
public enum APTCharacteristicPreset: String, Codable, CaseIterable, Equatable, Sendable {
    /// Advertises all prioritized APT pass-through services (`FFE0` > `FF00` > `FFF0` > `FE400001`)
    /// and lets `BLELinkSession` resolve the first discovered write/notify characteristic in priority order.
    case auto = "auto"
    /// `FFE0` service with `FFE1` notify and `FFE2` write.
    case ffe0SplitFFE2 = "ffe0_ffe1_ffe2"
    /// `FFE0` service with shared `FFE1` notify & write (HM-10 style).
    case ffe0SharedFFE1 = "ffe0_ffe1_shared"
    /// `FF00` service with `FF01` notify and `FF02` write.
    case ff00SplitFF02 = "ff00_ff01_ff02"
    /// `FF00` service with shared `FF01` notify & write.
    case ff00SharedFF01 = "ff00_ff01_shared"
    /// `FFF0` service with `FFF1` notify and `FFF2` write.
    case fff0SplitFFF2 = "fff0_fff1_fff2"
    /// `FFF0` service with shared `FFF1` notify & write.
    case fff0SharedFFF1 = "fff0_fff1_shared"
    /// Custom `FE400001` service with `FE400003` notify and `FE400002` write.
    case fe400001 = "fe400001"

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = ((try? container.decode(String.self)) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        self = APTCharacteristicPreset(rawValue: raw) ?? .auto
    }

    public var serviceUUIDs: [String] {
        switch self {
        case .auto:
            return APTProtocol.preferredServiceUUIDs + APTProtocol.fallbackServiceUUIDs
        case .ffe0SplitFFE2, .ffe0SharedFFE1:
            return [APTProtocol.ffe0ServiceUUIDString]
        case .ff00SplitFF02, .ff00SharedFF01:
            return [APTProtocol.ff00ServiceUUIDString]
        case .fff0SplitFFF2, .fff0SharedFFF1:
            return [APTProtocol.fff0ServiceUUIDString]
        case .fe400001:
            return [APTProtocol.fe40ServiceUUIDString]
        }
    }

    public var notifyCharacteristicUUIDs: [String] {
        switch self {
        case .auto:
            return APTProtocol.preferredNotifyUUIDs
        case .ffe0SplitFFE2, .ffe0SharedFFE1:
            return [APTProtocol.ffe1CharacteristicUUIDString]
        case .ff00SplitFF02, .ff00SharedFF01:
            return [APTProtocol.ff01CharacteristicUUIDString]
        case .fff0SplitFFF2, .fff0SharedFFF1:
            return [APTProtocol.fff1CharacteristicUUIDString]
        case .fe400001:
            return [APTProtocol.fe40NotifyCharacteristicUUIDString]
        }
    }

    public var writeCharacteristicUUIDs: [String] {
        switch self {
        case .auto:
            return APTProtocol.preferredWriteUUIDs
        case .ffe0SplitFFE2:
            return [APTProtocol.ffe2CharacteristicUUIDString]
        case .ffe0SharedFFE1:
            return [APTProtocol.ffe1CharacteristicUUIDString]
        case .ff00SplitFF02:
            return [APTProtocol.ff02CharacteristicUUIDString]
        case .ff00SharedFF01:
            return [APTProtocol.ff01CharacteristicUUIDString]
        case .fff0SplitFFF2:
            return [APTProtocol.fff2CharacteristicUUIDString]
        case .fff0SharedFFF1:
            return [APTProtocol.fff1CharacteristicUUIDString]
        case .fe400001:
            return [APTProtocol.fe40WriteCharacteristicUUIDString]
        }
    }

    public var additionalChannels: [BLEGATTChannel] {
        switch self {
        case .auto:
            return APTProtocol.autoAdditionalChannels
        case .ffe0SplitFFE2, .ffe0SharedFFE1,
             .ff00SplitFF02, .ff00SharedFF01,
             .fff0SplitFFF2, .fff0SharedFFF1,
             .fe400001:
            return []
        }
    }
}

/// Per-vehicle configuration persisted under `VehicleProfile.pluginConfigs[APTControllerDriver.pluginID]`.
public struct APTVehicleConfig: Codable, Equatable, Sendable {
    public var autoConnect: Bool
    public var protocolMode: APTProtocolMode
    public var characteristicPreset: APTCharacteristicPreset
    public var isAlwaysPowered: Bool
    public var gearRatio: Double
    public var speedCalibrationFactor: Double
    public var whitelistedNameKeywords: [String]
    public var boundPeripheralName: String?

    public enum CodingKeys: String, CodingKey {
        case autoConnect
        case protocolMode
        case characteristicPreset
        case isAlwaysPowered
        case gearRatio
        case speedCalibrationFactor
        case whitelistedNameKeywords
        case boundPeripheralName
    }

    public init(
        autoConnect: Bool = true,
        protocolMode: APTProtocolMode = .auto,
        characteristicPreset: APTCharacteristicPreset = .auto,
        isAlwaysPowered: Bool = false,
        gearRatio: Double = 1.0,
        speedCalibrationFactor: Double = 1.0,
        whitelistedNameKeywords: [String] = [],
        boundPeripheralName: String? = nil
    ) {
        self.autoConnect = autoConnect
        self.protocolMode = protocolMode
        self.characteristicPreset = characteristicPreset
        self.isAlwaysPowered = isAlwaysPowered
        self.gearRatio = Self.clampGearRatio(gearRatio)
        self.speedCalibrationFactor = Self.clampSpeedCalibrationFactor(speedCalibrationFactor)
        self.whitelistedNameKeywords = Self.sanitizeKeywords(whitelistedNameKeywords)
        self.boundPeripheralName = Self.sanitizeOptionalName(boundPeripheralName)
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.autoConnect = (try? container.decodeIfPresent(Bool.self, forKey: .autoConnect)) ?? true
        self.protocolMode = (try? container.decodeIfPresent(APTProtocolMode.self, forKey: .protocolMode)) ?? .auto
        self.characteristicPreset = (try? container.decodeIfPresent(APTCharacteristicPreset.self, forKey: .characteristicPreset)) ?? .auto
        self.isAlwaysPowered = (try? container.decodeIfPresent(Bool.self, forKey: .isAlwaysPowered)) ?? false
        let rawGearRatio = (try? container.decodeIfPresent(Double.self, forKey: .gearRatio)) ?? 1.0
        self.gearRatio = Self.clampGearRatio(rawGearRatio)
        let rawSpeedFactor = (try? container.decodeIfPresent(Double.self, forKey: .speedCalibrationFactor)) ?? 1.0
        self.speedCalibrationFactor = Self.clampSpeedCalibrationFactor(rawSpeedFactor)
        let rawKeywords = (try? container.decodeIfPresent([String].self, forKey: .whitelistedNameKeywords)) ?? []
        self.whitelistedNameKeywords = Self.sanitizeKeywords(rawKeywords)
        let rawBoundName = try? container.decodeIfPresent(String.self, forKey: .boundPeripheralName)
        self.boundPeripheralName = Self.sanitizeOptionalName(rawBoundName)
    }

    public static func decode(
        from profile: VehicleProfile,
        pluginID: String = APTControllerDriver.pluginID
    ) -> APTVehicleConfig {
        guard let data = profile.pluginConfigs[pluginID],
              let decoded = decode(from: data) else {
            return APTVehicleConfig()
        }
        return decoded
    }

    public static func decode(from data: Data) -> APTVehicleConfig? {
        let bytes = [UInt8](data)
        guard !bytes.isEmpty else { return nil }
        return try? JSONDecoder().decode(APTVehicleConfig.self, from: Data(bytes))
    }

    public func encodedData() -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try? encoder.encode(self)
    }

    private static func clampGearRatio(_ value: Double) -> Double {
        guard value.isFinite else { return 1.0 }
        return max(0.2, min(20.0, value))
    }

    private static func clampSpeedCalibrationFactor(_ value: Double) -> Double {
        guard value.isFinite else { return 1.0 }
        return max(0.70, min(1.30, value))
    }

    private static func sanitizeKeywords(_ keywords: [String]) -> [String] {
        var result: [String] = []
        var seen = Set<String>()
        for raw in keywords {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            guard !trimmed.isEmpty, !seen.contains(trimmed) else { continue }
            seen.insert(trimmed)
            result.append(String(trimmed.prefix(32)))
            if result.count >= 16 {
                break
            }
        }
        return result
    }

    private static func sanitizeOptionalName(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }
}
