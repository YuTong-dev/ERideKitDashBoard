// SPDX-License-Identifier: GPL-3.0-or-later
// Clean-room Xiaoha lithium battery BLE broadcast configuration model for ERideKitDashBoard.

import ERideDomain
import Foundation

/// Per-vehicle configuration persisted under `VehicleProfile.pluginConfigs[XiaohaBLEDriver.pluginID]`.
public struct XiaohaBLEConfig: Codable, Equatable, Sendable {
    public var autoConnect: Bool
    public var boundPrefix: String?
    public var boundPeripheralName: String?
    public var minRSSI: Int
    public var staleHoldSeconds: Double

    public enum CodingKeys: String, CodingKey {
        case autoConnect
        case boundPrefix
        case boundPeripheralName
        case minRSSI
        case staleHoldSeconds
    }

    public init(
        autoConnect: Bool = true,
        boundPrefix: String? = nil,
        boundPeripheralName: String? = nil,
        minRSSI: Int = XiaohaBLEProtocol.defaultMinRSSI,
        staleHoldSeconds: Double = XiaohaBLEProtocol.defaultStaleHoldSeconds
    ) {
        self.autoConnect = autoConnect
        self.boundPrefix = XiaohaBLEProtocol.normalizePrefix(boundPrefix)
        self.boundPeripheralName = Self.sanitizeOptionalName(boundPeripheralName)
        self.minRSSI = Self.clampMinRSSI(minRSSI)
        self.staleHoldSeconds = Self.clampStaleHoldSeconds(staleHoldSeconds)
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.autoConnect = (try? container.decodeIfPresent(Bool.self, forKey: .autoConnect)) ?? true
        let rawPrefix = try? container.decodeIfPresent(String.self, forKey: .boundPrefix)
        self.boundPrefix = XiaohaBLEProtocol.normalizePrefix(rawPrefix)
        let rawBoundName = try? container.decodeIfPresent(String.self, forKey: .boundPeripheralName)
        self.boundPeripheralName = Self.sanitizeOptionalName(rawBoundName)
        let rawRSSI = (try? container.decodeIfPresent(Int.self, forKey: .minRSSI)) ?? XiaohaBLEProtocol.defaultMinRSSI
        self.minRSSI = Self.clampMinRSSI(rawRSSI)
        let rawStale = (try? container.decodeIfPresent(Double.self, forKey: .staleHoldSeconds))
            ?? XiaohaBLEProtocol.defaultStaleHoldSeconds
        self.staleHoldSeconds = Self.clampStaleHoldSeconds(rawStale)
    }

    public static func decode(
        from profile: VehicleProfile,
        pluginID: String = XiaohaBLEDriver.pluginID
    ) -> XiaohaBLEConfig {
        guard let data = profile.pluginConfigs[pluginID],
              let decoded = decode(from: data) else {
            return XiaohaBLEConfig()
        }
        return decoded
    }

    public static func decode(from data: Data) -> XiaohaBLEConfig? {
        let bytes = [UInt8](data)
        guard !bytes.isEmpty else { return nil }
        return try? JSONDecoder().decode(XiaohaBLEConfig.self, from: Data(bytes))
    }

    public func encodedData() -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try? encoder.encode(self)
    }

    private static func clampMinRSSI(_ value: Int) -> Int {
        max(XiaohaBLEProtocol.minAllowedRSSI, min(XiaohaBLEProtocol.maxAllowedRSSI, value))
    }

    private static func clampStaleHoldSeconds(_ value: Double) -> Double {
        guard value.isFinite else { return XiaohaBLEProtocol.defaultStaleHoldSeconds }
        return max(XiaohaBLEProtocol.minStaleHoldSeconds, min(XiaohaBLEProtocol.maxStaleHoldSeconds, value))
    }

    private static func sanitizeOptionalName(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }
}
