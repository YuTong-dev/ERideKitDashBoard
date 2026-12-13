// SPDX-License-Identifier: GPL-3.0-or-later
// Clean-room TianPower Smart BMS configuration model for ERideKitDashBoard.

import ERideDomain
import Foundation

/// Per-vehicle configuration persisted under `VehicleProfile.pluginConfigs[TianPowerBMSDriver.pluginID]`.
public struct TianPowerBMSConfig: Codable, Equatable, Sendable {
    public var autoConnect: Bool
    public var pollIntervalMs: Int
    public var capacityPollEveryNCycles: Int
    public var invertCurrentPolarity: Bool
    public var whitelistedNameKeywords: [String]
    public var boundPeripheralName: String?

    public enum CodingKeys: String, CodingKey {
        case autoConnect
        case pollIntervalMs
        case capacityPollEveryNCycles
        case invertCurrentPolarity
        case whitelistedNameKeywords
        case boundPeripheralName
    }

    public init(
        autoConnect: Bool = true,
        pollIntervalMs: Int = 2000,
        capacityPollEveryNCycles: Int = 3,
        invertCurrentPolarity: Bool = false,
        whitelistedNameKeywords: [String] = [],
        boundPeripheralName: String? = nil
    ) {
        self.autoConnect = autoConnect
        self.pollIntervalMs = Self.clampPollInterval(pollIntervalMs)
        self.capacityPollEveryNCycles = Self.clampCapacityPollCycles(capacityPollEveryNCycles)
        self.invertCurrentPolarity = invertCurrentPolarity
        self.whitelistedNameKeywords = Self.sanitizeKeywords(whitelistedNameKeywords)
        self.boundPeripheralName = Self.sanitizeOptionalName(boundPeripheralName)
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.autoConnect = (try? container.decodeIfPresent(Bool.self, forKey: .autoConnect)) ?? true
        let rawPoll = (try? container.decodeIfPresent(Int.self, forKey: .pollIntervalMs)) ?? 2000
        self.pollIntervalMs = Self.clampPollInterval(rawPoll)
        let rawCapCycles = (try? container.decodeIfPresent(Int.self, forKey: .capacityPollEveryNCycles)) ?? 3
        self.capacityPollEveryNCycles = Self.clampCapacityPollCycles(rawCapCycles)
        self.invertCurrentPolarity = (try? container.decodeIfPresent(Bool.self, forKey: .invertCurrentPolarity)) ?? false
        let rawKeywords = (try? container.decodeIfPresent([String].self, forKey: .whitelistedNameKeywords)) ?? []
        self.whitelistedNameKeywords = Self.sanitizeKeywords(rawKeywords)
        let rawBoundName = try? container.decodeIfPresent(String.self, forKey: .boundPeripheralName)
        self.boundPeripheralName = Self.sanitizeOptionalName(rawBoundName)
    }

    public static func decode(
        from profile: VehicleProfile,
        pluginID: String = TianPowerBMSDriver.pluginID
    ) -> TianPowerBMSConfig {
        guard let data = profile.pluginConfigs[pluginID],
              let decoded = decode(from: data) else {
            return TianPowerBMSConfig()
        }
        return decoded
    }

    public static func decode(from data: Data) -> TianPowerBMSConfig? {
        let bytes = [UInt8](data)
        guard !bytes.isEmpty else { return nil }
        return try? JSONDecoder().decode(TianPowerBMSConfig.self, from: Data(bytes))
    }

    public func encodedData() -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try? encoder.encode(self)
    }

    private static func clampPollInterval(_ value: Int) -> Int {
        max(250, min(10_000, value))
    }

    private static func clampCapacityPollCycles(_ value: Int) -> Int {
        max(1, min(10, value))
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
