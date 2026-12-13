import CoreGraphics
import ERideDomain
import Foundation

/// Real-time two-wheel navigation progression engine with off-route rerouting,
/// pure-CPU dark static map tile caching, EPSG:3857 Web Mercator lockstep projection,
/// and generation-scoped async invalidation.
@MainActor
public final class CyclingNavigationEngine: ObservableObject {
    @Published public private(set) var activeRoute: NavigationRoute?
    @Published public private(set) var hudState: NavigationHUDState?
    @Published public private(set) var statusMessage: String = "未开启导航"

    /// Optional callback notified whenever the styled map backdrop `CGImage` or its monotonic token updates.
    public var onMapBackdropUpdated: (@Sendable (CGImage?, Int) -> Void)?
    /// North-up camera mode toggle (`false` = heading-up).
    public var northUpEnabled: Bool = false
    /// Tile visual style (`.darkCockpit` for dark dashboards, `.originalDaylight` for light themes).
    public var tileStyleMode: MapTileStyleMode = .darkCockpit
    /// Enables 1024x1024 tile fetches for full-screen phone/map viewports.
    public var fullScreenMapCoverage: Bool = false

    private struct FlattenedVertex {
        let point: NavigationGeoPoint
        let cumulativeMeters: Double
        let stepIndex: Int
    }

    private let client: AmapWebServiceClient
    private let tileProcessor: DarkMapTileProcessor
    private let logger: (any RideLoggerProtocol)?
    private let secretStore: (any SecretStoreProtocol)?
    private let uptimeClock: @Sendable () -> TimeInterval

    private var flattened: [FlattenedVertex] = []
    private var stepEndCumulativeMeters: [Double] = []
    private var stepEndVertexIndex: [Int] = []
    private var currentStepIndex = 0
    private var offRouteSince: TimeInterval?
    private var lastRerouteUptime: TimeInterval = 0
    private var lastLocationWGS84: NavigationGeoPoint?
    private var lastHeadingDegrees: Double = 0
    private var lastSpeedKmh: Double = 0
    private var lastSimpleMode: Bool = false
    private var lastPublishedTileToken: Int = 0
    private var cachedDarkMapData: Data?
    private var isRerouting = false
    private var sessionGeneration: UInt64 = 0

    public init(
        client: AmapWebServiceClient = AmapWebServiceClient(),
        logger: (any RideLoggerProtocol)? = nil,
        secretStore: (any SecretStoreProtocol)? = nil,
        uptimeClock: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    ) {
        self.client = client
        self.tileProcessor = DarkMapTileProcessor(client: client, logger: logger)
        self.logger = logger
        self.secretStore = secretStore
        self.uptimeClock = uptimeClock

        self.tileProcessor.setTileUpdateHandler { [weak self] tile in
            Task { @MainActor [weak self] in
                guard let self, self.activeRoute != nil else { return }
                guard !(self.hudState?.simpleMode ?? self.lastSimpleMode) else { return }
                self.publishTileBackdrop(tile)
                if let lastLoc = self.lastLocationWGS84 {
                    self.updateLocation(
                        lastLoc,
                        headingDegrees: self.lastHeadingDegrees,
                        simpleMode: self.lastSimpleMode,
                        key: nil,
                        speedKmh: self.lastSpeedKmh
                    )
                }
            }
        }
    }

    private func resolveKey(_ explicitKey: String?) -> String? {
        if let explicitKey {
            let trimmed = explicitKey.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                logger?.registerSecret(trimmed)
                return trimmed
            }
        }
        if let resolved = client.resolveKey(nil) {
            return resolved
        }
        if let secretStore,
           case .loaded(let stored) = secretStore.loadGlobalString(
               scope: AmapWebServiceClient.defaultCredentialScope,
               key: AmapWebServiceClient.defaultCredentialKey
           ) {
            let trimmed = stored.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                logger?.registerSecret(trimmed)
                return trimmed
            }
        }
        return nil
    }

    private func publishTileBackdrop(_ tile: DarkMapTileProcessor.CachedTile?) {
        if let tile {
            if lastPublishedTileToken != tile.token {
                lastPublishedTileToken = tile.token
                onMapBackdropUpdated?(tile.image, tile.token)
            }
        } else if lastPublishedTileToken != 0 {
            lastPublishedTileToken = 0
            onMapBackdropUpdated?(nil, 0)
        }
    }

    private func rebuildFlattenedRoute(_ route: NavigationRoute) {
        flattened.removeAll(keepingCapacity: true)
        stepEndCumulativeMeters.removeAll(keepingCapacity: true)
        stepEndVertexIndex.removeAll(keepingCapacity: true)

        var cum = 0.0
        for (stepIdx, step) in route.steps.enumerated() {
            for pt in step.polyline {
                guard pt.latitude.isFinite, pt.longitude.isFinite else { continue }
                if let prev = flattened.last {
                    let seg = GeoCoordMath.haversineMeters(prev.point, pt)
                    if !seg.isFinite || seg < 0.25 {
                        continue
                    }
                    cum += seg
                }
                flattened.append(FlattenedVertex(point: pt, cumulativeMeters: cum, stepIndex: stepIdx))
            }
            stepEndCumulativeMeters.append(cum)
            stepEndVertexIndex.append(max(0, flattened.count - 1))
        }
    }

    public func startNavigation(
        originWGS84: NavigationGeoPoint,
        destination: NavigationPOI,
        mode: NavigationTravelMode,
        simpleMode: Bool,
        key: String? = nil
    ) async throws {
        sessionGeneration &+= 1
        let expectedGen = sessionGeneration
        statusMessage = "正在规划\(mode.displayName)路线…"
        let resolvedKey = resolveKey(key)
        let route = try await client.planRoute(originWGS84: originWGS84, destination: destination, mode: mode, key: resolvedKey)
        guard sessionGeneration == expectedGen else { return }

        activeRoute = route
        rebuildFlattenedRoute(route)
        currentStepIndex = 0
        offRouteSince = nil
        lastRerouteUptime = 0
        lastLocationWGS84 = originWGS84
        lastHeadingDegrees = 0
        lastSpeedKmh = 0
        lastSimpleMode = simpleMode
        cachedDarkMapData = nil
        isRerouting = false
        statusMessage = "导航中：\(destination.name)"
        let safeDistMeters = route.totalDistanceMeters.isFinite
            ? Int(max(0.0, min(999_999_999.0, route.totalDistanceMeters)))
            : 0
        logger?.log("高德骑行导航已开始 -> \(destination.name)（\(safeDistMeters)m）", category: "NAV")
        updateLocation(originWGS84, headingDegrees: 0, simpleMode: simpleMode, key: resolvedKey)
    }

    public func stopNavigation() {
        sessionGeneration &+= 1
        activeRoute = nil
        hudState = nil
        flattened.removeAll()
        stepEndCumulativeMeters.removeAll()
        stepEndVertexIndex.removeAll()
        currentStepIndex = 0
        offRouteSince = nil
        lastLocationWGS84 = nil
        cachedDarkMapData = nil
        isRerouting = false
        tileProcessor.clearCache()
        publishTileBackdrop(nil)
        statusMessage = "已结束导航"
        logger?.log("骑行导航已结束", category: "NAV")
    }

    public func setSimpleMode(_ simple: Bool) {
        lastSimpleMode = simple
        hudState?.simpleMode = simple
        if simple {
            hudState?.darkMapImageData = nil
            hudState?.hasMapBackdrop = false
            hudState?.mapBackdropToken = 0
            publishTileBackdrop(nil)
        } else {
            hudState?.darkMapImageData = cachedDarkMapData
        }
    }

    public func updateLocation(
        _ originWGS84: NavigationGeoPoint,
        headingDegrees: Double,
        simpleMode: Bool,
        key: String? = nil,
        speedKmh: Double = 0.0
    ) {
        guard let route = activeRoute, !route.steps.isEmpty else { return }
        let now = uptimeClock()
        lastSimpleMode = simpleMode
        lastSpeedKmh = speedKmh.isFinite ? max(0.0, speedKmh) : 0.0

        let hasFiniteLocation = originWGS84.latitude.isFinite && originWGS84.longitude.isFinite
        let hasFiniteHeading = headingDegrees.isFinite
        let userGCJ = hasFiniteLocation ? CoordinateTransform.wgs84ToGCJ02(originWGS84) : NavigationGeoPoint(latitude: .nan, longitude: .nan)

        if hasFiniteLocation && hasFiniteHeading {
            lastLocationWGS84 = originWGS84
            lastHeadingDegrees = headingDegrees
        }

        let distToDest = hasFiniteLocation ? userGCJ.distanceMeters(to: route.destination.location) : .nan
        if distToDest.isFinite && distToDest < 25 {
            publishTileBackdrop(nil)
            hudState = NavigationHUDState(
                status: .arrived,
                travelMode: route.travelMode,
                simpleMode: simpleMode,
                destinationName: route.destination.name,
                maneuver: .destination,
                nextRoadName: route.destination.name,
                instruction: "已到达目的地附近",
                distanceToManeuverMeters: 0,
                remainingDistanceMeters: 0,
                remainingDurationSeconds: 0,
                headingDegrees: hasFiniteHeading ? headingDegrees : 0,
                projectedRoutePoints: [],
                isRerouting: false,
                darkMapImageData: nil,
                upcomingPoints: [],
                passedPoints: [],
                hasMapBackdrop: false,
                mapHeadingDeg: hasFiniteHeading ? GeoCoordMath.normalizeDegrees(headingDegrees) : 0,
                riderHeadingDeg: hasFiniteHeading ? GeoCoordMath.normalizeDegrees(headingDegrees) : 0,
                isNorthUp: northUpEnabled,
                routeProgress: 1.0,
                offRouteMeters: 0.0
            )
            statusMessage = "已到达：\(route.destination.name)"
            return
        }

        var bestStep = currentStepIndex
        var bestDist = Double.greatestFiniteMagnitude
        if hasFiniteLocation && userGCJ.latitude.isFinite && userGCJ.longitude.isFinite {
            let upper = min(route.steps.count - 1, currentStepIndex + 2)
            for sIdx in currentStepIndex...upper {
                for pt in route.steps[sIdx].polyline {
                    let d = userGCJ.distanceMeters(to: pt)
                    if d.isFinite && d < bestDist {
                        bestDist = d
                        bestStep = sIdx
                    }
                }
            }
        }
        currentStepIndex = bestStep

        let resolvedKey = resolveKey(key)
        let validGCJ = hasFiniteLocation && userGCJ.latitude.isFinite && userGCJ.longitude.isFinite
        if validGCJ && bestDist > 65 {
            if offRouteSince == nil { offRouteSince = now }
            if let since = offRouteSince,
               (now - since) >= 4.0,
               (now - lastRerouteUptime) >= 15.0,
               !isRerouting,
               let activeKey = resolvedKey {
                triggerReroute(from: originWGS84, route: route, simpleMode: simpleMode, key: activeKey)
            }
        } else {
            offRouteSince = nil
        }

        let step = route.steps[currentStepIndex]
        let stepEnd = step.polyline.last ?? route.destination.location
        let rawManeuverDist = validGCJ ? userGCJ.distanceMeters(to: stepEnd) : .nan
        let distToManeuver = rawManeuverDist.isFinite ? rawManeuverDist : step.distanceMeters

        var remDist = distToManeuver
        var remDur = max(5, distToManeuver / 5.5)
        if currentStepIndex + 1 < route.steps.count {
            for s in route.steps[(currentStepIndex + 1)...] {
                remDist += s.distanceMeters
                remDur += s.durationSeconds
            }
        }
        let totalLen = max(1.0, route.totalDistanceMeters)
        let routeProgress = min(1.0, max(0.0, 1.0 - remDist / totalLen))

        let nextStep = (currentStepIndex + 1 < route.steps.count) ? route.steps[currentStepIndex + 1] : step
        let projected = projectUpcomingPolyline(userGCJ: userGCJ, headingDegrees: headingDegrees, route: route, startStep: currentStepIndex)

        var activeTile: DarkMapTileProcessor.CachedTile? = nil
        if !simpleMode, validGCJ, hasFiniteHeading, let activeKey = resolvedKey {
            activeTile = tileProcessor.resolveTile(
                for: userGCJ,
                apiKey: activeKey,
                enabled: true,
                uptime: now,
                styleMode: tileStyleMode,
                fullScreenCoverage: fullScreenMapCoverage
            )
            if let activeTile {
                publishTileBackdrop(activeTile)
            }
        } else if simpleMode {
            publishTileBackdrop(nil)
        }

        // Exact EPSG:3857 Mercator lockstep projection for tile + vector polylines
        let riderHeading = hasFiniteHeading ? GeoCoordMath.normalizeDegrees(headingDegrees) : 0.0
        let cameraHeading = northUpEnabled ? 0.0 : riderHeading
        let targetMpp = Self.selectHudMetersPerPx(speedKmh: lastSpeedKmh, distToTurnMeters: distToManeuver)

        var upcomingPts: [ProjectedRoutePoint] = []
        var passedPts: [ProjectedRoutePoint] = []
        var hasTurnPt = false
        var turnPt = ProjectedRoutePoint(x: 0, y: 0)
        var hasDestPt = false
        var destPt = ProjectedRoutePoint(x: 0, y: 0)
        var tileProj = MercatorTileProjection.none
        var effectiveMpp = targetMpp

        if validGCJ && hasFiniteHeading {
            let projZoom = activeTile?.cell.zoom ?? DarkMapTileProcessor.tileZoom
            let tileMpp = GeoCoordMath.metersPerPixel(latitude: userGCJ.latitude, zoom: projZoom)
            let effectiveScale = min(2.2, max(0.65, tileMpp / max(0.5, targetMpp)))
            effectiveMpp = tileMpp / effectiveScale
            let cameraWorld = GeoCoordMath.latLngToWorldPx(userGCJ, zoom: projZoom)

            let split = projectMercatorPolylines(
                userGCJ: userGCJ,
                cameraWorld: cameraWorld,
                projZoom: projZoom,
                effectiveScale: effectiveScale,
                cameraHeadingDeg: cameraHeading,
                effectiveMetersPerPx: effectiveMpp
            )
            passedPts = split.passed
            upcomingPts = split.upcoming

            let boundX = fullScreenMapCoverage ? 460.0 : 135.0
            let boundY = fullScreenMapCoverage ? 420.0 : 185.0
            if stepEnd.latitude.isFinite && stepEnd.longitude.isFinite {
                turnPt = GeoCoordMath.projectMercatorPoint(
                    stepEnd,
                    cameraWorld: cameraWorld,
                    projZoom: projZoom,
                    effectiveScale: effectiveScale,
                    cameraHeadingDeg: cameraHeading
                )
                hasTurnPt = abs(turnPt.x) <= boundX && abs(turnPt.y) <= boundY
            }
            if route.destination.location.latitude.isFinite && route.destination.location.longitude.isFinite {
                destPt = GeoCoordMath.projectMercatorPoint(
                    route.destination.location,
                    cameraWorld: cameraWorld,
                    projZoom: projZoom,
                    effectiveScale: effectiveScale,
                    cameraHeadingDeg: cameraHeading
                )
                hasDestPt = abs(destPt.x) <= boundX && abs(destPt.y) <= boundY
            }

            if !simpleMode, let alignment = activeTile?.alignment {
                tileProj = Self.computeTileProjection(
                    cameraWorld: cameraWorld,
                    effectiveScale: effectiveScale,
                    tileAlignment: alignment
                )
            }
        }

        hudState = NavigationHUDState(
            status: isRerouting ? .rerouting : .navigating,
            travelMode: route.travelMode,
            simpleMode: simpleMode,
            destinationName: route.destination.name,
            maneuver: nextStep.maneuver,
            nextRoadName: nextStep.roadName.isEmpty ? step.roadName : nextStep.roadName,
            instruction: step.instruction,
            distanceToManeuverMeters: distToManeuver,
            remainingDistanceMeters: remDist,
            remainingDurationSeconds: remDur,
            headingDegrees: riderHeading,
            projectedRoutePoints: projected,
            isRerouting: isRerouting,
            darkMapImageData: simpleMode ? nil : cachedDarkMapData,
            upcomingPoints: upcomingPts,
            passedPoints: passedPts,
            hasMapBackdrop: tileProj.hasTile,
            mapBackdropOffsetX: tileProj.offsetX,
            mapBackdropOffsetY: tileProj.offsetY,
            mapBackdropScale: tileProj.scale,
            mapBackdropTilePx: tileProj.tilePx,
            mapBackdropToken: tileProj.token,
            mapHeadingDeg: cameraHeading,
            riderHeadingDeg: riderHeading,
            isNorthUp: northUpEnabled,
            mapScaleMetersPerPx: effectiveMpp,
            hasNextTurnPoint: hasTurnPt,
            nextTurnX: turnPt.x,
            nextTurnY: turnPt.y,
            hasDestPoint: hasDestPt,
            destX: destPt.x,
            destY: destPt.y,
            routeProgress: routeProgress,
            offRouteMeters: bestDist.isFinite ? bestDist : 0.0,
            isDemoRoute: false
        )
    }

    // MARK: - Mercator Tile Lockstep Helpers (Public for deterministic unit tests)

    public struct MercatorTileProjection: Equatable, Sendable {
        public let hasTile: Bool
        public let offsetX: Double
        public let offsetY: Double
        public let scale: Double
        public let tilePx: Double
        public let token: Int

        public static let none = MercatorTileProjection(
            hasTile: false,
            offsetX: 0.0,
            offsetY: 0.0,
            scale: 1.0,
            tilePx: 512.0,
            token: 0
        )
    }

    nonisolated public static func selectHudMetersPerPx(speedKmh: Double, distToTurnMeters: Double) -> Double {
        if distToTurnMeters > 0.0 && distToTurnMeters < 110.0 {
            return 1.25
        }
        if speedKmh >= 65.0 { return 2.65 }
        if speedKmh >= 42.0 { return 2.30 }
        if speedKmh >= 24.0 { return 1.80 }
        return 1.45
    }

    nonisolated public static func computeTileProjection(
        cameraWorld: GeoCoordMath.MercatorPixel,
        effectiveScale: Double,
        tileAlignment: NavigationTileAlignment?
    ) -> MercatorTileProjection {
        guard let tile = tileAlignment else { return .none }
        let safeTilePx = Double(max(256, tile.tileSizePx))
        let halfTilePx = safeTilePx * 0.5
        let offX = cameraWorld.x - tile.centerWorldPx.x
        let offY = cameraWorld.y - tile.centerWorldPx.y
        let maxReachSrcPx = (safeTilePx >= 900.0 ? 340.0 : 198.0) / max(0.65, effectiveScale)
        let maxAllowedOffset = max(96.0, halfTilePx - maxReachSrcPx * 0.55)
        if abs(offX) > maxAllowedOffset || abs(offY) > maxAllowedOffset {
            return MercatorTileProjection(hasTile: false, offsetX: 0.0, offsetY: 0.0, scale: 1.0, tilePx: safeTilePx, token: 0)
        }
        return MercatorTileProjection(
            hasTile: true,
            offsetX: offX,
            offsetY: offY,
            scale: effectiveScale,
            tilePx: safeTilePx,
            token: tile.token
        )
    }

    /// Demo preview route generator for offline ThemeGallery & PreviewCLI navigation showcases.
    nonisolated public static func makeDemoHUDState(
        elapsedSec: Double,
        speedKmh: Double,
        headingDegrees: Double,
        simpleMode: Bool = false
    ) -> NavigationHUDState {
        let cycleSec = 42.0
        let rawPhase = elapsedSec.truncatingRemainder(dividingBy: cycleSec)
        let normPhase = rawPhase < 0 ? rawPhase + cycleSec : rawPhase
        let turnDist = max(18.0, 420.0 * (1.0 - normPhase / cycleSec))
        let remDist = max(320.0, 3_420.0 - normPhase * 18.0)
        let remDur = max(75.0, remDist / max(3.5, speedKmh / 3.6))
        let progress = min(0.92, max(0.18, 1.0 - remDist / 4_800.0))

        let rawLeg = Int(floor(elapsedSec / cycleSec)) % 3
        let legIndex = rawLeg < 0 ? rawLeg + 3 : rawLeg
        let maneuver: NavigationManeuverKind
        let roadName: String
        let turnDir: Double
        switch legIndex {
        case 0:
            maneuver = .turnLeft
            roadName = "望京街"
            turnDir = -1.0
        case 1:
            maneuver = .turnRight
            roadName = "阜通东大街"
            turnDir = 1.0
        default:
            maneuver = .slightRight
            roadName = "滨河骑行道"
            turnDir = 0.55
        }

        let mPerPx = 1.65
        let turnY = -min(108.0, max(20.0, turnDist / mPerPx))
        let passed: [ProjectedRoutePoint] = [
            ProjectedRoutePoint(x: 0.0, y: 58.0),
            ProjectedRoutePoint(x: 0.0, y: 28.0),
            ProjectedRoutePoint(x: 0.0, y: 0.0)
        ]
        var upcoming: [ProjectedRoutePoint] = [
            ProjectedRoutePoint(x: 0.0, y: 0.0),
            ProjectedRoutePoint(x: 0.0, y: turnY * 0.5),
            ProjectedRoutePoint(x: 0.0, y: turnY)
        ]
        if abs(turnDir) > 0.7 {
            upcoming.append(ProjectedRoutePoint(x: turnDir * 24.0, y: turnY - 6.0))
            upcoming.append(ProjectedRoutePoint(x: turnDir * 68.0, y: turnY - 8.0))
            upcoming.append(ProjectedRoutePoint(x: turnDir * 98.0, y: turnY - 22.0))
        } else {
            upcoming.append(ProjectedRoutePoint(x: turnDir * 28.0, y: turnY - 26.0))
            upcoming.append(ProjectedRoutePoint(x: turnDir * 56.0, y: turnY - 62.0))
        }

        let normHead = GeoCoordMath.normalizeDegrees(headingDegrees)
        return NavigationHUDState(
            status: .navigating,
            travelMode: .ebike,
            simpleMode: simpleMode,
            destinationName: "奥林匹克森林公园",
            maneuver: maneuver,
            nextRoadName: roadName,
            instruction: "前方\(Int(turnDist.rounded()))米\(maneuver.title)进入\(roadName)",
            distanceToManeuverMeters: turnDist,
            remainingDistanceMeters: remDist,
            remainingDurationSeconds: remDur,
            headingDegrees: normHead,
            projectedRoutePoints: [
                ProjectedRoutePoint(x: 0.0, y: -0.5),
                ProjectedRoutePoint(x: 0.0, y: 0.35),
                ProjectedRoutePoint(x: turnDir * 0.55, y: 0.45)
            ],
            isRerouting: false,
            darkMapImageData: nil,
            upcomingPoints: upcoming,
            passedPoints: passed,
            hasMapBackdrop: false,
            mapHeadingDeg: normHead,
            riderHeadingDeg: normHead,
            isNorthUp: false,
            mapScaleMetersPerPx: mPerPx,
            hasNextTurnPoint: true,
            nextTurnX: 0.0,
            nextTurnY: turnY,
            hasDestPoint: false,
            destX: 0.0,
            destY: 0.0,
            routeProgress: progress,
            offRouteMeters: 0.0,
            isDemoRoute: true
        )
    }

    // MARK: - Internal Helpers

    private func triggerReroute(from originWGS84: NavigationGeoPoint, route: NavigationRoute, simpleMode: Bool, key: String) {
        isRerouting = true
        lastRerouteUptime = uptimeClock()
        statusMessage = "偏航重算中…"
        logger?.log("检测到偏航，自动重新规划路线…", category: "NAV")
        let expectedGen = sessionGeneration
        Task { [weak self] in
            guard let self else { return }
            let newRoute = try? await self.client.planRoute(originWGS84: originWGS84, destination: route.destination, mode: route.travelMode, key: key)
            guard self.sessionGeneration == expectedGen else { return }
            self.isRerouting = false
            if let newRoute {
                self.activeRoute = newRoute
                self.rebuildFlattenedRoute(newRoute)
                self.currentStepIndex = 0
                self.offRouteSince = nil
                self.statusMessage = "已重算：\(route.destination.name)"
                self.logger?.log("偏航重算成功", category: "NAV")
                self.updateLocation(originWGS84, headingDegrees: self.hudState?.headingDegrees ?? 0, simpleMode: simpleMode, key: key)
            }
        }
    }

    private func projectMercatorPolylines(
        userGCJ: NavigationGeoPoint,
        cameraWorld: GeoCoordMath.MercatorPixel,
        projZoom: Int,
        effectiveScale: Double,
        cameraHeadingDeg: Double,
        effectiveMetersPerPx: Double
    ) -> (passed: [ProjectedRoutePoint], upcoming: [ProjectedRoutePoint]) {
        guard !flattened.isEmpty else { return ([], []) }

        var bestIdx = 0
        var bestDist = Double.greatestFiniteMagnitude
        var bestProj = flattened[0].point
        if flattened.count >= 2 {
            for i in 0..<(flattened.count - 1) {
                let res = GeoCoordMath.projectPointToSegment(p: userGCJ, a: flattened[i].point, b: flattened[i + 1].point)
                if res.crossTrackMeters < bestDist {
                    bestDist = res.crossTrackMeters
                    bestIdx = i
                    bestProj = res.projectedPoint
                }
            }
        }

        let backLimitMeters = 180.0
        let aheadLimitMeters = max(560.0, effectiveMetersPerPx * 340.0)
        let baseCum = flattened[bestIdx].cumulativeMeters

        let splitPt = GeoCoordMath.projectMercatorPoint(
            bestProj,
            cameraWorld: cameraWorld,
            projZoom: projZoom,
            effectiveScale: effectiveScale,
            cameraHeadingDeg: cameraHeadingDeg
        )

        var passed: [ProjectedRoutePoint] = []
        passed.reserveCapacity(18)
        var backIdx = bestIdx
        while backIdx > 0 && (baseCum - flattened[backIdx].cumulativeMeters) < backLimitMeters {
            backIdx -= 1
        }
        for i in backIdx...bestIdx {
            let p = GeoCoordMath.projectMercatorPoint(
                flattened[i].point,
                cameraWorld: cameraWorld,
                projZoom: projZoom,
                effectiveScale: effectiveScale,
                cameraHeadingDeg: cameraHeadingDeg
            )
            if let last = passed.last {
                let d2 = (p.x - last.x) * (p.x - last.x) + (p.y - last.y) * (p.y - last.y)
                if d2 < 9.0 && i < bestIdx { continue }
            }
            passed.append(p)
        }
        passed.append(splitPt)

        var upcoming: [ProjectedRoutePoint] = [splitPt]
        upcoming.reserveCapacity(64)
        var idx = min(bestIdx + 1, flattened.count - 1)
        while idx < flattened.count {
            let p = GeoCoordMath.projectMercatorPoint(
                flattened[idx].point,
                cameraWorld: cameraWorld,
                projZoom: projZoom,
                effectiveScale: effectiveScale,
                cameraHeadingDeg: cameraHeadingDeg
            )
            if let last = upcoming.last {
                let d2 = (p.x - last.x) * (p.x - last.x) + (p.y - last.y) * (p.y - last.y)
                if d2 < 6.0 && idx < flattened.count - 1 {
                    idx += 1
                    continue
                }
            }
            upcoming.append(p)
            if (flattened[idx].cumulativeMeters - baseCum) > aheadLimitMeters || upcoming.count >= 96 {
                break
            }
            idx += 1
        }
        return (passed, upcoming)
    }

    private func projectUpcomingPolyline(
        userGCJ: NavigationGeoPoint,
        headingDegrees: Double,
        route: NavigationRoute,
        startStep: Int
    ) -> [ProjectedRoutePoint] {
        guard userGCJ.latitude.isFinite,
              userGCJ.longitude.isFinite,
              headingDegrees.isFinite else {
            return []
        }

        let headingRad = headingDegrees * .pi / 180.0
        let metersPerDegLat = 111_320.0
        let metersPerDegLon = 111_320.0 * cos(userGCJ.latitude * .pi / 180.0)
        guard metersPerDegLon.isFinite else { return [] }
        let viewRadiusMeters = 220.0

        var out: [ProjectedRoutePoint] = []
        let endStep = min(route.steps.count - 1, startStep + 3)
        guard startStep >= 0, startStep <= endStep else { return [] }
        for idx in startStep...endStep {
            for pt in route.steps[idx].polyline {
                guard pt.latitude.isFinite, pt.longitude.isFinite else { continue }
                let east = (pt.longitude - userGCJ.longitude) * metersPerDegLon
                let north = (pt.latitude - userGCJ.latitude) * metersPerDegLat
                let forward = north * cos(headingRad) + east * sin(headingRad)
                let right = east * cos(headingRad) - north * sin(headingRad)
                guard forward.isFinite, right.isFinite else { continue }
                if forward < -60 || forward > 350 { continue }
                let nx = max(-1.0, min(1.0, right / viewRadiusMeters))
                let ny = max(-1.0, min(1.0, (forward - 40.0) / viewRadiusMeters))
                guard nx.isFinite, ny.isFinite else { continue }
                out.append(ProjectedRoutePoint(x: nx, y: ny))
                if out.count >= 28 { return out }
            }
        }
        return out
    }
}
