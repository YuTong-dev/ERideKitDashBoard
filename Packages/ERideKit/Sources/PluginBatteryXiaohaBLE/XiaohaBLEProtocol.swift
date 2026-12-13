// SPDX-License-Identifier: GPL-3.0-or-later
// Clean-room Xiaoha lithium battery passive BLE advertisement parser and anti-hijack signal selector.

import ERideDomain
import Foundation

/// Decoded reading from a Xiaoha lithium battery BLE broadcast (`HBB...SOC0XX` / `SOC100`).
public struct XiaohaBatteryReading: Equatable, Sendable {
    public var percent: Int
    public var devicePrefix: String
    public var rawName: String
    public var peripheralID: UUID
    public var rssi: Int
    public var advertisedServiceUUIDs: [String]
    public var observedAt: Date
    public var observedUptime: TimeInterval

    public init(
        percent: Int,
        devicePrefix: String,
        rawName: String,
        peripheralID: UUID,
        rssi: Int,
        advertisedServiceUUIDs: [String] = [],
        observedAt: Date = Date(),
        observedUptime: TimeInterval = 0
    ) {
        self.percent = percent
        self.devicePrefix = devicePrefix
        self.rawName = rawName
        self.peripheralID = peripheralID
        self.rssi = rssi
        self.advertisedServiceUUIDs = advertisedServiceUUIDs
        self.observedAt = observedAt
        self.observedUptime = observedUptime
    }
}

/// Strongest-signal window selector with RSSI hysteresis for unbound passive broadcasts,
/// preventing weaker neighboring packs (e.g. at traffic lights) from hijacking an active closer pack.
public struct XiaohaUnboundSignalSelector: Equatable, Sendable {
    public static let defaultSwitchHysteresisDB: Int = 8
    public static let defaultActiveWindowSeconds: TimeInterval = 15.0

    public private(set) var activePrefix: String?
    public private(set) var activePeripheralID: UUID?
    public private(set) var activeRSSI: Int?
    public private(set) var activeUptime: TimeInterval?

    public let switchHysteresisDB: Int
    public let activeWindowSeconds: TimeInterval

    public init(
        switchHysteresisDB: Int = XiaohaUnboundSignalSelector.defaultSwitchHysteresisDB,
        activeWindowSeconds: TimeInterval = XiaohaUnboundSignalSelector.defaultActiveWindowSeconds
    ) {
        self.switchHysteresisDB = max(0, min(40, switchHysteresisDB))
        self.activeWindowSeconds = activeWindowSeconds.isFinite
            ? max(1.0, min(300.0, activeWindowSeconds))
            : Self.defaultActiveWindowSeconds
    }

    public mutating func reset() {
        activePrefix = nil
        activePeripheralID = nil
        activeRSSI = nil
        activeUptime = nil
    }

    /// Records an already-authorized (for example explicitly bound) reading as active.
    public mutating func recordAccepted(_ reading: XiaohaBatteryReading, uptime: TimeInterval) {
        guard uptime.isFinite else { return }
        activePrefix = reading.devicePrefix
        activePeripheralID = reading.peripheralID
        activeRSSI = reading.rssi
        activeUptime = uptime
    }

    /// Evaluates an unbound broadcast reading against `minRSSI`, active hold window, and switch hysteresis.
    /// Returns `true` and updates tracked active pack state if accepted; `false` if suppressed.
    public mutating func evaluateUnbound(
        _ reading: XiaohaBatteryReading,
        minRSSI: Int,
        uptime: TimeInterval
    ) -> Bool {
        guard uptime.isFinite,
              XiaohaBLEProtocol.meetsMinRSSI(reading.rssi, minRSSI: minRSSI) else {
            return false
        }

        guard let currentPrefix = activePrefix,
              let currentRSSI = activeRSSI,
              let currentUptime = activeUptime else {
            recordAccepted(reading, uptime: uptime)
            return true
        }

        if reading.devicePrefix == currentPrefix {
            activePeripheralID = reading.peripheralID
            activeRSSI = reading.rssi
            if uptime >= currentUptime {
                activeUptime = uptime
            }
            return true
        }

        let activeExpired = (uptime >= currentUptime) && ((uptime - currentUptime) > activeWindowSeconds)
        let significantlyStronger = Int64(reading.rssi) >= (Int64(currentRSSI) + Int64(switchHysteresisDB))
        if activeExpired || significantlyStronger {
            recordAccepted(reading, uptime: uptime)
            return true
        }

        return false
    }
}

/// Pure Swift parser and matching helpers for Xiaoha lithium battery BLE broadcast advertisements.
public enum XiaohaBLEProtocol {
    public static let excludedNordicNUSServiceUUID = "6E400001-B5A3-F393-E0A9-E50E24DCCA9E"
    public static let excludedNinebotNUSServiceUUID = "6E400001-0000-0000-006E-696E65626F74"
    public static let protocolLabel = "小哈锂电广播"

    public static let defaultMinRSSI: Int = -95
    public static let minAllowedRSSI: Int = -110
    public static let maxAllowedRSSI: Int = -30

    public static let defaultStaleHoldSeconds: Double = 180.0
    public static let minStaleHoldSeconds: Double = 30.0
    public static let maxStaleHoldSeconds: Double = 1800.0

    private static let prefixTrimCharacterSet = CharacterSet(charactersIn: "-_ ").union(.whitespacesAndNewlines)

    /// Normalizes a BLE service UUID string (uppercased; expands 4-hex 16-bit UUIDs to Bluetooth Base UUID).
    public static func normalizeServiceUUID(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if trimmed.count == 4 {
            return "0000\(trimmed)-0000-1000-8000-00805F9B34FB"
        }
        return trimmed
    }

    /// Returns `true` when any advertised service UUID matches restricted Nordic/Ninebot NUS (`6E400001*`).
    public static func hasRestrictedNUSService(_ advertisedServiceUUIDs: [String]) -> Bool {
        advertisedServiceUUIDs.contains { raw in
            let normalized = normalizeServiceUUID(raw)
            return normalized == "6E400001" || normalized.hasPrefix("6E400001-")
        }
    }

    /// Normalizes an optional Xiaoha device prefix (trimmed of `-_ ` and whitespace, uppercased).
    public static func normalizePrefix(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw
            .trimmingCharacters(in: prefixTrimCharacterSet)
            .uppercased()
        guard !trimmed.isEmpty else { return nil }
        return String(trimmed.prefix(64))
    }

    /// Validates that `rssi` is a real BLE reading (not CoreBluetooth's `+127` unavailable sentinel)
    /// and meets the configured `minRSSI` floor.
    public static func meetsMinRSSI(_ rssi: Int, minRSSI: Int) -> Bool {
        guard rssi <= 0 && rssi >= -127 else { return false }
        return rssi >= minRSSI
    }

    /// Parses a Xiaoha BLE broadcast name starting with `HBB` and ending with `SOC0XX` / `SOC100`
    /// (for example `"HBB1000000001SOC046"` -> `percent = 46`, `devicePrefix = "HBB1000000001"`).
    public static func parse(
        name: String,
        peripheralID: UUID,
        rssi: Int,
        advertisedServiceUUIDs: [String] = [],
        observedAt: Date = Date(),
        uptime: TimeInterval = 0
    ) -> XiaohaBatteryReading? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let upper = trimmed.uppercased()
        guard upper.count >= 8, upper.hasPrefix("HBB") else { return nil }

        guard let socRange = upper.range(of: "SOC", options: .backwards) else { return nil }
        guard let hbbEnd = upper.index(upper.startIndex, offsetBy: 3, limitedBy: upper.endIndex),
              socRange.lowerBound >= hbbEnd else {
            return nil
        }

        let digitsSub = upper[socRange.upperBound...]
        guard digitsSub.count == 2 || digitsSub.count == 3,
              digitsSub.unicodeScalars.count == digitsSub.count,
              digitsSub.unicodeScalars.allSatisfy({ $0.value >= 48 && $0.value <= 57 }),
              let percent = Int(digitsSub),
              (0...100).contains(percent) else {
            return nil
        }

        let rawPrefix = String(upper[..<socRange.lowerBound])
            .trimmingCharacters(in: prefixTrimCharacterSet)
        guard rawPrefix.hasPrefix("HBB") else { return nil }

        return XiaohaBatteryReading(
            percent: percent,
            devicePrefix: rawPrefix,
            rawName: trimmed,
            peripheralID: peripheralID,
            rssi: rssi,
            advertisedServiceUUIDs: advertisedServiceUUIDs,
            observedAt: observedAt,
            observedUptime: uptime.isFinite ? uptime : 0
        )
    }

    /// Parses a discovered BLE peripheral by checking `localName` first (live advertisement payload)
    /// and falling back to `name`. Rejects peripherals advertising restricted NUS (`6E400001*`).
    public static func parse(
        peripheral: BLEDiscoveredPeripheral,
        uptime: TimeInterval = 0
    ) -> XiaohaBatteryReading? {
        if hasRestrictedNUSService(peripheral.advertisedServiceUUIDs) {
            return nil
        }
        if let localName = peripheral.localName,
           let reading = parse(
               name: localName,
               peripheralID: peripheral.id,
               rssi: peripheral.rssi,
               advertisedServiceUUIDs: peripheral.advertisedServiceUUIDs,
               observedAt: peripheral.lastSeen,
               uptime: uptime
           ) {
            return reading
        }
        return parse(
            name: peripheral.name,
            peripheralID: peripheral.id,
            rssi: peripheral.rssi,
            advertisedServiceUUIDs: peripheral.advertisedServiceUUIDs,
            observedAt: peripheral.lastSeen,
            uptime: uptime
        )
    }

    /// Returns `true` if `reading` satisfies the user's optional prefix binding (survives iOS CoreBluetooth
    /// UUID rotation) or peripheral UUID binding. When both are `nil`/empty, all valid readings match.
    public static func matchesBinding(
        reading: XiaohaBatteryReading,
        boundPrefix: String?,
        boundPeripheralID: UUID?
    ) -> Bool {
        let normalizedPrefix = normalizePrefix(boundPrefix)
        if normalizedPrefix == nil && boundPeripheralID == nil {
            return true
        }
        if let normalizedPrefix, reading.devicePrefix.uppercased() == normalizedPrefix {
            return true
        }
        if let boundPeripheralID, reading.peripheralID == boundPeripheralID {
            return true
        }
        return false
    }
}
