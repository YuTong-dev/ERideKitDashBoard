// SPDX-License-Identifier: GPL-3.0-or-later
// Clean-room Yanxin (VIT MCU) motor controller configuration model for ERideKitDashBoard.

import ERideDomain
import Foundation

/// Per-vehicle non-secret configuration persisted under `VehicleProfile.pluginConfigs[YanxinControllerDriver.pluginID]`.
///
/// The optional 4-character printable ASCII BLE handshake password is NEVER persisted in this JSON struct;
/// it is stored exclusively in `SecretStoreProtocol` and injected at runtime via `configure(profile:secret:)`.
public struct YanxinVehicleConfig: Codable, Equatable, Sendable {
    public var autoConnect: Bool
    public var isAlwaysPowered: Bool
    public var boundPeripheralName: String?
    public var whitelistedNameKeywords: [String]

    public enum CodingKeys: String, CodingKey {
        case autoConnect
        case isAlwaysPowered
        case boundPeripheralName
        case whitelistedNameKeywords
    }

    public init(
        autoConnect: Bool = true,
        isAlwaysPowered: Bool = false,
        boundPeripheralName: String? = nil,
        whitelistedNameKeywords: [String] = []
    ) {
        self.autoConnect = autoConnect
        self.isAlwaysPowered = isAlwaysPowered
        self.boundPeripheralName = Self.sanitizeOptionalName(boundPeripheralName)
        self.whitelistedNameKeywords = Self.sanitizeKeywords(whitelistedNameKeywords)
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.autoConnect = (try? container.decodeIfPresent(Bool.self, forKey: .autoConnect)) ?? true
        self.isAlwaysPowered = (try? container.decodeIfPresent(Bool.self, forKey: .isAlwaysPowered)) ?? false
        let rawBoundName = try? container.decodeIfPresent(String.self, forKey: .boundPeripheralName)
        self.boundPeripheralName = Self.sanitizeOptionalName(rawBoundName)
        let rawKeywords = (try? container.decodeIfPresent([String].self, forKey: .whitelistedNameKeywords)) ?? []
        self.whitelistedNameKeywords = Self.sanitizeKeywords(rawKeywords)
    }

    public static func decode(
        from profile: VehicleProfile,
        pluginID: String = YanxinControllerDriver.pluginID
    ) -> YanxinVehicleConfig {
        guard let data = profile.pluginConfigs[pluginID],
              let decoded = decode(from: data) else {
            return YanxinVehicleConfig()
        }
        return decoded
    }

    public static func decode(from data: Data) -> YanxinVehicleConfig? {
        let bytes = [UInt8](data)
        guard !bytes.isEmpty else { return nil }
        return try? JSONDecoder().decode(YanxinVehicleConfig.self, from: Data(bytes))
    }

    public func encodedData() -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try? encoder.encode(self)
    }

    private static func sanitizeOptionalName(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        return String(trimmed.prefix(48))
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
}
