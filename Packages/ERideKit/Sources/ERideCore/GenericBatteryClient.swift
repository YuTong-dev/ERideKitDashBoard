import Foundation
import ERideDomain

/// Generic managed Smart BMS BLE client operating over `BLERadioBrokerProtocol` and `SmartBMSDriver`.
/// Supports both connected GATT polling and passive advertisement ingestion,
/// while strictly tagging every emitted `powerEvidence` as `.ineligible` per anti-false-trigger rules.
public final class GenericBatteryClient: @unchecked Sendable {
    public let driver: any SmartBMSDriver
    private let broker: any BLERadioBrokerProtocol
    private let logger: (any RideLoggerProtocol)?
    private let queue = DispatchQueue(label: "com.eridekit.core.batteryclient", qos: .userInitiated)
    private let lock = NSLock()
    private let bindBrokerDiscovery: Bool

    public let watchdogTimeoutSeconds: TimeInterval
    public let backoffBaseSeconds: TimeInterval
    public let maxBackoffSeconds: TimeInterval

    private var _state: BLELinkSessionState = .idle
    private var _boundPeripheralID: UUID?
    private var _connectedDeviceID: UUID?
    private var _validFrames: Int = 0
    private var _discoveredPeripherals: [BLEDiscoveredPeripheral] = []
    private var _isInBackgroundStandby: Bool = false

    private var _onStateChanged: (@Sendable (BLELinkSessionState) -> Void)?
    private var _onObservation: (@Sendable (TelemetryObservation) -> Void)?
    private var _onDevicesDiscovered: (@Sendable ([BLEDiscoveredPeripheral]) -> Void)?
    private var _onLog: (@Sendable (String) -> Void)?

    private var running = false
    private var manualScanOnly = false
    private var didBindBrokerDiscovery = false
    private var backgroundStandbyMode = false
    private var deferredReconnectAfterStandby = false
    private var hasSentInitialHandshake = false
    private var hasReceivedValidFrameInSession = false
    private var activeLinkProfile: BLELinkProfile?
    private var session: (any BLELinkSessionProtocol)?
    private var leasedPeripheralID: UUID?
    private var connectionEpoch: UInt64 = 0
    private var retryAttempt = 0
    private var lastRxUptime: TimeInterval = 0
    private var pollTimer: DispatchSourceTimer?
    private var watchdogTimer: DispatchSourceTimer?
    private var reconnectWorkItem: DispatchWorkItem?
    private var pendingFrameWorkItems: [UInt64: DispatchWorkItem] = [:]
    private var frameWorkSeq: UInt64 = 0
    private var connectTask: Task<Void, Never>?
    private var connectAttemptInFlight = false

    public var state: BLELinkSessionState { lock.withLock { _state } }
    public var connectedDeviceID: UUID? { lock.withLock { _connectedDeviceID } }
    public var validFrames: Int { lock.withLock { _validFrames } }
    public var discoveredPeripherals: [BLEDiscoveredPeripheral] { lock.withLock { _discoveredPeripherals } }
    public var isInBackgroundStandby: Bool { lock.withLock { _isInBackgroundStandby } }

    public var boundPeripheralID: UUID? {
        get { lock.withLock { _boundPeripheralID } }
        set { lock.withLock { _boundPeripheralID = newValue } }
    }

    public var onStateChanged: (@Sendable (BLELinkSessionState) -> Void)? {
        get { lock.withLock { _onStateChanged } }
        set { lock.withLock { _onStateChanged = newValue } }
    }

    public var onObservation: (@Sendable (TelemetryObservation) -> Void)? {
        get { lock.withLock { _onObservation } }
        set { lock.withLock { _onObservation = newValue } }
    }

    public var onDevicesDiscovered: (@Sendable ([BLEDiscoveredPeripheral]) -> Void)? {
        get { lock.withLock { _onDevicesDiscovered } }
        set { lock.withLock { _onDevicesDiscovered = newValue } }
    }

    public var onLog: (@Sendable (String) -> Void)? {
        get { lock.withLock { _onLog } }
        set { lock.withLock { _onLog = newValue } }
    }

    public init(
        driver: any SmartBMSDriver,
        broker: any BLERadioBrokerProtocol,
        logger: (any RideLoggerProtocol)? = nil,
        watchdogTimeoutSeconds: TimeInterval = 12.0,
        backoffBaseSeconds: TimeInterval = 2.0,
        maxBackoffSeconds: TimeInterval = 15.0,
        bindBrokerDiscovery: Bool = true
    ) {
        self.driver = driver
        self.broker = broker
        self.logger = logger
        self.watchdogTimeoutSeconds = max(0.5, watchdogTimeoutSeconds)
        self.backoffBaseSeconds = max(0.05, backoffBaseSeconds)
        self.maxBackoffSeconds = max(0.1, maxBackoffSeconds)
        self.bindBrokerDiscovery = bindBrokerDiscovery
    }

    deinit {
        if lock.withLock({ didBindBrokerDiscovery }) {
            BrokerDiscoveryMultiplexer.shared.unregister(broker: broker, ownerID: ObjectIdentifier(self))
        }
        connectTask?.cancel()
        pollTimer?.cancel()
        watchdogTimer?.cancel()
        reconnectWorkItem?.cancel()
        for item in pendingFrameWorkItems.values {
            item.cancel()
        }
        let activeSession = session
        let activeBroker = broker
        let leasedID = leasedPeripheralID
        queue.async {
            activeBroker.stopScan(for: .batteryBMS)
            if let activeSession {
                activeSession.onStateChanged = nil
                activeSession.onCharacteristicsDiscovered = nil
                activeSession.onValueReceived = nil
                activeSession.onWriteFailure = nil
                activeSession.onWriteModeFlipped = nil
                activeSession.onLog = nil
                activeBroker.invalidateSession(activeSession, for: .batteryBMS)
            }
            if let leasedID {
                activeBroker.releaseLease(peripheralID: leasedID, for: .batteryBMS)
            }
        }
    }

    public func configure(profile: VehicleProfile) {
        driver.configure(profile: profile)
    }

    public func start() {
        ensureBrokerDiscoveryHook()
        queue.async { [weak self] in
            guard let self else { return }
            self.manualScanOnly = false
            guard !self.running else { return }
            self.running = true
            self.retryAttempt = 0
            self.beginConnectOrScan()
        }
    }

    public func stop() {
        queue.async { [weak self] in
            guard let self else { return }
            self.running = false
            self.manualScanOnly = false
            self.deferredReconnectAfterStandby = false
            self.reconnectWorkItem?.cancel()
            self.reconnectWorkItem = nil
            self.teardownConnection()
            self.broker.stopScan(for: .batteryBMS)
            self.emitState(.idle)
            self.emitLog("\(self.driver.displayName) 已停止")
        }
    }

    /// Suspends periodic polling, watchdog timers, and reconnect loops while backgrounded idle,
    /// and resumes telemetry acquisition / reconnect immediately upon waking.
    public func setBackgroundStandbyMode(_ enabled: Bool) {
        queue.async { [weak self] in
            guard let self, self.backgroundStandbyMode != enabled else { return }
            self.backgroundStandbyMode = enabled
            self.lock.withLock { self._isInBackgroundStandby = enabled }

            if enabled {
                let hadPendingReconnect = (self.reconnectWorkItem != nil)
                let currentState = self.lock.withLock { self._state }
                let wasActivelyScanning = (currentState == .scanning)
                self.pollTimer?.cancel()
                self.pollTimer = nil
                self.watchdogTimer?.cancel()
                self.watchdogTimer = nil
                self.reconnectWorkItem?.cancel()
                self.reconnectWorkItem = nil
                self.cancelPendingFrameWorkItems()

                if self.driver.passiveAdvertisementOnly {
                    self.broker.stopScan(for: .batteryBMS)
                } else if self.running && !self.manualScanOnly && self.session == nil {
                    if wasActivelyScanning {
                        self.broker.stopScan(for: .batteryBMS)
                    }
                    if hadPendingReconnect || wasActivelyScanning {
                        self.deferredReconnectAfterStandby = true
                    }
                } else if self.running && !self.state.isConnected && hadPendingReconnect {
                    self.deferredReconnectAfterStandby = true
                }
                if self.running {
                    self.emitLog("\(self.driver.displayName) 已进入后台低功耗待机（暂停轮询与后台重连）")
                }
            } else {
                guard self.running && !self.manualScanOnly else {
                    self.deferredReconnectAfterStandby = false
                    return
                }
                if self.driver.passiveAdvertisementOnly {
                    self.deferredReconnectAfterStandby = false
                    self.beginConnectOrScan()
                    return
                }
                let now = ProcessInfo.processInfo.systemUptime
                if self.session != nil && self.state.isConnected {
                    self.lastRxUptime = now
                    self.emitLog("\(self.driver.displayName) 已恢复前台电量采集")
                    self.startPollLoop(intervalMs: self.driver.defaultPollIntervalMs)
                    self.startWatchdogTimer()
                    if !self.hasSentInitialHandshake || !self.hasReceivedValidFrameInSession {
                        self.hasSentInitialHandshake = true
                        self.sendCommands(self.driver.initialHandshakeCommands(), spacingMs: 70)
                    } else {
                        let cmds = self.driver.pollCommands(nowUptime: now)
                        if !cmds.isEmpty {
                            self.sendCommands(cmds, spacingMs: 120)
                        }
                    }
                } else if self.deferredReconnectAfterStandby
                            || (self.session == nil && self.reconnectWorkItem == nil && !self.connectAttemptInFlight) {
                    self.deferredReconnectAfterStandby = false
                    self.retryAttempt = 0
                    self.emitLog("\(self.driver.displayName) 已恢复前台重连…")
                    self.beginConnectOrScan()
                }
            }
        }
    }

    public func startManualScan() {
        ensureBrokerDiscoveryHook()
        queue.async { [weak self] in
            guard let self else { return }
            self.manualScanOnly = true
            self.emitState(.scanning)
            self.broker.startScan(
                for: .batteryBMS,
                profile: self.driver.linkProfile,
                allowDuplicates: self.driver.passiveAdvertisementOnly
            )
            self.processDiscoveryList(self.broker.discoveredPeripherals, nowUptime: ProcessInfo.processInfo.systemUptime)
        }
    }

    public func connect(deviceID: UUID) {
        ensureBrokerDiscoveryHook()
        queue.async { [weak self] in
            guard let self else { return }
            self.lock.withLock { self._boundPeripheralID = deviceID }
            self.manualScanOnly = false
            self.running = true
            self.retryAttempt = 0
            self.deferredReconnectAfterStandby = false
            self.reconnectWorkItem?.cancel()
            self.reconnectWorkItem = nil
            self.teardownConnection()
            if self.driver.passiveAdvertisementOnly {
                self.beginConnectOrScan()
                return
            }
            self.connectToPeripheral(
                id: deviceID,
                displayName: self.lookupDisplayName(for: deviceID),
                mode: .interactive()
            )
        }
    }

    public func nudgeReconnectIfNeeded() {
        queue.async { [weak self] in
            guard let self else { return }
            guard self.running, !self.manualScanOnly, !self.backgroundStandbyMode, self.broker.bluetoothAvailable else {
                return
            }
            if self.driver.passiveAdvertisementOnly {
                let currentState = self.lock.withLock { self._state }
                if currentState != .scanning {
                    self.beginConnectOrScan()
                }
                return
            }
            guard self.session == nil else {
                return
            }
            let currentState = self.lock.withLock { self._state }
            let shouldWake: Bool
            if self.reconnectWorkItem != nil {
                shouldWake = true
            } else {
                switch currentState {
                case .bluetoothUnavailable, .reconnecting, .failed, .idle:
                    shouldWake = true
                case .scanning, .awaitingPowerOn, .connecting, .connected:
                    shouldWake = false
                }
            }
            guard shouldWake else { return }
            self.reconnectWorkItem?.cancel()
            self.reconnectWorkItem = nil
            self.retryAttempt = 0
            self.beginConnectOrScan()
        }
    }

    public func ingestDiscoveredPeripherals(
        _ peripherals: [BLEDiscoveredPeripheral],
        nowUptime: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) {
        queue.async { [weak self] in
            self?.processDiscoveryList(peripherals, nowUptime: nowUptime)
        }
    }

    // MARK: - Internal Lifecycle (Serial Queue Only)

    private func ensureBrokerDiscoveryHook() {
        guard bindBrokerDiscovery else { return }
        let shouldBind = lock.withLock { () -> Bool in
            if didBindBrokerDiscovery { return false }
            didBindBrokerDiscovery = true
            return true
        }
        guard shouldBind else { return }
        BrokerDiscoveryMultiplexer.shared.register(broker: broker, owner: self) { [weak self] peripherals in
            self?.ingestDiscoveredPeripherals(peripherals)
        }
    }

    private func beginConnectOrScan() {
        guard running else { return }
        guard broker.bluetoothAvailable else {
            emitState(.bluetoothUnavailable(broker.bluetoothStateDescription))
            return
        }

        if backgroundStandbyMode {
            deferredReconnectAfterStandby = true
            return
        }

        if driver.passiveAdvertisementOnly {
            emitState(.scanning)
            broker.startScan(for: .batteryBMS, profile: driver.linkProfile, allowDuplicates: true)
            processDiscoveryList(broker.discoveredPeripherals, nowUptime: ProcessInfo.processInfo.systemUptime)
            return
        }

        let boundID = lock.withLock { _boundPeripheralID }
        if let boundID {
            connectToPeripheral(
                id: boundID,
                displayName: lookupDisplayName(for: boundID),
                mode: .awaitPowerOn()
            )
            return
        }

        let systemConnected = broker.retrieveSystemConnectedPeripherals(
            serviceUUIDs: driver.linkProfile.allCandidateServiceUUIDs
        )
        let combined = systemConnected + broker.discoveredPeripherals
        if let match = selectBestCandidate(from: combined, boundID: nil) {
            connectToPeripheral(id: match.id, displayName: match.name, mode: .interactive())
            return
        }

        emitState(.scanning)
        broker.startScan(for: .batteryBMS, profile: driver.linkProfile, allowDuplicates: false)
    }

    private func startScanFallbackForBoundPeripheral() {
        teardownConnection()
        guard running, !backgroundStandbyMode else { return }
        emitState(.scanning)
        broker.startScan(
            for: .batteryBMS,
            profile: driver.linkProfile,
            allowDuplicates: driver.passiveAdvertisementOnly
        )
    }

    private func processDiscoveryList(_ peripherals: [BLEDiscoveredPeripheral], nowUptime: TimeInterval) {
        let shouldSeekCandidate = running
            && !manualScanOnly
            && !backgroundStandbyMode
            && !driver.passiveAdvertisementOnly
            && session == nil
        let devCallback = lock.withLock { _onDevicesDiscovered }
        if !running && devCallback == nil {
            return
        }

        let sorted = peripherals.sorted { $0.rssi > $1.rssi }
        lock.withLock {
            _discoveredPeripherals = sorted
        }
        devCallback?(sorted)

        let boundID = lock.withLock { _boundPeripheralID }

        // Passive advertisement path (works even before or without a GATT connection)
        if running && !backgroundStandbyMode {
            for p in sorted {
                if let boundID, p.id != boundID { continue }
                let confidence = driver.matchConfidence(for: p, boundPeripheralID: boundID)
                if boundID == nil && confidence <= 0 { continue }
                if let advObs = driver.ingestAdvertisement(p, uptime: nowUptime) {
                    emitSanitizedObservation(advObs)
                }
            }
        }

        guard shouldSeekCandidate else { return }
        if let candidate = selectBestCandidate(from: sorted, boundID: boundID) {
            reconnectWorkItem?.cancel()
            reconnectWorkItem = nil
            connectToPeripheral(id: candidate.id, displayName: candidate.name, mode: .interactive())
        }
    }

    private func selectBestCandidate(
        from peripherals: [BLEDiscoveredPeripheral],
        boundID: UUID?
    ) -> BLEDiscoveredPeripheral? {
        if let boundID {
            return peripherals.first { p in
                guard p.id == boundID else { return false }
                let holder = broker.leaseHolder(for: p.id)
                return holder == nil || holder == .batteryBMS
            }
        }

        var best: (peripheral: BLEDiscoveredPeripheral, score: Int)?
        for p in peripherals {
            if let holder = broker.leaseHolder(for: p.id), holder != .batteryBMS {
                continue
            }
            let score = driver.matchConfidence(for: p, boundPeripheralID: nil)
            guard score > 0 else { continue }
            if let currentBest = best {
                if score > currentBest.score || (score == currentBest.score && p.rssi > currentBest.peripheral.rssi) {
                    best = (p, score)
                }
            } else {
                best = (p, score)
            }
        }
        return best?.peripheral
    }

    private func lookupDisplayName(for id: UUID) -> String {
        let cached = lock.withLock { _discoveredPeripherals.first(where: { $0.id == id })?.name }
        if let cached, !cached.isEmpty { return cached }
        if let disc = broker.discoveredPeripherals.first(where: { $0.id == id }), !disc.name.isEmpty {
            return disc.name
        }
        return driver.displayName
    }

    private func connectToPeripheral(id: UUID, displayName: String, mode: BLELinkConnectMode) {
        guard running, !driver.passiveAdvertisementOnly else { return }
        if let holder = broker.leaseHolder(for: id), holder != .batteryBMS {
            emitLog("BMS 外设 \(id.uuidString.prefix(8)) 已被 \(holder.displayName) 占用，拒绝连接")
            emitState(.failed(reason: "设备已被\(holder.displayName)占用"))
            return
        }
        guard broker.acquireLease(peripheralID: id, for: .batteryBMS) else {
            scheduleReconnect(reason: "租约获取失败")
            return
        }

        broker.stopScan(for: .batteryBMS)
        leasedPeripheralID = id
        connectionEpoch &+= 1
        let epoch = connectionEpoch

        let resolvedProfile = driver.linkProfile(forDeviceNameHint: displayName)
        do {
            let newSession = try broker.openSession(
                slot: .batteryBMS,
                profile: resolvedProfile,
                permission: .readOnlyTelemetry,
                guardPolicy: driver.commandGuard
            )
            activeLinkProfile = resolvedProfile
            session = newSession
            connectAttemptInFlight = true
            wireSessionCallbacks(newSession, peripheralID: id, epoch: epoch)
            switch mode {
            case .awaitPowerOn:
                emitState(.awaitingPowerOn(peripheralName: displayName, peripheralID: id))
                emitLog("等待 \(displayName) (\(id.uuidString.prefix(8))) 通电…")
            case .interactive:
                emitState(.connecting(peripheralName: displayName, peripheralID: id))
                emitLog("正在连接 \(displayName) (\(id.uuidString.prefix(8)))…")
            }

            connectTask?.cancel()
            connectTask = Task { [weak self] in
                guard !Task.isCancelled else { return }
                let canProceed: Bool = await withCheckedContinuation { cont in
                    guard let self else {
                        cont.resume(returning: false)
                        return
                    }
                    self.queue.async { [weak self] in
                        guard let self,
                              !Task.isCancelled,
                              self.running,
                              self.connectionEpoch == epoch,
                              self.session === newSession else {
                            cont.resume(returning: false)
                            return
                        }
                        cont.resume(returning: true)
                    }
                }
                guard canProceed, !Task.isCancelled else { return }
                do {
                    try await newSession.connect(peripheralID: id, mode: mode)
                    self?.queue.async { [weak self] in
                        guard let self, self.connectionEpoch == epoch, self.session === newSession else { return }
                        self.connectAttemptInFlight = false
                    }
                } catch {
                    self?.queue.async { [weak self] in
                        guard let self, self.running, self.connectionEpoch == epoch, self.session === newSession else {
                            newSession.disconnect()
                            return
                        }
                        self.connectAttemptInFlight = false
                        let kind = (error as? any BLELinkErrorClassifiable)?.bleLinkErrorKind
                        switch kind {
                        case .cancelled:
                            return
                        case .bluetoothUnavailable:
                            self.teardownConnection()
                            self.emitState(.bluetoothUnavailable(self.broker.bluetoothStateDescription))
                        case .peripheralNotFound:
                            if case .awaitPowerOn = mode {
                                self.startScanFallbackForBoundPeripheral()
                            } else {
                                self.handleSessionDrop(reason: error.localizedDescription)
                            }
                        default:
                            self.handleSessionDrop(reason: error.localizedDescription)
                        }
                    }
                }
            }
        } catch {
            broker.releaseLease(peripheralID: id, for: .batteryBMS)
            leasedPeripheralID = nil
            scheduleReconnect(reason: error.localizedDescription)
        }
    }

    private func wireSessionCallbacks(
        _ newSession: any BLELinkSessionProtocol,
        peripheralID: UUID,
        epoch: UInt64
    ) {
        newSession.onStateChanged = { [weak self] newState in
            self?.queue.async { [weak self] in
                guard let self, self.connectionEpoch == epoch else { return }
                switch newState {
                case .awaitingPowerOn(let name, let id):
                    self.emitState(.awaitingPowerOn(peripheralName: name, peripheralID: id))
                case .connecting(let name, let id):
                    self.emitState(.connecting(peripheralName: name, peripheralID: id))
                case .connected(let name, let id):
                    self.connectAttemptInFlight = false
                    self.lock.withLock { self._connectedDeviceID = id }
                    self.emitState(.connected(peripheralName: name, peripheralID: id))
                case .reconnecting(let reason):
                    if self.running && !self.connectAttemptInFlight {
                        self.handleSessionDrop(reason: reason)
                    }
                case .failed(let reason):
                    if self.connectAttemptInFlight {
                        return
                    }
                    if self.running {
                        self.handleSessionDrop(reason: reason)
                    } else {
                        self.emitState(.failed(reason: reason))
                    }
                case .idle:
                    if self.running && self.session != nil && !self.connectAttemptInFlight {
                        self.handleSessionDrop(reason: "连接断开")
                    }
                case .bluetoothUnavailable(let detail):
                    self.connectAttemptInFlight = false
                    self.teardownConnection()
                    self.emitState(.bluetoothUnavailable(detail))
                default:
                    break
                }
            }
        }

        newSession.onCharacteristicsDiscovered = { [weak self] _ in
            self?.queue.async { [weak self] in
                guard let self, self.connectionEpoch == epoch, self.running else { return }
                self.onSessionReady()
            }
        }

        newSession.onValueReceived = { [weak self] charUUID, data in
            self?.queue.async { [weak self] in
                guard let self, self.connectionEpoch == epoch, self.running else { return }
                self.handleIncomingData(data, characteristicUUID: charUUID)
            }
        }

        newSession.onWriteFailure = { [weak self] charUUID, message in
            self?.queue.async { [weak self] in
                guard let self, self.connectionEpoch == epoch else { return }
                self.emitLog("BMS 写入特征 \(charUUID) 失败: \(message)")
            }
        }

        newSession.onWriteModeFlipped = { [weak self] charUUID, newModeDescription in
            self?.queue.async { [weak self] in
                guard let self,
                      self.connectionEpoch == epoch,
                      self.running,
                      !self.backgroundStandbyMode,
                      !self.hasReceivedValidFrameInSession else { return }
                self.emitLog("BMS 写入模式已切换（\(charUUID) -> \(newModeDescription)），重发初始化握手…")
                let handshakes = self.driver.initialHandshakeCommands()
                self.sendCommands(handshakes, spacingMs: 70)
            }
        }

        newSession.onLog = { [weak self] message in
            self?.emitLog(message)
        }
    }

    private func onSessionReady() {
        cancelPendingFrameWorkItems()
        driver.resetSession()
        let resolvedDeviceName = session?.connectedPeripheralName
            ?? leasedPeripheralID.map { lookupDisplayName(for: $0) }
            ?? driver.displayName
        driver.onSessionConnected(
            deviceName: resolvedDeviceName,
            activeServiceUUID: session?.activeServiceUUID
        )
        hasReceivedValidFrameInSession = false
        lastRxUptime = ProcessInfo.processInfo.systemUptime

        if backgroundStandbyMode {
            hasSentInitialHandshake = false
            pollTimer?.cancel()
            pollTimer = nil
            watchdogTimer?.cancel()
            watchdogTimer = nil
            return
        }

        hasSentInitialHandshake = true
        let handshakes = driver.initialHandshakeCommands()
        sendCommands(handshakes, spacingMs: 70)

        startPollLoop(intervalMs: driver.defaultPollIntervalMs)
        startWatchdogTimer()
    }

    private func sendCommands(_ commands: [Data], spacingMs: Int) {
        guard !commands.isEmpty, !backgroundStandbyMode else { return }
        let epoch = connectionEpoch
        for (idx, cmd) in commands.enumerated() {
            if idx == 0 {
                sendCommand(cmd)
            } else {
                frameWorkSeq &+= 1
                let seq = frameWorkSeq
                let item = DispatchWorkItem { [weak self] in
                    guard let self else { return }
                    self.pendingFrameWorkItems.removeValue(forKey: seq)
                    guard self.connectionEpoch == epoch,
                          self.running,
                          !self.backgroundStandbyMode else { return }
                    self.sendCommand(cmd)
                }
                pendingFrameWorkItems[seq] = item
                queue.asyncAfter(deadline: .now() + .milliseconds(spacingMs * idx), execute: item)
            }
        }
    }

    private func sendCommand(_ data: Data) {
        guard let session else { return }
        let profile = activeLinkProfile ?? driver.linkProfile
        let targetUUID: String?
        if profile.additionalChannels.isEmpty && profile.writeCharacteristicUUIDs.count == 1 {
            targetUUID = profile.writeCharacteristicUUIDs.first
        } else {
            targetUUID = nil
        }
        do {
            try session.write(data, auditFrame: data, to: targetUUID)
        } catch {
            emitLog("BMS 指令发送失败: \(error.localizedDescription)")
        }
    }

    private func cancelPendingFrameWorkItems() {
        for item in pendingFrameWorkItems.values {
            item.cancel()
        }
        pendingFrameWorkItems.removeAll()
    }

    private func startPollLoop(intervalMs: Int) {
        let clamped = max(100, min(10_000, intervalMs))
        pollTimer?.cancel()

        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + .milliseconds(clamped), repeating: .milliseconds(clamped))
        let epoch = connectionEpoch
        timer.setEventHandler { [weak self] in
            guard let self,
                  self.connectionEpoch == epoch,
                  self.running,
                  !self.backgroundStandbyMode else { return }
            let now = ProcessInfo.processInfo.systemUptime
            let cmds = self.driver.pollCommands(nowUptime: now)
            if !cmds.isEmpty {
                self.sendCommands(cmds, spacingMs: 120)
            }
        }
        pollTimer = timer
        timer.resume()
    }

    private func startWatchdogTimer() {
        watchdogTimer?.cancel()
        let checkMs = max(100, min(2000, Int((watchdogTimeoutSeconds / 3.0) * 1000.0)))
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + .milliseconds(checkMs), repeating: .milliseconds(checkMs))
        let epoch = connectionEpoch
        timer.setEventHandler { [weak self] in
            guard let self,
                  self.connectionEpoch == epoch,
                  self.running,
                  !self.backgroundStandbyMode else { return }
            let now = ProcessInfo.processInfo.systemUptime
            if (now - self.lastRxUptime) > self.watchdogTimeoutSeconds {
                if !self.hasReceivedValidFrameInSession,
                   let activeSession = self.session,
                   activeSession.tryNextChannel() {
                    self.cancelPendingFrameWorkItems()
                    self.pollTimer?.cancel()
                    self.pollTimer = nil
                    self.hasSentInitialHandshake = false
                    self.lastRxUptime = now
                    self.emitLog("当前 BMS 通道响应超时，正在尝试下一候选蓝牙通道…")
                    return
                }
                self.emitLog("BMS 响应超时 (\(String(format: "%.1f", self.watchdogTimeoutSeconds))s)，触发重连")
                self.handleSessionDrop(reason: "BMS 通信超时")
            }
        }
        watchdogTimer = timer
        timer.resume()
    }

    private func handleIncomingData(_ data: Data, characteristicUUID: String) {
        guard !backgroundStandbyMode else { return }
        let nowUptime = ProcessInfo.processInfo.systemUptime
        let observations = driver.ingestNotification(
            data: data,
            characteristicUUID: characteristicUUID,
            timestamp: Date(),
            uptime: nowUptime
        )
        guard !observations.isEmpty else { return }

        hasReceivedValidFrameInSession = true
        lastRxUptime = nowUptime
        retryAttempt = 0
        for obs in observations {
            emitSanitizedObservation(obs)
        }
    }

    private func emitSanitizedObservation(_ raw: TelemetryObservation) {
        var obs = raw
        // Strictly enforce anti-false-trigger rule: Smart BMS never acts as an auto-ride power trigger.
        obs.powerEvidence = PowerEvidence(
            origin: obs.origin,
            state: .unknown,
            tier: .ineligible,
            observedUptime: obs.observedUptime,
            reason: "bms_ineligible"
        )
        let obsCallback = lock.withLock { () -> (@Sendable (TelemetryObservation) -> Void)? in
            _validFrames += 1
            return _onObservation
        }
        obsCallback?(obs)
    }

    private func handleSessionDrop(reason: String) {
        teardownConnection()
        if running {
            scheduleReconnect(reason: reason)
        }
    }

    private func teardownConnection() {
        connectionEpoch &+= 1
        connectAttemptInFlight = false
        hasSentInitialHandshake = false
        hasReceivedValidFrameInSession = false
        activeLinkProfile = nil
        connectTask?.cancel()
        connectTask = nil
        pollTimer?.cancel()
        pollTimer = nil
        watchdogTimer?.cancel()
        watchdogTimer = nil
        cancelPendingFrameWorkItems()

        if let s = session {
            s.onStateChanged = nil
            s.onCharacteristicsDiscovered = nil
            s.onValueReceived = nil
            s.onWriteFailure = nil
            s.onWriteModeFlipped = nil
            s.onLog = nil
            broker.invalidateSession(s, for: .batteryBMS)
        }
        session = nil

        if let leasedID = leasedPeripheralID {
            broker.releaseLease(peripheralID: leasedID, for: .batteryBMS)
            leasedPeripheralID = nil
        }

        lock.withLock {
            _connectedDeviceID = nil
        }
        driver.resetSession()
    }

    private func scheduleReconnect(reason: String) {
        guard running else { return }
        reconnectWorkItem?.cancel()
        reconnectWorkItem = nil
        if backgroundStandbyMode {
            deferredReconnectAfterStandby = true
            emitState(.reconnecting(reason: "后台待机暂停重连"))
            return
        }
        retryAttempt = min(retryAttempt + 1, 6)
        let delay = min(maxBackoffSeconds, backoffBaseSeconds * pow(1.5, Double(retryAttempt - 1)))
        emitState(.reconnecting(reason: reason))
        emitLog(String(format: "%@断开（%@），%.2f 秒后重连…", driver.displayName, reason, delay))

        let item = DispatchWorkItem { [weak self] in
            guard let self, self.running, !self.backgroundStandbyMode, self.session == nil else { return }
            self.beginConnectOrScan()
        }
        reconnectWorkItem = item
        queue.asyncAfter(deadline: .now() + delay, execute: item)
    }

    private func emitState(_ newState: BLELinkSessionState) {
        let callback = lock.withLock { () -> (@Sendable (BLELinkSessionState) -> Void)? in
            _state = newState
            return _onStateChanged
        }
        callback?(newState)
    }

    private func emitLog(_ message: String) {
        logger?.log(message, category: "BMS")
        let callback = lock.withLock { _onLog }
        callback?(message)
    }
}
