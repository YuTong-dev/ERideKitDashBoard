// SPDX-License-Identifier: GPL-3.0-or-later
// Standalone AUSI (Yucheng Tech / 玉铖科技) Slot 3 MotorControllerDriver configuration model.

import ERideDomain
import Foundation

/// Per-vehicle configuration persisted under `VehicleProfile.pluginConfigs[AUSIControllerDriver.pluginID]`.
/// Wheel geometry (`circumferenceMeters`, `gearRatio`) and `speedCalibrationFactor` live on
/// `VehicleProfile.calibration` (`CalibrationSpec`) as the single source of truth.
public struct AUSIVehicleConfig: Codable, Equatable, Sendable {
    public var autoConnect: Bool
    public var isAlwaysPowered: Bool
    public var whitelistedNameKeywords: [String]
    public var boundPeripheralName: String?

    public enum CodingKeys: String, CodingKey {
        case autoConnect
        case isAlwaysPowered
        case whitelistedNameKeywords
        case boundPeripheralName
    }

    public init(
        autoConnect: Bool = true,
        isAlwaysPowered: Bool = false,
        whitelistedNameKeywords: [String] = [],
        boundPeripheralName: String? = nil
    ) {
        self.autoConnect = autoConnect
        self.isAlwaysPowered = isAlwaysPowered
        self.whitelistedNameKeywords = Self.sanitizeKeywords(whitelistedNameKeywords)
        self.boundPeripheralName = Self.sanitizeOptionalName(boundPeripheralName)
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.autoConnect = (try? container.decodeIfPresent(Bool.self, forKey: .autoConnect)) ?? true
        self.isAlwaysPowered = (try? container.decodeIfPresent(Bool.self, forKey: .isAlwaysPowered)) ?? false
        let rawKeywords = (try? container.decodeIfPresent([String].self, forKey: .whitelistedNameKeywords)) ?? []
        self.whitelistedNameKeywords = Self.sanitizeKeywords(rawKeywords)
        let rawBoundName = try? container.decodeIfPresent(String.self, forKey: .boundPeripheralName)
        self.boundPeripheralName = Self.sanitizeOptionalName(rawBoundName)
    }

    public static func decode(
        from profile: VehicleProfile,
        pluginID: String = AUSIControllerDriver.pluginID
    ) -> AUSIVehicleConfig {
        guard let data = profile.pluginConfigs[pluginID],
              let decoded = decode(from: data) else {
            return AUSIVehicleConfig()
        }
        return decoded
    }

    public static func decode(from data: Data) -> AUSIVehicleConfig? {
        let bytes = [UInt8](data)
        guard !bytes.isEmpty else { return nil }
        return try? JSONDecoder().decode(AUSIVehicleConfig.self, from: Data(bytes))
    }

    public func encodedData() -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try? encoder.encode(self)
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
