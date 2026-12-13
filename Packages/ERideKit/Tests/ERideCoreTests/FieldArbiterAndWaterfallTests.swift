import Foundation
import XCTest
@testable import ERideCore
import ERideDomain

// MARK: - Local Mocks for GenericControllerClient & GenericBatteryClient

private final class MockBLELinkSession: BLELinkSessionProtocol, @unchecked Sendable {
    let slotID: BLESlotID
    let permission: BLELinkPermission

    private let lock = NSLock()
    private var _state: BLELinkSessionState = .idle
    private var _connectedPeripheralID: UUID?
    private var _connectedPeripheralName: String?
    private var _discoveredCharacteristics: [String: [String]] = [:]
    private var _writtenPayloads: [(data: Data, charUUID: String?)] = []
    private var _connectCalls = 0
    private var _disconnectCalls = 0
    private var _lastConnectMode: BLELinkConnectMode?
    private var _candidateServices: [String] = []
    private var _activeServiceIndex: Int = 0
    private var _tryNextChannelCalls = 0

    var onStateChanged: (@Sendable (BLELinkSessionState) -> Void)?
    var onCharacteristicsDiscovered: (@Sendable ([String: [String]]) -> Void)?
    var onValueReceived: (@Sendable (_ characteristicUUID: String, _ data: Data) -> Void)?
    var onWriteFailure: (@Sendable (_ characteristicUUID: String, _ errorMessage: String) -> Void)?
    var onWriteModeFlipped: (@Sendable (_ characteristicUUID: String, _ newModeDescription: String) -> Void)?
    var onLog: (@Sendable (String) -> Void)?

    var state: BLELinkSessionState { lock.withLock { _state } }
    var connectedPeripheralID: UUID? { lock.withLock { _connectedPeripheralID } }
    var connectedPeripheralName: String? { lock.withLock { _connectedPeripheralName } }
    var discoveredCharacteristics: [String: [String]] { lock.withLock { _discoveredCharacteristics } }
    var activeServiceUUID: String? {
        lock.withLock {
            guard _activeServiceIndex < _candidateServices.count else { return nil }
            return _candidateServices[_activeServiceIndex]
        }
    }
    var writtenPayloads: [(data: Data, charUUID: String?)] { lock.withLock { _writtenPayloads } }
    var connectCalls: Int { lock.withLock { _connectCalls } }
    var disconnectCalls: Int { lock.withLock { _disconnectCalls } }
    var tryNextChannelCalls: Int { lock.withLock { _tryNextChannelCalls } }
    var lastConnectMode: BLELinkConnectMode? { lock.withLock { _lastConnectMode } }

    var shouldFailConnect = false
    var connectErrorOverride: (any Error & Sendable)?
    var autoDiscoverOnConnect = true
    var characteristicMap: [String: [String]] = ["FFF0": ["FFF1", "FFF2"]]
    var candidateServices: [String] {
        get { lock.withLock { _candidateServices } }
        set { lock.withLock { _candidateServices = newValue; _activeServiceIndex = 0 } }
    }
    var connectDelayNanoseconds: UInt64 = 0
    fileprivate weak var broker: MockBLERadioBroker?

    init(slotID: BLESlotID, permission: BLELinkPermission, broker: MockBLERadioBroker? = nil) {
        self.slotID = slotID
        self.permission = permission
        self.broker = broker
    }

    func connect(peripheralID: UUID) async throws {
        try await connect(peripheralID: peripheralID, mode: .interactive())
    }

    func connect(peripheralID: UUID, mode: BLELinkConnectMode) async throws {
        lock.withLock { _lastConnectMode = mode }
        if Task.isCancelled {
            throw CancellationError()
        }
        if let broker, !broker.isCurrentSession(self, for: slotID) {
            throw CancellationError()
        }
        if let broker, !broker.acquireLease(peripheralID: peripheralID, for: slotID) {
            throw NSError(domain: "MockBLE", code: 2, userInfo: [NSLocalizedDescriptionKey: "lease_denied"])
        }
        lock.withLock { _connectCalls += 1 }
        if connectDelayNanoseconds > 0 {
            do {
                try await Task.sleep(nanoseconds: connectDelayNanoseconds)
            } catch {
                broker?.releaseLease(peripheralID: peripheralID, for: slotID)
                lock.withLock {
                    _state = .idle
                    _connectedPeripheralID = nil
                }
                throw CancellationError()
            }
        }
        if Task.isCancelled || (broker != nil && broker?.isCurrentSession(self, for: slotID) == false) {
            broker?.releaseLease(peripheralID: peripheralID, for: slotID)
            lock.withLock {
                _state = .idle
                _connectedPeripheralID = nil
            }
            throw CancellationError()
        }
        if let connectErrorOverride {
            lock.withLock { _state = .failed(reason: connectErrorOverride.localizedDescription) }
            onStateChanged?(.failed(reason: connectErrorOverride.localizedDescription))
            throw connectErrorOverride
        }
        if shouldFailConnect {
            let err = NSError(domain: "MockBLE", code: 1, userInfo: [NSLocalizedDescriptionKey: "connect_failed"])
            lock.withLock { _state = .failed(reason: "connect_failed") }
            onStateChanged?(.failed(reason: "connect_failed"))
            throw err
        }
        lock.withLock {
            _connectedPeripheralID = peripheralID
            _connectedPeripheralName = "MockDevice"
            _state = .connected(peripheralName: "MockDevice", peripheralID: peripheralID)
        }
        onStateChanged?(.connected(peripheralName: "MockDevice", peripheralID: peripheralID))
        if autoDiscoverOnConnect {
            lock.withLock { _discoveredCharacteristics = characteristicMap }
            onCharacteristicsDiscovered?(characteristicMap)
        }
    }

    func disconnect() {
        let prevID = lock.withLock { () -> UUID? in
            _disconnectCalls += 1
            let id = _connectedPeripheralID
            _state = .idle
            _connectedPeripheralID = nil
            return id
        }
        if let prevID {
            broker?.releaseLease(peripheralID: prevID, for: slotID)
        }
        onStateChanged?(.idle)
    }

    func write(_ data: Data, auditFrame: Data?, to characteristicUUID: String?) throws {
        lock.withLock {
            _writtenPayloads.append((data, characteristicUUID))
        }
    }

    func readValue(characteristicUUID: String) {}
    func setNotifyEnabled(_ enabled: Bool, characteristicUUID: String) {}

    func tryNextChannel() -> Bool {
        let map: [String: [String]]? = lock.withLock {
            _tryNextChannelCalls += 1
            guard _activeServiceIndex + 1 < _candidateServices.count else { return nil }
            _activeServiceIndex += 1
            return _discoveredCharacteristics
        }
        guard let map else { return false }
        onCharacteristicsDiscovered?(map)
        return true
    }

    func simulateIncoming(characteristicUUID: String, data: Data) {
        onValueReceived?(characteristicUUID, data)
    }

    func simulateWriteModeFlipped(characteristicUUID: String, newModeDescription: String) {
        onWriteModeFlipped?(characteristicUUID, newModeDescription)
    }
}

private final class MockBLERadioBroker: BLERadioBrokerProtocol, @unchecked Sendable {
    private let lock = NSLock()
    private var _bluetoothAvailable = true
    private var _bluetoothStateDescription = "蓝牙已就绪"
    private var _discoveredPeripherals: [BLEDiscoveredPeripheral] = []
    private var _systemConnected: [BLEDiscoveredPeripheral] = []
    private var leases: [UUID: BLESlotID] = [:]
    private var _openedSessions: [MockBLELinkSession] = []
    private var _currentSessionBySlot: [BLESlotID: MockBLELinkSession] = [:]
    private var _openSessionUptimes: [TimeInterval] = []

    var onDiscoveredPeripheralsChanged: (@Sendable ([BLEDiscoveredPeripheral]) -> Void)?
    var onBluetoothStateChanged: (@Sendable (_ available: Bool, _ description: String) -> Void)?

    var bluetoothAvailable: Bool { lock.withLock { _bluetoothAvailable } }
    var bluetoothStateDescription: String { lock.withLock { _bluetoothStateDescription } }
    var discoveredPeripherals: [BLEDiscoveredPeripheral] { lock.withLock { _discoveredPeripherals } }
    var openedSessions: [MockBLELinkSession] { lock.withLock { _openedSessions } }
    var openSessionUptimes: [TimeInterval] { lock.withLock { _openSessionUptimes } }

    var nextSessionConfigurator: (@Sendable (MockBLELinkSession) -> Void)?
    var sessionConfiguratorByIndex: (@Sendable (Int, MockBLELinkSession) -> Void)?
    var onSessionOpened: (@Sendable (Int, MockBLELinkSession) -> Void)?

    func setDiscovered(_ peripherals: [BLEDiscoveredPeripheral], notify: Bool = true) {
        lock.withLock { _discoveredPeripherals = peripherals }
        if notify {
            onDiscoveredPeripheralsChanged?(peripherals)
        }
    }

    func setSystemConnected(_ peripherals: [BLEDiscoveredPeripheral]) {
        lock.withLock { _systemConnected = peripherals }
    }

    func startScan(for slot: BLESlotID, profile: BLELinkProfile, allowDuplicates: Bool) {}
    func stopScan(for slot: BLESlotID) {}

    func retrieveSystemConnectedPeripherals(serviceUUIDs: [String]) -> [BLEDiscoveredPeripheral] {
        lock.withLock { _systemConnected }
    }

    func acquireLease(peripheralID: UUID, for slot: BLESlotID) -> Bool {
        lock.withLock {
            if let existing = leases[peripheralID], existing != slot {
                return false
            }
            leases[peripheralID] = slot
            return true
        }
    }

    func releaseLease(peripheralID: UUID, for slot: BLESlotID) {
        lock.withLock {
            if leases[peripheralID] == slot {
                leases.removeValue(forKey: peripheralID)
            }
        }
    }

    func leaseHolder(for peripheralID: UUID) -> BLESlotID? {
        lock.withLock { leases[peripheralID] }
    }

    func openSession(
        slot: BLESlotID,
        profile: BLELinkProfile,
        permission: BLELinkPermission,
        guardPolicy: any CommandGuardPolicy
    ) throws -> any BLELinkSessionProtocol {
        let session = MockBLELinkSession(slotID: slot, permission: permission, broker: self)
        let (index, prior): (Int, MockBLELinkSession?) = lock.withLock {
            let idx = _openedSessions.count
            _openedSessions.append(session)
            _openSessionUptimes.append(ProcessInfo.processInfo.systemUptime)
            let prev = _currentSessionBySlot[slot]
            _currentSessionBySlot[slot] = session
            return (idx, prev)
        }
        prior?.disconnect()
        nextSessionConfigurator?(session)
        sessionConfiguratorByIndex?(index, session)
        onSessionOpened?(index, session)
        return session
    }

    func invalidateSession(_ session: any BLELinkSessionProtocol, for slot: BLESlotID) {
        session.disconnect()
        lock.withLock {
            if let existing = _currentSessionBySlot[slot], existing === session {
                _currentSessionBySlot.removeValue(forKey: slot)
            }
        }
    }

    func currentSession(for slot: BLESlotID) -> MockBLELinkSession? {
        lock.withLock { _currentSessionBySlot[slot] }
    }

    fileprivate func isCurrentSession(_ session: MockBLELinkSession, for slot: BLESlotID) -> Bool {
        lock.withLock { _currentSessionBySlot[slot] === session }
    }
}

private struct MockControllerDriver: MotorControllerDriver {
    let pluginID = "plugin.controller.mock"
    let displayName = "MockController"
    let linkProfile: BLELinkProfile
    let commandGuard: any CommandGuardPolicy = DenyAllCommandGuardPolicy()
    let defaultPollIntervalMs: Int

    private let lock = NSLock()
    private let confidenceMap: [UUID: Int]
    private let mockObservations: [TelemetryObservation]
    private let nextPollIntervalMs: Int
    private let pollHandler: (@Sendable (Double?, Double?, TimeInterval) -> (command: Data, suggestedIntervalMs: Int)?)?

    init(
        isAlwaysPowered: Bool = false,
        confidenceMap: [UUID: Int] = [:],
        observations: [TelemetryObservation] = [],
        defaultPollIntervalMs: Int = 100,
        nextPollIntervalMs: Int = 100,
        writeCharacteristicUUIDs: [String] = ["FFF2"],
        pollHandler: (@Sendable (Double?, Double?, TimeInterval) -> (command: Data, suggestedIntervalMs: Int)?)? = nil
    ) {
        self.linkProfile = BLELinkProfile(
            slotID: .controller,
            pluginID: "plugin.controller.mock",
            serviceUUIDs: ["FFF0"],
            notifyCharacteristicUUIDs: ["FFF1"],
            writeCharacteristicUUIDs: writeCharacteristicUUIDs,
            isAlwaysPowered: isAlwaysPowered
        )
        self.confidenceMap = confidenceMap
        self.mockObservations = observations
        self.defaultPollIntervalMs = defaultPollIntervalMs
        self.nextPollIntervalMs = nextPollIntervalMs
        self.pollHandler = pollHandler
    }

    func matchConfidence(for peripheral: BLEDiscoveredPeripheral, boundPeripheralID: UUID?) -> Int {
        if let boundPeripheralID, peripheral.id == boundPeripheralID {
            return 100
        }
        return confidenceMap[peripheral.id] ?? 0
    }

    func configure(profile: VehicleProfile) {}

    func initialHandshakeCommands() -> [Data] {
        [Data([0xAA, 0x55, 0x01])]
    }

    func pollCommand(
        speedKmh: Double?,
        powerWatts: Double?,
        nowUptime: TimeInterval
    ) -> (command: Data, suggestedIntervalMs: Int)? {
        if let pollHandler {
            return pollHandler(speedKmh, powerWatts, nowUptime)
        }
        return (Data([0xAA, 0x55, 0x22]), nextPollIntervalMs)
    }

    func ingestNotification(
        data: Data,
        characteristicUUID: String,
        timestamp: Date,
        uptime: TimeInterval
    ) -> [TelemetryObservation] {
        lock.withLock {
            if !mockObservations.isEmpty {
                return mockObservations.map {
                    var copy = $0
                    copy.observedUptime = uptime
                    copy.timestamp = timestamp
                    return copy
                }
            }
            let rpm = data.count >= 2 ? Int(data[0]) * 10 : 500
            let speed = Double(rpm) * 0.05
            let power = Double(data.count >= 2 ? Int(data[1]) * 20 : 1000)
            return [
                TelemetryObservation(
                    origin: TelemetryOrigin(domain: .controller, pluginID: pluginID, displayLabel: displayName),
                    observedUptime: uptime,
                    timestamp: timestamp,
                    speedKmh: speed,
                    motorRPM: rpm,
                    busVoltageVolts: 52.0,
                    lineCurrentAmps: power / 52.0,
                    powerWatts: power
                )
            ]
        }
    }

    func resetSession() {}
}

private final class LockedBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: Value

    init(_ initial: Value) {
        self.storage = initial
    }

    func withValue<R>(_ body: (inout Value) -> R) -> R {
        lock.withLock { body(&storage) }
    }

    var value: Value {
        lock.withLock { storage }
    }
}

private final class AdvancedMockControllerDriver: MotorControllerDriver, @unchecked Sendable {
    let pluginID = "plugin.controller.advanced"
    let displayName = "AdvancedMockCtrl"
    let commandGuard: any CommandGuardPolicy = DenyAllCommandGuardPolicy()
    let defaultPollIntervalMs: Int

    private let lock = NSLock()
    private let confidenceMap: [UUID: Int]
    private var _capabilities: ControllerCapabilityProfile
    private var _extraHandshakeGraceSeconds: TimeInterval
    private var _minimumWriteModeProbeSeconds: TimeInterval
    private var _supportsWriteModeAutoFlip: Bool
    private var _usesRandomAddressPerBoot: Bool
    private var _additionalChannels: [BLEGATTChannel]
    private var _preSubscribeAuthWrite: BLEPreSubscribeWrite?
    private var _handshakeFrames: [ControllerOutboundFrame]
    private var _flipFrames: [ControllerOutboundFrame]
    private var _pollFrames: [ControllerOutboundFrame]
    private var _configuredCircumference: Double = 1.42
    private var _configuredSecret: String?
    private var _connectedServices: [String] = []
    private var _resyncCount: Int = 0
    private var _flipCallCount: Int = 0
    private var _hasRealtime: Bool = false

    init(
        confidenceMap: [UUID: Int] = [:],
        defaultPollIntervalMs: Int = 90,
        capabilities: ControllerCapabilityProfile = ControllerCapabilityProfile(
            supportsAutoParamSync: true,
            usesPolePairsForSpeed: true,
            usesWheelGeometryForSpeed: true,
            supportsSpeedCalibrationFactor: true,
            passwordPolicy: .numeric6Digits,
            usesRandomAddressPerBoot: true
        ),
        extraHandshakeGraceSeconds: TimeInterval = 0,
        minimumWriteModeProbeSeconds: TimeInterval = 0,
        supportsWriteModeAutoFlip: Bool = true,
        usesRandomAddressPerBoot: Bool = false,
        additionalChannels: [BLEGATTChannel] = [],
        preSubscribeAuthWrite: BLEPreSubscribeWrite? = nil,
        handshakeFrames: [ControllerOutboundFrame] = [ControllerOutboundFrame(data: Data([0xA1]), delayAfterMs: 0)],
        flipFrames: [ControllerOutboundFrame] = [],
        pollFrames: [ControllerOutboundFrame] = [ControllerOutboundFrame(data: Data([0xB1]), delayAfterMs: 0)]
    ) {
        self.confidenceMap = confidenceMap
        self.defaultPollIntervalMs = defaultPollIntervalMs
        self._capabilities = capabilities
        self._extraHandshakeGraceSeconds = extraHandshakeGraceSeconds
        self._minimumWriteModeProbeSeconds = minimumWriteModeProbeSeconds
        self._supportsWriteModeAutoFlip = supportsWriteModeAutoFlip
        self._usesRandomAddressPerBoot = usesRandomAddressPerBoot
        self._additionalChannels = additionalChannels
        self._preSubscribeAuthWrite = preSubscribeAuthWrite
        self._handshakeFrames = handshakeFrames
        self._flipFrames = flipFrames
        self._pollFrames = pollFrames
    }

    var connectedServices: [String] { lock.withLock { _connectedServices } }
    var resyncCount: Int { lock.withLock { _resyncCount } }
    var flipCallCount: Int { lock.withLock { _flipCallCount } }
    var configuredSecret: String? { lock.withLock { _configuredSecret } }

    var capabilities: ControllerCapabilityProfile { lock.withLock { _capabilities } }
    var extraHandshakeGraceSeconds: TimeInterval { lock.withLock { _extraHandshakeGraceSeconds } }
    var minimumWriteModeProbeSeconds: TimeInterval { lock.withLock { _minimumWriteModeProbeSeconds } }
    var supportsWriteModeAutoFlip: Bool { lock.withLock { _supportsWriteModeAutoFlip } }

    var linkProfile: BLELinkProfile {
        let (randomAddr, extra, preAuth) = lock.withLock {
            (_usesRandomAddressPerBoot, _additionalChannels, _preSubscribeAuthWrite)
        }
        return BLELinkProfile(
            slotID: .controller,
            pluginID: pluginID,
            serviceUUIDs: ["FFE0"],
            notifyCharacteristicUUIDs: ["FFE1"],
            writeCharacteristicUUIDs: ["FFE2"],
            preSubscribeAuthWrite: preAuth,
            additionalChannels: extra,
            usesRandomAddressPerBoot: randomAddr
        )
    }

    func matchConfidence(for peripheral: BLEDiscoveredPeripheral, boundPeripheralID: UUID?) -> Int {
        if let boundPeripheralID, peripheral.id == boundPeripheralID { return 100 }
        if let explicit = confidenceMap[peripheral.id] { return explicit }
        return peripheral.name.hasPrefix("Ctrl-") ? 85 : 0
    }

    func configure(profile: VehicleProfile) {
        lock.withLock {
            _configuredCircumference = profile.calibration.circumferenceMeters
        }
    }

    func configure(profile: VehicleProfile, secret: String?) {
        lock.withLock {
            _configuredCircumference = profile.calibration.circumferenceMeters
            _configuredSecret = secret
        }
    }

    func onSessionConnected(deviceName: String, activeServiceUUID: String?) {
        lock.withLock {
            if let svc = activeServiceUUID {
                _connectedServices.append(svc)
            }
        }
    }

    func onWriteModeFlipped(uptime: TimeInterval) -> [ControllerOutboundFrame] {
        lock.withLock {
            _flipCallCount += 1
            return _flipFrames
        }
    }

    func initialHandshakeCommands() -> [Data] {
        lock.withLock { _handshakeFrames.map(\.data) }
    }

    func initialHandshakeFrames() -> [ControllerOutboundFrame] {
        lock.withLock { _handshakeFrames }
    }

    func pollCommand(speedKmh: Double?, powerWatts: Double?, nowUptime: TimeInterval) -> (command: Data, suggestedIntervalMs: Int)? {
        nil
    }

    func nextPollPlan(
        speedKmh: Double?,
        powerWatts: Double?,
        nowUptime: TimeInterval,
        connectedAtUptime: TimeInterval,
        lastRealtimeUptime: TimeInterval?,
        lastWriteUptime: TimeInterval?
    ) -> ControllerTickPlan {
        let frames = lock.withLock { _pollFrames }
        return ControllerTickPlan(frames: frames, nextPollIntervalMs: defaultPollIntervalMs)
    }

    func ingestNotification(
        data: Data,
        characteristicUUID: String,
        timestamp: Date,
        uptime: TimeInterval
    ) -> [TelemetryObservation] {
        let bytes = [UInt8](data)
        let origin = TelemetryOrigin(domain: .controller, pluginID: pluginID, displayLabel: displayName)
        if bytes.first == 0xD0 {
            // Diagnostic-only frame (must NOT count as realtime telemetry for watchdog)
            return [
                TelemetryObservation(
                    origin: origin,
                    observedUptime: uptime,
                    timestamp: timestamp,
                    controllerSummary: ControllerTelemetrySummary(
                        protocolLabel: "DiagOnly",
                        validFrames: 1,
                        checksumErrors: 0
                    )
                )
            ]
        }
        let circ = lock.withLock { () -> Double in
            _hasRealtime = true
            return _configuredCircumference
        }
        return [
            TelemetryObservation(
                origin: origin,
                observedUptime: uptime,
                timestamp: timestamp,
                speedKmh: 20.0 * circ,
                motorRPM: 400,
                busVoltageVolts: 60.0,
                lineCurrentAmps: 14.2,
                powerWatts: 850,
                controllerSummary: ControllerTelemetrySummary(
                    protocolLabel: "LiveFOC",
                    controllerModel: "Adv-400",
                    validFrames: 5,
                    checksumErrors: 1
                )
            )
        ]
    }

    func recomputeDerivedObservationIfPossible(timestamp: Date, uptime: TimeInterval) -> TelemetryObservation? {
        let (hasRT, circ) = lock.withLock { (_hasRealtime, _configuredCircumference) }
        guard hasRT else { return nil }
        let origin = TelemetryOrigin(domain: .controller, pluginID: pluginID, displayLabel: displayName)
        return TelemetryObservation(
            origin: origin,
            observedUptime: uptime,
            timestamp: timestamp,
            speedKmh: 20.0 * circ,
            motorRPM: 400,
            powerWatts: 850
        )
    }

    func requestReSyncAutoParams() {
        lock.withLock { _resyncCount += 1 }
    }

    func resetSession() {
        lock.withLock { _hasRealtime = false }
    }
}

private struct MockBMSDriver: SmartBMSDriver {
    let pluginID = "plugin.bms.mock"
    let displayName = "MockSmartBMS"
    let linkProfile: BLELinkProfile
    let commandGuard: any CommandGuardPolicy = DenyAllCommandGuardPolicy()
    let defaultPollIntervalMs: Int
    private let confidenceMap: [UUID: Int]

    init(confidenceMap: [UUID: Int] = [:], defaultPollIntervalMs: Int = 500) {
        self.linkProfile = BLELinkProfile(
            slotID: .batteryBMS,
            pluginID: "plugin.bms.mock",
            serviceUUIDs: ["FFE0"],
            notifyCharacteristicUUIDs: ["FFE1"],
            writeCharacteristicUUIDs: ["FFE2"]
        )
        self.confidenceMap = confidenceMap
        self.defaultPollIntervalMs = defaultPollIntervalMs
    }

    func matchConfidence(for peripheral: BLEDiscoveredPeripheral, boundPeripheralID: UUID?) -> Int {
        if let boundPeripheralID, peripheral.id == boundPeripheralID {
            return 100
        }
        return confidenceMap[peripheral.id] ?? 0
    }

    func configure(profile: VehicleProfile) {}
    func initialHandshakeCommands() -> [Data] { [Data([0xDD, 0xA5])] }
    func pollCommand(nowUptime: TimeInterval) -> Data? { Data([0xDD, 0xA5, 0x03]) }

    func ingestNotification(
        data: Data,
        characteristicUUID: String,
        timestamp: Date,
        uptime: TimeInterval
    ) -> [TelemetryObservation] {
        // Intentionally attempt to emit an .on / .ignitionSwitched evidence to prove GenericBatteryClient blocks it!
        let origin = TelemetryOrigin(domain: .batteryBMS, pluginID: pluginID, displayLabel: displayName)
        return [
            TelemetryObservation(
                origin: origin,
                observedUptime: uptime,
                timestamp: timestamp,
                batteryPercent: 78.0,
                batteryVoltageVolts: 51.8,
                powerEvidence: PowerEvidence(origin: origin, state: .on, tier: .ignitionSwitched, observedUptime: uptime)
            )
        ]
    }

    func ingestAdvertisement(_ peripheral: BLEDiscoveredPeripheral, uptime: TimeInterval) -> TelemetryObservation? {
        guard let mfg = peripheral.manufacturerData, let soc = mfg.first else { return nil }
        let origin = TelemetryOrigin(domain: .batteryBMS, pluginID: pluginID, displayLabel: displayName)
        return TelemetryObservation(
            origin: origin,
            observedUptime: uptime,
            batteryPercent: Double(soc),
            batteryVoltageVolts: 52.4,
            powerEvidence: PowerEvidence(origin: origin, state: .on, tier: .motionDerived, observedUptime: uptime)
        )
    }

    func resetSession() {}
}

private struct PassiveBroadcastBMSDriver: SmartBMSDriver {
    let pluginID = "plugin.bms.passive"
    let displayName = "PassiveBroadcastBMS"
    let linkProfile = BLELinkProfile(
        slotID: .batteryBMS,
        pluginID: "plugin.bms.passive",
        serviceUUIDs: ["FFE0"],
        requiresUnfilteredForegroundScan: true
    )
    let commandGuard: any CommandGuardPolicy = DenyAllCommandGuardPolicy()
    let defaultPollIntervalMs = 1000
    let passiveAdvertisementOnly = true
    let targetID: UUID

    func matchConfidence(for peripheral: BLEDiscoveredPeripheral, boundPeripheralID: UUID?) -> Int {
        if let boundPeripheralID { return peripheral.id == boundPeripheralID ? 100 : 0 }
        return peripheral.id == targetID ? 95 : 0
    }
    func configure(profile: VehicleProfile) {}
    func initialHandshakeCommands() -> [Data] { [] }
    func pollCommand(nowUptime: TimeInterval) -> Data? { nil }
    func ingestNotification(data: Data, characteristicUUID: String, timestamp: Date, uptime: TimeInterval) -> [TelemetryObservation] { [] }
    func ingestAdvertisement(_ peripheral: BLEDiscoveredPeripheral, uptime: TimeInterval) -> TelemetryObservation? {
        guard let mfg = peripheral.manufacturerData, mfg.count >= 1 else { return nil }
        let soc = Double([UInt8](mfg)[0])
        let origin = TelemetryOrigin(domain: .batteryBMS, pluginID: pluginID, displayLabel: displayName)
        return TelemetryObservation(
            origin: origin,
            observedUptime: uptime,
            batteryPercent: soc,
            batteryVoltageVolts: 52.8,
            powerEvidence: PowerEvidence(origin: origin, state: .on, tier: .ignitionSwitched, observedUptime: uptime)
        )
    }
    func resetSession() {}
}

private final class MultiChannelBMSDriver: SmartBMSDriver, @unchecked Sendable {
    let pluginID = "plugin.bms.multichannel"
    let displayName = "MultiChannelBMS"
    let linkProfile = BLELinkProfile(
        slotID: .batteryBMS,
        pluginID: "plugin.bms.multichannel",
        serviceUUIDs: ["FFE0"],
        notifyCharacteristicUUIDs: ["FFE1"],
        writeCharacteristicUUIDs: ["FFE1"],
        additionalChannels: [
            BLEGATTChannel(serviceUUID: "FF00", writeCharacteristicUUID: "FF02", notifyCharacteristicUUID: "FF01")
        ]
    )
    let commandGuard: any CommandGuardPolicy = DenyAllCommandGuardPolicy()
    let defaultPollIntervalMs = 250
    let targetID: UUID

    private let lock = NSLock()
    private var _connectedServices: [String] = []
    var connectedServices: [String] { lock.withLock { _connectedServices } }

    init(targetID: UUID) { self.targetID = targetID }

    func matchConfidence(for peripheral: BLEDiscoveredPeripheral, boundPeripheralID: UUID?) -> Int {
        peripheral.id == targetID ? 95 : 0
    }
    func configure(profile: VehicleProfile) {}
    func onSessionConnected(deviceName: String, activeServiceUUID: String?) {
        lock.withLock { _connectedServices.append(activeServiceUUID ?? "nil") }
    }
    func initialHandshakeCommands() -> [Data] { [Data([0xAA, 0x01])] }
    func pollCommand(nowUptime: TimeInterval) -> Data? { nil }
    func pollCommands(nowUptime: TimeInterval) -> [Data] {
        [Data([0xBB, 0x01]), Data([0xBB, 0x02])]
    }
    func ingestNotification(data: Data, characteristicUUID: String, timestamp: Date, uptime: TimeInterval) -> [TelemetryObservation] {
        let origin = TelemetryOrigin(domain: .batteryBMS, pluginID: pluginID, displayLabel: displayName)
        return [
            TelemetryObservation(
                origin: origin,
                observedUptime: uptime,
                timestamp: timestamp,
                batteryPercent: 81.0,
                batteryVoltageVolts: 74.2
            )
        ]
    }
    func ingestAdvertisement(_ peripheral: BLEDiscoveredPeripheral, uptime: TimeInterval) -> TelemetryObservation? { nil }
    func resetSession() {}
}

private final class MockDisplayWakeCap: DisplayWakeCapability, NativeOverlayAppearanceCapability, FieldYieldSubscriber, @unchecked Sendable {
    private let lock = NSLock()
    var isDisplayWakeEnabled: Bool { lock.withLock { _enabled } }
    var displayWakeState: DisplayWakeState { lock.withLock { _state } }
    var onDisplayWakeStateChanged: (@Sendable (DisplayWakeState) -> Void)?
    var onVehicleExitedDisplay: (@Sendable () -> Void)?

    private var _enabled = true
    private var _state: DisplayWakeState = .standby
    private(set) var wakeCalls: [(modeID: String?, force: Bool)] = []
    private(set) var sleepCalls = 0
    private(set) var overlayLightCalls: [Bool] = []
    private(set) var ownershipNotifications: [FieldOwnershipMap] = []

    func setEnabled(_ enabled: Bool) { lock.withLock { _enabled = enabled } }
    func setWakeState(_ state: DisplayWakeState) {
        lock.withLock { _state = state }
        onDisplayWakeStateChanged?(state)
    }

    func requestDisplayWake(modeID: String?, forceIfAuthenticated: Bool) {
        lock.withLock { wakeCalls.append((modeID, forceIfAuthenticated)) }
    }

    func requestDisplaySleep() {
        lock.withLock { sleepCalls += 1 }
    }

    func setNativeOverlayLightAppearance(_ isLight: Bool) {
        lock.withLock { overlayLightCalls.append(isLight) }
    }

    func fieldOwnershipDidChange(_ ownership: FieldOwnershipMap) {
        lock.withLock { ownershipNotifications.append(ownership) }
    }
}

private final class ObservationRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [TelemetryObservation] = []

    func append(_ obs: TelemetryObservation) {
        lock.withLock { items.append(obs) }
    }

    func snapshot() -> [TelemetryObservation] {
        lock.withLock { items }
    }
}

private final class LockedState<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value

    init(_ initial: Value) {
        self.value = initial
    }

    func withLock<R>(_ body: (inout Value) -> R) -> R {
        lock.withLock { body(&value) }
    }
}

// MARK: - Tests

final class FieldArbiterAndWaterfallTests: XCTestCase {
    func testControllerSpeedAuthoritativeAndGPSFallbackTriggersOnlyAfterStaleTimeout() {
        let hub = TelemetryHub()
        let controllerOrigin = TelemetryOrigin(domain: .controller, pluginID: "ctrl.a", displayLabel: "主控制器")
        let gpsOrigin = TelemetryOrigin(domain: .phoneSensor, pluginID: "core.gps", displayLabel: "手机 GPS")

        hub.publish(TelemetryObservation(
            origin: gpsOrigin,
            observedUptime: 10.0,
            speedKmh: 22.0,
            hasGPSFix: true,
            latitudeWGS84: 31.23,
            longitudeWGS84: 121.47
        ))
        hub.publish(TelemetryObservation(
            origin: controllerOrigin,
            observedUptime: 10.0,
            speedKmh: 37.8,
            motorRPM: 500,
            busVoltageVolts: 52.0,
            lineCurrentAmps: 20.0,
            powerWatts: 1040.0
        ))

        let res1 = hub.produceSnapshot(profile: nil, nowUptime: 10.5)
        XCTAssertEqual(res1.snapshot.primaryOrigin?.domain, .controller)
        XCTAssertEqual(res1.snapshot.speedKmh ?? -1, 37.8, accuracy: 0.01)
        XCTAssertEqual(res1.snapshot.powerWatts ?? -1, 1040.0, accuracy: 0.1)
        XCTAssertEqual(res1.ownership[.speed]?.domain, .controller)

        // Advance past controller stale timeout (2.5s) while GPS stays fresh (<= 5.0s)
        hub.publish(TelemetryObservation(
            origin: gpsOrigin,
            observedUptime: 13.5,
            speedKmh: 24.0,
            hasGPSFix: true,
            latitudeWGS84: 31.231,
            longitudeWGS84: 121.471
        ))
        let res2 = hub.produceSnapshot(profile: nil, nowUptime: 14.0)
        XCTAssertEqual(res2.snapshot.primaryOrigin?.domain, .phoneSensor)
        XCTAssertEqual(res2.snapshot.speedKmh ?? -1, 24.0, accuracy: 0.01)
        XCTAssertNil(res2.snapshot.powerWatts)

        // When GPS fallback is disallowed, .phoneSensor is excluded from speed arbitration
        let resFrozen = hub.produceSnapshot(profile: nil, allowGPSFallback: false, nowUptime: 14.1)
        XCTAssertNil(resFrozen.snapshot.speedKmh)
        XCTAssertNil(resFrozen.ownership[.speed])
    }

    func testMixedSourceDecoupledBatteryPercentAndVoltageAndIgnoresReferenceSpeed() {
        let hub = TelemetryHub()
        let vehicleOrigin = TelemetryOrigin(domain: .vehicleHead, pluginID: "veh.a", displayLabel: "原厂车机")
        let ctrlOrigin = TelemetryOrigin(domain: .controller, pluginID: "ctrl.a", displayLabel: "主控制器")

        var profile = VehicleProfile.template(
            name: "混搭测试车",
            vehiclePluginID: vehicleOrigin.pluginID,
            controllerPluginID: ctrlOrigin.pluginID
        )
        profile.fieldAuthority = FieldAuthorityPolicy(
            speedPriority: [.controller, .phoneSensor],
            powerPriority: [.controller],
            batteryPercentPriority: [.vehicleHead, .controller],
            batteryVoltagePriority: [.controller, .vehicleHead],
            rangePriority: [.vehicleHead],
            tempPriority: [.controller],
            tirePressurePriority: [.vehicleHead],
            allowVoltageEstimatedSOCFallback: true
        )
        profile.rangePolicy = RangePolicy(mode: .vehicleReported, fallbackToCalculatedWhenVehicleUnavailable: true)

        hub.publish(TelemetryObservation(
            origin: ctrlOrigin,
            observedUptime: 50.0,
            speedKmh: 37.8,
            motorRPM: 500,
            busVoltageVolts: 52.0,
            lineCurrentAmps: 20.0,
            powerWatts: 1040.0,
            controllerTempC: 36.0,
            motorTempC: 44.0
        ))
        hub.publish(TelemetryObservation(
            origin: vehicleOrigin,
            observedUptime: 50.2,
            batteryPercent: 82.0,
            estimatedRangeKm: 54.5,
            tirePressure: TirePressureReading(frontPressureBar: 2.3, rearPressureBar: 2.5),
            vehicleMainPowerOn: true,
            vehicleStatusRaw: 0x0012,
            referenceSpeedKmh: 21.0
        ))

        let res = hub.produceSnapshot(profile: profile, nowUptime: 50.5)
        XCTAssertEqual(res.snapshot.speedKmh ?? -1, 37.8, accuracy: 0.01)
        XCTAssertEqual(res.snapshot.powerWatts ?? -1, 1040.0, accuracy: 0.1)
        XCTAssertEqual(res.ownership[.batteryPercent]?.domain, .vehicleHead)
        XCTAssertEqual(res.ownership[.batteryVoltage]?.domain, .controller)
        XCTAssertEqual(res.snapshot.batteryPercent ?? -1, 82.0, accuracy: 0.01)
        XCTAssertEqual(res.snapshot.batteryVoltageVolts ?? -1, 52.0, accuracy: 0.01)
        XCTAssertFalse(res.snapshot.batteryIsEstimated)
        XCTAssertEqual(res.snapshot.estimatedRangeKm ?? -1, 54.5, accuracy: 0.01)
        XCTAssertEqual(res.snapshot.tirePressure?.frontPressureBar ?? -1, 2.3, accuracy: 0.01)
    }

    func testWaterfallPreviewVsLiveAndSentinelFallback() {
        var profile = VehicleProfile.template(name: "瀑布图测试")
        profile.fieldAuthority.speedPriority = [.controller, .phoneSensor]

        // Offline preview (observations empty)
        let preview = FieldArbiter.buildWaterfall(profile: profile, observations: [], nowUptime: 10.0)
        XCTAssertEqual(preview.rows.count, TelemetryField.allCases.count)
        let previewSpeed = preview.rows.first { $0.field == .speed }
        XCTAssertEqual(previewSpeed?.isLive, false)
        XCTAssertEqual(previewSpeed?.fallbackChain, ["电机控制器", "手机传感"])

        // Live with sentinel nil on higher priority falls back to lower priority
        let ctrlOrigin = TelemetryOrigin(domain: .controller, pluginID: "ctrl.a", displayLabel: "主控制器")
        let gpsOrigin = TelemetryOrigin(domain: .phoneSensor, pluginID: "core.gps", displayLabel: "手机 GPS")
        let live = FieldArbiter.buildWaterfall(
            profile: profile,
            observations: [
                TelemetryObservation(origin: ctrlOrigin, observedUptime: 10.0, speedKmh: nil, busVoltageVolts: 52.0, powerWatts: 800),
                TelemetryObservation(origin: gpsOrigin, observedUptime: 10.0, speedKmh: 28.0)
            ],
            nowUptime: 10.5
        )
        let liveSpeed = live.rows.first { $0.field == .speed }
        let livePower = live.rows.first { $0.field == .power }
        XCTAssertEqual(liveSpeed?.isLive, true)
        XCTAssertEqual(liveSpeed?.activeDomain, .phoneSensor)
        XCTAssertEqual(livePower?.isLive, true)
        XCTAssertEqual(livePower?.activeDomain, .controller)

        // Voltage-estimated-only battery preference updates waterfall batteryPercent row
        var estProfile = profile
        estProfile.batteryPack.batteryPercentSourcePreference = .voltageEstimatedOnly
        let estWaterfall = FieldArbiter.buildWaterfall(
            profile: estProfile,
            observations: [
                TelemetryObservation(origin: ctrlOrigin, observedUptime: 10.0, speedKmh: 25.0, busVoltageVolts: 52.0)
            ],
            nowUptime: 10.5
        )
        let pctRow = estWaterfall.rows.first { $0.field == .batteryPercent }
        XCTAssertEqual(pctRow?.isLive, true)
        XCTAssertTrue(pctRow?.activeSourceLabel.contains("电压压降估算") == true)
    }

    func testGenericControllerClientIgnitionSwitchedDisconnectEmitsOffEvidenceAndWatchdogReconnects() async throws {
        let broker = MockBLERadioBroker()
        let ctrlID = UUID()
        let driver = MockControllerDriver(isAlwaysPowered: false, confidenceMap: [ctrlID: 95], nextPollIntervalMs: 80)
        let client = GenericControllerClient(
            driver: driver,
            broker: broker,
            watchdogTimeoutSeconds: 0.25,
            backoffBaseSeconds: 0.05
        )
        let recorder = ObservationRecorder()
        client.onObservation = { recorder.append($0) }

        broker.setDiscovered([
            BLEDiscoveredPeripheral(id: ctrlID, name: "Ctrl-Main", rssi: -50, advertisedServiceUUIDs: ["FFF0"])
        ], notify: false)

        client.start()
        try await Task.sleep(nanoseconds: 120_000_000)

        let firstSession = try XCTUnwrap(broker.openedSessions.first)
        firstSession.simulateIncoming(characteristicUUID: "FFF1", data: Data([40, 30]))

        // Wait past watchdog timeout (0.25s) + backoff (0.05s) so watchdog emits .off evidence and reconnects
        for _ in 0..<30 {
            let hasOff = recorder.snapshot().contains { $0.powerEvidence?.tier == .ignitionSwitched && $0.powerEvidence?.state == .off }
            if hasOff && broker.openedSessions.count >= 2 {
                break
            }
            try await Task.sleep(nanoseconds: 50_000_000)
        }

        let captured = recorder.snapshot()
        XCTAssertTrue(captured.contains { $0.powerEvidence?.tier == .ignitionSwitched && $0.powerEvidence?.state == .on })
        XCTAssertTrue(captured.contains { $0.powerEvidence?.tier == .ignitionSwitched && $0.powerEvidence?.state == .off })
        XCTAssertGreaterThanOrEqual(broker.openedSessions.count, 2)

        client.stop()
    }

    func testCapabilityRouterFieldYieldAndDisplayWakeCoordinator() {
        let cap = MockDisplayWakeCap()
        let router = CapabilityRouter()
        router.register(plugins: [cap])

        let hub = TelemetryHub()
        let gpsOrigin = TelemetryOrigin(domain: .phoneSensor, pluginID: "gps", displayLabel: "GPS")
        let ctrlOrigin = TelemetryOrigin(domain: .controller, pluginID: "ctrl", displayLabel: "控制器")

        // 1. Initial snapshot triggers yield notification once
        hub.publish(TelemetryObservation(origin: gpsOrigin, observedUptime: 10.0, speedKmh: 15.0))
        _ = hub.produceSnapshot(profile: nil, capabilityRouter: router, nowUptime: 10.5)
        XCTAssertEqual(cap.ownershipNotifications.count, 1)

        // Same ownership -> no duplicate yield notification
        _ = hub.produceSnapshot(profile: nil, capabilityRouter: router, nowUptime: 10.6)
        XCTAssertEqual(cap.ownershipNotifications.count, 1)

        // Controller takes over speed -> yield notification fires again
        hub.publish(TelemetryObservation(origin: ctrlOrigin, observedUptime: 11.0, speedKmh: 30.0))
        _ = hub.produceSnapshot(profile: nil, capabilityRouter: router, nowUptime: 11.2)
        XCTAssertEqual(cap.ownershipNotifications.count, 2)
        XCTAssertEqual(cap.ownershipNotifications.last?[.speed]?.domain, .controller)

        // DisplayWakeCoordinator: 2s boot animation delay + 4s cooldown + suppression
        router.wakeCoordinator.beginPowerSession(at: 100.0)
        XCTAssertFalse(router.requestDisplayWake(modeID: "std", reason: .autoRidePowerOn, nowUptime: 101.0))
        XCTAssertTrue(router.requestDisplayWake(modeID: "std", reason: .autoRidePowerOn, nowUptime: 102.1))
        // Cooldown blocks immediate retry
        XCTAssertFalse(router.requestDisplayWake(modeID: "std", reason: .autoRidePowerOn, nowUptime: 104.0))
        // After cooldown succeeds
        XCTAssertTrue(router.requestDisplayWake(modeID: "std", reason: .autoRidePowerOn, nowUptime: 106.5))
        // Vehicle exited display suppresses cycle until manual start or new power session
        cap.onVehicleExitedDisplay?()
        XCTAssertTrue(router.wakeCoordinator.isSuppressedForCycle)
        XCTAssertFalse(router.requestDisplayWake(modeID: "std", reason: .autoRidePowerOn, nowUptime: 120.0))
        // Overlay appearance deduplicated
        router.syncOverlayAppearance(isLight: true)
        router.syncOverlayAppearance(isLight: true)
        router.syncOverlayAppearance(isLight: false)
        XCTAssertEqual(cap.overlayLightCalls, [true, false])
    }

    func testGenericControllerClientBoundUUIDAndAlwaysPoweredMotionEvidence() async throws {
        let broker = MockBLERadioBroker()
        let unknownID = UUID()
        let boundID = UUID()

        // Driver gives score 0 to unknownID -> must NOT blind connect when boundID == nil
        let driver = MockControllerDriver(isAlwaysPowered: true, confidenceMap: [unknownID: 0])
        let client = GenericControllerClient(
            driver: driver,
            broker: broker,
            watchdogTimeoutSeconds: 0.4,
            backoffBaseSeconds: 0.05
        )
        let recorder = ObservationRecorder()
        client.onObservation = { obs in
            recorder.append(obs)
        }

        broker.setDiscovered([
            BLEDiscoveredPeripheral(id: unknownID, name: "RandomFFF0", rssi: -50, advertisedServiceUUIDs: ["FFF0"])
        ], notify: false)
        client.start()
        try await Task.sleep(nanoseconds: 120_000_000)
        XCTAssertEqual(broker.openedSessions.count, 0, "Must never blind-connect to score-0 peripheral")

        // Manually bind boundID -> connects cleanly
        broker.setDiscovered([
            BLEDiscoveredPeripheral(id: unknownID, name: "RandomFFF0", rssi: -50, advertisedServiceUUIDs: ["FFF0"]),
            BLEDiscoveredPeripheral(id: boundID, name: "BoundCtrl", rssi: -60, advertisedServiceUUIDs: ["FFF0"])
        ], notify: false)
        client.connect(deviceID: boundID)
        try await Task.sleep(nanoseconds: 150_000_000)

        XCTAssertEqual(broker.openedSessions.count, 1)
        XCTAssertEqual(client.connectedDeviceID, boundID)
        XCTAssertEqual(broker.leaseHolder(for: boundID), .controller)

        let session = try XCTUnwrap(broker.openedSessions.first)
        // Stationary frame (RPM = 0, power = 0) -> motionDerived .off
        session.simulateIncoming(characteristicUUID: "FFF1", data: Data([0, 0]))
        // Active motion frame (RPM = 200, power = 400W) -> motionDerived .on
        session.simulateIncoming(characteristicUUID: "FFF1", data: Data([20, 20]))
        try await Task.sleep(nanoseconds: 100_000_000)

        let captured = recorder.snapshot()
        XCTAssertEqual(captured.count, 2)
        XCTAssertEqual(captured[0].powerEvidence?.tier, .motionDerived)
        XCTAssertEqual(captured[0].powerEvidence?.state, .off)
        XCTAssertEqual(captured[1].powerEvidence?.tier, .motionDerived)
        XCTAssertEqual(captured[1].powerEvidence?.state, .on)

        client.stop()
        try await Task.sleep(nanoseconds: 80_000_000)
        XCTAssertNil(broker.leaseHolder(for: boundID))
    }

    func testGenericBatteryClientEnforcesIneligiblePowerEvidence() async throws {
        let broker = MockBLERadioBroker()
        let bmsID = UUID()
        let driver = MockBMSDriver(confidenceMap: [bmsID: 90])
        let client = GenericBatteryClient(driver: driver, broker: broker)

        let recorder = ObservationRecorder()
        client.onObservation = { obs in
            recorder.append(obs)
        }

        broker.setDiscovered([
            BLEDiscoveredPeripheral(
                id: bmsID,
                name: "SmartBMS",
                rssi: -55,
                advertisedServiceUUIDs: ["FFE0"],
                manufacturerData: Data([85])
            )
        ], notify: false)

        client.start()
        try await Task.sleep(nanoseconds: 150_000_000)

        let session = try XCTUnwrap(broker.openedSessions.first)
        session.simulateIncoming(characteristicUUID: "FFE1", data: Data([0x01]))
        try await Task.sleep(nanoseconds: 100_000_000)

        let captured = recorder.snapshot()
        XCTAssertGreaterThanOrEqual(captured.count, 1)
        for obs in captured {
            XCTAssertEqual(obs.powerEvidence?.tier, .ineligible)
            XCTAssertEqual(obs.powerEvidence?.state, .unknown)
        }
        client.stop()
    }

    func testZeroAndLowVoltageDoesNotShadowFallbackAndWaterfallMatchesSnapshot() {
        let vcuOrigin = TelemetryOrigin(domain: .vehicleHead, pluginID: "vcu.test", displayLabel: "TestVCU")
        let ctrlOrigin = TelemetryOrigin(domain: .controller, pluginID: "ctrl.test", displayLabel: "TestCtrl")

        var profile = VehicleProfile.template(name: "电压兜底测试")
        profile.fieldAuthority.batteryVoltagePriority = [.vehicleHead, .controller]
        profile.fieldAuthority.batteryPercentPriority = [.vehicleHead]
        profile.batteryPack.batteryPercentSourcePreference = .voltageEstimatedOnly
        profile.rangePolicy = RangePolicy(mode: .dynamicMeasuredWhPerKm)

        // 1. 0.0V sentinel on higher-priority vehicleHead must NOT shadow valid 52.3V on controller
        let hub1 = TelemetryHub()
        hub1.publish(TelemetryObservation(origin: vcuOrigin, observedUptime: 10.0, batteryVoltageVolts: 0.0))
        hub1.publish(TelemetryObservation(origin: ctrlOrigin, observedUptime: 10.0, busVoltageVolts: 52.3))

        let res1 = hub1.produceSnapshot(profile: profile, nowUptime: 10.2)
        XCTAssertEqual(res1.snapshot.batteryVoltageVolts ?? -1, 52.3, accuracy: 0.01)
        XCTAssertNotNil(res1.snapshot.batteryPercent)
        XCTAssertEqual(res1.ownership[.batteryVoltage]?.domain, .controller)

        let wf1 = hub1.buildWaterfall(profile: profile, nowUptime: 10.2)
        let wf1Volt = wf1.rows.first { $0.field == .batteryVoltage }
        let wf1Pct = wf1.rows.first { $0.field == .batteryPercent }
        XCTAssertEqual(wf1Volt?.activeDomain, .controller)
        XCTAssertEqual(wf1Volt?.isLive, true)
        XCTAssertEqual(wf1Pct?.activeDomain, .controller)
        XCTAssertEqual(wf1Pct?.isLive, true)

        // 2. Out-of-bounds 15.0V under .voltageEstimatedOnly -> snapshot nil AND waterfall isLive == false
        let hub2 = TelemetryHub()
        hub2.publish(TelemetryObservation(origin: ctrlOrigin, observedUptime: 10.0, busVoltageVolts: 15.0))
        let res2 = hub2.produceSnapshot(profile: profile, nowUptime: 10.2)
        XCTAssertNil(res2.snapshot.batteryVoltageVolts)
        XCTAssertNil(res2.snapshot.batteryPercent)
        XCTAssertNil(res2.snapshot.estimatedRangeKm)

        let wf2 = hub2.buildWaterfall(profile: profile, nowUptime: 10.2)
        XCTAssertEqual(wf2.rows.first { $0.field == .batteryPercent }?.isLive, false)
        XCTAssertEqual(wf2.rows.first { $0.field == .range }?.isLive, false)

        // 3. allowVoltageEstimatedSOCFallback == false with missing % and 52.0V -> range isLive == false
        var noFallbackProfile = VehicleProfile.template(name: "禁用压降兜底")
        noFallbackProfile.batteryPack.batteryPercentSourcePreference = .automatic
        noFallbackProfile.fieldAuthority.allowVoltageEstimatedSOCFallback = false
        noFallbackProfile.rangePolicy = RangePolicy(mode: .dynamicMeasuredWhPerKm)

        let hub3 = TelemetryHub()
        hub3.publish(TelemetryObservation(origin: ctrlOrigin, observedUptime: 10.0, busVoltageVolts: 52.0))
        let res3 = hub3.produceSnapshot(profile: noFallbackProfile, nowUptime: 10.2)
        XCTAssertNil(res3.snapshot.batteryPercent)
        XCTAssertNil(res3.snapshot.estimatedRangeKm)

        let wf3 = hub3.buildWaterfall(profile: noFallbackProfile, nowUptime: 10.2)
        XCTAssertEqual(wf3.rows.first { $0.field == .batteryPercent }?.isLive, false)
        XCTAssertEqual(wf3.rows.first { $0.field == .range }?.isLive, false)
    }

    func testDisplayWakeCoordinatorSupportsZeroStartUptimeAndEndPowerSession() {
        let cap = MockDisplayWakeCap()
        let router = CapabilityRouter()
        router.register(plugins: [cap])

        router.wakeCoordinator.beginPowerSession(at: 0.0)
        XCTAssertFalse(router.requestDisplayWake(modeID: "std", reason: .autoRidePowerOn, nowUptime: 1.5))
        XCTAssertTrue(router.requestDisplayWake(modeID: "std", reason: .autoRidePowerOn, nowUptime: 2.0))

        // Manual user wake at 0.0 works cleanly even after endPowerSession / fresh beginPowerSession
        router.wakeCoordinator.endPowerSession()
        XCTAssertFalse(router.requestDisplayWake(modeID: "std", reason: .autoRidePowerOn, nowUptime: 10.0))

        router.wakeCoordinator.beginPowerSession(at: 0.0)
        XCTAssertTrue(router.requestDisplayWake(modeID: "std", reason: .manualUser, nowUptime: 0.0))
    }

    func testGenericControllerClientAdaptivePollingCadenceSwitching() async throws {
        final class PollRecorder: @unchecked Sendable {
            private let lock = NSLock()
            private var entries: [(uptime: TimeInterval, payload: Data)] = []
            var onRecord: (@Sendable ([(uptime: TimeInterval, payload: Data)]) -> Void)?

            func record(uptime: TimeInterval, payload: Data) {
                let (snapshot, cb) = lock.withLock { () -> ([(uptime: TimeInterval, payload: Data)], (@Sendable ([(uptime: TimeInterval, payload: Data)]) -> Void)?) in
                    entries.append((uptime, payload))
                    return (entries, onRecord)
                }
                cb?(snapshot)
            }

            func snapshot() -> [(uptime: TimeInterval, payload: Data)] {
                lock.withLock { entries }
            }
        }

        let broker = MockBLERadioBroker()
        let ctrlID = UUID()
        let pollRecorder = PollRecorder()

        let idleExp = expectation(description: "First idle poll observed")
        let fastExp = expectation(description: "At least 5 fast 0x02 polls observed")
        let clampedExp = expectation(description: "Clamped 0x03 polls observed")

        struct AdaptiveFlags {
            var didFulfillIdle = false
            var didFulfillFast = false
            var didFulfillClamped = false
            var useClampTest = false
        }
        let flags = LockedState(AdaptiveFlags())

        pollRecorder.onRecord = { items in
            flags.withLock { state in
                if !state.didFulfillIdle, items.contains(where: { $0.payload == Data([0x01]) }) {
                    state.didFulfillIdle = true
                    idleExp.fulfill()
                }
                if !state.didFulfillFast, items.filter({ $0.payload == Data([0x02]) }).count >= 5 {
                    state.didFulfillFast = true
                    fastExp.fulfill()
                }
                if !state.didFulfillClamped, items.filter({ $0.payload == Data([0x03]) }).count >= 4 {
                    state.didFulfillClamped = true
                    clampedExp.fulfill()
                }
            }
        }

        let driver = MockControllerDriver(
            confidenceMap: [ctrlID: 95],
            defaultPollIntervalMs: 300,
            pollHandler: { speedKmh, _, nowUptime in
                let clampMode = flags.withLock { $0.useClampTest }
                if clampMode {
                    let cmd = Data([0x03])
                    pollRecorder.record(uptime: nowUptime, payload: cmd)
                    return (cmd, 10) // must clamp to >= 50ms
                }
                if (speedKmh ?? 0) >= 30.0 {
                    let cmd = Data([0x02])
                    pollRecorder.record(uptime: nowUptime, payload: cmd)
                    return (cmd, 50)
                }
                let cmd = Data([0x01])
                pollRecorder.record(uptime: nowUptime, payload: cmd)
                return (cmd, 300)
            }
        )

        let client = GenericControllerClient(
            driver: driver,
            broker: broker,
            watchdogTimeoutSeconds: 3.0,
            backoffBaseSeconds: 0.05
        )

        broker.setDiscovered([
            BLEDiscoveredPeripheral(id: ctrlID, name: "AdaptiveCtrl", rssi: -50, advertisedServiceUUIDs: ["FFF0"])
        ], notify: false)
        client.start()

        await fulfillment(of: [idleExp], timeout: 2.0)

        let session = try XCTUnwrap(broker.openedSessions.first)
        // High-speed frame (rpm = 800 -> speed = 40.0 km/h, power = 1500W)
        session.simulateIncoming(characteristicUUID: "FFF1", data: Data([80, 75]))

        await fulfillment(of: [fastExp], timeout: 2.5)

        let fastPolls = pollRecorder.snapshot().filter { $0.payload == Data([0x02]) }
        XCTAssertGreaterThanOrEqual(fastPolls.count, 5)
        let fastIntervals = zip(fastPolls.dropFirst(), fastPolls).map { $0.uptime - $1.uptime }
        let avgFastMs = (fastIntervals.reduce(0, +) / Double(fastIntervals.count)) * 1000.0
        XCTAssertLessThan(avgFastMs, 150.0)

        // Verify suggestedIntervalMs == 10 clamps to >= 50ms
        flags.withLock { $0.useClampTest = true }
        await fulfillment(of: [clampedExp], timeout: 2.0)
        let clampPolls = pollRecorder.snapshot().filter { $0.payload == Data([0x03]) }
        let clampIntervals = zip(clampPolls.dropFirst(), clampPolls).map { $0.uptime - $1.uptime }
        let avgClampMs = (clampIntervals.reduce(0, +) / Double(clampIntervals.count)) * 1000.0
        XCTAssertGreaterThanOrEqual(avgClampMs, 38.0)

        client.stop()
    }

    func testGenericControllerClientAndBatteryClientWatchdogAndExponentialBackoff() async throws {
        struct BackoffFlags {
            var fulfilledS4 = false
            var fulfilledFrame = false
            var didTimeout = false
            var didReconnect = false
        }
        let flags = LockedState(BackoffFlags())

        // Part 1: Controller exponential backoff across 3 failed connections -> session 4 succeeds
        let ctrlBroker = MockBLERadioBroker()
        let ctrlID = UUID()
        let ctrlDriver = MockControllerDriver(confidenceMap: [ctrlID: 95], defaultPollIntervalMs: 200)
        let session4Exp = expectation(description: "4th controller session opened after backoff")
        let validFrameExp = expectation(description: "Valid controller frame received on session 4")

        ctrlBroker.sessionConfiguratorByIndex = { idx, session in
            session.shouldFailConnect = (idx < 3)
        }
        ctrlBroker.onSessionOpened = { idx, _ in
            if idx >= 3 {
                flags.withLock { state in
                    if !state.fulfilledS4 {
                        state.fulfilledS4 = true
                        session4Exp.fulfill()
                    }
                }
            }
        }

        let ctrlClient = GenericControllerClient(
            driver: ctrlDriver,
            broker: ctrlBroker,
            watchdogTimeoutSeconds: 2.0,
            backoffBaseSeconds: 0.20,
            maxBackoffSeconds: 0.80
        )
        ctrlClient.onObservation = { _ in
            flags.withLock { state in
                if !state.fulfilledFrame {
                    state.fulfilledFrame = true
                    validFrameExp.fulfill()
                }
            }
        }
        ctrlBroker.setDiscovered([
            BLEDiscoveredPeripheral(id: ctrlID, name: "BackoffCtrl", rssi: -50, advertisedServiceUUIDs: ["FFF0"])
        ], notify: false)
        ctrlClient.start()

        await fulfillment(of: [session4Exp], timeout: 5.0)
        let uptimes = ctrlBroker.openSessionUptimes
        XCTAssertGreaterThanOrEqual(uptimes.count, 4)
        let d1 = uptimes[1] - uptimes[0]
        let d2 = uptimes[2] - uptimes[1]
        let d3 = uptimes[3] - uptimes[2]
        XCTAssertGreaterThanOrEqual(d1, 0.15)
        XCTAssertGreaterThanOrEqual(d2, 0.24)
        XCTAssertGreaterThanOrEqual(d3, 0.38)
        XCTAssertGreaterThan(d3, d1)

        // Ensure session 4 receives valid frame cleanly
        try await Task.sleep(nanoseconds: 50_000_000)
        ctrlBroker.openedSessions[3].simulateIncoming(characteristicUUID: "FFF1", data: Data([30, 20]))
        await fulfillment(of: [validFrameExp], timeout: 1.5)
        XCTAssertGreaterThanOrEqual(ctrlClient.validFrames, 1)
        ctrlClient.stop()

        // Part 2: Battery client polling + watchdog timeout ("BMS 通信超时") + reconnect
        let bmsBroker = MockBLERadioBroker()
        let bmsID = UUID()
        let bmsDriver = MockBMSDriver(confidenceMap: [bmsID: 95], defaultPollIntervalMs: 120)
        let bmsClient = GenericBatteryClient(
            driver: bmsDriver,
            broker: bmsBroker,
            watchdogTimeoutSeconds: 0.50,
            backoffBaseSeconds: 0.06,
            maxBackoffSeconds: 0.30
        )

        let bmsTimeoutExp = expectation(description: "BMS watchdog emits reconnecting(BMS 通信超时)")
        let bmsReconnectExp = expectation(description: "BMS opens 2nd session after watchdog")

        bmsClient.onStateChanged = { state in
            if case .reconnecting(let reason) = state, reason == "BMS 通信超时" {
                flags.withLock { s in
                    if !s.didTimeout {
                        s.didTimeout = true
                        bmsTimeoutExp.fulfill()
                    }
                }
            }
        }
        bmsBroker.onSessionOpened = { idx, _ in
            if idx >= 1 {
                flags.withLock { s in
                    if !s.didReconnect {
                        s.didReconnect = true
                        bmsReconnectExp.fulfill()
                    }
                }
            }
        }

        bmsBroker.setDiscovered([
            BLEDiscoveredPeripheral(id: bmsID, name: "WatchdogBMS", rssi: -55, advertisedServiceUUIDs: ["FFE0"])
        ], notify: false)
        bmsClient.start()

        await fulfillment(of: [bmsTimeoutExp, bmsReconnectExp], timeout: 3.0)
        let session1 = try XCTUnwrap(bmsBroker.openedSessions.first)
        XCTAssertGreaterThanOrEqual(session1.disconnectCalls, 1)
        XCTAssertTrue(session1.writtenPayloads.contains { $0.data == Data([0xDD, 0xA5, 0x03]) })
        bmsClient.stop()
    }

    func testBrokerDiscoveryMultiplexerDoesNotAccumulateDeadClients() async throws {
        let broker = MockBLERadioBroker()
        let ctrlID = UUID()
        let driver = MockControllerDriver(confidenceMap: [ctrlID: 90])

        func createAndDropTemporaryClients() {
            for _ in 0..<10 {
                let temp = GenericControllerClient(driver: driver, broker: broker, bindBrokerDiscovery: true)
                temp.startManualScan()
            }
        }

        createAndDropTemporaryClients()
        try await Task.sleep(nanoseconds: 80_000_000)

        var aliveClient: GenericControllerClient? = GenericControllerClient(
            driver: driver,
            broker: broker,
            bindBrokerDiscovery: true
        )
        let discoveryExp = expectation(description: "Alive client #11 receives discovery")
        let fulfilledDiscovery = LockedState(false)
        aliveClient?.onDevicesDiscovered = { devices in
            if devices.contains(where: { $0.id == ctrlID }) {
                fulfilledDiscovery.withLock { done in
                    if !done {
                        done = true
                        discoveryExp.fulfill()
                    }
                }
            }
        }
        aliveClient?.startManualScan()

        let peripheral = BLEDiscoveredPeripheral(id: ctrlID, name: "SharedBrokerCtrl", rssi: -48, advertisedServiceUUIDs: ["FFF0"])
        broker.setDiscovered([peripheral], notify: true)

        await fulfillment(of: [discoveryExp], timeout: 1.5)
        XCTAssertEqual(aliveClient?.discoveredPeripherals.first?.id, ctrlID)

        // When alive client #11 also deallocates, broker discovery hook is cleanly released
        aliveClient = nil
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertNil(broker.onDiscoveredPeripheralsChanged)
    }

    func testPowerEvidenceWaterfallAndArbitrationRespectAutoRidePolicy() {
        let ctrlOrigin = TelemetryOrigin(domain: .controller, pluginID: "ctrl.always", displayLabel: "AlwaysCtrl")
        let dispOrigin = TelemetryOrigin(domain: .vehicleHead, pluginID: "disp.link", displayLabel: "DispLink")

        // 1. Both motionDerived and displayLink disabled -> arbitrate ownership[.powerEvidence] == nil and waterfall isLive == false
        var gatedProfile = VehicleProfile.template(name: "PowerEvidence策略门控")
        gatedProfile.autoRide = AutoRidePolicy(
            enabled: true,
            allowDisplayLinkPowerEvidence: false,
            allowMotionDerivedPowerEvidence: false
        )

        let motionObs = TelemetryObservation(
            origin: ctrlOrigin,
            observedUptime: 10.0,
            powerEvidence: PowerEvidence(origin: ctrlOrigin, state: .on, tier: .motionDerived, observedUptime: 10.0)
        )
        let arbMotion = FieldArbiter.arbitrate(profile: gatedProfile, observations: [motionObs], nowUptime: 10.2)
        XCTAssertNil(arbMotion.ownership[.powerEvidence])
        let wfMotion = FieldArbiter.buildWaterfall(profile: gatedProfile, observations: [motionObs], nowUptime: 10.2)
        let wfMotionRow = wfMotion.rows.first { $0.field == .powerEvidence }
        XCTAssertEqual(wfMotionRow?.isLive, false)
        XCTAssertNil(wfMotionRow?.activePluginID)
        XCTAssertEqual(wfMotionRow?.fallbackChain, ["受电门控制/就绪信号"])

        let dispObs = TelemetryObservation(
            origin: dispOrigin,
            observedUptime: 10.0,
            powerEvidence: PowerEvidence(origin: dispOrigin, state: .on, tier: .displayLink, observedUptime: 10.0)
        )
        let arbDisp = FieldArbiter.arbitrate(profile: gatedProfile, observations: [dispObs], nowUptime: 10.2)
        XCTAssertNil(arbDisp.ownership[.powerEvidence])
        let wfDisp = FieldArbiter.buildWaterfall(profile: gatedProfile, observations: [dispObs], nowUptime: 10.2)
        let wfDispRow = wfDisp.rows.first { $0.field == .powerEvidence }
        XCTAssertEqual(wfDispRow?.isLive, false)
        XCTAssertNil(wfDispRow?.activePluginID)

        // 2. ignitionSwitched remains eligible when motion/displayLink are disabled
        let ignObs = TelemetryObservation(
            origin: ctrlOrigin,
            observedUptime: 10.0,
            powerEvidence: PowerEvidence(origin: ctrlOrigin, state: .on, tier: .ignitionSwitched, observedUptime: 10.0)
        )
        let arbIgn = FieldArbiter.arbitrate(profile: gatedProfile, observations: [ignObs, motionObs], nowUptime: 10.2)
        XCTAssertEqual(arbIgn.ownership[.powerEvidence], ctrlOrigin)
        let wfIgn = FieldArbiter.buildWaterfall(profile: gatedProfile, observations: [ignObs, motionObs], nowUptime: 10.2)
        XCTAssertEqual(wfIgn.rows.first { $0.field == .powerEvidence }?.isLive, true)

        // 3. Explicit ignitionSwitched .off overrides displayLink .on even when displayLink is enabled
        var defaultProfile = VehicleProfile.template(name: "默认策略")
        defaultProfile.autoRide = AutoRidePolicy(enabled: true)
        let ignOffObs = TelemetryObservation(
            origin: ctrlOrigin,
            observedUptime: 10.1,
            powerEvidence: PowerEvidence(origin: ctrlOrigin, state: .off, tier: .ignitionSwitched, observedUptime: 10.1)
        )
        let wfOverride = FieldArbiter.buildWaterfall(profile: defaultProfile, observations: [ignOffObs, dispObs], nowUptime: 10.2)
        XCTAssertEqual(wfOverride.rows.first { $0.field == .powerEvidence }?.isLive, false)
    }

    func testTelemetryHubSanitizesNonFiniteTripMetrics() {
        let hub = TelemetryHub()
        let dirtyMetrics = TripMetricsInput(
            tripDistanceKm: .nan,
            tripDurationSec: .infinity,
            maxSpeedKmh: -.infinity,
            avgSpeedKmh: .nan,
            peakPowerWatts: .infinity,
            peakRegenWatts: .nan,
            tripEnergyWh: .infinity,
            effectiveWhPerKm: .infinity,
            circumferenceMeters: .nan,
            speedHistory: [10.0, .nan, .infinity, 25.0],
            fallbackLongitudinalG: .nan
        )
        let res = hub.produceSnapshot(profile: nil, tripMetrics: dirtyMetrics, nowUptime: 10.0)
        XCTAssertTrue(res.snapshot.effectiveWhPerKm.isFinite)
        XCTAssertEqual(res.snapshot.effectiveWhPerKm, 28.0, accuracy: 0.01)
        XCTAssertEqual(res.snapshot.tripDistanceKm, 0)
        XCTAssertEqual(res.snapshot.tripDurationSec, 0)
        XCTAssertEqual(res.snapshot.maxSpeedKmh, 0)
        XCTAssertEqual(res.snapshot.avgSpeedKmh, 0)
        XCTAssertEqual(res.snapshot.peakPowerWatts, 0)
        XCTAssertEqual(res.snapshot.peakRegenWatts, 0)
        XCTAssertEqual(res.snapshot.tripEnergyWh, 0)
        XCTAssertEqual(res.snapshot.circumferenceMeters, CalibrationSpec.defaultCircumferenceMeters, accuracy: 0.0001)
        XCTAssertEqual(res.snapshot.speedHistory, [10.0, 25.0])
        XCTAssertNil(res.snapshot.longitudinalG)
    }

    func testGenericControllerClientConnectThenImmediateStopNeverLeaksLeaseOrZombieSession() async throws {
        let broker = MockBLERadioBroker()
        let ctrlID = UUID()
        broker.setDiscovered([
            BLEDiscoveredPeripheral(id: ctrlID, name: "LBMC_Race", rssi: -45, advertisedServiceUUIDs: ["FFF0"])
        ], notify: false)
        broker.nextSessionConfigurator = { session in
            session.connectDelayNanoseconds = 30_000_000
        }

        let driver = MockControllerDriver(confidenceMap: [ctrlID: 95])
        let client = GenericControllerClient(driver: driver, broker: broker, bindBrokerDiscovery: false)

        for _ in 0..<10 {
            client.connect(deviceID: ctrlID)
            client.stop()
            try await Task.sleep(nanoseconds: 80_000_000)

            XCTAssertEqual(client.state, .idle)
            XCTAssertNil(broker.leaseHolder(for: ctrlID))
            XCTAssertNil(broker.currentSession(for: .controller))
            XCTAssertNotEqual(broker.openedSessions.last?.state.isConnected, true)
        }
    }

    func testGenericBatteryClientConnectThenImmediateStopNeverLeaksLeaseOrZombieSession() async throws {
        let broker = MockBLERadioBroker()
        let bmsID = UUID()
        broker.setDiscovered([
            BLEDiscoveredPeripheral(id: bmsID, name: "SmartBMS_Race", rssi: -45, advertisedServiceUUIDs: ["FFE0"])
        ], notify: false)
        broker.nextSessionConfigurator = { session in
            session.connectDelayNanoseconds = 30_000_000
        }

        let driver = MockBMSDriver(confidenceMap: [bmsID: 95])
        let client = GenericBatteryClient(driver: driver, broker: broker, bindBrokerDiscovery: false)

        for _ in 0..<10 {
            client.connect(deviceID: bmsID)
            client.stop()
            try await Task.sleep(nanoseconds: 80_000_000)

            XCTAssertEqual(client.state, .idle)
            XCTAssertNil(broker.leaseHolder(for: bmsID))
            XCTAssertNil(broker.currentSession(for: .batteryBMS))
            XCTAssertNotEqual(broker.openedSessions.last?.state.isConnected, true)
        }
    }

    func testGenericControllerClientAlwaysPoweredRespectsMotionDerivedAndThresholdAlignment() async throws {
        let origin = TelemetryOrigin(domain: .controller, pluginID: "plugin.controller.mock", displayLabel: "MockController")

        // 1. Driver-produced .motionDerived .on at rpm=20, power=35W, speed=1.2 km/h must be preserved (not downgraded to .off)
        let driverWithEvidence = MockControllerDriver(
            isAlwaysPowered: true,
            confidenceMap: [UUID(): 95],
            observations: [
                TelemetryObservation(
                    origin: origin,
                    observedUptime: 1.0,
                    speedKmh: 1.2,
                    motorRPM: 20,
                    busVoltageVolts: 50.0,
                    lineCurrentAmps: 0.70,
                    powerWatts: 35.0,
                    powerEvidence: PowerEvidence(
                        origin: origin,
                        state: .on,
                        tier: .motionDerived,
                        observedUptime: 1.0,
                        reason: "driver_motion_on"
                    )
                )
            ]
        )
        let broker1 = MockBLERadioBroker()
        let id1 = UUID()
        broker1.setDiscovered([
            BLEDiscoveredPeripheral(id: id1, name: "AlwaysCtrl1", rssi: -50, advertisedServiceUUIDs: ["FFF0"])
        ], notify: false)
        let client1 = GenericControllerClient(driver: driverWithEvidence, broker: broker1, bindBrokerDiscovery: false)
        let rec1 = ObservationRecorder()
        client1.onObservation = { rec1.append($0) }
        client1.connect(deviceID: id1)
        try await Task.sleep(nanoseconds: 100_000_000)

        let session1 = try XCTUnwrap(broker1.openedSessions.first)
        session1.simulateIncoming(characteristicUUID: "FFF1", data: Data([0x01]))
        try await Task.sleep(nanoseconds: 80_000_000)

        let obs1 = try XCTUnwrap(rec1.snapshot().last)
        XCTAssertEqual(obs1.powerEvidence?.tier, .motionDerived)
        XCTAssertEqual(obs1.powerEvidence?.state, .on)
        XCTAssertEqual(obs1.powerEvidence?.reason, "driver_motion_on")
        client1.stop()

        // 2. Fallback path (nil driver powerEvidence) aligns with Lingbo threshold (rpm != 0 || abs(power) >= 30W)
        let driverWithoutEvidence = MockControllerDriver(
            isAlwaysPowered: true,
            confidenceMap: [UUID(): 95],
            observations: [
                TelemetryObservation(
                    origin: origin,
                    observedUptime: 1.0,
                    speedKmh: 1.2,
                    motorRPM: 20,
                    busVoltageVolts: 50.0,
                    lineCurrentAmps: 0.70,
                    powerWatts: 35.0
                )
            ]
        )
        let broker2 = MockBLERadioBroker()
        let id2 = UUID()
        broker2.setDiscovered([
            BLEDiscoveredPeripheral(id: id2, name: "AlwaysCtrl2", rssi: -50, advertisedServiceUUIDs: ["FFF0"])
        ], notify: false)
        let client2 = GenericControllerClient(driver: driverWithoutEvidence, broker: broker2, bindBrokerDiscovery: false)
        let rec2 = ObservationRecorder()
        client2.onObservation = { rec2.append($0) }
        client2.connect(deviceID: id2)
        try await Task.sleep(nanoseconds: 100_000_000)

        let session2 = try XCTUnwrap(broker2.openedSessions.first)
        session2.simulateIncoming(characteristicUUID: "FFF1", data: Data([0x01]))
        try await Task.sleep(nanoseconds: 80_000_000)

        let obs2 = try XCTUnwrap(rec2.snapshot().last)
        XCTAssertEqual(obs2.powerEvidence?.tier, .motionDerived)
        XCTAssertEqual(obs2.powerEvidence?.state, .on)
        client2.stop()
    }

    func testControllerClientUsesAwaitPowerOnFallsBackToScanAndWakesOnNudge() async throws {
        struct ClassifiedTestError: BLELinkErrorClassifiable, LocalizedError {
            let bleLinkErrorKind: BLELinkErrorKind
            var errorDescription: String? { "classified_\(bleLinkErrorKind)" }
        }

        // 1. Bound peripheral auto-connect uses .awaitPowerOn and falls back to scan on .peripheralNotFound
        let broker1 = MockBLERadioBroker()
        let boundID = UUID()
        let fallbackScanExp = expectation(description: "Falls back to scanning when bound peripheral not in cache")
        let fallbackFulfilled = LockedState(false)

        broker1.onSessionOpened = { idx, session in
            if idx == 0 {
                session.connectErrorOverride = ClassifiedTestError(bleLinkErrorKind: .peripheralNotFound)
            }
        }

        let driver1 = MockControllerDriver(confidenceMap: [boundID: 95])
        let client1 = GenericControllerClient(
            driver: driver1,
            broker: broker1,
            backoffBaseSeconds: 5.0,
            maxBackoffSeconds: 8.0,
            bindBrokerDiscovery: false
        )
        client1.boundPeripheralID = boundID
        client1.onStateChanged = { state in
            if state == .scanning {
                fallbackFulfilled.withLock { done in
                    if !done {
                        done = true
                        fallbackScanExp.fulfill()
                    }
                }
            }
        }

        client1.start()
        await fulfillment(of: [fallbackScanExp], timeout: 2.0)

        let firstSession = try XCTUnwrap(broker1.openedSessions.first)
        XCTAssertEqual(firstSession.lastConnectMode, .awaitPowerOn())
        XCTAssertEqual(client1.state, .scanning)
        client1.stop()

        // 2. When sleeping in a long reconnect backoff, nudgeReconnectIfNeeded() wakes immediately
        let broker2 = MockBLERadioBroker()
        let id2 = UUID()
        let reconnectingExp = expectation(description: "Enters backoff after connect error")
        let nudgedConnectExp = expectation(description: "Reconnects immediately on nudge")
        let flags = LockedState((didReconnectState: false, didConnect: false))

        broker2.onSessionOpened = { idx, session in
            if idx == 0 {
                session.shouldFailConnect = true
            }
        }

        let driver2 = MockControllerDriver(confidenceMap: [id2: 95])
        let client2 = GenericControllerClient(
            driver: driver2,
            broker: broker2,
            backoffBaseSeconds: 8.0,
            maxBackoffSeconds: 8.0,
            bindBrokerDiscovery: false
        )
        client2.boundPeripheralID = id2
        client2.onStateChanged = { state in
            if case .reconnecting = state {
                flags.withLock { f in
                    if !f.didReconnectState {
                        f.didReconnectState = true
                        reconnectingExp.fulfill()
                    }
                }
            } else if case .connected = state {
                flags.withLock { f in
                    if !f.didConnect {
                        f.didConnect = true
                        nudgedConnectExp.fulfill()
                    }
                }
            }
        }

        client2.start()
        await fulfillment(of: [reconnectingExp], timeout: 2.0)

        // Without nudge this would sleep 8s; nudgeReconnectIfNeeded must connect within <1s
        client2.nudgeReconnectIfNeeded()
        await fulfillment(of: [nudgedConnectExp], timeout: 1.5)
        XCTAssertTrue(client2.state.isConnected)
        client2.stop()
    }

    func testGenericControllerClientDelegatesMultiWriteUUIDResolutionToSession() async throws {
        // 1. Multi-write-UUID driver delegates resolution (charUUID == nil) to BLELinkSession
        let broker = MockBLERadioBroker()
        let ctrlID = UUID()
        broker.setDiscovered([
            BLEDiscoveredPeripheral(id: ctrlID, name: "MultiCharCtrl", rssi: -45, advertisedServiceUUIDs: ["FFE0"])
        ], notify: false)

        let connectedExp = expectation(description: "multi-char connected")
        let didFulfillMulti = LockedState(false)
        let driver = MockControllerDriver(
            confidenceMap: [ctrlID: 90],
            writeCharacteristicUUIDs: ["FFE2", "FFE1", "FF02"]
        )
        let client = GenericControllerClient(
            driver: driver,
            broker: broker,
            bindBrokerDiscovery: false
        )
        client.onStateChanged = { state in
            if case .connected = state {
                didFulfillMulti.withLock { done in
                    if !done {
                        done = true
                        connectedExp.fulfill()
                    }
                }
            }
        }

        client.start()
        await fulfillment(of: [connectedExp], timeout: 2.0)
        try await Task.sleep(nanoseconds: 120_000_000)

        let session = try XCTUnwrap(broker.currentSession(for: .controller))
        XCTAssertFalse(session.writtenPayloads.isEmpty)
        XCTAssertTrue(
            session.writtenPayloads.allSatisfy { $0.charUUID == nil },
            "Multi-write-UUID drivers must pass nil so BLELinkSession resolves the first discovered write characteristic"
        )
        client.stop()

        // 2. Single-write-UUID driver preserves explicit write UUID behavior
        let singleBroker = MockBLERadioBroker()
        let singleID = UUID()
        singleBroker.setDiscovered([
            BLEDiscoveredPeripheral(id: singleID, name: "SingleCharCtrl", rssi: -45, advertisedServiceUUIDs: ["FFF0"])
        ], notify: false)

        let singleExp = expectation(description: "single-char connected")
        let didFulfillSingle = LockedState(false)
        let singleDriver = MockControllerDriver(
            confidenceMap: [singleID: 90],
            writeCharacteristicUUIDs: ["FFF2"]
        )
        let singleClient = GenericControllerClient(
            driver: singleDriver,
            broker: singleBroker,
            bindBrokerDiscovery: false
        )
        singleClient.onStateChanged = { state in
            if case .connected = state {
                didFulfillSingle.withLock { done in
                    if !done {
                        done = true
                        singleExp.fulfill()
                    }
                }
            }
        }

        singleClient.start()
        await fulfillment(of: [singleExp], timeout: 2.0)
        try await Task.sleep(nanoseconds: 120_000_000)

        let singleSession = try XCTUnwrap(singleBroker.currentSession(for: .controller))
        XCTAssertFalse(singleSession.writtenPayloads.isEmpty)
        XCTAssertTrue(singleSession.writtenPayloads.allSatisfy { $0.charUUID == "FFF2" })
        singleClient.stop()
    }

    func testGenericBatteryClientPassiveAdvertisementOnlyNeverOpensGATTSession() async throws {
        let broker = MockBLERadioBroker()
        let bmsID = UUID()
        let driver = PassiveBroadcastBMSDriver(targetID: bmsID)
        let client = GenericBatteryClient(
            driver: driver,
            broker: broker,
            watchdogTimeoutSeconds: 0.20,
            bindBrokerDiscovery: true
        )
        let recorder = ObservationRecorder()
        client.onObservation = { recorder.append($0) }

        broker.setDiscovered([
            BLEDiscoveredPeripheral(
                id: bmsID,
                name: "BroadcastPack",
                rssi: -52,
                advertisedServiceUUIDs: ["FFE0"],
                manufacturerData: Data([87])
            )
        ], notify: false)

        client.start()
        try await Task.sleep(nanoseconds: 350_000_000)

        // Never opens GATT session or acquires lease; stays scanning and ingests adv telemetry
        XCTAssertTrue(broker.openedSessions.isEmpty)
        XCTAssertNil(broker.leaseHolder(for: bmsID))
        XCTAssertEqual(client.state, .scanning)
        let captured = recorder.snapshot()
        XCTAssertGreaterThanOrEqual(captured.count, 1)
        XCTAssertEqual(captured.last?.batteryPercent, 87.0)
        XCTAssertEqual(captured.last?.powerEvidence?.tier, .ineligible)

        // Explicit connect(deviceID:) binds without opening GATT
        client.connect(deviceID: bmsID)
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertTrue(broker.openedSessions.isEmpty)
        XCTAssertEqual(client.boundPeripheralID, bmsID)
        client.stop()
    }

    func testGenericBatteryClientMultiChannelSwitchWriteModeFlipReplayAndMultiPollCommands() async throws {
        let broker = MockBLERadioBroker()
        let bmsID = UUID()
        broker.nextSessionConfigurator = { session in
            session.candidateServices = ["FFE0", "FF00"]
        }
        broker.setDiscovered([
            BLEDiscoveredPeripheral(id: bmsID, name: "MultiBMS", rssi: -50, advertisedServiceUUIDs: ["FFE0"])
        ], notify: false)

        let driver = MultiChannelBMSDriver(targetID: bmsID)
        let client = GenericBatteryClient(
            driver: driver,
            broker: broker,
            watchdogTimeoutSeconds: 0.50,
            backoffBaseSeconds: 0.20,
            bindBrokerDiscovery: false
        )
        client.start()
        try await Task.sleep(nanoseconds: 120_000_000)

        let session = try XCTUnwrap(broker.openedSessions.first)
        XCTAssertEqual(driver.connectedServices, ["FFE0"])
        XCTAssertTrue(session.writtenPayloads.allSatisfy { $0.charUUID == nil })
        let initialHandshakeCount = session.writtenPayloads.filter { $0.data == Data([0xAA, 0x01]) }.count
        XCTAssertEqual(initialHandshakeCount, 1)

        // Write mode flip before first valid frame replays initialHandshakeCommands()
        session.simulateWriteModeFlipped(characteristicUUID: "FFE1", newModeDescription: "withResponse")
        try await Task.sleep(nanoseconds: 80_000_000)
        XCTAssertEqual(session.writtenPayloads.filter { $0.data == Data([0xAA, 0x01]) }.count, 2)

        // Watchdog timeout with zero valid frames calls tryNextChannel() on the same live session (no disconnect)
        try await Task.sleep(nanoseconds: 600_000_000)
        XCTAssertEqual(broker.openedSessions.count, 1)
        XCTAssertEqual(session.tryNextChannelCalls, 1)
        XCTAssertEqual(driver.connectedServices, ["FFE0", "FF00"])

        // Deliver valid frames on channel 2, keeping watchdog fed while waiting for spaced multi-command poll
        session.simulateIncoming(characteristicUUID: "FF01", data: Data([0x01]))
        try await Task.sleep(nanoseconds: 260_000_000)
        session.simulateIncoming(characteristicUUID: "FF01", data: Data([0x01]))
        try await Task.sleep(nanoseconds: 220_000_000)
        XCTAssertTrue(session.writtenPayloads.contains { $0.data == Data([0xBB, 0x01]) })
        XCTAssertTrue(session.writtenPayloads.contains { $0.data == Data([0xBB, 0x02]) })

        // Write mode flip AFTER valid frame on live session must NOT replay handshake
        session.simulateIncoming(characteristicUUID: "FF01", data: Data([0x01]))
        let handshakesBeforeLateFlip = session.writtenPayloads.filter { $0.data == Data([0xAA, 0x01]) }.count
        session.simulateWriteModeFlipped(characteristicUUID: "FF02", newModeDescription: "withoutResponse")
        try await Task.sleep(nanoseconds: 80_000_000)
        XCTAssertEqual(broker.openedSessions.count, 1)
        XCTAssertTrue(client.state.isConnected)
        XCTAssertEqual(session.writtenPayloads.filter { $0.data == Data([0xAA, 0x01]) }.count, handshakesBeforeLateFlip)

        client.stop()
    }

    func testGenericBatteryClientBackgroundStandbyModeSuspendsAndResumes() async throws {
        let broker = MockBLERadioBroker()
        let bmsID = UUID()
        broker.setDiscovered([
            BLEDiscoveredPeripheral(id: bmsID, name: "StandbyBMS", rssi: -48, advertisedServiceUUIDs: ["FFE0"])
        ], notify: false)

        let driver = MockBMSDriver(confidenceMap: [bmsID: 95], defaultPollIntervalMs: 120)
        let client = GenericBatteryClient(
            driver: driver,
            broker: broker,
            watchdogTimeoutSeconds: 0.50,
            backoffBaseSeconds: 0.08,
            bindBrokerDiscovery: false
        )
        client.start()
        try await Task.sleep(nanoseconds: 120_000_000)

        let session = try XCTUnwrap(broker.openedSessions.first)
        session.simulateIncoming(characteristicUUID: "FFE1", data: Data([0x01]))
        try await Task.sleep(nanoseconds: 60_000_000)

        // Enter background standby -> suspends poll & watchdog so session stays connected past 0.50s watchdog
        client.setBackgroundStandbyMode(true)
        try await Task.sleep(nanoseconds: 80_000_000)
        XCTAssertTrue(client.isInBackgroundStandby)
        let writesAtStandby = session.writtenPayloads.count

        try await Task.sleep(nanoseconds: 650_000_000)
        XCTAssertEqual(session.writtenPayloads.count, writesAtStandby, "No poll frames may fire while in background standby")
        XCTAssertEqual(session.disconnectCalls, 0, "Watchdog must stay suspended during background standby")
        XCTAssertTrue(client.state.isConnected)

        // Resume foreground -> triggers immediate poll & restores timers
        client.setBackgroundStandbyMode(false)
        try await Task.sleep(nanoseconds: 180_000_000)
        XCTAssertFalse(client.isInBackgroundStandby)
        XCTAssertGreaterThan(session.writtenPayloads.count, writesAtStandby)

        client.stop()
    }

    func testFieldArbiterAndTelemetryHubPropagateBMSTelemetrySummary() {
        let hub = TelemetryHub()
        let bmsOrigin = TelemetryOrigin(domain: .batteryBMS, pluginID: "plugin.bms.test", displayLabel: "SmartBMS")
        let summary = BMSTelemetrySummary(
            cellCount: 16,
            cellVoltagesVolts: [3.310, 3.325],
            minCellVolts: 3.310,
            maxCellVolts: 3.325,
            deltaCellMillivolts: 15,
            remainingCapacityAh: 42.0,
            designCapacityAh: 50.0,
            cycleCount: 18,
            sohPercent: 99.0,
            cellTemperaturesC: [24.0, 26.5],
            mosfetTempC: 31.0,
            chargeMosfetOn: true,
            dischargeMosfetOn: true,
            balancingActive: false,
            faultCode: 0,
            protocolLabel: "TestBMS-16S"
        )

        hub.publish(TelemetryObservation(
            origin: bmsOrigin,
            observedUptime: 20.0,
            batteryPercent: 84.0,
            batteryVoltageVolts: 53.1,
            bmsSummary: summary
        ))

        let live = hub.produceSnapshot(profile: nil, nowUptime: 22.0)
        XCTAssertTrue(live.snapshot.batteryBMSConnected)
        XCTAssertEqual(live.snapshot.bmsSummary, summary)

        // Stale after 8.0s BMS maxAge -> bmsSummary clears to nil
        let stale = hub.produceSnapshot(profile: nil, nowUptime: 30.0)
        XCTAssertFalse(stale.snapshot.batteryBMSConnected)
        XCTAssertNil(stale.snapshot.bmsSummary)
    }

    func testFieldArbiterAndTelemetryHubPropagateControllerTelemetrySummary() {
        let hub = TelemetryHub()
        let ctrlOrigin = TelemetryOrigin(domain: .controller, pluginID: "plugin.ctrl.test", displayLabel: "Ctrl")
        let summary = ControllerTelemetrySummary(
            protocolLabel: "FOC-Live",
            controllerModel: "Ctrl-600",
            firmwareVersion: "v2.4",
            brakeActive: false,
            throttleDisplayText: "2.1 V",
            faultSummary: nil,
            rawFrameHex: "AA 55 10",
            validFrames: 12,
            checksumErrors: 1,
            autoSyncedSummary: "14 寸 · 20 极对"
        )

        hub.publish(TelemetryObservation(
            origin: ctrlOrigin,
            observedUptime: 50.0,
            speedKmh: 34.5,
            motorRPM: 420,
            busVoltageVolts: 62.4,
            lineCurrentAmps: 19.2,
            powerWatts: 1200,
            controllerSummary: summary
        ))

        let live = hub.produceSnapshot(profile: nil, nowUptime: 51.0)
        XCTAssertTrue(live.snapshot.controllerConnected)
        XCTAssertEqual(live.snapshot.controllerSummary, summary)

        // Stale after 2.5s controller maxAge -> controllerSummary clears to nil
        let stale = hub.produceSnapshot(profile: nil, nowUptime: 53.0)
        XCTAssertFalse(stale.snapshot.controllerConnected)
        XCTAssertNil(stale.snapshot.controllerSummary)
    }

    func testGenericControllerClientPacedBurstWatchdogChannelFailoverAndWriteModeFlip() async throws {
        let broker = MockBLERadioBroker()
        let ctrlID = UUID()
        broker.setDiscovered([
            BLEDiscoveredPeripheral(id: ctrlID, name: "Ctrl-Multi", rssi: -44, advertisedServiceUUIDs: ["FFE0"])
        ], notify: false)

        broker.nextSessionConfigurator = { session in
            session.candidateServices = ["FFE0", "FF00"]
            session.characteristicMap = ["FFE0": ["FFE1", "FFE2"], "FF00": ["FF01", "FF02"]]
        }

        let driver = AdvancedMockControllerDriver(
            confidenceMap: [ctrlID: 95],
            defaultPollIntervalMs: 80,
            extraHandshakeGraceSeconds: 0.10,
            minimumWriteModeProbeSeconds: 0.08,
            supportsWriteModeAutoFlip: true,
            additionalChannels: [
                BLEGATTChannel(serviceUUID: "FF00", writeCharacteristicUUID: "FF02", notifyCharacteristicUUID: "FF01")
            ],
            handshakeFrames: [
                ControllerOutboundFrame(data: Data([0xA1]), delayAfterMs: 60),
                ControllerOutboundFrame(data: Data([0xA2]), delayAfterMs: 0)
            ],
            flipFrames: [
                ControllerOutboundFrame(data: Data([0xF1]), delayAfterMs: 0)
            ],
            pollFrames: [
                ControllerOutboundFrame(data: Data([0xB1]), delayAfterMs: 0)
            ]
        )

        let client = GenericControllerClient(
            driver: driver,
            broker: broker,
            watchdogTimeoutSeconds: 0.45,
            backoffBaseSeconds: 0.08,
            bindBrokerDiscovery: false
        )
        client.start()
        try await Task.sleep(nanoseconds: 140_000_000)

        let session = try XCTUnwrap(broker.openedSessions.first)
        // Paced multi-frame handshake burst transmitted both frames in order
        let sentHex = session.writtenPayloads.map(\.data)
        let idxA1 = try XCTUnwrap(sentHex.firstIndex(of: Data([0xA1])))
        let idxA2 = try XCTUnwrap(sentHex.firstIndex(of: Data([0xA2])))
        XCTAssertLessThan(idxA1, idxA2)
        XCTAssertEqual(driver.connectedServices, ["FFE0"])

        // Write mode flip after minimumWriteModeProbeSeconds triggers driver.onWriteModeFlipped()
        session.simulateWriteModeFlipped(characteristicUUID: "FFE2", newModeDescription: "withResponse")
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(driver.flipCallCount, 1)
        XCTAssertTrue(session.writtenPayloads.contains { $0.data == Data([0xF1]) })

        // Diagnostic-only frame increments validFrames WITHOUT preventing watchdog channel failover
        session.simulateIncoming(characteristicUUID: "FFE1", data: Data([0xD0]))
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(client.validFrames, 1)

        // Poll in 20ms steps until watchdogTimeout (0.45s) + extraHandshakeGraceSeconds (0.10s) triggers tryNextChannel()
        var switchedToChannel2 = false
        for _ in 0..<75 {
            if session.tryNextChannelCalls == 1 && driver.connectedServices == ["FFE0", "FF00"] {
                switchedToChannel2 = true
                break
            }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertTrue(switchedToChannel2, "Expected watchdog channel failover to FF00 on the same live session")
        XCTAssertEqual(broker.openedSessions.count, 1)
        XCTAssertEqual(session.tryNextChannelCalls, 1)
        XCTAssertEqual(driver.connectedServices, ["FFE0", "FF00"])

        // Deliver realtime frame on channel 2 -> subsequent write-mode flip must NOT replay handshake
        session.simulateIncoming(characteristicUUID: "FF01", data: Data([0x01]))
        try await Task.sleep(nanoseconds: 60_000_000)
        let flipsBeforeLate = driver.flipCallCount
        session.simulateWriteModeFlipped(characteristicUUID: "FF02", newModeDescription: "withoutResponse")
        try await Task.sleep(nanoseconds: 60_000_000)
        XCTAssertEqual(driver.flipCallCount, flipsBeforeLate)

        client.stop()
    }

    func testGenericControllerClientRandomAddressFallbackAndPinSafety() async throws {
        // Part 1: Without secret, random-MAC per-boot fallback switches to same-name non-NUS peripheral
        let broker = MockBLERadioBroker()
        let oldID = UUID()
        let nusImposterID = UUID()
        let newID = UUID()

        broker.setDiscovered([
            BLEDiscoveredPeripheral(
                id: nusImposterID,
                name: "Ctrl-Random",
                rssi: -30,
                advertisedServiceUUIDs: ["6E400001-B5A3-F393-E0A9-E50E24DCCA9E"]
            ),
            BLEDiscoveredPeripheral(
                id: newID,
                name: "Ctrl-Random",
                rssi: -48,
                advertisedServiceUUIDs: ["FFE0"]
            )
        ], notify: false)

        broker.sessionConfiguratorByIndex = { index, session in
            if index == 0 {
                // Keep initial .awaitPowerOn connect pending so random-MAC fallback timer triggers
                session.connectDelayNanoseconds = 2_000_000_000
            }
        }

        let driver = AdvancedMockControllerDriver(usesRandomAddressPerBoot: true)
        let client = GenericControllerClient(
            driver: driver,
            broker: broker,
            watchdogTimeoutSeconds: 5.0,
            backoffBaseSeconds: 0.10,
            bindBrokerDiscovery: false,
            randomAddressFallbackDelaySeconds: 0.08
        )
        let resolvedEvents = LockedBox<[(UUID, String)]>([])
        client.onResolvedPeripheralIDChanged = { id, name in
            resolvedEvents.withValue { $0.append((id, name)) }
        }
        client.boundPeripheralID = oldID
        client.boundPeripheralNameHint = "Ctrl-Random"
        client.start()

        try await Task.sleep(nanoseconds: 280_000_000)
        XCTAssertEqual(client.boundPeripheralID, newID, "Random-MAC fallback must update boundPeripheralID to non-NUS match")
        XCTAssertTrue(client.state.isConnected)
        let events = resolvedEvents.value
        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(events.first?.0, newID)
        client.stop()

        // Part 2: When a password/secret is configured, random-MAC fallback MUST refuse unpinned UUIDs
        let pinBroker = MockBLERadioBroker()
        pinBroker.setDiscovered([
            BLEDiscoveredPeripheral(
                id: newID,
                name: "Ctrl-Random",
                rssi: -45,
                advertisedServiceUUIDs: ["FFE0"]
            )
        ], notify: false)
        pinBroker.sessionConfiguratorByIndex = { index, session in
            if index == 0 {
                session.connectDelayNanoseconds = 2_000_000_000
            }
        }

        let pinDriver = AdvancedMockControllerDriver(usesRandomAddressPerBoot: true)
        let pinClient = GenericControllerClient(
            driver: pinDriver,
            broker: pinBroker,
            watchdogTimeoutSeconds: 5.0,
            backoffBaseSeconds: 0.10,
            bindBrokerDiscovery: false,
            randomAddressFallbackDelaySeconds: 0.08
        )
        let pinResolvedCount = LockedBox<Int>(0)
        pinClient.onResolvedPeripheralIDChanged = { _, _ in
            pinResolvedCount.withValue { $0 += 1 }
        }
        pinClient.boundPeripheralID = oldID
        pinClient.boundPeripheralNameHint = "Ctrl-Random"
        pinClient.configure(profile: VehicleProfile.phoneOnlyPreset(name: "PinBike"), secret: "123456")
        pinClient.start()

        try await Task.sleep(nanoseconds: 240_000_000)
        XCTAssertEqual(pinBroker.openedSessions.count, 1, "Must NEVER open a session to unpinned UUID when secret is configured")
        XCTAssertEqual(pinClient.boundPeripheralID, oldID)
        XCTAssertEqual(pinResolvedCount.value, 0)
        pinClient.stop()

        // Part 3: Scan-fallback path after .peripheralNotFound updates boundPeripheralID and fires callback
        struct NotFoundTestError: BLELinkErrorClassifiable, LocalizedError {
            let bleLinkErrorKind: BLELinkErrorKind = .peripheralNotFound
            var errorDescription: String? { "peripheral_not_found" }
        }
        let scanFallbackBroker = MockBLERadioBroker()
        scanFallbackBroker.sessionConfiguratorByIndex = { idx, session in
            if idx == 0 {
                session.connectErrorOverride = NotFoundTestError()
            }
        }
        let scanFallbackDriver = AdvancedMockControllerDriver(usesRandomAddressPerBoot: true)
        let scanFallbackClient = GenericControllerClient(
            driver: scanFallbackDriver,
            broker: scanFallbackBroker,
            watchdogTimeoutSeconds: 5.0,
            backoffBaseSeconds: 0.10,
            bindBrokerDiscovery: false
        )
        let scanResolved = LockedBox<[UUID]>([])
        scanFallbackClient.onResolvedPeripheralIDChanged = { id, _ in
            scanResolved.withValue { $0.append(id) }
        }
        scanFallbackClient.boundPeripheralID = oldID
        scanFallbackClient.boundPeripheralNameHint = "Ctrl-Random"
        scanFallbackClient.start()
        try await Task.sleep(nanoseconds: 100_000_000)

        scanFallbackClient.ingestDiscoveredPeripherals([
            BLEDiscoveredPeripheral(id: newID, name: "Ctrl-Random", rssi: -46, advertisedServiceUUIDs: ["FFE0"])
        ])
        var didResolveFromScan = false
        for _ in 0..<30 {
            if scanFallbackClient.boundPeripheralID == newID && scanResolved.value == [newID] {
                didResolveFromScan = true
                break
            }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertTrue(didResolveFromScan, "Scan fallback after .peripheralNotFound must update boundPeripheralID and emit callback")
        scanFallbackClient.stop()

        // Part 4: Legacy direct-config driver with preSubscribeAuthWrite + boundID == nil + secret == nil stays allowed
        let legacyBroker = MockBLERadioBroker()
        let legacyID = UUID()
        legacyBroker.setDiscovered([
            BLEDiscoveredPeripheral(id: legacyID, name: "Ctrl-LegacyAuth", rssi: -45, advertisedServiceUUIDs: ["FFE0"])
        ], notify: false)
        let legacyDriver = AdvancedMockControllerDriver(
            confidenceMap: [legacyID: 95],
            preSubscribeAuthWrite: BLEPreSubscribeWrite(
                serviceUUID: "FFE0",
                characteristicUUID: "FFC0",
                payload: Data("AT+BOND=999999".utf8)
            )
        )
        let legacyClient = GenericControllerClient(
            driver: legacyDriver,
            broker: legacyBroker,
            watchdogTimeoutSeconds: 5.0,
            backoffBaseSeconds: 0.10,
            bindBrokerDiscovery: false
        )
        legacyClient.start()
        var legacyConnected = false
        for _ in 0..<30 {
            if legacyClient.state.isConnected {
                legacyConnected = true
                break
            }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertTrue(legacyConnected, "Legacy direct-config driver without secret store binding must remain backward-compatible")
        legacyClient.stop()
    }

    func testGenericControllerClientBackgroundStandbyHotReloadAndAutoParamResync() async throws {
        let broker = MockBLERadioBroker()
        let ctrlID = UUID()
        broker.setDiscovered([
            BLEDiscoveredPeripheral(id: ctrlID, name: "Ctrl-Hot", rssi: -46, advertisedServiceUUIDs: ["FFE0"])
        ], notify: false)

        let driver = AdvancedMockControllerDriver(confidenceMap: [ctrlID: 95], defaultPollIntervalMs: 80)
        let client = GenericControllerClient(
            driver: driver,
            broker: broker,
            watchdogTimeoutSeconds: 0.35,
            backoffBaseSeconds: 0.08,
            bindBrokerDiscovery: false
        )

        var profile = VehicleProfile.phoneOnlyPreset(name: "HotBike")
        profile.calibration.circumferenceMeters = 1.40
        client.boundPeripheralID = ctrlID
        client.configure(profile: profile, secret: nil)

        let receivedSpeeds = LockedBox<[Double]>([])
        client.onObservation = { obs in
            if let spd = obs.speedKmh {
                receivedSpeeds.withValue { $0.append(spd) }
            }
        }

        client.start()
        try await Task.sleep(nanoseconds: 120_000_000)

        let session0 = try XCTUnwrap(broker.openedSessions.first)
        session0.simulateIncoming(characteristicUUID: "FFE1", data: Data([0x01]))
        try await Task.sleep(nanoseconds: 60_000_000)
        XCTAssertEqual(receivedSpeeds.value.last ?? 0, 28.0, accuracy: 0.01)

        // Calibration-only reload must keep BLE connected (no reconnect) and emit recomputed speed live
        var updatedProfile = profile
        updatedProfile.calibration.circumferenceMeters = 1.80
        client.reloadConfiguration(profile: updatedProfile, secret: nil)
        try await Task.sleep(nanoseconds: 80_000_000)
        XCTAssertEqual(broker.openedSessions.count, 1)
        XCTAssertEqual(receivedSpeeds.value.last ?? 0, 36.0, accuracy: 0.01)

        // requestReSyncAutoParams forwards to driver
        client.requestReSyncAutoParams()
        try await Task.sleep(nanoseconds: 60_000_000)
        XCTAssertEqual(driver.resyncCount, 1)

        // Background standby suspends poll & watchdog past 0.35s timeout without dropping BLE
        client.setBackgroundStandbyMode(true)
        try await Task.sleep(nanoseconds: 60_000_000)
        XCTAssertTrue(client.isInBackgroundStandby)
        let writesAtStandby = session0.writtenPayloads.count
        try await Task.sleep(nanoseconds: 480_000_000)
        XCTAssertEqual(session0.writtenPayloads.count, writesAtStandby)
        XCTAssertEqual(session0.disconnectCalls, 0)
        XCTAssertTrue(client.state.isConnected)

        // Resume foreground -> polls resume
        client.setBackgroundStandbyMode(false)
        try await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertFalse(client.isInBackgroundStandby)
        XCTAssertGreaterThan(session0.writtenPayloads.count, writesAtStandby)

        // Secret change triggers atomic session reconnect
        client.reloadConfiguration(profile: updatedProfile, secret: "654321")
        try await Task.sleep(nanoseconds: 160_000_000)
        XCTAssertEqual(broker.openedSessions.count, 2)
        XCTAssertEqual(driver.configuredSecret, "654321")

        client.stop()
    }

    func testTelemetryHubDiagnosticsOnlyObservationPreservesRealtimeTelemetryAndDoesNotSpoofFreshness() throws {
        let hub = TelemetryHub()
        let ctrlOrigin = TelemetryOrigin(domain: .controller, pluginID: "ctrl.diag", displayLabel: "控制器")

        // 1. Diagnostics-only observation arriving first is stored so model/diagnostics are visible pre-telemetry.
        hub.publish(TelemetryObservation(
            origin: ctrlOrigin,
            observedUptime: 9.0,
            diagnostics: ["ctrl.model": "FOC-72180"],
            controllerSummary: ControllerTelemetrySummary(
                protocolLabel: "FOC-V1",
                controllerModel: "FOC-72180",
                validFrames: 1,
                checksumErrors: 0
            )
        ))
        let initial = hub.produceSnapshot(profile: nil, nowUptime: 9.1)
        XCTAssertEqual(initial.snapshot.controllerSummary?.controllerModel, "FOC-72180")
        XCTAssertNil(initial.snapshot.speedKmh)

        // 2. Realtime telemetry replaces initial diagnostics-only observation.
        hub.publish(TelemetryObservation(
            origin: ctrlOrigin,
            observedUptime: 10.0,
            speedKmh: 36.5,
            motorRPM: 620,
            busVoltageVolts: 72.4,
            lineCurrentAmps: 18.0,
            powerWatts: 1303.2,
            powerEvidence: PowerEvidence(
                origin: ctrlOrigin,
                state: .on,
                tier: .motionDerived,
                observedUptime: 10.0,
                reason: "motion_active"
            ),
            diagnostics: ["ctrl.mode": "run"],
            controllerSummary: ControllerTelemetrySummary(
                protocolLabel: "FOC-V1",
                controllerModel: "FOC-72180",
                brakeActive: true,
                throttleDisplayText: "2.40 V",
                validFrames: 5,
                checksumErrors: 0
            )
        ))

        // 3. Later diagnostics-only frame (e.g. coeff retry or ACK at +1.2s) merges diagnostics/summary
        //    WITHOUT wiping live telemetry or advancing observedUptime freshness.
        hub.publish(TelemetryObservation(
            origin: ctrlOrigin,
            observedUptime: 11.2,
            diagnostics: ["ctrl.coeff": "494"],
            controllerSummary: ControllerTelemetrySummary(
                protocolLabel: "FOC-V1",
                firmwareVersion: "V3.2",
                rawFrameHex: "AA550D60",
                validFrames: 6,
                checksumErrors: 1
            )
        ))

        let live = hub.produceSnapshot(profile: nil, nowUptime: 11.3)
        XCTAssertEqual(live.snapshot.speedKmh ?? -1, 36.5, accuracy: 0.01)
        XCTAssertEqual(live.snapshot.busVoltageVolts ?? -1, 72.4, accuracy: 0.01)
        XCTAssertEqual(live.snapshot.powerWatts ?? -1, 1303.2, accuracy: 0.1)
        XCTAssertEqual(live.powerEvidences.first?.state, .on)
        XCTAssertEqual(live.snapshot.controllerSummary?.controllerModel, "FOC-72180")
        XCTAssertEqual(live.snapshot.controllerSummary?.firmwareVersion, "V3.2")
        XCTAssertEqual(live.snapshot.controllerSummary?.brakeActive, true)
        XCTAssertEqual(live.snapshot.controllerSummary?.throttleDisplayText, "2.40 V")
        XCTAssertEqual(live.snapshot.controllerSummary?.validFrames, 6)
        XCTAssertEqual(live.snapshot.controllerSummary?.checksumErrors, 1)

        let stored = try XCTUnwrap(hub.latestObservations().first)
        XCTAssertEqual(stored.observedUptime, 10.0, accuracy: 0.001)
        XCTAssertEqual(stored.diagnostics["ctrl.mode"], "run")
        XCTAssertEqual(stored.diagnostics["ctrl.coeff"], "494")

        // 4. Stale freshness check: at 13.0s (3.0s after last realtime at 10.0s, even though diag arrived at 11.2s),
        //    FieldArbiter must treat telemetry as stale (TTL = 2.5s) rather than spoofed fresh.
        let stale = hub.produceSnapshot(profile: nil, nowUptime: 13.0)
        XCTAssertNil(stale.snapshot.speedKmh)

        // 5. Explicit disconnect powerEvidence (.off) is NOT diagnostics-only and still replaces stored state.
        hub.publish(TelemetryObservation(
            origin: ctrlOrigin,
            observedUptime: 13.5,
            powerEvidence: PowerEvidence(
                origin: ctrlOrigin,
                state: .off,
                tier: .ignitionSwitched,
                observedUptime: 13.5,
                reason: "controller_disconnected"
            )
        ))
        let off = hub.produceSnapshot(profile: nil, nowUptime: 13.6)
        XCTAssertNil(off.snapshot.speedKmh)
        XCTAssertEqual(off.powerEvidences.first?.state, .off)
    }
}
