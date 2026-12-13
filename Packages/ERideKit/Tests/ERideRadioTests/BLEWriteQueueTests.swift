import ERideDomain
@testable import ERideRadio
import XCTest

private struct AllowAllTestGuardPolicy: CommandGuardPolicy {
    let policyID = "test.allow_all"
    func validateOutbound(_ frame: Data, permission: BLELinkPermission) -> CommandValidationResult {
        .allowed
    }
}

final class BLEWriteQueueTests: XCTestCase {
    func testMTUChunkingUsesMaxOf20AndNegotiatedMaxWriteLength() async throws {
        // Pure queue verification: 29B packet at MTU 182 -> single chunk
        var largeMTUQueue = BLEWriteQueue(maxDepth: 24)
        let frame29 = Data((0..<29).map { UInt8($0) })
        largeMTUQueue.enqueue(
            data: frame29,
            characteristicUUID: "FFF2",
            preferredMode: .withoutResponse,
            negotiatedMaxWriteLength: 182
        )
        let largeChunk = try XCTUnwrap(largeMTUQueue.nextChunk(canSendWriteWithoutResponse: true))
        XCTAssertEqual(largeChunk.chunk, frame29)
        XCTAssertTrue(largeChunk.isFinalChunkOfPacket)
        XCTAssertTrue(largeMTUQueue.isEmpty)

        // Sub-20 negotiated length clamps to max(20, negotiatedMaxWriteLength) = 20
        var smallMTUQueue = BLEWriteQueue(maxDepth: 24)
        smallMTUQueue.enqueue(
            data: frame29,
            characteristicUUID: "FFF2",
            preferredMode: .withoutResponse,
            negotiatedMaxWriteLength: 12
        )
        let chunk1 = try XCTUnwrap(smallMTUQueue.nextChunk(canSendWriteWithoutResponse: true))
        XCTAssertEqual(chunk1.chunk.count, 20)
        XCTAssertFalse(chunk1.isFinalChunkOfPacket)
        let chunk2 = try XCTUnwrap(smallMTUQueue.nextChunk(canSendWriteWithoutResponse: true))
        XCTAssertEqual(chunk2.chunk.count, 9)
        XCTAssertTrue(chunk2.isFinalChunkOfPacket)
        XCTAssertEqual(chunk1.chunk + chunk2.chunk, frame29)

        // Integration check through MockBLELinkSession
        let broker = MockBLERadioBroker()
        let peripheralID = UUID()
        broker.simulateDiscover(BLEDiscoveredPeripheral(
            id: peripheralID,
            name: "MTUDevice",
            rssi: -45,
            advertisedServiceUUIDs: ["FFF0"]
        ))
        let profile = BLELinkProfile(
            slotID: .controller,
            pluginID: "plugin.mtu",
            serviceUUIDs: ["FFF0"],
            notifyCharacteristicUUIDs: ["FFF1"],
            writeCharacteristicUUIDs: ["FFF2"]
        )
        let session = try XCTUnwrap(
            try broker.openSession(
                slot: .controller,
                profile: profile,
                permission: .whitelistedDisplayControl,
                guardPolicy: AllowAllTestGuardPolicy()
            ) as? MockBLELinkSession
        )
        session.maxWriteLength = 182
        try await session.connect(peripheralID: peripheralID)
        try session.write(frame29, to: "FFF2")
        XCTAssertEqual(session.transmittedChunks.count, 1)
        XCTAssertEqual(session.transmittedChunks[0].chunk, frame29)
    }

    func testEvictionPreservesPartialHeadPacketWhenOffsetGtZero() throws {
        var queue = BLEWriteQueue(maxDepth: 3)
        let packet1 = Data((0..<45).map { UInt8($0) })
        let packet2 = Data([0xAA, 0xBB])
        let packet3 = Data([0xCC, 0xDD])
        let packet4 = Data([0xEE, 0xFF])

        queue.enqueue(data: packet1, characteristicUUID: "FFF2", preferredMode: .withoutResponse, negotiatedMaxWriteLength: 20)
        queue.enqueue(data: packet2, characteristicUUID: "FFF2", preferredMode: .withoutResponse, negotiatedMaxWriteLength: 20)
        queue.enqueue(data: packet3, characteristicUUID: "FFF2", preferredMode: .withoutResponse, negotiatedMaxWriteLength: 20)

        // Transmit first 20 bytes of packet1 -> packets[0].offset becomes 20 (> 0)
        let firstSlice = try XCTUnwrap(queue.nextChunk(canSendWriteWithoutResponse: true))
        XCTAssertEqual(firstSlice.chunk.count, 20)
        XCTAssertEqual(queue.packets[0].offset, 20)

        // Enqueue packet4 at maxDepth=3 -> MUST preserve packets[0] and evict packets[1] (packet2)
        let (_, evictedCount) = queue.enqueue(
            data: packet4,
            characteristicUUID: "FFF2",
            preferredMode: .withoutResponse,
            negotiatedMaxWriteLength: 20
        )
        XCTAssertEqual(evictedCount, 1)
        XCTAssertEqual(queue.count, 3)
        XCTAssertEqual(queue.packets[0].data, packet1)
        XCTAssertEqual(queue.packets[0].offset, 20)
        XCTAssertEqual(queue.packets[1].data, packet3)
        XCTAssertEqual(queue.packets[2].data, packet4)

        // Remaining slices of packet1 reassemble cleanly without mid-frame corruption
        let secondSlice = try XCTUnwrap(queue.nextChunk(canSendWriteWithoutResponse: true))
        let thirdSlice = try XCTUnwrap(queue.nextChunk(canSendWriteWithoutResponse: true))
        XCTAssertEqual(firstSlice.chunk + secondSlice.chunk + thirdSlice.chunk, packet1)
    }

    func testEvictionRemovesOldestHeadPacketWhenOffsetIsZero() {
        var queue = BLEWriteQueue(maxDepth: 3)
        let packet1 = Data([0x01])
        let packet2 = Data([0x02])
        let packet3 = Data([0x03])
        let packet4 = Data([0x04])

        queue.enqueue(data: packet1, characteristicUUID: "FFF2", preferredMode: .withoutResponse, negotiatedMaxWriteLength: 20)
        queue.enqueue(data: packet2, characteristicUUID: "FFF2", preferredMode: .withoutResponse, negotiatedMaxWriteLength: 20)
        queue.enqueue(data: packet3, characteristicUUID: "FFF2", preferredMode: .withoutResponse, negotiatedMaxWriteLength: 20)

        let (_, evictedCount) = queue.enqueue(
            data: packet4,
            characteristicUUID: "FFF2",
            preferredMode: .withoutResponse,
            negotiatedMaxWriteLength: 20
        )
        XCTAssertEqual(evictedCount, 1)
        XCTAssertEqual(queue.packets.map(\.data), [packet2, packet3, packet4])
    }

    func testWithResponseGateAndBackpressure() {
        var queue = BLEWriteQueue(maxDepth: 24)
        queue.enqueue(data: Data([0x01]), characteristicUUID: "FFF2", preferredMode: .withResponse, negotiatedMaxWriteLength: 20)
        queue.enqueue(data: Data([0x02]), characteristicUUID: "FFF2", preferredMode: .withResponse, negotiatedMaxWriteLength: 20)

        XCTAssertNotNil(queue.nextChunk(canSendWriteWithoutResponse: false))
        // Blocked until didCompleteWriteWithResponse
        XCTAssertNil(queue.nextChunk(canSendWriteWithoutResponse: true))
        queue.didCompleteWriteWithResponse()
        XCTAssertNotNil(queue.nextChunk(canSendWriteWithoutResponse: true))
    }

    func testSilentWriteModeMonitorFlipsOnTimeoutAndCancelsOnInboundResponse() async throws {
        var monitor = SilentWriteModeMonitor(
            initialMode: .withoutResponse,
            supportsWithoutResponse: true,
            supportsWithResponse: true,
            timeoutSeconds: 2.5
        )

        monitor.recordWriteSent(at: 10.0)
        XCTAssertNil(monitor.evaluateTimeout(at: 12.0))
        XCTAssertEqual(monitor.evaluateTimeout(at: 12.5), .withResponse)
        XCTAssertEqual(monitor.currentMode, .withResponse)
        XCTAssertEqual(monitor.flipCount, 1)

        // Inbound response cancels unanswered timer
        monitor.recordWriteSent(at: 15.0)
        monitor.recordInboundResponse(at: 16.0)
        XCTAssertNil(monitor.evaluateTimeout(at: 25.0))
        XCTAssertEqual(monitor.currentMode, .withResponse)

        // Next unanswered write flips back to withoutResponse
        monitor.recordWriteSent(at: 30.0)
        XCTAssertEqual(monitor.evaluateTimeout(at: 32.5), .withoutResponse)
        XCTAssertEqual(monitor.flipCount, 2)

        // End-to-end check on MockBLELinkSession
        let broker = MockBLERadioBroker()
        let peripheralID = UUID()
        broker.simulateDiscover(BLEDiscoveredPeripheral(
            id: peripheralID,
            name: "FlipCtrl",
            rssi: -44,
            advertisedServiceUUIDs: ["FFF0"]
        ))
        let profile = BLELinkProfile(
            slotID: .controller,
            pluginID: "plugin.flip",
            serviceUUIDs: ["FFF0"],
            notifyCharacteristicUUIDs: ["FFF1"],
            writeCharacteristicUUIDs: ["FFF2"],
            silentWriteFlipTimeoutSeconds: 1.5
        )
        let session = try XCTUnwrap(
            try broker.openSession(
                slot: .controller,
                profile: profile,
                permission: .whitelistedDisplayControl,
                guardPolicy: AllowAllTestGuardPolicy()
            ) as? MockBLELinkSession
        )
        try await session.connect(peripheralID: peripheralID)
        XCTAssertEqual(session.currentWriteMode(for: "FFF2"), .withoutResponse)

        try session.write(Data([0x01, 0x02]), to: "FFF2")
        let flipped = session.evaluateSilentWriteTimeout(
            for: "FFF2",
            at: ProcessInfo.processInfo.systemUptime + 2.0
        )
        XCTAssertEqual(flipped, .withResponse)
        XCTAssertEqual(session.currentWriteMode(for: "FFF2"), .withResponse)
    }

    func testDataSliceWithNonZeroStartIndexDoesNotTrapInQueueOrMockSession() async throws {
        // 1. Direct BLEWriteQueue with Data.dropFirst(n) and subrange slice (startIndex > 0)
        let rawBytes = Data((0..<60).map { UInt8($0) })
        let droppedSlice = rawBytes.dropFirst(5) // startIndex == 5, count == 55
        XCTAssertGreaterThan(droppedSlice.startIndex, 0)

        var queue = BLEWriteQueue(maxDepth: 24)
        let (enqueued, _) = queue.enqueue(
            data: droppedSlice,
            characteristicUUID: "FFF2",
            preferredMode: .withoutResponse,
            negotiatedMaxWriteLength: 20
        )
        XCTAssertEqual(enqueued.data.startIndex, 0)
        XCTAssertEqual(enqueued.data, Data(droppedSlice))

        var reassembled = Data()
        while let chunk = queue.nextChunk(canSendWriteWithoutResponse: true) {
            XCTAssertEqual(chunk.chunk.startIndex, 0)
            reassembled.append(chunk.chunk)
        }
        XCTAssertEqual(reassembled, Data(droppedSlice))

        // 2. Also verify BLEOutgoingPacket directly constructed with a non-zero startIndex Data slice
        let subSlice = rawBytes[10..<37] // startIndex == 10, count == 27
        XCTAssertGreaterThan(subSlice.startIndex, 0)
        let directPacket = BLEOutgoingPacket(
            id: 99,
            data: subSlice,
            characteristicUUID: "FFF2",
            preferredMode: .withoutResponse,
            maxChunkSize: 20
        )
        XCTAssertEqual(directPacket.data.startIndex, 0)
        XCTAssertEqual(directPacket.data, Data(subSlice))

        // 3. End-to-end MockBLELinkSession.write with sliced payload and sliced auditFrame
        let broker = MockBLERadioBroker()
        let peripheralID = UUID()
        broker.simulateDiscover(BLEDiscoveredPeripheral(
            id: peripheralID,
            name: "SliceDevice",
            rssi: -43,
            advertisedServiceUUIDs: ["FFF0"]
        ))
        let profile = BLELinkProfile(
            slotID: .controller,
            pluginID: "plugin.slice",
            serviceUUIDs: ["FFF0"],
            notifyCharacteristicUUIDs: ["FFF1"],
            writeCharacteristicUUIDs: ["FFF2"]
        )
        let session = try XCTUnwrap(
            try broker.openSession(
                slot: .controller,
                profile: profile,
                permission: .whitelistedDisplayControl,
                guardPolicy: AllowAllTestGuardPolicy()
            ) as? MockBLELinkSession
        )
        session.maxWriteLength = 20
        try await session.connect(peripheralID: peripheralID)

        let payloadSlice = Data([0xAA, 0xBB, 0xCC, 0xDD, 0xEE, 0xFF]).dropFirst(2)
        let auditSlice = Data([0x01, 0x02, 0x03, 0x04]).dropFirst(1)
        XCTAssertGreaterThan(payloadSlice.startIndex, 0)
        XCTAssertGreaterThan(auditSlice.startIndex, 0)

        try session.write(payloadSlice, auditFrame: auditSlice, to: "FFF2")
        XCTAssertEqual(session.sentWriteRequests.count, 1)
        XCTAssertEqual(session.sentWriteRequests.first?.data, Data(payloadSlice))
        XCTAssertEqual(session.sentWriteRequests.first?.data.startIndex, 0)
        XCTAssertEqual(session.sentWriteRequests.first?.auditFrame, Data(auditSlice))
        XCTAssertEqual(session.sentWriteRequests.first?.auditFrame?.startIndex, 0)
        XCTAssertEqual(session.transmittedChunks.count, 1)
        XCTAssertEqual(session.transmittedChunks.first?.chunk, Data(payloadSlice))

        // Multi-chunk Data slice through MockBLELinkSession
        let longSlice = rawBytes.dropFirst(7) // 53 bytes -> 20 + 20 + 13
        try session.write(longSlice, to: "FFF2")
        let allLongChunks = session.transmittedChunks.dropFirst(1)
        let combined = allLongChunks.reduce(into: Data()) { $0.append($1.chunk) }
        XCTAssertEqual(combined, Data(longSlice))
    }

    func testBLELinkSessionTracksSilentWriteTimersPerCharacteristic() {
        let broker = BLERadioBroker()
        let profile = BLELinkProfile(
            slotID: .controller,
            pluginID: "plugin.multichar",
            serviceUUIDs: ["FFF0"],
            notifyCharacteristicUUIDs: ["FFF1"],
            writeCharacteristicUUIDs: ["FFF2", "FFF3"],
            silentWriteFlipTimeoutSeconds: 1.0
        )
        let session = BLELinkSession(
            slotID: .controller,
            profile: profile,
            permission: .whitelistedDisplayControl,
            guardPolicy: AllowAllTestGuardPolicy(),
            broker: broker,
            bleQueue: DispatchQueue(label: "com.eridekit.test.multichar")
        )

        let exp = expectation(description: "Schedule independent silent-write timers")
        broker.enqueueBarrierForTesting {
            session.writeMonitorsByChar["FFF2"] = SilentWriteModeMonitor(
                initialMode: .withoutResponse,
                supportsWithoutResponse: true,
                supportsWithResponse: true,
                timeoutSeconds: 1.0
            )
            session.writeMonitorsByChar["FFF3"] = SilentWriteModeMonitor(
                initialMode: .withoutResponse,
                supportsWithoutResponse: true,
                supportsWithResponse: true,
                timeoutSeconds: 1.0
            )
            session.scheduleSilentFlipCheckOnQueue(charKey: "FFF2", token: 0)
            session.scheduleSilentFlipCheckOnQueue(charKey: "FFF3", token: 0)

            XCTAssertEqual(Set(session.silentFlipWorkItemsByChar.keys), Set(["FFF2", "FFF3"]))
            session.cancelAllTimersOnQueue()
            XCTAssertTrue(session.silentFlipWorkItemsByChar.isEmpty)
            exp.fulfill()
        }
        wait(for: [exp], timeout: 2.0)
    }

    func testBLELinkSessionSelectsWritableWriteCharacteristicOverNonWritablePriority() {
        let discovered: [String: [String]] = [
            "FFE0": ["FFE1", "FFE2"],
            "FFF0": ["FFF1", "FFF2"]
        ]
        let preferred = ["FFE2", "FFE1", "FFF2", "FFF1"]

        // Non-writable FFE2 alongside writable FFE1 -> skips FFE2 and selects writable FFE1
        let resolvedShared = BLELinkSession.selectWriteCharacteristicUUID(
            explicit: nil,
            discoveredMap: discovered,
            writableUUIDs: ["FFE1", "FFF2"],
            preferredWriteUUIDs: preferred
        )
        XCTAssertEqual(resolvedShared, "FFE1")

        // Split board where FFE2 is writable -> selects highest-priority writable FFE2
        let resolvedSplit = BLELinkSession.selectWriteCharacteristicUUID(
            explicit: nil,
            discoveredMap: discovered,
            writableUUIDs: ["FFE2"],
            preferredWriteUUIDs: preferred
        )
        XCTAssertEqual(resolvedSplit, "FFE2")

        // Empty writable metadata falls back cleanly to priority order
        let resolvedFallback = BLELinkSession.selectWriteCharacteristicUUID(
            explicit: nil,
            discoveredMap: discovered,
            writableUUIDs: [],
            preferredWriteUUIDs: preferred
        )
        XCTAssertEqual(resolvedFallback, "FFE2")

        // Explicit UUID selection preserved
        let resolvedExplicit = BLELinkSession.selectWriteCharacteristicUUID(
            explicit: "FFF2",
            discoveredMap: discovered,
            writableUUIDs: ["FFE1", "FFF2"],
            preferredWriteUUIDs: preferred
        )
        XCTAssertEqual(resolvedExplicit, "FFF2")
    }

    func testBLELinkSessionScopesSilentWriteInboundResetByService() {
        // 1. Dual-service board (FFE0 UART + FFF0 aux): FFF1 traffic must NOT cancel FFE2's silent-write flip
        let dualServices: [String: [String]] = [
            "FFE0": ["FFE1", "FFE2"],
            "FFF0": ["FFF1", "FFF2"]
        ]
        let dualSubscribed: Set<String> = ["FFE1", "FFF1"]
        let dualMonitors = ["FFE2", "FFF2"]

        XCTAssertEqual(
            BLELinkSession.writeMonitorKeysAffectedByInbound(
                characteristicUUID: "FFF1",
                characteristicKeysByService: dualServices,
                subscribedNotifyUUIDs: dualSubscribed,
                writeMonitorKeys: dualMonitors
            ),
            ["FFF2"]
        )
        XCTAssertEqual(
            BLELinkSession.writeMonitorKeysAffectedByInbound(
                characteristicUUID: "0000FFE1-0000-1000-8000-00805F9B34FB",
                characteristicKeysByService: dualServices,
                subscribedNotifyUUIDs: dualSubscribed,
                writeMonitorKeys: dualMonitors
            ),
            ["FFE2"]
        )

        // 2. Dual-service board where auxiliary FFF0 is notify-only (no FFF2): FFF1 traffic still must NOT cancel FFE2
        let auxNotifyOnly: [String: [String]] = [
            "FFE0": ["FFE1", "FFE2"],
            "FFF0": ["FFF1"]
        ]
        XCTAssertEqual(
            BLELinkSession.writeMonitorKeysAffectedByInbound(
                characteristicUUID: "FFF1",
                characteristicKeysByService: auxNotifyOnly,
                subscribedNotifyUUIDs: ["FFE1", "FFF1"],
                writeMonitorKeys: ["FFE2"]
            ),
            []
        )

        // 3. Reversed FFE0 (FFE1 write, FFE2 notify): FFE2 inbound cancels FFE1's monitor
        let reversedFFE0: [String: [String]] = [
            "FFE0": ["FFE1", "FFE2"]
        ]
        XCTAssertEqual(
            BLELinkSession.writeMonitorKeysAffectedByInbound(
                characteristicUUID: "FFE2",
                characteristicKeysByService: reversedFFE0,
                subscribedNotifyUUIDs: ["FFE2"],
                writeMonitorKeys: ["FFE1"]
            ),
            ["FFE1"]
        )

        // 4. Split TX/RX services (FFE0 notify-only, FFE5 write-only): FFE1 inbound clears FFE9 fallback
        let splitTxRx: [String: [String]] = [
            "FFE0": ["FFE1"],
            "FFE5": ["FFE9"]
        ]
        XCTAssertEqual(
            BLELinkSession.writeMonitorKeysAffectedByInbound(
                characteristicUUID: "FFE1",
                characteristicKeysByService: splitTxRx,
                subscribedNotifyUUIDs: ["FFE1"],
                writeMonitorKeys: ["FFE9"]
            ),
            ["FFE9"]
        )

        // 5. Unknown service metadata preserves legacy fallback (clears all monitors)
        XCTAssertEqual(
            BLELinkSession.writeMonitorKeysAffectedByInbound(
                characteristicUUID: "FFE1",
                characteristicKeysByService: [:],
                subscribedNotifyUUIDs: [],
                writeMonitorKeys: ["FFE2", "FFF2"]
            ),
            ["FFE2", "FFF2"]
        )
    }

    func testBLELinkSessionResolvesDualHandleSameUUIDWithoutOverwritingAndExcludes2A05And2B29() {
        let profile = BLELinkProfile(
            slotID: .batteryBMS,
            pluginID: "plugin.bms.dual_handle",
            serviceUUIDs: ["FFE0"],
            notifyCharacteristicUUIDs: ["FFE1"],
            writeCharacteristicUUIDs: ["FFE1"]
        )

        // 1. Two distinct CBCharacteristic handles sharing UUID FFE1: [0]=write-only, [1]=notify-only
        let dualHandlesForward: [BLEGATTCharacteristicDescriptor] = [
            BLEGATTCharacteristicDescriptor(uuid: "FFE1", canWriteWithoutResponse: true, canNotify: false),
            BLEGATTCharacteristicDescriptor(uuid: "FFE1", canWrite: false, canNotify: true)
        ]
        let forwardPairs = BLELinkSession.resolveServiceEndpoints(
            serviceUUID: "FFE0",
            characteristics: dualHandlesForward,
            profile: profile
        )
        XCTAssertEqual(forwardPairs, [BLEGATTChannelEndpointIndices(writeIndex: 0, notifyIndex: 1)])

        // 2. Reversed discovery order: [0]=notify-only, [1]=write-only
        let dualHandlesReversed: [BLEGATTCharacteristicDescriptor] = [
            BLEGATTCharacteristicDescriptor(uuid: "FFE1", canWrite: false, canNotify: true),
            BLEGATTCharacteristicDescriptor(uuid: "FFE1", canWriteWithResponse: true, canNotify: false)
        ]
        let reversedPairs = BLELinkSession.resolveServiceEndpoints(
            serviceUUID: "FFE0",
            characteristics: dualHandlesReversed,
            profile: profile
        )
        XCTAssertEqual(reversedPairs, [BLEGATTChannelEndpointIndices(writeIndex: 1, notifyIndex: 0)])

        // 3. Generic fallback must NEVER pick 2A05 (Service Changed) or 2B29 (Client Features)
        let genericProfile = BLELinkProfile(
            slotID: .batteryBMS,
            pluginID: "plugin.bms.generic",
            serviceUUIDs: ["FFE0"],
            notifyCharacteristicUUIDs: ["FFE9"],
            writeCharacteristicUUIDs: ["FFE8"]
        )
        let infraOnlyChars: [BLEGATTCharacteristicDescriptor] = [
            BLEGATTCharacteristicDescriptor(uuid: "2A05", canNotify: true),
            BLEGATTCharacteristicDescriptor(uuid: "2B29", canWriteWithResponse: true)
        ]
        XCTAssertTrue(
            BLELinkSession.resolveServiceEndpoints(
                serviceUUID: "FFE0",
                characteristics: infraOnlyChars,
                profile: genericProfile
            ).isEmpty
        )

        let infraPlusRealChars: [BLEGATTCharacteristicDescriptor] = [
            BLEGATTCharacteristicDescriptor(uuid: "2A05", canNotify: true),
            BLEGATTCharacteristicDescriptor(uuid: "2B29", canWriteWithResponse: true),
            BLEGATTCharacteristicDescriptor(uuid: "FFF4", canNotify: true),
            BLEGATTCharacteristicDescriptor(uuid: "FFF5", canWriteWithoutResponse: true)
        ]
        XCTAssertEqual(
            BLELinkSession.resolveServiceEndpoints(
                serviceUUID: "FFE0",
                characteristics: infraPlusRealChars,
                profile: genericProfile
            ),
            [BLEGATTChannelEndpointIndices(writeIndex: 3, notifyIndex: 2)]
        )

        // 4. Multi-channel profile resolves primary + additional channel on same service cleanly
        let multiProfile = BLELinkProfile(
            slotID: .batteryBMS,
            pluginID: "plugin.bms.multi",
            serviceUUIDs: ["FFE0"],
            notifyCharacteristicUUIDs: ["FFE1"],
            writeCharacteristicUUIDs: ["FFE1"],
            additionalChannels: [
                BLEGATTChannel(serviceUUID: "FFE0", writeCharacteristicUUID: "FFE2", notifyCharacteristicUUID: "FFE1"),
                BLEGATTChannel(serviceUUID: "FF00", writeCharacteristicUUID: "FF02", notifyCharacteristicUUID: "FF01")
            ]
        )
        let ffe0Chars: [BLEGATTCharacteristicDescriptor] = [
            BLEGATTCharacteristicDescriptor(uuid: "FFE1", canWriteWithoutResponse: true, canNotify: true),
            BLEGATTCharacteristicDescriptor(uuid: "FFE2", canWriteWithoutResponse: true, canNotify: false)
        ]
        XCTAssertEqual(
            BLELinkSession.resolveServiceEndpoints(
                serviceUUID: "FFE0",
                characteristics: ffe0Chars,
                profile: multiProfile
            ),
            [
                BLEGATTChannelEndpointIndices(writeIndex: 0, notifyIndex: 0),
                BLEGATTChannelEndpointIndices(writeIndex: 1, notifyIndex: 0)
            ]
        )

        // 5. selectWriteCharacteristicUUID honors activeChannelWriteUUID when explicit == nil
        let selected = BLELinkSession.selectWriteCharacteristicUUID(
            explicit: nil,
            discoveredMap: ["FFE0": ["FFE1"], "FF00": ["FF01", "FF02"]],
            writableUUIDs: ["FFE1", "FF02"],
            preferredWriteUUIDs: ["FFE1", "FF02"],
            activeChannelWriteUUID: "FF02"
        )
        XCTAssertEqual(selected, "FF02")
    }
}
