import ERideDomain
import Foundation

/// Pure-math geographic coordinate & Web Mercator (EPSG:3857) helpers for two-wheel navigation.
public enum GeoCoordMath {
    private static let earthRadiusMeters = 6_378_137.0

    public struct ProjectedSegmentResult: Equatable, Sendable {
        public let projectedPoint: NavigationGeoPoint
        public let crossTrackMeters: Double
        public let alongFraction: Double

        public init(projectedPoint: NavigationGeoPoint, crossTrackMeters: Double, alongFraction: Double) {
            self.projectedPoint = projectedPoint
            self.crossTrackMeters = crossTrackMeters
            self.alongFraction = alongFraction
        }
    }

    public struct MercatorPixel: Equatable, Hashable, Sendable {
        public let x: Double
        public let y: Double

        public init(x: Double, y: Double) {
            self.x = x
            self.y = y
        }
    }

    public struct QuantizedTileCell: Equatable, Hashable, Sendable {
        public let zoom: Int
        public let gridX: Int
        public let gridY: Int
        public let center: NavigationGeoPoint
        public let centerWorldPx: MercatorPixel

        public var cacheKey: String {
            "\(zoom)_\(gridX)_\(gridY)"
        }

        public init(
            zoom: Int,
            gridX: Int,
            gridY: Int,
            center: NavigationGeoPoint,
            centerWorldPx: MercatorPixel
        ) {
            self.zoom = zoom
            self.gridX = gridX
            self.gridY = gridY
            self.center = center
            self.centerWorldPx = centerWorldPx
        }
    }

    /// Spherical Haversine distance in meters between two coordinates (WGS-84 equatorial radius).
    public static func haversineMeters(_ a: NavigationGeoPoint, _ b: NavigationGeoPoint) -> Double {
        guard a.latitude.isFinite, a.longitude.isFinite,
              b.latitude.isFinite, b.longitude.isFinite else {
            return .nan
        }
        let lat1 = a.latitude * .pi / 180.0
        let lat2 = b.latitude * .pi / 180.0
        let dLat = (b.latitude - a.latitude) * .pi / 180.0
        let dLng = (b.longitude - a.longitude) * .pi / 180.0
        let sLat = sin(dLat * 0.5)
        let sLng = sin(dLng * 0.5)
        let h = sLat * sLat + cos(lat1) * cos(lat2) * sLng * sLng
        return 2.0 * earthRadiusMeters * asin(min(1.0, sqrt(max(0.0, h))))
    }

    /// Initial compass bearing in degrees [0, 360), where 0 = North, 90 = East.
    public static func initialBearingDeg(from a: NavigationGeoPoint, to b: NavigationGeoPoint) -> Double {
        guard a.latitude.isFinite, a.longitude.isFinite,
              b.latitude.isFinite, b.longitude.isFinite else {
            return 0.0
        }
        let lat1 = a.latitude * .pi / 180.0
        let lat2 = b.latitude * .pi / 180.0
        let dLng = (b.longitude - a.longitude) * .pi / 180.0
        let y = sin(dLng) * cos(lat2)
        let x = cos(lat1) * sin(lat2) - sin(lat1) * cos(lat2) * cos(dLng)
        let deg = atan2(y, x) * 180.0 / .pi
        return normalizeDegrees(deg)
    }

    public static func normalizeDegrees(_ deg: Double) -> Double {
        guard deg.isFinite else { return 0.0 }
        let r = deg.truncatingRemainder(dividingBy: 360.0)
        return r < 0.0 ? r + 360.0 : r
    }

    /// Shortest signed angular delta (target - current) in (-180, +180].
    public static func shortestAngleDeltaDeg(from current: Double, to target: Double) -> Double {
        var delta = normalizeDegrees(target) - normalizeDegrees(current)
        if delta > 180.0 { delta -= 360.0 }
        if delta <= -180.0 { delta += 360.0 }
        return delta
    }

    /// Shortest signed longitude delta (to - from) in (-180, +180].
    public static func shortestLngDeltaDeg(from: Double, to: Double) -> Double {
        guard from.isFinite, to.isFinite else { return 0.0 }
        var delta = (to - from).truncatingRemainder(dividingBy: 360.0)
        if delta > 180.0 { delta -= 360.0 }
        if delta <= -180.0 { delta += 360.0 }
        return delta
    }

    /// Projects point `p` onto segment `a -> b` in local tangent-plane meters.
    public static func projectPointToSegment(
        p: NavigationGeoPoint,
        a: NavigationGeoPoint,
        b: NavigationGeoPoint
    ) -> ProjectedSegmentResult {
        let refLatRad = ((a.latitude + b.latitude) * 0.5) * .pi / 180.0
        let mPerDegLat = 111_132.92
        let mPerDegLng = max(1.0, 111_319.49 * cos(refLatRad))

        let dLngAB = shortestLngDeltaDeg(from: a.longitude, to: b.longitude)
        let dLngAP = shortestLngDeltaDeg(from: a.longitude, to: p.longitude)
        let bx = dLngAB * mPerDegLng
        let by = (b.latitude - a.latitude) * mPerDegLat
        let px = dLngAP * mPerDegLng
        let py = (p.latitude - a.latitude) * mPerDegLat

        let abLenSq = bx * bx + by * by
        let t: Double
        if abLenSq < 1e-6 {
            t = 0.0
        } else {
            t = min(1.0, max(0.0, (px * bx + py * by) / abLenSq))
        }
        let dx = px - bx * t
        let dy = py - by * t
        let dist = sqrt(dx * dx + dy * dy)
        var projLng = a.longitude + dLngAB * t
        if projLng > 180.0 { projLng -= 360.0 }
        if projLng < -180.0 { projLng += 360.0 }
        let projPoint = NavigationGeoPoint(
            latitude: a.latitude + (b.latitude - a.latitude) * t,
            longitude: projLng
        )
        return ProjectedSegmentResult(
            projectedPoint: projPoint,
            crossTrackMeters: dist,
            alongFraction: t
        )
    }

    /// Exact Web Mercator (EPSG:3857) world pixel coordinates at integer zoom level (`256 * 2^zoom` world size).
    public static func latLngToWorldPx(_ point: NavigationGeoPoint, zoom: Int) -> MercatorPixel {
        let safeLat = point.latitude.isFinite ? point.latitude : 0.0
        let safeLng = point.longitude.isFinite ? point.longitude : 0.0
        let clampedLat = min(max(safeLat, -85.05112878), 85.05112878)
        let clampedZoom = min(max(zoom, 0), 22)
        let worldSize = 256.0 * pow(2.0, Double(clampedZoom))
        let x = (safeLng + 180.0) / 360.0 * worldSize
        let sinLat = sin(clampedLat * .pi / 180.0)
        let y = (0.5 - log((1.0 + sinLat) / (1.0 - sinLat)) / (4.0 * .pi)) * worldSize
        return MercatorPixel(x: x, y: y)
    }

    /// Inverse Web Mercator world pixel -> lat/lng.
    public static func worldPxToLatLng(_ px: MercatorPixel, zoom: Int) -> NavigationGeoPoint {
        let clampedZoom = min(max(zoom, 0), 22)
        let worldSize = 256.0 * pow(2.0, Double(clampedZoom))
        let lng = px.x / worldSize * 360.0 - 180.0
        let n = .pi - 2.0 * .pi * px.y / worldSize
        let lat = 180.0 / .pi * atan(0.5 * (exp(n) - exp(-n)))
        return NavigationGeoPoint(latitude: lat, longitude: lng)
    }

    /// Ground resolution in meters per Web Mercator pixel at `latitude` and `zoom`.
    public static func metersPerPixel(latitude: Double, zoom: Int) -> Double {
        let clampedZoom = min(max(zoom, 0), 22)
        let safeLat = latitude.isFinite ? min(max(latitude, -85.05112878), 85.05112878) : 0.0
        let worldSize = 256.0 * pow(2.0, Double(clampedZoom))
        return max(0.05, cos(safeLat * .pi / 180.0) * 2.0 * .pi * earthRadiusMeters / worldSize)
    }

    /// Quantizes a GCJ-02 point onto a stable Web Mercator tile grid (`gridStepPx` spacing,
    /// default 128 px for 512x512 static maps so rotated viewports stay covered).
    public static func quantizedTileCell(
        for gcjPoint: NavigationGeoPoint,
        zoom: Int = 16,
        gridStepPx: Double = 128.0
    ) -> QuantizedTileCell {
        let safeStep = max(16.0, gridStepPx.isFinite ? gridStepPx : 128.0)
        let world = latLngToWorldPx(gcjPoint, zoom: zoom)
        let gx = Int(floor(world.x / safeStep))
        let gy = Int(floor(world.y / safeStep))
        let centerPx = MercatorPixel(
            x: (Double(gx) + 0.5) * safeStep,
            y: (Double(gy) + 0.5) * safeStep
        )
        let center = worldPxToLatLng(centerPx, zoom: zoom)
        return QuantizedTileCell(
            zoom: zoom,
            gridX: gx,
            gridY: gy,
            center: center,
            centerWorldPx: centerPx
        )
    }

    /// Projects a target geographic coordinate into camera-centered rotated Mercator pixel offsets (`-y` forward).
    public static func projectMercatorPoint(
        _ target: NavigationGeoPoint,
        cameraWorld: MercatorPixel,
        projZoom: Int,
        effectiveScale: Double,
        cameraHeadingDeg: Double
    ) -> ProjectedRoutePoint {
        let tw = latLngToWorldPx(target, zoom: projZoom)
        let dxPx = (tw.x - cameraWorld.x) * effectiveScale
        let dyPx = (tw.y - cameraWorld.y) * effectiveScale
        let rad = cameraHeadingDeg * .pi / 180.0
        let cosH = cos(rad)
        let sinH = sin(rad)
        // Rotate by -heading so cameraHeading points straight up (-Y)
        let rx = dxPx * cosH + dyPx * sinH
        let ry = -dxPx * sinH + dyPx * cosH
        return ProjectedRoutePoint(x: rx, y: ry)
    }
}
