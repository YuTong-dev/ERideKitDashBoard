// SPDX-License-Identifier: GPL-3.0-or-later
// Clean-room BlueStone (BST) motor-controller configuration model for ERideKitDashBoard.

import ERideDomain
import Foundation

/// Per-vehicle configuration persisted under `VehicleProfile.pluginConfigs[BSTControllerDriver.pluginID]`.
public struct BSTVehicleConfig: Codable, Equatable, Sendable {
    public var autoConnect: Bool
    public var isAlwaysPowered: Bool
    public var boundPeripheralName: String?

    public enum CodingKeys: String, CodingKey {
        case autoConnect
        case isAlwaysPowered
        case boundPeripheralName
    }

    public init(
        autoConnect: Bool = true,
        isAlwaysPowered: Bool = false,
        boundPeripheralName: String? = nil
    ) {
        self.autoConnect = autoConnect
        self.isAlwaysPowered = isAlwaysPowered
        self.boundPeripheralName = Self.sanitizeOptionalName(boundPeripheralName)
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.autoConnect = (try? container.decodeIfPresent(Bool.self, forKey: .autoConnect)) ?? true
        self.isAlwaysPowered = (try? container.decodeIfPresent(Bool.self, forKey: .isAlwaysPowered)) ?? false
        let rawBoundName = try? container.decodeIfPresent(String.self, forKey: .boundPeripheralName)
        self.boundPeripheralName = Self.sanitizeOptionalName(rawBoundName)
    }

    public static func decode(
        from profile: VehicleProfile,
        pluginID: String = BSTControllerDriver.pluginID
    ) -> BSTVehicleConfig {
        guard let data = profile.pluginConfigs[pluginID],
              let decoded = decode(from: data) else {
            return BSTVehicleConfig()
        }
        return decoded
    }

    public static func decode(from data: Data) -> BSTVehicleConfig? {
        let bytes = [UInt8](data)
        guard !bytes.isEmpty else { return nil }
        return try? JSONDecoder().decode(BSTVehicleConfig.self, from: Data(bytes))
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
        return trimmed
    }
}
