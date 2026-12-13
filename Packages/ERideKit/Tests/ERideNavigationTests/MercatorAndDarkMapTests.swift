import CoreGraphics
import ERideDomain
import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import ERideNavigation

final class MercatorAndDarkMapTests: XCTestCase {
    func testGeoCoordMathWebMercatorInverseAndLockstepAlignment() {
        let camera = NavigationGeoPoint(latitude: 39.99124, longitude: 116.47182)
        let target = NavigationGeoPoint(latitude: 39.99285, longitude: 116.47341)
        let zoom = 16

        // 1. Inverse Web Mercator round-trip precision
        let camWorld = GeoCoordMath.latLngToWorldPx(camera, zoom: zoom)
        let roundTrip = GeoCoordMath.worldPxToLatLng(camWorld, zoom: zoom)
        XCTAssertEqual(roundTrip.latitude, camera.latitude, accuracy: 1e-6)
        XCTAssertEqual(roundTrip.longitude, camera.longitude, accuracy: 1e-6)

        // 2. Lockstep verification: target point rendered on rotated raster tile MUST align to < 1e-6 px
        // with vector polyline point produced by GeoCoordMath.projectMercatorPoint!
        let cell = GeoCoordMath.quantizedTileCell(for: camera, zoom: zoom, gridStepPx: 128.0)
        let alignment = NavigationTileAlignment(zoom: cell.zoom, centerWorldPx: cell.centerWorldPx, token: 7, tileSizePx: 512)
        let targetWorld = GeoCoordMath.latLngToWorldPx(target, zoom: zoom)

        for heading in [0.0, 37.5, 143.25, 270.0] {
            for scale in [0.8, 1.35, 2.0] {
                let tileProj = CyclingNavigationEngine.computeTileProjection(
                    cameraWorld: camWorld,
                    effectiveScale: scale,
                    tileAlignment: alignment
                )
                XCTAssertTrue(tileProj.hasTile)

                // Vector screen offset relative to rider
                let vecPt = GeoCoordMath.projectMercatorPoint(
                    target,
                    cameraWorld: camWorld,
                    projZoom: zoom,
                    effectiveScale: scale,
                    cameraHeadingDeg: heading
                )

                // Raster pixel coordinate of `target` inside the 512x512 tile, transformed identically to NavViewportWidget
                let tilePx = tileProj.tilePx
                let drawSize = tilePx * tileProj.scale
                let anchorX = 0.5 + tileProj.offsetX / tilePx
                let anchorY = 0.5 + tileProj.offsetY / tilePx
                let targetFracX = 0.5 + (targetWorld.x - cell.centerWorldPx.x) / tilePx
                let targetFracY = 0.5 + (targetWorld.y - cell.centerWorldPx.y) / tilePx
                let localX = (targetFracX - anchorX) * drawSize
                let localY = (targetFracY - anchorY) * drawSize
                let rotRad = -heading * .pi / 180.0
                let rasterX = localX * cos(rotRad) - localY * sin(rotRad)
                let rasterY = localX * sin(rotRad) + localY * cos(rotRad)

                XCTAssertEqual(vecPt.x, rasterX, accuracy: 1e-6, "Mercator X lockstep drift at heading=\(heading), scale=\(scale)")
                XCTAssertEqual(vecPt.y, rasterY, accuracy: 1e-6, "Mercator Y lockstep drift at heading=\(heading), scale=\(scale)")
            }
        }
    }

    func testDarkMapTileProcessorPureCPUShaderAndDemoHUDState() throws {
        // Water (blue) -> deep navy (7, 24, 48)
        let water = DarkMapTileProcessor.transformDaylightMapPixel(r: 140, g: 185, b: 235)
        XCTAssertEqual(water.0, 7)
        XCTAssertEqual(water.1, 24)
        XCTAssertEqual(water.2, 48)

        // Park (green) -> dark teal (10, 30, 26)
        let park = DarkMapTileProcessor.transformDaylightMapPixel(r: 170, g: 215, b: 175)
        XCTAssertEqual(park.0, 10)
        XCTAssertEqual(park.1, 30)
        XCTAssertEqual(park.2, 26)

        // White road -> steel blue (34, 50, 74)
        let road = DarkMapTileProcessor.transformDaylightMapPixel(r: 254, g: 254, b: 254)
        XCTAssertEqual(road.0, 34)
        XCTAssertEqual(road.1, 50)
        XCTAssertEqual(road.2, 74)

        // Decode synthetic PNG in both dark and original daylight modes (zero Metal/CIContext)
        let pngData = try makeSyntheticTilePNG(width: 64, height: 64)
        let darkImg = try XCTUnwrap(DarkMapTileProcessor.decodeAndDarkStyle(pngData: pngData))
        XCTAssertEqual(darkImg.width, 64)
        XCTAssertEqual(darkImg.height, 64)

        let dayImg = try XCTUnwrap(DarkMapTileProcessor.decodeOriginalDaylight(pngData: pngData))
        XCTAssertEqual(dayImg.width, 64)
        XCTAssertEqual(dayImg.height, 64)

        // Demo HUD generator
        let demo = CyclingNavigationEngine.makeDemoHUDState(elapsedSec: 12.0, speedKmh: 34.0, headingDegrees: 42.0)
        XCTAssertEqual(demo.status, .navigating)
        XCTAssertTrue(demo.isDemoRoute)
        XCTAssertGreaterThanOrEqual(demo.upcomingPoints.count, 4)
        XCTAssertGreaterThanOrEqual(demo.passedPoints.count, 2)
        XCTAssertTrue(demo.hasNextTurnPoint)
    }

    func testDarkMapTileProcessorScopedPointerSafetyAndRepeatedDecode() throws {
        let pngData = try makeSyntheticTilePNG(width: 128, height: 128)
        for _ in 0..<24 {
            let darkImg = try XCTUnwrap(DarkMapTileProcessor.decodeAndDarkStyle(pngData: pngData))
            XCTAssertEqual(darkImg.width, 128)
            XCTAssertEqual(darkImg.height, 128)
        }
        let darkImg = try XCTUnwrap(DarkMapTileProcessor.decodeAndDarkStyle(pngData: pngData))
        var rgba = [UInt8](repeating: 0, count: 128 * 128 * 4)
        let rendered = rgba.withUnsafeMutableBytes { buf -> Bool in
            guard let base = buf.baseAddress,
                  let ctx = CGContext(
                      data: base,
                      width: 128,
                      height: 128,
                      bitsPerComponent: 8,
                      bytesPerRow: 128 * 4,
                      space: CGColorSpaceCreateDeviceRGB(),
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
                  ) else { return false }
            ctx.draw(darkImg, in: CGRect(x: 0, y: 0, width: 128, height: 128))
            return true
        }
        XCTAssertTrue(rendered)
        // Bottom-left quadrant (in CG origin, so y=96 in top-down memory) had water blue -> dark navy (7, 24, 48).
        let waterOff = (96 * 128 + 32) * 4
        XCTAssertLessThan(rgba[waterOff], 20)
        XCTAssertLessThan(rgba[waterOff + 1], 40)
        XCTAssertGreaterThan(rgba[waterOff + 2], 30)
        XCTAssertEqual(rgba[waterOff + 3], 255)

        // Invalid / truncated PNG must return nil cleanly without crashing.
        XCTAssertNil(DarkMapTileProcessor.decodeAndDarkStyle(pngData: Data([0x00, 0x01, 0x02])))
        XCTAssertNil(DarkMapTileProcessor.decodeOriginalDaylight(pngData: Data()))
    }

    private func makeSyntheticTilePNG(width: Int, height: Int) throws -> Data {
        let cs = CGColorSpaceCreateDeviceRGB()
        let ctx = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.setFillColor(CGColor(srgbRed: 0.94, green: 0.94, blue: 0.94, alpha: 1.0))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.setFillColor(CGColor(srgbRed: 0.55, green: 0.75, blue: 0.95, alpha: 1.0))
        ctx.fill(CGRect(x: 0, y: 0, width: width / 2, height: height / 2))
        let img = try XCTUnwrap(ctx.makeImage())
        let out = NSMutableData()
        let dest = try XCTUnwrap(CGImageDestinationCreateWithData(out as CFMutableData, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, img, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return out as Data
    }
}
