// SPDX-License-Identifier: GPL-3.0-or-later
// Clean-room Lanbao FA50 dual-table metering module configuration model for ERideKitDashBoard.

import ERideDomain
import Foundation

/// Per-vehicle configuration persisted under `VehicleProfile.pluginConfigs[LanbaoBMSDriver.pluginID]`.
///
/// Security Note: Never emit `matchCode` or its parsed wire bytes into `TelemetryObservation.diagnostics` or logs.
public struct LanbaoBMSConfig: Codable, Equatable, Sendable {
    public var autoConnect: Bool
    public var pollIntervalMs: Int
    public var invertCurrentPolarity: Bool
    /// Empty string uses factory default match code `666666` (`[6, 6, 6, 6, 6, 6]`).
    /// Accepts 6 ASCII decimal digits (e.g. `"123456"`) or 12 hex characters (optionally separated by spaces/`:`/`-`).
    public var matchCode: String
    public var whitelistedNameKeywords: [String]
    public var boundPeripheralName: String?

    public enum CodingKeys: String, CodingKey {
        case autoConnect
        case pollIntervalMs
        case invertCurrentPolarity
        case matchCode
        case whitelistedNameKeywords
        case boundPeripheralName
    }

    public init(
        autoConnect: Bool = true,
        pollIntervalMs: Int = 2000,
        invertCurrentPolarity: Bool = false,
        matchCode: String = "",
        whitelistedNameKeywords: [String] = [],
        boundPeripheralName: String? = nil
    ) {
        self.autoConnect = autoConnect
        self.pollIntervalMs = Self.clampPollInterval(pollIntervalMs)
        self.invertCurrentPolarity = invertCurrentPolarity
        self.matchCode = Self.sanitizeMatchCode(matchCode)
        self.whitelistedNameKeywords = Self.sanitizeKeywords(whitelistedNameKeywords)
        self.boundPeripheralName = Self.sanitizeOptionalName(boundPeripheralName)
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.autoConnect = (try? container.decodeIfPresent(Bool.self, forKey: .autoConnect)) ?? true
        let rawPoll = (try? container.decodeIfPresent(Int.self, forKey: .pollIntervalMs)) ?? 2000
        self.pollIntervalMs = Self.clampPollInterval(rawPoll)
        self.invertCurrentPolarity = (try? container.decodeIfPresent(Bool.self, forKey: .invertCurrentPolarity)) ?? false
        let rawMatchCode = (try? container.decodeIfPresent(String.self, forKey: .matchCode)) ?? ""
        self.matchCode = Self.sanitizeMatchCode(rawMatchCode)
        let rawKeywords = (try? container.decodeIfPresent([String].self, forKey: .whitelistedNameKeywords)) ?? []
        self.whitelistedNameKeywords = Self.sanitizeKeywords(rawKeywords)
        let rawBoundName = try? container.decodeIfPresent(String.self, forKey: .boundPeripheralName)
        self.boundPeripheralName = Self.sanitizeOptionalName(rawBoundName)
    }

    /// Resolved 6-byte wire match code (falls back safely to factory default `[6, 6, 6, 6, 6, 6]`).
    public var resolvedMatchCodeBytes: [UInt8] {
        LanbaoBMSProtocol.parseMatchCode(matchCode)
    }

    /// Returns `true` when the resolved match code differs from the factory default `666666`.
    public var usesCustomMatchCode: Bool {
        resolvedMatchCodeBytes != LanbaoBMSProtocol.defaultMatchCodeBytes
    }

    public static func decode(
        from profile: VehicleProfile,
        pluginID: String = LanbaoBMSDriver.pluginID
    ) -> LanbaoBMSConfig {
        guard let data = profile.pluginConfigs[pluginID],
              let decoded = decode(from: data) else {
            return LanbaoBMSConfig()
        }
        return decoded
    }

    public static func decode(from data: Data) -> LanbaoBMSConfig? {
        let bytes = [UInt8](data)
        guard !bytes.isEmpty else { return nil }
        return try? JSONDecoder().decode(LanbaoBMSConfig.self, from: Data(bytes))
    }

    public func encodedData() -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try? encoder.encode(self)
    }

    private static func clampPollInterval(_ value: Int) -> Int {
        max(500, min(10_000, value))
    }

    private static func sanitizeMatchCode(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, LanbaoBMSProtocol.isValidMatchCodeInput(trimmed) else {
            return ""
        }
        return trimmed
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
