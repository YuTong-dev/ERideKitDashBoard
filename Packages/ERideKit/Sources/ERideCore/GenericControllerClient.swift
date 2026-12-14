import Foundation
import ERideDomain

/// Generic managed motor-controller BLE client operating purely over `BLERadioBrokerProtocol` and `MotorControllerDriver`.
/// Supports paced multi-frame bursts, realtime-vs-diagnostic watchdog separation, multi-channel failover,
/// write-mode flip recovery, random-MAC per-boot name-hint fallback with PIN protection,
/// background low-power standby, and live vs atomic configuration reload.
public final class GenericControllerClient: @unchecked Sendable {
    public let driver: any MotorControllerDriver
    private let broker: any BLERadioBrokerProtocol
    private let logger: (any RideLoggerProtocol)?
    private let queue = DispatchQueue(label: "com.eridekit.core.controllerclient", qos: .userInitiated)
    private let lock = NSLock()
    private let bindBrokerDiscovery: Bool

    public let watchdogTimeoutSeconds: TimeInterval
    public let backoffBaseSeconds: TimeInterval
    public let maxBackoffSeconds: TimeInterval
    public let randomAddressFallbackDelaySeconds: TimeInterval

    private var _state: BLELinkSessionState = .idle
    private var _boundPeripheralID: UUID?
    private var _boundPeripheralNameHint: String?
    private var _connectedDeviceID: UUID?
    private var _frameRateHz: Double = 0
    private var _validFrames: Int = 0
    private var _discoveredPeripherals: [BLEDiscoveredPeripheral] = []
    private var _isInBackgroundStandby: Bool = false
    private var _activeSecret: String?
    private var _lastConfiguredProfile: VehicleProfile?

    private var _onStateChanged: (@Sendable (BLELinkSessionState) -> Void)?
    private var _onObservation: (@Sendable (TelemetryObservation) -> Void)?
    private var _onStatsChanged: (@Sendable (_ frameRateHz: Double, _ validFrames: Int) -> Void)?
    private var _onDevicesDiscovered: (@Sendable ([BLEDiscoveredPeripheral]) -> Void)?
    private var _onResolvedPeripheralIDChanged: (@Sendable (_ newPeripheralID: UUID, _ peripheralName: String) -> Void)?
    private var _onLog: (@Sendable (String) -> Void)?

    // MARK: - Queue-Serialized Lifecycle State
    private var running = false
    private var manualScanOnly = false
    private var didBindBrokerDiscovery = false
    private var backgroundStandbyMode = false
    private var deferredReconnectAfterStandby = false
    private var hasSentInitialHandshake = false
    private var hasReceivedRealtimeInSession = false
    private var activeLinkProfile: BLELinkProfile?
    private var session: (any BLELinkSessionProtocol)?
    private var leasedPeripheralID: UUID?
    private var connectionEpoch: UInt64 = 0
    private var retryAttempt = 0
    private var connectedAtUptime: TimeInterval = 0
    private var lastRealtimeUptime: TimeInterval?
    private var lastWriteUptime: TimeInterval?
    private var latestSpeedKmh: Double?
    private var latestPowerWatts: Double?
    private var frameUptimes: [TimeInterval] = []
    private var activePollIntervalMs: Int = 0
    private var pollTimer: DispatchSourceTimer?
    private var watchdogTimer: DispatchSourceTimer?
    private var reconnectWorkItem: DispatchWorkItem?
    private var randomAddressFallbackWorkItem: DispatchWorkItem?
    private var randomAddressFallbackScanActive = false
    private var pendingRandomMACFallbackCandidate: (id: UUID, name: String)?
    private var pendingFrameWorkItems: [UInt64: DispatchWorkItem] = [:]
    private var frameWorkSeq: UInt64 = 0
    private var burstDrainUntilUptime: TimeInterval = 0
    private var connectTask: Task<Void, Never>?
    private var connectAttemptInFlight = false

    public var state: BLELinkSessionState { lock.withLock { _state } }
    public var connectedDeviceID: UUID? { lock.withLock { _connectedDeviceID } }
    public var frameRateHz: Double { lock.withLock { _frameRateHz } }
    public var validFrames: Int { lock.withLock { _validFrames } }
    public var discoveredPeripherals: [BLEDiscoveredPeripheral] { lock.withLock { _discoveredPeripherals } }
    public var isInBackgroundStandby: Bool { lock.withLock { _isInBackgroundStandby } }

    public var boundPeripheralID: UUID? {
        get { lock.withLock { _boundPeripheralID } }
        set { lock.withLock { _boundPeripheralID = newValue } }
    }

    public var boundPeripheralNameHint: String? {
        get { lock.withLock { _boundPeripheralNameHint } }
        set {
            let sanitized = Self.sanitizeNameHint(newValue)
            lock.withLock { _boundPeripheralNameHint = sanitized }
        }
    }

    public var onStateChanged: (@Sendable (BLELinkSessionState) -> Void)? {
        get { lock.withLock { _onStateChanged } }
        set { lock.withLock { _onStateChanged = newValue } }
    }

    public var onObservation: (@Sendable (TelemetryObservation) -> Void)? {
        get { lock.withLock { _onObservation } }
        set { lock.withLock { _onObservation = newValue } }
    }

    public var onStatsChanged: (@Sendable (_ frameRateHz: Double, _ validFrames: Int) -> Void)? {
        get { lock.withLock { _onStatsChanged } }
        set { lock.withLock { _onStatsChanged = newValue } }
    }

    public var onDevicesDiscovered: (@Sendable ([BLEDiscoveredPeripheral]) -> Void)? {
        get { lock.withLock { _onDevicesDiscovered } }
        set { lock.withLock { _onDevicesDiscovered = newValue } }
    }

    public var onResolvedPeripheralIDChanged: (@Sendable (_ newPeripheralID: UUID, _ peripheralName: String) -> Void)? {
        get { lock.withLock { _onResolvedPeripheralIDChanged } }
        set { lock.withLock { _onResolvedPeripheralIDChanged = newValue } }
    }

    public var onLog: (@Sendable (String) -> Void)? {
        get { lock.withLock { _onLog } }
        set { lock.withLock { _onLog = newValue } }
    }

    public init(
        driver: any MotorControllerDriver,
        broker: any BLERadioBrokerProtocol,
        logger: (any RideLoggerProtocol)? = nil,
        watchdogTimeoutSeconds: TimeInterval = 6.0,
        backoffBaseSeconds: TimeInterval = 1.2,
        maxBackoffSeconds: TimeInterval = 8.0,
        bindBrokerDiscovery: Bool = true,
        randomAddressFallbackDelaySeconds: TimeInterval = 2.0
    ) {
        self.driver = driver
        self.broker = broker
        self.logger = logger
        self.watchdogTimeoutSeconds = max(0.2, watchdogTimeoutSeconds)
        self.backoffBaseSeconds = max(0.05, backoffBaseSeconds)
        self.maxBackoffSeconds = max(0.1, maxBackoffSeconds)
        self.bindBrokerDiscovery = bindBrokerDiscovery
        self.randomAddressFallbackDelaySeconds = (randomAddressFallbackDelaySeconds.isFinite && randomAddressFallbackDelaySeconds >= 0.05)
            ? randomAddressFallbackDelaySeconds
            : 2.0
    }

    deinit {
        if lock.withLock({ didBindBrokerDiscovery }) {
            BrokerDiscoveryMultiplexer.shared.unregister(broker: broker, ownerID: ObjectIdentifier(self))
        }
        connectTask?.cancel()
        pollTimer?.cancel()
        watchdogTimer?.cancel()
        reconnectWorkItem?.cancel()
        randomAddressFallbackWorkItem?.cancel()
        for item in pendingFrameWorkItems.values {
            item.cancel()
        }
        let activeSession = session
        let activeBroker = broker
        let leasedID = leasedPeripheralID
        queue.async {
            activeBroker.stopScan(for: .controller)
            if let activeSession {
                activeSession.onStateChanged = nil
                activeSession.onCharacteristicsDiscovered = nil
                activeSession.onValueReceived = nil
                activeSession.onWriteFailure = nil
                activeSession.onWriteModeFlipped = nil
                activeSession.onLog = nil
                activeBroker.invalidateSession(activeSession, for: .controller)
            }
            if let leasedID {
                activeBroker.releaseLease(peripheralID: leasedID, for: .controller)
            }
        }
    }

    public func configure(profile: VehicleProfile) {
        let currentSecret = lock.withLock { _activeSecret }
        configure(profile: profile, secret: currentSecret)
    }

    public func configure(profile: VehicleProfile, secret: String?) {
        let sanitizedSecret = Self.sanitizeSecret(secret)
        lock.withLock {
            _activeSecret = sanitizedSecret
            _lastConfiguredProfile = profile
        }
        driver.configure(profile: profile, secret: sanitizedSecret)
    }

    /// Hot-reloads profile/secret configuration:
    /// - Updates driver state synchronously so properties such as `driver.autoConnectEnabled`
    ///   are immediately visible to callers.
    /// - If `driver.requiresSessionReconnect(...)` or the resolved `BLELinkProfile` changed while active,
    ///   atomically tears down and reconnects the BLE session.
    /// - Otherwise keeps the BLE link alive and immediately emits a recomputed derived observation if possible.
    public func reloadConfiguration(profile: VehicleProfile, secret: String?) {
        let sanitizedSecret = Self.sanitizeSecret(secret)
        let (oldProfile, oldSecret, nameHint) = lock.withLock {
            (_lastConfiguredProfile, _activeSecret, _boundPeripheralNameHint)
        }
        let resolvedHint = nameHint ?? driver.displayName
        let oldLink = driver.linkProfile(forDeviceNameHint: resolvedHint, secret: oldSecret)

        lock.withLock {
            _activeSecret = sanitizedSecret
            _lastConfiguredProfile = profile
        }
        driver.configure(profile: profile, secret: sanitizedSecret)

        let newLink = driver.linkProfile(forDeviceNameHint: resolvedHint, secret: sanitizedSecret)
        var normalizedOld = oldLink
        normalizedOld.pinnedPeripheralID = nil
        var normalizedNew = newLink
        normalizedNew.pinnedPeripheralID = nil

        let driverRequestedReconnect: Bool
        if let oldProfile {
            driverRequestedReconnect = driver.requiresSessionReconnect(
                from: oldProfile,
                oldSecret: oldSecret,
                to: profile,
                newSecret: sanitizedSecret
            )
        } else {
            driverRequestedReconnect = (oldSecret != sanitizedSecret)
        }
        let needsReconnect = driverRequestedReconnect || (normalizedOld != normalizedNew)

        queue.async { [weak self] in
            guard let self else { return }
            guard self.running, !self.manualScanOnly else {
                return
            }

            if needsReconnect {
                self.emitLog("\(self.driver.displayName) 链路或认证配置已变更，正在重新建立连接…")
                self.reconnectWorkItem?.cancel()
                self.reconnectWorkItem = nil
                self.teardownConnection()
                self.retryAttempt = 0
                if !self.backgroundStandbyMode {
                    self.beginConnectOrScan()
                } else {
                    self.deferredReconnectAfterStandby = true
                }
                return
            }

            if self.session != nil && self.state.isConnected {
                let now = ProcessInfo.processInfo.systemUptime
                if let recomputed = self.driver.recomputeDerivedObservationIfPossible(timestamp: Date(), uptime: now) {
                    var obs = recomputed
                    if let speed = obs.speedKmh, speed.isFinite {
                        self.latestSpeedKmh = speed
                    }
                    if let pwr = obs.powerWatts, pwr.isFinite {
                        self.latestPowerWatts = pwr
                    }
                    if Self.carriesRealtimeTelemetry(obs) || obs.powerEvidence != nil {
                        obs.powerEvidence = self.enrichPowerEvidence(for: obs)
                    }
                    let obsCallback = self.lock.withLock { self._onObservation }
                    obsCallback?(obs)
                }
            }
        }
    }

    public func requestReSyncAutoParams() {
        queue.async { [weak self] in
            guard let self else { return }
            self.driver.requestReSyncAutoParams()
        }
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
            self.broker.stopScan(for: .controller)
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
                let wasActivelyScanning = (currentState == .scanning) || self.randomAddressFallbackScanActive
                self.pollTimer?.cancel()
                self.pollTimer = nil
                self.activePollIntervalMs = 0
                self.watchdogTimer?.cancel()
                self.watchdogTimer = nil
                self.reconnectWorkItem?.cancel()
                self.reconnectWorkItem = nil
                self.cancelRandomAddressFallbackOnQueue()
                self.cancelPendingFrameWorkItems()

                if self.running && !self.manualScanOnly && self.session == nil {
                    if wasActivelyScanning {
                        self.broker.stopScan(for: .controller)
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
                let now = ProcessInfo.processInfo.systemUptime
                if self.session != nil && self.state.isConnected {
                    self.connectedAtUptime = now
                    if self.lastRealtimeUptime != nil {
                        self.lastRealtimeUptime = now
                    }
                    self.emitLog("\(self.driver.displayName) 已恢复前台实时采集")
                    self.startPollLoop(intervalMs: self.driver.defaultPollIntervalMs)
                    self.startWatchdogTimer()
                    if !self.hasSentInitialHandshake || !self.hasReceivedRealtimeInSession {
                        self.hasSentInitialHandshake = true
                        let handshakes = self.driver.initialHandshakeFrames()
                        if !handshakes.isEmpty {
                            self.sendBurst(handshakes)
                        }
                    } else {
                        let plan = self.driver.nextPollPlan(
                            speedKmh: self.latestSpeedKmh,
                            powerWatts: self.latestPowerWatts,
                            nowUptime: now,
                            connectedAtUptime: self.connectedAtUptime,
                            lastRealtimeUptime: self.lastRealtimeUptime,
                            lastWriteUptime: self.lastWriteUptime
                        )
                        if !plan.frames.isEmpty {
                            self.sendBurst(plan.frames)
                        }
                    }
                } else if self.session != nil,
                          case .awaitingPowerOn(_, let awaitingID) = self.state,
                          let boundID = self.lock.withLock({ self._boundPeripheralID }),
                          boundID == awaitingID,
                          let activeProfile = self.activeLinkProfile {
                    self.deferredReconnectAfterStandby = false
                    self.scheduleRandomAddressFallbackIfEligible(
                        boundID: boundID,
                        profile: activeProfile,
                        epoch: self.connectionEpoch
                    )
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
            let scanProfile = self.driver.linkProfile(
                forDeviceNameHint: self.lock.withLock { self._boundPeripheralNameHint } ?? self.driver.displayName,
                secret: self.lock.withLock { self._activeSecret }
            )
            self.broker.startScan(for: .controller, profile: scanProfile, allowDuplicates: false)
            self.processDiscoveryList(self.broker.discoveredPeripherals)
        }
    }

    public func connect(deviceID: UUID) {
        ensureBrokerDiscoveryHook()
        queue.async { [weak self] in
            guard let self else { return }
            let discoveredName = self.lookupDiscoveredNameIfPresent(for: deviceID)
            self.lock.withLock {
                self._boundPeripheralID = deviceID
                if let discoveredName {
                    self._boundPeripheralNameHint = discoveredName
                }
            }
            self.manualScanOnly = false
            self.running = true
            self.retryAttempt = 0
            self.deferredReconnectAfterStandby = false
            self.reconnectWorkItem?.cancel()
            self.reconnectWorkItem = nil
            self.teardownConnection()
            self.connectToPeripheral(
                id: deviceID,
                displayName: discoveredName ?? self.lookupDisplayName(for: deviceID),
                mode: .interactive(),
                isRandomMACFallback: false
            )
        }
    }

    public func nudgeReconnectIfNeeded() {
        queue.async { [weak self] in
            guard let self else { return }
            guard self.running, !self.manualScanOnly, !self.backgroundStandbyMode, self.session == nil, self.broker.bluetoothAvailable else {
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

    public func ingestDiscoveredPeripherals(_ peripherals: [BLEDiscoveredPeripheral]) {
        queue.async { [weak self] in
            self?.processDiscoveryList(peripherals)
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

        let (boundID, nameHint, secret) = lock.withLock {
            (_boundPeripheralID, _boundPeripheralNameHint, _activeSecret)
        }
        if let boundID {
            let displayName = nameHint ?? lookupDisplayName(for: boundID)
            connectToPeripheral(
                id: boundID,
                displayName: displayName,
                mode: .awaitPowerOn(),
                isRandomMACFallback: false
            )
            return
        }

        let probeProfile = driver.linkProfile(forDeviceNameHint: nameHint ?? driver.displayName, secret: secret)
        let systemConnected = broker.retrieveSystemConnectedPeripherals(
            serviceUUIDs: probeProfile.allCandidateServiceUUIDs
        )
        let combined = systemConnected + broker.discoveredPeripherals
        if let match = selectBestCandidate(from: combined, boundID: nil) {
            if isUnpinnedSecretBlocked(candidateID: match.id, boundID: nil, displayName: match.name) {
                emitState(.failed(reason: "已配置连接密码，请先在扫描列表手动绑定目标控制器"))
                return
            }
            emitLog("匹配到\(driver.displayName)：\(match.name)")
            connectToPeripheral(id: match.id, displayName: match.name, mode: .interactive(), isRandomMACFallback: false)
            return
        }

        emitState(.scanning)
        broker.startScan(for: .controller, profile: probeProfile, allowDuplicates: false)
    }

    private func startScanFallbackForBoundPeripheral() {
        teardownConnection()
        guard running, !backgroundStandbyMode else { return }
        let (nameHint, secret) = lock.withLock { (_boundPeripheralNameHint, _activeSecret) }
        let scanProfile = driver.linkProfile(forDeviceNameHint: nameHint ?? driver.displayName, secret: secret)
        emitState(.scanning)
        emitLog("未在系统蓝牙缓存找到已绑定设备，已切回低功耗扫描等待通电")
        broker.startScan(for: .controller, profile: scanProfile, allowDuplicates: false)
    }

    private func scheduleRandomAddressFallbackIfEligible(
        boundID: UUID,
        profile: BLELinkProfile,
        epoch: UInt64
    ) {
        cancelRandomAddressFallbackOnQueue()
        guard profile.usesRandomAddressPerBoot,
              driver.capabilities.usesRandomAddressPerBoot,
              !backgroundStandbyMode else {
            return
        }
        let nameHint = lock.withLock { _boundPeripheralNameHint }
        guard let nameHint, !nameHint.isEmpty else {
            return
        }

        let work = DispatchWorkItem { [weak self] in
            guard let self,
                  self.running,
                  !self.manualScanOnly,
                  !self.backgroundStandbyMode,
                  self.connectionEpoch == epoch,
                  !self.state.isConnected else {
                return
            }
            self.randomAddressFallbackWorkItem = nil
            self.randomAddressFallbackScanActive = true
            self.emitLog("绑定地址长时间未响应，启动同名控制器随机地址扫描兜底（\(nameHint)）…")
            self.broker.startScan(for: .controller, profile: profile, allowDuplicates: false)
            self.processDiscoveryList(self.broker.discoveredPeripherals)
        }
        randomAddressFallbackWorkItem = work
        queue.asyncAfter(deadline: .now() + randomAddressFallbackDelaySeconds, execute: work)
    }

    private func cancelRandomAddressFallbackOnQueue() {
        randomAddressFallbackWorkItem?.cancel()
        randomAddressFallbackWorkItem = nil
        if randomAddressFallbackScanActive {
            randomAddressFallbackScanActive = false
            broker.stopScan(for: .controller)
        }
    }

    private func isUnpinnedSecretBlocked(candidateID: UUID, boundID: UUID?, displayName: String) -> Bool {
        if let boundID, boundID == candidateID {
            return false
        }
        let secret = lock.withLock { _activeSecret }
        let hasSecret = !(secret?.isEmpty ?? true)
        if boundID != nil {
            let candidateProfile = driver.linkProfile(forDeviceNameHint: displayName, secret: secret)
            let requiresPinnedPreAuth = candidateProfile.preSubscribeAuthWrite?.requirePinnedPeripheralID == true
            if hasSecret || requiresPinnedPreAuth {
                emitLog("安全保护：已设置连接密码，拒绝向非绑定地址设备（\(candidateID.uuidString.prefix(8))）自动发送密码，请手动扫描重新绑定")
                return true
            }
            return false
        }
        if hasSecret {
            emitLog("安全保护：已设置连接密码，请先在扫描列表手动绑定目标控制器（\(candidateID.uuidString.prefix(8))）")
            return true
        }
        return false
    }

    private func processDiscoveryList(_ peripherals: [BLEDiscoveredPeripheral]) {
        let seekingNormalCandidate = running && !manualScanOnly && !backgroundStandbyMode && session == nil
        let seekingRandomMACFallback = running && !manualScanOnly && !backgroundStandbyMode && randomAddressFallbackScanActive && !state.isConnected
        let devCallback = lock.withLock { _onDevicesDiscovered }
        if devCallback == nil && !seekingNormalCandidate && !seekingRandomMACFallback {
            return
        }

        let sorted = peripherals.sorted { $0.rssi > $1.rssi }
        lock.withLock {
            _discoveredPeripherals = sorted
        }
        devCallback?(sorted)

        let (boundID, nameHint) = lock.withLock { (_boundPeripheralID, _boundPeripheralNameHint) }

        if seekingRandomMACFallback, let boundID, let nameHint, !nameHint.isEmpty {
            if let fallbackMatch = selectRandomMACFallbackCandidate(
                from: sorted,
                boundID: boundID,
                nameHint: nameHint
            ) {
                if fallbackMatch.id != boundID {
                    if isUnpinnedSecretBlocked(candidateID: fallbackMatch.id, boundID: boundID, displayName: fallbackMatch.name) {
                        cancelRandomAddressFallbackOnQueue()
                        return
                    }
                    emitLog("同名控制器随机地址兜底命中：\(fallbackMatch.name) (\(fallbackMatch.id.uuidString.prefix(8)))")
                    cancelRandomAddressFallbackOnQueue()
                    teardownConnection()
                    connectToPeripheral(
                        id: fallbackMatch.id,
                        displayName: fallbackMatch.name,
                        mode: .interactive(),
                        isRandomMACFallback: true
                    )
                    return
                }
            }
        }

        guard seekingNormalCandidate else { return }
        if let candidate = selectBestCandidate(from: sorted, boundID: boundID) {
            if isUnpinnedSecretBlocked(candidateID: candidate.id, boundID: boundID, displayName: candidate.name) {
                return
            }
            reconnectWorkItem?.cancel()
            reconnectWorkItem = nil
            let isRandomFallback = (boundID != nil && candidate.id != boundID)
            connectToPeripheral(
                id: candidate.id,
                displayName: candidate.name,
                mode: .interactive(),
                isRandomMACFallback: isRandomFallback
            )
        }
    }

    private func selectRandomMACFallbackCandidate(
        from peripherals: [BLEDiscoveredPeripheral],
        boundID: UUID,
        nameHint: String
    ) -> BLEDiscoveredPeripheral? {
        let normalizedHint = nameHint.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedHint.isEmpty else { return nil }

        var best: (peripheral: BLEDiscoveredPeripheral, score: Int)?
        for p in peripherals {
            if let holder = broker.leaseHolder(for: p.id), holder != .controller {
                continue
            }
            if Self.advertisesRestrictedUART(p) {
                continue
            }
            let names = [p.name, p.localName ?? ""]
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            let matchesHint = names.contains { $0.caseInsensitiveCompare(normalizedHint) == .orderedSame }
            guard matchesHint else { continue }

            let score = driver.matchConfidence(for: p, boundPeripheralID: nil)
            guard score > 0 else { continue }
            if let currentBest = best {
                if p.id == boundID && currentBest.peripheral.id != boundID {
                    best = (p, score)
                } else if score > currentBest.score || (score == currentBest.score && p.rssi > currentBest.peripheral.rssi) {
                    best = (p, score)
                }
            } else {
                best = (p, score)
            }
        }
        return best?.peripheral
    }

    private func selectBestCandidate(
        from peripherals: [BLEDiscoveredPeripheral],
        boundID: UUID?
    ) -> BLEDiscoveredPeripheral? {
        if let boundID {
            if let exact = peripherals.first(where: { p in
                guard p.id == boundID else { return false }
                let holder = broker.leaseHolder(for: p.id)
                return holder == nil || holder == .controller
            }) {
                return exact
            }
            let (nameHint, secret) = lock.withLock { (_boundPeripheralNameHint, _activeSecret) }
            let probeProfile = driver.linkProfile(forDeviceNameHint: nameHint ?? driver.displayName, secret: secret)
            if probeProfile.usesRandomAddressPerBoot,
               driver.capabilities.usesRandomAddressPerBoot,
               let nameHint, !nameHint.isEmpty {
                return selectRandomMACFallbackCandidate(from: peripherals, boundID: boundID, nameHint: nameHint)
            }
            return nil
        }

        var best: (peripheral: BLEDiscoveredPeripheral, score: Int)?
        for p in peripherals {
            if let holder = broker.leaseHolder(for: p.id), holder != .controller {
                continue
            }
            if Self.advertisesRestrictedUART(p) {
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

    private func lookupDiscoveredNameIfPresent(for id: UUID) -> String? {
        let cached = lock.withLock { _discoveredPeripherals.first(where: { $0.id == id })?.name }
        if let cached, !cached.isEmpty { return cached }
        if let disc = broker.discoveredPeripherals.first(where: { $0.id == id }), !disc.name.isEmpty {
            return disc.name
        }
        return nil
    }

    private func lookupDisplayName(for id: UUID) -> String {
        if let found = lookupDiscoveredNameIfPresent(for: id) {
            return found
        }
        if let hint = lock.withLock({ _boundPeripheralNameHint }), !hint.isEmpty {
            return hint
        }
        return driver.displayName
    }

    private func connectToPeripheral(
        id: UUID,
        displayName: String,
        mode: BLELinkConnectMode,
        isRandomMACFallback: Bool
    ) {
        guard running else { return }
        if let holder = broker.leaseHolder(for: id), holder != .controller {
            emitLog("外设 \(id.uuidString.prefix(8)) 已被 \(holder.displayName) 占用，拒绝连接")
            emitState(.failed(reason: "设备已被\(holder.displayName)占用"))
            return
        }
        guard broker.acquireLease(peripheralID: id, for: .controller) else {
            emitLog("获取控制器租约失败：\(id.uuidString.prefix(8))")
            scheduleReconnect(reason: "租约获取失败")
            return
        }

        broker.stopScan(for: .controller)
        randomAddressFallbackScanActive = false
        leasedPeripheralID = id
        connectionEpoch &+= 1
        let epoch = connectionEpoch

        let (boundID, activeSecret) = lock.withLock { (_boundPeripheralID, _activeSecret) }
        var resolvedProfile = driver.linkProfile(forDeviceNameHint: displayName, secret: activeSecret)
        if let boundID {
            resolvedProfile.pinnedPeripheralID = boundID
        }

        do {
            let newSession = try broker.openSession(
                slot: .controller,
                profile: resolvedProfile,
                permission: .readOnlyTelemetry,
                guardPolicy: driver.commandGuard
            )
            activeLinkProfile = resolvedProfile
            session = newSession
            connectAttemptInFlight = true
            hasReceivedRealtimeInSession = false
            hasSentInitialHandshake = false
            pendingRandomMACFallbackCandidate = isRandomMACFallback ? (id: id, name: displayName) : nil
            wireSessionCallbacks(newSession, peripheralID: id, epoch: epoch)

            switch mode {
            case .awaitPowerOn:
                emitState(.awaitingPowerOn(peripheralName: displayName, peripheralID: id))
                emitLog("等待 \(displayName) (\(id.uuidString.prefix(8))) 通电…")
                if let boundID, boundID == id {
                    scheduleRandomAddressFallbackIfEligible(
                        boundID: boundID,
                        profile: resolvedProfile,
                        epoch: epoch
                    )
                }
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
                        case .excludedPeripheral:
                            self.teardownConnection()
                            self.emitState(.failed(reason: error.localizedDescription))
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
            broker.releaseLease(peripheralID: id, for: .controller)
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
                    self.cancelRandomAddressFallbackOnQueue()
                    var notifyResolvedChange: (id: UUID, name: String)?
                    if let pending = self.pendingRandomMACFallbackCandidate, pending.id == id {
                        self.pendingRandomMACFallbackCandidate = nil
                        let resolvedName = name.isEmpty ? pending.name : name
                        self.lock.withLock {
                            self._boundPeripheralID = id
                            if !resolvedName.isEmpty {
                                self._boundPeripheralNameHint = resolvedName
                            }
                        }
                        notifyResolvedChange = (id, resolvedName)
                    }
                    self.lock.withLock { self._connectedDeviceID = id }
                    self.emitState(.connected(peripheralName: name, peripheralID: id))
                    if let changed = notifyResolvedChange {
                        let cb = self.lock.withLock { self._onResolvedPeripheralIDChanged }
                        cb?(changed.id, changed.name)
                    }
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
                self.emitLog("写入特征 \(charUUID) 失败: \(message)")
            }
        }

        newSession.onWriteModeFlipped = { [weak self] charUUID, newModeDescription in
            self?.queue.async { [weak self] in
                guard let self,
                      self.connectionEpoch == epoch,
                      self.running,
                      !self.backgroundStandbyMode,
                      !self.hasReceivedRealtimeInSession else { return }
                guard self.driver.supportsWriteModeAutoFlip else {
                    self.emitLog("控制器驱动已禁用写模式自动翻转重发（\(charUUID) -> \(newModeDescription)）")
                    return
                }
                let now = ProcessInfo.processInfo.systemUptime
                let minProbe = (self.driver.minimumWriteModeProbeSeconds.isFinite && self.driver.minimumWriteModeProbeSeconds > 0)
                    ? self.driver.minimumWriteModeProbeSeconds
                    : 0
                guard (now - self.connectedAtUptime) >= minProbe else {
                    self.emitLog("写入模式切换早于探测窗口 (\(String(format: "%.2f", minProbe))s)，跳过重发")
                    return
                }
                self.emitLog("控制器写入模式已切换（\(charUUID) -> \(newModeDescription)），触发握手重发…")
                self.cancelPendingFrameWorkItems()
                let driverFrames = self.driver.onWriteModeFlipped(uptime: now)
                let replayFrames = driverFrames.isEmpty ? self.driver.initialHandshakeFrames() : driverFrames
                if !replayFrames.isEmpty {
                    self.sendBurst(replayFrames)
                }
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

        let now = ProcessInfo.processInfo.systemUptime
        connectedAtUptime = now
        lastRealtimeUptime = nil
        lastWriteUptime = nil
        hasReceivedRealtimeInSession = false
        latestSpeedKmh = nil
        latestPowerWatts = nil
        frameUptimes.removeAll()

        if backgroundStandbyMode {
            hasSentInitialHandshake = false
            pollTimer?.cancel()
            pollTimer = nil
            activePollIntervalMs = 0
            watchdogTimer?.cancel()
            watchdogTimer = nil
            return
        }

        hasSentInitialHandshake = true
        let handshakes = driver.initialHandshakeFrames()
        if !handshakes.isEmpty {
            sendBurst(handshakes)
        }

        startPollLoop(intervalMs: driver.defaultPollIntervalMs)
        startWatchdogTimer()
    }

    private func sendBurst(_ frames: [ControllerOutboundFrame]) {
        guard !frames.isEmpty, !backgroundStandbyMode else { return }
        let epoch = connectionEpoch
        let now = ProcessInfo.processInfo.systemUptime
        var cumulativeMs = 0

        for frame in frames {
            if cumulativeMs == 0 {
                sendCommand(frame.data)
            } else {
                frameWorkSeq &+= 1
                let seq = frameWorkSeq
                let payload = frame.data
                let item = DispatchWorkItem { [weak self] in
                    guard let self else { return }
                    self.pendingFrameWorkItems.removeValue(forKey: seq)
                    guard self.connectionEpoch == epoch,
                          self.running,
                          !self.backgroundStandbyMode else { return }
                    self.sendCommand(payload)
                }
                pendingFrameWorkItems[seq] = item
                queue.asyncAfter(deadline: .now() + .milliseconds(cumulativeMs), execute: item)
            }
            cumulativeMs += max(0, frame.delayAfterMs)
        }

        if cumulativeMs > 0 {
            let drainEnd = now + (Double(cumulativeMs) / 1000.0)
            if drainEnd > burstDrainUntilUptime {
                burstDrainUntilUptime = drainEnd
            }
        }
    }

    private func cancelPendingFrameWorkItems() {
        for item in pendingFrameWorkItems.values {
            item.cancel()
        }
        pendingFrameWorkItems.removeAll()
        burstDrainUntilUptime = 0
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
            lastWriteUptime = ProcessInfo.processInfo.systemUptime
        } catch {
            emitLog("控制器指令发送失败: \(error.localizedDescription)")
        }
    }

    private func startPollLoop(intervalMs: Int) {
        let clamped = max(50, min(5000, intervalMs))
        if activePollIntervalMs == clamped && pollTimer != nil {
            return
        }
        pollTimer?.cancel()
        activePollIntervalMs = clamped

        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + .milliseconds(clamped), repeating: .milliseconds(clamped))
        let epoch = connectionEpoch
        timer.setEventHandler { [weak self] in
            guard let self,
                  self.connectionEpoch == epoch,
                  self.running,
                  !self.backgroundStandbyMode else { return }
            let now = ProcessInfo.processInfo.systemUptime
            guard self.pendingFrameWorkItems.isEmpty, now >= self.burstDrainUntilUptime else {
                return
            }
            let plan = self.driver.nextPollPlan(
                speedKmh: self.latestSpeedKmh,
                powerWatts: self.latestPowerWatts,
                nowUptime: now,
                connectedAtUptime: self.connectedAtUptime,
                lastRealtimeUptime: self.lastRealtimeUptime,
                lastWriteUptime: self.lastWriteUptime
            )
            if let diag = plan.diagnosticMessage, !diag.isEmpty {
                self.emitLog(diag)
            }
            if !plan.frames.isEmpty {
                self.sendBurst(plan.frames)
            }
            if let nextMs = plan.nextPollIntervalMs {
                let clampedNext = max(50, min(5000, nextMs))
                if clampedNext != self.activePollIntervalMs {
                    self.startPollLoop(intervalMs: clampedNext)
                }
            }
        }
        pollTimer = timer
        timer.resume()
    }

    private func startWatchdogTimer() {
        watchdogTimer?.cancel()
        let rawCheckMs = (watchdogTimeoutSeconds / 3.0) * 1000.0
        let safeCheckMs = rawCheckMs.isFinite ? Int(max(50.0, min(1000.0, rawCheckMs))) : 200
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + .milliseconds(safeCheckMs), repeating: .milliseconds(safeCheckMs))
        let epoch = connectionEpoch
        timer.setEventHandler { [weak self] in
            guard let self,
                  self.connectionEpoch == epoch,
                  self.running,
                  !self.backgroundStandbyMode else { return }
            let now = ProcessInfo.processInfo.systemUptime
            let extraGrace = (self.driver.extraHandshakeGraceSeconds.isFinite && self.driver.extraHandshakeGraceSeconds > 0)
                ? self.driver.extraHandshakeGraceSeconds
                : 0
            let effectiveTimeout: TimeInterval
            let referenceUptime: TimeInterval
            if self.hasReceivedRealtimeInSession, let lastRT = self.lastRealtimeUptime {
                effectiveTimeout = self.watchdogTimeoutSeconds
                referenceUptime = lastRT
            } else {
                effectiveTimeout = self.watchdogTimeoutSeconds + extraGrace
                referenceUptime = self.connectedAtUptime
            }

            if (now - referenceUptime) > effectiveTimeout {
                if !self.hasReceivedRealtimeInSession,
                   let activeSession = self.session,
                   activeSession.tryNextChannel() {
                    self.cancelPendingFrameWorkItems()
                    self.pollTimer?.cancel()
                    self.pollTimer = nil
                    self.activePollIntervalMs = 0
                    self.hasSentInitialHandshake = false
                    self.connectedAtUptime = now
                    self.lastRealtimeUptime = nil
                    self.lastWriteUptime = nil
                    self.emitLog("当前控制器通道未收到实时帧，正在尝试下一候选蓝牙通道…")
                    return
                }
                self.emitLog(String(format: "控制器实时响应超时 (%.1fs)，触发看门狗重连", effectiveTimeout))
                self.handleSessionDrop(reason: "通信超时")
            }
        }
        watchdogTimer = timer
        timer.resume()
    }

    private func handleIncomingData(_ data: Data, characteristicUUID: String) {
        guard !backgroundStandbyMode else { return }
        let nowUptime = ProcessInfo.processInfo.systemUptime
        let nowDate = Date()
        let observations = driver.ingestNotification(
            data: data,
            characteristicUUID: characteristicUUID,
            timestamp: nowDate,
            uptime: nowUptime
        )
        guard !observations.isEmpty else { return }

        let obsCallback = lock.withLock { _onObservation }
        for var obs in observations {
            let isRealtime = Self.carriesRealtimeTelemetry(obs)
            if isRealtime {
                lastRealtimeUptime = nowUptime
                hasReceivedRealtimeInSession = true
                retryAttempt = 0
            }
            if let speed = obs.speedKmh, speed.isFinite {
                latestSpeedKmh = speed
            }
            if let pwr = obs.powerWatts, pwr.isFinite {
                latestPowerWatts = pwr
            }
            if isRealtime || obs.powerEvidence != nil {
                obs.powerEvidence = enrichPowerEvidence(for: obs)
            }
            obsCallback?(obs)

            frameUptimes.append(obs.observedUptime)
            let cutoff = obs.observedUptime - 2.0
            frameUptimes.removeAll { $0 < cutoff }
            let fps = Double(frameUptimes.count) / 2.0
            let (totalValid, statsCallback) = lock.withLock { () -> (Int, (@Sendable (Double, Int) -> Void)?) in
                _frameRateHz = fps
                _validFrames += 1
                return (_validFrames, _onStatsChanged)
            }
            statsCallback?(fps, totalValid)
        }
    }

    private func enrichPowerEvidence(for obs: TelemetryObservation) -> PowerEvidence {
        let isAlwaysPowered = activeLinkProfile?.isAlwaysPowered ?? driver.linkProfile.isAlwaysPowered
        if isAlwaysPowered {
            if let existing = obs.powerEvidence, existing.tier == .motionDerived {
                return existing
            }
            let rpmActive = obs.motorRPM.map { $0 != 0 } ?? false
            let powerActive = obs.powerWatts.map { $0.isFinite && abs($0) >= 30.0 } ?? false
            let speedActive = obs.speedKmh.map { $0.isFinite && $0 >= 2.0 } ?? false
            let isActiveMotion = rpmActive || powerActive || speedActive
            return PowerEvidence(
                origin: obs.origin,
                state: isActiveMotion ? .on : .off,
                tier: .motionDerived,
                observedUptime: obs.observedUptime,
                reason: isActiveMotion ? "always_powered_motion" : "always_powered_idle"
            )
        }
        if let existing = obs.powerEvidence {
            return existing
        }
        return PowerEvidence(
            origin: obs.origin,
            state: .on,
            tier: .ignitionSwitched,
            observedUptime: obs.observedUptime,
            reason: "controller_frame"
        )
    }

    private func handleSessionDrop(reason: String) {
        let isAlwaysPowered = activeLinkProfile?.isAlwaysPowered ?? driver.linkProfile.isAlwaysPowered
        let shouldEmitOffEvidence = running && hasReceivedRealtimeInSession && !isAlwaysPowered
        teardownConnection()
        if shouldEmitOffEvidence {
            let now = ProcessInfo.processInfo.systemUptime
            let origin = TelemetryOrigin(
                domain: .controller,
                pluginID: driver.pluginID,
                displayLabel: driver.displayName
            )
            let offObs = TelemetryObservation(
                origin: origin,
                observedUptime: now,
                powerEvidence: PowerEvidence(
                    origin: origin,
                    state: .off,
                    tier: .ignitionSwitched,
                    observedUptime: now,
                    reason: "controller_disconnected"
                )
            )
            let obsCallback = lock.withLock { _onObservation }
            obsCallback?(offObs)
        }
        if running {
            if backgroundStandbyMode {
                deferredReconnectAfterStandby = true
            } else {
                scheduleReconnect(reason: reason)
            }
        }
    }

    private func teardownConnection() {
        connectionEpoch &+= 1
        connectAttemptInFlight = false
        connectTask?.cancel()
        connectTask = nil
        pollTimer?.cancel()
        pollTimer = nil
        watchdogTimer?.cancel()
        watchdogTimer = nil
        cancelRandomAddressFallbackOnQueue()
        cancelPendingFrameWorkItems()
        activePollIntervalMs = 0
        pendingRandomMACFallbackCandidate = nil

        if let s = session {
            s.onStateChanged = nil
            s.onCharacteristicsDiscovered = nil
            s.onValueReceived = nil
            s.onWriteFailure = nil
            s.onWriteModeFlipped = nil
            s.onLog = nil
            broker.invalidateSession(s, for: .controller)
        }
        session = nil
        activeLinkProfile = nil

        if let leasedID = leasedPeripheralID {
            broker.releaseLease(peripheralID: leasedID, for: .controller)
            leasedPeripheralID = nil
        }

        lock.withLock {
            _connectedDeviceID = nil
        }
        hasSentInitialHandshake = false
        hasReceivedRealtimeInSession = false
        lastRealtimeUptime = nil
        lastWriteUptime = nil
        driver.resetSession()
    }

    private func scheduleReconnect(reason: String) {
        guard running, !backgroundStandbyMode else {
            if running && backgroundStandbyMode {
                deferredReconnectAfterStandby = true
            }
            return
        }
        reconnectWorkItem?.cancel()
        retryAttempt = min(retryAttempt + 1, 5)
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
        let callback = lock.withLock { _onLog }
        if let callback {
            callback(message)
        } else {
            logger?.log(message, category: "CTRL")
        }
    }

    private static func carriesRealtimeTelemetry(_ obs: TelemetryObservation) -> Bool {
        if let v = obs.speedKmh, v.isFinite { return true }
        if obs.motorRPM != nil { return true }
        if let v = obs.busVoltageVolts, v.isFinite { return true }
        if let v = obs.powerWatts, v.isFinite { return true }
        if let v = obs.lineCurrentAmps, v.isFinite { return true }
        return false
    }

    private static func advertisesRestrictedUART(_ peripheral: BLEDiscoveredPeripheral) -> Bool {
        peripheral.advertisedServiceUUIDs.contains { raw in
            let upper = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            return upper == "6E400001" || upper.hasPrefix("6E400001-")
        }
    }

    private static func sanitizeNameHint(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    private static func sanitizeSecret(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }
}
