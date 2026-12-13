// SPDX-License-Identifier: GPL-3.0-or-later
// Clean-room Xiaoha lithium battery passive BLE broadcast Slot 4 SmartBMSDriver implementation.

import ERideDomain
import Foundation

/// Slot 4 (`SmartBMSDriver`) implementation for Xiaoha lithium battery BLE broadcast packets
/// (`HBB...SOC0XX` / `SOC100`). Strictly passive receive-only: never initiates GATT connections
/// and denies every outbound write via `DenyAllCommandGuardPolicy`.
public final class XiaohaBLEDriver: SmartBMSDriver, @unchecked Sendable {
    public static let pluginID = "battery.xiaoha_ble"

    public static let settingsDescriptor = PluginSettingsDescriptor(
        pluginID: pluginID,
        slotKind: .batteryAndRange,
        displayName: "Xiaoha / 小哈锂电（纯广播）",
        summary: "HBB...SOCxxx 纯被动 BLE 广播电量读取（零连接、零写入）",
        supportsBLEScanning: true,
        supportsDedicatedSettingsSheet: false
    )

    public let pluginID: String = XiaohaBLEDriver.pluginID
    public let displayName: String = "Xiaoha / 小哈锂电（纯广播）"
    public let commandGuard: any CommandGuardPolicy = DenyAllCommandGuardPolicy(
        policyID: "guard.battery.xiaoha_ble",
        reason: "Xiaoha BLE broadcast battery plugin is passive receive-only; outbound BLE writes are disabled"
    )
    public let defaultPollIntervalMs: Int = 1000
    public var passiveAdvertisementOnly: Bool { true }

    private let lock = NSLock()
    private var config: XiaohaBLEConfig
    private var _boundPeripheralID: UUID?
    private var signalSelector: XiaohaUnboundSignalSelector
    private var _lastReading: XiaohaBatteryReading?

    public init(
        config: XiaohaBLEConfig = XiaohaBLEConfig(),
        boundPeripheralID: UUID? = nil,
        switchHysteresisDB: Int = XiaohaUnboundSignalSelector.defaultSwitchHysteresisDB,
        activeWindowSeconds: TimeInterval = XiaohaUnboundSignalSelector.defaultActiveWindowSeconds
    ) {
        self.config = config
        self._boundPeripheralID = boundPeripheralID
        self.signalSelector = XiaohaUnboundSignalSelector(
            switchHysteresisDB: switchHysteresisDB,
            activeWindowSeconds: activeWindowSeconds
        )
    }

    public var currentConfig: XiaohaBLEConfig {
        lock.withLock { config }
    }

    public var boundPeripheralID: UUID? {
        get { lock.withLock { _boundPeripheralID } }
        set {
            lock.withLock {
                if _boundPeripheralID != newValue {
                    _boundPeripheralID = newValue
                    signalSelector.reset()
                    if let last = _lastReading,
                       !XiaohaBLEProtocol.matchesBinding(
                           reading: last,
                           boundPrefix: config.boundPrefix,
                           boundPeripheralID: newValue
                       ) {
                        _lastReading = nil
                    }
                }
            }
        }
    }

    public var lastReading: XiaohaBatteryReading? {
        lock.withLock { _lastReading }
    }

    public var activeDevicePrefix: String? {
        lock.withLock { signalSelector.activePrefix }
    }

    /// Returns the last accepted reading if it is still within `config.staleHoldSeconds` at `uptime`.
    public func freshReading(atUptime uptime: TimeInterval) -> XiaohaBatteryReading? {
        guard uptime.isFinite else { return nil }
        return lock.withLock {
            guard let reading = _lastReading,
                  uptime >= reading.observedUptime,
                  (uptime - reading.observedUptime) <= config.staleHoldSeconds else {
                return nil
            }
            return reading
        }
    }

    public var linkProfile: BLELinkProfile {
        BLELinkProfile(
            slotID: .batteryBMS,
            pluginID: pluginID,
            serviceUUIDs: [],
            excludedServiceUUIDs: [
                XiaohaBLEProtocol.excludedNordicNUSServiceUUID,
                XiaohaBLEProtocol.excludedNinebotNUSServiceUUID
            ],
            excludedNameKeywords: [],
            notifyCharacteristicUUIDs: [],
            writeCharacteristicUUIDs: [],
            readCharacteristicUUIDs: [],
            preSubscribeAuthWrite: nil,
            isAlwaysPowered: false,
            gattSettleDelaySeconds: 0,
            requiresUnfilteredForegroundScan: true,
            silentWriteFlipTimeoutSeconds: 2.5
        )
    }

    public func matchConfidence(for peripheral: BLEDiscoveredPeripheral, boundPeripheralID: UUID?) -> Int {
        if XiaohaBLEProtocol.hasRestrictedNUSService(peripheral.advertisedServiceUUIDs) {
            return 0
        }

        guard let reading = XiaohaBLEProtocol.parse(peripheral: peripheral, uptime: 0) else {
            return 0
        }

        let (cfgPrefix, storedBoundID) = lock.withLock { (config.boundPrefix, _boundPeripheralID) }
        let effectiveBoundID = boundPeripheralID ?? storedBoundID
        let hasBinding = (cfgPrefix != nil) || (effectiveBoundID != nil)

        if !hasBinding {
            return 85
        }

        return XiaohaBLEProtocol.matchesBinding(
            reading: reading,
            boundPrefix: cfgPrefix,
            boundPeripheralID: effectiveBoundID
        ) ? 100 : 0
    }

    public func configure(profile: VehicleProfile) {
        let decoded = XiaohaBLEConfig.decode(from: profile, pluginID: pluginID)
        lock.withLock {
            let prefixChanged = self.config.boundPrefix != decoded.boundPrefix
            self.config = decoded
            if prefixChanged {
                self.signalSelector.reset()
                if let last = self._lastReading,
                   !XiaohaBLEProtocol.matchesBinding(
                       reading: last,
                       boundPrefix: decoded.boundPrefix,
                       boundPeripheralID: self._boundPeripheralID
                   ) {
                    self._lastReading = nil
                }
            }
        }
    }

    public func initialHandshakeCommands() -> [Data] {
        []
    }

    public func pollCommand(nowUptime: TimeInterval) -> Data? {
        _ = nowUptime
        return nil
    }

    public func ingestNotification(
        data: Data,
        characteristicUUID: String,
        timestamp: Date,
        uptime: TimeInterval
    ) -> [TelemetryObservation] {
        _ = data
        _ = characteristicUUID
        _ = timestamp
        _ = uptime
        return []
    }

    public func ingestAdvertisement(
        _ peripheral: BLEDiscoveredPeripheral,
        uptime: TimeInterval
    ) -> TelemetryObservation? {
        guard uptime.isFinite else { return nil }
        if XiaohaBLEProtocol.hasRestrictedNUSService(peripheral.advertisedServiceUUIDs) {
            return nil
        }

        guard let reading = XiaohaBLEProtocol.parse(peripheral: peripheral, uptime: uptime) else {
            return nil
        }

        let accepted: Bool = lock.withLock {
            guard XiaohaBLEProtocol.meetsMinRSSI(reading.rssi, minRSSI: config.minRSSI) else {
                return false
            }

            let hasBinding = (config.boundPrefix != nil) || (_boundPeripheralID != nil)
            if hasBinding {
                guard XiaohaBLEProtocol.matchesBinding(
                    reading: reading,
                    boundPrefix: config.boundPrefix,
                    boundPeripheralID: _boundPeripheralID
                ) else {
                    return false
                }
                signalSelector.recordAccepted(reading, uptime: uptime)
            } else {
                guard signalSelector.evaluateUnbound(
                    reading,
                    minRSSI: config.minRSSI,
                    uptime: uptime
                ) else {
                    return false
                }
            }

            _lastReading = reading
            return true
        }

        guard accepted else { return nil }

        let origin = TelemetryOrigin(
            domain: .batteryBMS,
            pluginID: pluginID,
            displayLabel: displayName
        )
        let summary = BMSTelemetrySummary(
            protocolLabel: XiaohaBLEProtocol.protocolLabel,
            deviceModel: reading.devicePrefix
        )
        let diagnostics: [String: String] = [
            "xiaoha.prefix": reading.devicePrefix,
            "xiaoha.rawName": reading.rawName,
            "xiaoha.rssi": "\(reading.rssi)",
            "xiaoha.percent": "\(reading.percent)"
        ]

        return TelemetryObservation(
            origin: origin,
            observedUptime: uptime,
            timestamp: reading.observedAt,
            batteryPercent: Double(reading.percent),
            powerEvidence: nil,
            diagnostics: diagnostics,
            bmsSummary: summary
        )
    }

    public func resetSession() {
        lock.withLock {
            signalSelector.reset()
            _lastReading = nil
        }
    }
}
