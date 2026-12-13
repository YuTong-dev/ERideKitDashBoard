import CoreGraphics
import CoreText
import ERideDomain
import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import ERideRendering

/// L1 Vector Audit Canvas verifying frameless cluster hygiene, keepout clipping discipline,
/// balanced save/restore stack, minimum stroke width, and TPMS typography across all built-in themes.
private final class SpecAuditCanvas: DashCanvas {
    var screen: CanvasScreenProfile
    var hasCustomWallpaper: Bool = false

    private(set) var saveDepth: Int = 0
    private(set) var maxSaveDepth: Int = 0
    private(set) var keepoutClipStack: [Int] = []
    private(set) var unclippedTexts: [String] = []
    private(set) var forbiddenCardCalls: Int = 0
    private(set) var forbiddenBarUnitTexts: [String] = []
    private(set) var minObservedStrokeWidth: Double = .infinity
    private(set) var renderedTexts: [(text: String, size: Double)] = []
    private(set) var drawCallCount: Int = 0

    init(screen: CanvasScreenProfile) {
        self.screen = screen
    }

    private var isInsideKeepoutClip: Bool {
        !keepoutClipStack.isEmpty
    }

    func save() {
        saveDepth += 1
        maxSaveDepth = max(maxSaveDepth, saveDepth)
    }

    func restore() {
        while let top = keepoutClipStack.last, top >= saveDepth {
            keepoutClipStack.removeLast()
        }
        saveDepth -= 1
    }

    func translate(dx: Double, dy: Double) {}
    func scale(sx: Double, sy: Double) {}
    func clipRect(rect: DashRect) {}
    func clipPath(path: DashPath, evenOdd: Bool) {}
    func clipStrokedPath(path: DashPath, lineWidth: Double, cap: DashLineCap, join: DashLineJoin) {
        if lineWidth > 0 { minObservedStrokeWidth = min(minObservedStrokeWidth, lineWidth) }
    }

    func clipOutKeepouts() {
        keepoutClipStack.append(saveDepth)
    }

    func setShadow(blur: Double, color: DashColor) {}
    func clearShadow() {}
    func setFontDesign(design: DashFontDesign) {}

    func fillRect(rect: DashRect, color: DashColor) { drawCallCount += 1 }
    func fillPath(path: DashPath, color: DashColor) { drawCallCount += 1 }
    func strokePath(path: DashPath, color: DashColor, lineWidth: Double, cap: DashLineCap, join: DashLineJoin, dash: [Double]?) {
        drawCallCount += 1
        if lineWidth > 0 { minObservedStrokeWidth = min(minObservedStrokeWidth, lineWidth) }
    }
    func fillCircle(cx: Double, cy: Double, radius: Double, color: DashColor) { drawCallCount += 1 }
    func drawLine(x1: Double, y1: Double, x2: Double, y2: Double, color: DashColor, width: Double, cap: DashLineCap) {
        drawCallCount += 1
        if width > 0 { minObservedStrokeWidth = min(minObservedStrokeWidth, width) }
    }
    func drawArc(cx: Double, cy: Double, radius: Double, startDeg: Double, endDeg: Double, color: DashColor, lineWidth: Double, cap: DashLineCap) {
        drawCallCount += 1
        if lineWidth > 0 { minObservedStrokeWidth = min(minObservedStrokeWidth, lineWidth) }
    }
    func drawPill(rect: DashRect, fill: DashColor, stroke: DashColor, radius: Double) { drawCallCount += 1 }
    func drawSolidCard(rect: DashRect, fill: DashColor, stroke: DashColor, radius: Double) {
        drawCallCount += 1
        forbiddenCardCalls += 1
    }
    func drawGlassCard(rect: DashRect) {
        drawCallCount += 1
        forbiddenCardCalls += 1
    }
    func fillLinearGradient(rect: DashRect, x1: Double, y1: Double, x2: Double, y2: Double, colors: [DashColor], locations: [Double]?) { drawCallCount += 1 }
    func drawRadialGlow(cx: Double, cy: Double, radius: Double, innerColor: DashColor, outerColor: DashColor) { drawCallCount += 1 }
    func drawRadialGradient(cx: Double, cy: Double, radius: Double, colors: [DashColor], locations: [Double]) { drawCallCount += 1 }

    func drawText(
        text: String, x: Double, y: Double, size: Double, weight: DashFontWeight, color: DashColor,
        align: DashTextAlign, monoDigits: Bool, glowColor: DashColor?, skew: Double, kern: Double,
        strokeColor: DashColor?, strokeWidthPercent: Double
    ) {
        drawCallCount += 1
        renderedTexts.append((text, size))
        if !isInsideKeepoutClip {
            unclippedTexts.append(text)
        }
        if text.lowercased().contains("bar") {
            forbiddenBarUnitTexts.append(text)
        }
    }

    func drawGradientText(
        text: String, x: Double, y: Double, size: Double, colors: [DashColor], glowColor: DashColor,
        skew: Double, align: DashTextAlign, kern: Double, horizontal: Bool
    ) {
        drawCallCount += 1
        renderedTexts.append((text, size))
        if !isInsideKeepoutClip {
            unclippedTexts.append(text)
        }
        if text.lowercased().contains("bar") {
            forbiddenBarUnitTexts.append(text)
        }
    }

    func drawImage(
        name: String, cx: Double, cy: Double, width: Double, height: Double,
        anchorX: Double, anchorY: Double, rotationDeg: Double, scaleX: Double, scaleY: Double,
        alpha: Double, additive: Bool
    ) {
        drawCallCount += 1
    }

    func drawCustomWallpaper(rect: DashRect) { drawCallCount += 1 }
}

final class DashboardUpgradeSpecTests: XCTestCase {
    private func makeTelemetrySignals(withNav: Bool = true, withTPMS: Bool = true, withGear: Bool = true) -> RenderSignals {
        var snap = UnifiedRideSnapshot(
            timestamp: Date(timeIntervalSince1970: 1_700_000_000),
            uptime: 120.0,
            isSimulated: false,
            tripDistanceKm: 18.4,
            tripDurationSec: 1840,
            maxSpeedKmh: 62.5,
            avgSpeedKmh: 38.2,
            peakPowerWatts: 2940,
            peakRegenWatts: 620,
            speedHistory: [12, 24, 36, 44, 52, 48, 41, 46, 55, 49],
            primaryOrigin: TelemetryOrigin(domain: .controller, pluginID: "ctrl.test", displayLabel: "电控 BLE"),
            speedKmh: 48.6,
            powerWatts: 1680,
            powerLevel: .sport,
            busVoltageVolts: 72.4,
            lineCurrentAmps: 23.2,
            controllerTempC: 36,
            motorTempC: 48,
            batteryPercent: 82,
            batteryVoltageVolts: 72.4,
            estimatedRangeKm: 44.5,
            headingDegrees: 118,
            hasGPSFix: true,
            leanAngleDeg: 18,
            longitudinalG: 0.28,
            vehicleHeadConnected: true,
            controllerConnected: true,
            displayConnected: true
        )
        snap.maxLeftLeanDeg = 24
        snap.maxRightLeanDeg = 21
        if withTPMS {
            snap.tirePressure = .samplePreview
        }
        if withGear {
            snap.vehicleGear = .samplePreview
        }
        if withNav {
            snap.navigation = NavigationHUDState(
                status: .navigating,
                travelMode: .ebike,
                simpleMode: false,
                destinationName: "科技园",
                maneuver: .turnLeft,
                nextRoadName: "深南大道",
                instruction: "前方120米左转",
                distanceToManeuverMeters: 120,
                remainingDistanceMeters: 3800,
                remainingDurationSeconds: 620,
                headingDegrees: 118,
                upcomingPoints: [
                    ProjectedRoutePoint(x: 0, y: 0),
                    ProjectedRoutePoint(x: 0, y: -45),
                    ProjectedRoutePoint(x: -36, y: -62)
                ],
                passedPoints: [
                    ProjectedRoutePoint(x: 0, y: 40),
                    ProjectedRoutePoint(x: 0, y: 0)
                ],
                hasNextTurnPoint: true,
                nextTurnX: 0,
                nextTurnY: -45
            )
        }
        return RenderSignals(
            snapshot: snap,
            maxSpeedScale: 80,
            maxPowerWatts: 3000,
            keepoutDebug: false,
            nowUptime: 120.0
        )
    }

    func testCoreTextMonospacedDigitsMatchWidthFor111And888() {
        let font = DashFontCache.shared.font(size: 48.0, weight: .heavy, monoDigits: true, design: .standard)
        func measure(_ text: String) -> CGFloat {
            let attrs: [CFString: Any] = [kCTFontAttributeName: font]
            let attrStr = CFAttributedStringCreate(kCFAllocatorDefault, text as CFString, attrs as CFDictionary)!
            let line = CTLineCreateWithAttributedString(attrStr)
            return CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        }
        let w111 = measure("111")
        let w888 = measure("888")
        XCTAssertGreaterThan(w111, 20.0)
        XCTAssertEqual(w111, w888, accuracy: 0.75, "Tabular numerals must align 111 and 888 without horizontal jitter")

        let mechaFont = DashFontCache.shared.font(size: 64.0, weight: .heavy, monoDigits: true, design: .mecha)
        XCTAssertGreaterThan(CTFontGetCapHeight(mechaFont), 20.0)
    }

    func testL1SpecAuditAcrossAll11ReactiveThemesAndScreenProfiles() {
        let renderer = DashboardRenderer()
        let signals = makeTelemetrySignals(withNav: true, withTPMS: true, withGear: true)
        let profiles: [DashScreenProfile] = [
            DashScreenProfiles.standard848x480,
            DashScreenProfiles.compact480x272,
            DashScreenProfiles.wide1024x600,
            DashScreenProfile.phoneFullScreen()
        ]

        for desc in ThemeRegistry.allDescriptors {
            XCTAssertTrue(desc.isReactiveLayout, "Theme \(desc.id) should declare isReactiveLayout == true")
            for profile in profiles {
                let audit = SpecAuditCanvas(screen: CanvasScreenProfile(from: profile))
                let surface = RenderSurfaceContext()
                renderer.renderCanvasTheme(themeID: desc.id, canvas: audit, signals: signals, surface: surface)

                XCTAssertEqual(audit.saveDepth, 0, "Unbalanced save/restore in \(desc.id) @ \(profile.id)")
                XCTAssertEqual(audit.forbiddenCardCalls, 0, "Web-style framed card used in \(desc.id) @ \(profile.id)")
                XCTAssertTrue(audit.unclippedTexts.isEmpty, "Unclipped text \(audit.unclippedTexts) in \(desc.id) @ \(profile.id)")
                XCTAssertTrue(audit.forbiddenBarUnitTexts.isEmpty, "Redundant 'bar' unit text \(audit.forbiddenBarUnitTexts) in \(desc.id)")
                XCTAssertGreaterThanOrEqual(audit.minObservedStrokeWidth, 1.39, "Sub-1.4px stroke in \(desc.id) @ \(profile.id)")
                XCTAssertGreaterThan(audit.drawCallCount, 12, "Suspiciously few draw calls in \(desc.id)")

                if profile.id == DashScreenProfiles.standard848x480.id {
                    let tpmsSamples = audit.renderedTexts.filter { $0.text == "2.4" || $0.text == "2.6" }
                    XCTAssertFalse(tpmsSamples.isEmpty, "Theme \(desc.id) should render embedded TPMS pressure samples")
                    for sample in tpmsSamples {
                        XCTAssertGreaterThanOrEqual(sample.size, 15.5, "TPMS font too small in \(desc.id)")
                        XCTAssertLessThanOrEqual(sample.size, 19.5, "TPMS font too large in \(desc.id)")
                    }
                }
            }
        }
    }

    func testL2PixelKeepoutLeakageForStaticDarkAndLightThemes() throws {
        let renderer = DashboardRenderer()
        let signals = makeTelemetrySignals(withNav: true, withTPMS: true, withGear: true)
        let profile = DashScreenProfiles.standard848x480

        let staticDarkIDs = ["cockpit", "kinetik", "blade", "motopro", "cyber", "track", "purespeed"]
        for themeID in staticDarkIDs {
            let img = try XCTUnwrap(renderer.renderCGImage(themeID: themeID, signals: signals, screenProfile: profile, surface: RenderSurfaceContext()))
            let bytes = try extractRGBA(from: img)
            let w = img.width
            // Check top status bar keepout (y in 2..<44) and right floating keepout (x in 620..<844, y in 48..<256)
            for y in stride(from: 4, to: 42, by: 6) {
                for x in stride(from: 10, to: w - 10, by: 20) {
                    let off = (y * w + x) * 4
                    XCTAssertLessThanOrEqual(bytes[off], 12, "Top keepout pixel R leak in \(themeID) at (\(x),\(y))")
                    XCTAssertLessThanOrEqual(bytes[off + 1], 14, "Top keepout pixel G leak in \(themeID) at (\(x),\(y))")
                    XCTAssertLessThanOrEqual(bytes[off + 2], 22, "Top keepout pixel B leak in \(themeID) at (\(x),\(y))")
                }
            }
            for y in stride(from: 52, to: 254, by: 14) {
                for x in stride(from: 622, to: 842, by: 16) {
                    let off = (y * w + x) * 4
                    XCTAssertLessThanOrEqual(bytes[off], 12, "Right keepout pixel R leak in \(themeID) at (\(x),\(y))")
                    XCTAssertLessThanOrEqual(bytes[off + 1], 14, "Right keepout pixel G leak in \(themeID) at (\(x),\(y))")
                    XCTAssertLessThanOrEqual(bytes[off + 2], 22, "Right keepout pixel B leak in \(themeID) at (\(x),\(y))")
                }
            }
        }

        // Static light theme: keepouts must remain unpolluted flat daylight bg (242, 245, 250)
        let dayImg = try XCTUnwrap(renderer.renderCGImage(themeID: "daylight", signals: signals, screenProfile: profile, surface: RenderSurfaceContext()))
        let dayBytes = try extractRGBA(from: dayImg)
        for y in stride(from: 4, to: 42, by: 8) {
            for x in stride(from: 10, to: dayImg.width - 10, by: 24) {
                let off = (y * dayImg.width + x) * 4
                XCTAssertEqual(Int(dayBytes[off]), 242, accuracy: 3)
                XCTAssertEqual(Int(dayBytes[off + 1]), 245, accuracy: 3)
                XCTAssertEqual(Int(dayBytes[off + 2]), 250, accuracy: 3)
            }
        }
    }

    func testViewportCropAndHiDPIBackingScaleRendering() throws {
        let renderer = DashboardRenderer()
        let signals = makeTelemetrySignals()

        // 1. Data-driven ViewportCropSpec (6.2" 1024x480 cropping 48px top bar)
        let croppedProfile = DashScreenProfile(
            id: "test.crop.1024x480",
            displayName: "Cropped 6.2",
            width: 1024,
            height: 480,
            physicalInches: 6.2,
            insets: DashInsets(top: 0, left: 0, bottom: 0, right: 0),
            floatingKeepout: nil,
            viewportCrop: ViewportCropSpec(sourceWidth: 848, sourceHeight: 480, cropTop: 48)
        )
        let croppedImg = try XCTUnwrap(renderer.renderCGImage(themeID: "cockpit", signals: signals, screenProfile: croppedProfile, surface: RenderSurfaceContext()))
        XCTAssertEqual(croppedImg.width, 1024)
        XCTAssertEqual(croppedImg.height, 480)

        // 2. HiDPI phone fullscreen profile
        let hiDPI = DashScreenProfile.phoneFullScreen(aspectRatio: 19.5 / 9.0, targetPixelHeight: 1080)
        XCTAssertGreaterThan(hiDPI.normalizedBackingScale, 1.5)
        XCTAssertEqual(hiDPI.backingPixelHeight, 1080)
        let hiDPIImg = try XCTUnwrap(renderer.renderCGImage(themeID: "navhud", signals: signals, screenProfile: hiDPI, surface: RenderSurfaceContext()))
        XCTAssertEqual(hiDPIImg.width, hiDPI.backingPixelWidth)
        XCTAssertEqual(hiDPIImg.height, hiDPI.backingPixelHeight)

        renderer.releaseOversizedPixelBufferPools(maxPixels: 1280 * 720)
    }

    func testVisualStateFrameGateAndCustomWallpaperStore() throws {
        var gate = DashboardFrameGate()
        let parked = UnifiedRideSnapshot(
            timestamp: Date(timeIntervalSince1970: 1_700_000_000),
            uptime: 10.0,
            speedKmh: 0.0,
            powerWatts: 0.0,
            batteryPercent: 80.0
        )
        XCTAssertTrue(gate.shouldRenderVisualState(at: 10.0, targetFPS: 30, idleGateEnabled: true, snapshot: parked, themeID: "cockpit", themeHasAmbientAnimation: false))
        // Immediately after (within 1/30s): skips duplicate render
        XCTAssertFalse(gate.shouldRenderVisualState(at: 10.01, targetFPS: 30, idleGateEnabled: true, snapshot: parked, themeID: "cockpit", themeHasAmbientAnimation: false))
        // After > 2.0s idle settle window with identical state: throttled to 3 FPS (0.333s interval)
        XCTAssertTrue(gate.shouldRenderVisualState(at: 13.0, targetFPS: 30, idleGateEnabled: true, snapshot: parked, themeID: "cockpit", themeHasAmbientAnimation: false))
        XCTAssertFalse(gate.shouldRenderVisualState(at: 13.10, targetFPS: 30, idleGateEnabled: true, snapshot: parked, themeID: "cockpit", themeHasAmbientAnimation: false))
        // State mutation (speed change) wakes immediately at full FPS
        var moved = parked
        moved.speedKmh = 12.0
        XCTAssertTrue(gate.shouldRenderVisualState(at: 13.15, targetFPS: 30, idleGateEnabled: true, snapshot: moved, themeID: "cockpit", themeHasAmbientAnimation: false))

        // CustomWallpaperStore path sanitization & round-trip
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("eride_wp_test_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let store = CustomWallpaperStore(baseDirectory: tempDir)
        let evilURL = store.imageURL(forThemeID: "../../etc/passwd")
        XCTAssertEqual(evilURL.deletingLastPathComponent().standardizedFileURL, tempDir.standardizedFileURL)
        XCTAssertFalse(evilURL.lastPathComponent.contains(".."))

        let png = try makeTinyPNG()
        _ = try store.saveWallpaper(rawData: png, forThemeID: "cockpit", supportsCustomWallpaper: true)
        var cfg = store.config(forThemeID: "cockpit")
        cfg.zoom = 1.5
        cfg.offsetX = 0.1
        cfg.offsetY = -0.2
        cfg.dimStrength = 0.5
        store.saveConfig(cfg, forThemeID: "cockpit")

        let loadedCfg = store.config(forThemeID: "cockpit")
        XCTAssertEqual(loadedCfg.isEnabled, true)
        XCTAssertEqual(loadedCfg.zoom, 1.5, accuracy: 0.01)
        XCTAssertNotNil(store.loadImage(forThemeID: "cockpit"))

        store.removeWallpaper(forThemeID: "cockpit")
        XCTAssertNil(store.loadImage(forThemeID: "cockpit"))
    }

    private func extractRGBA(from image: CGImage) throws -> [UInt8] {
        let w = image.width
        let h = image.height
        var buf = [UInt8](repeating: 0, count: w * h * 4)
        let cs = CGColorSpaceCreateDeviceRGB()
        let info = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        let ctx = try XCTUnwrap(CGContext(data: &buf, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: cs, bitmapInfo: info))
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return buf
    }

    private func makeTinyPNG() throws -> Data {
        let cs = CGColorSpaceCreateDeviceRGB()
        let ctx = try XCTUnwrap(CGContext(data: nil, width: 32, height: 32, bitsPerComponent: 8, bytesPerRow: 32 * 4, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.setFillColor(CGColor(srgbRed: 0.2, green: 0.5, blue: 0.8, alpha: 1.0))
        ctx.fill(CGRect(x: 0, y: 0, width: 32, height: 32))
        let img = try XCTUnwrap(ctx.makeImage())
        let data = NSMutableData()
        let dest = try XCTUnwrap(CGImageDestinationCreateWithData(data as CFMutableData, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, img, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return data as Data
    }
}
