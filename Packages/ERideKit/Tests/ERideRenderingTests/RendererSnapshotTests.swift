import CoreGraphics
import CoreVideo
import ERideDomain
import Foundation
import XCTest
@testable import ERideRendering

final class RendererSnapshotTests: XCTestCase {
    private func makeRichSnapshot(
        speed: Double = 48.2,
        powerW: Double = 1520,
        simpleNav: Bool = false,
        uptime: TimeInterval = 205.0
    ) -> UnifiedRideSnapshot {
        UnifiedRideSnapshot(
            timestamp: Date(timeIntervalSince1970: 1_700_000_000),
            uptime: uptime,
            isSimulated: false,
            tripDistanceKm: 12.64,
            tripDurationSec: 20 * 60 + 45,
            maxSpeedKmh: 64.5,
            avgSpeedKmh: 36.8,
            peakPowerWatts: 2850,
            peakRegenWatts: 720,
            tripEnergyWh: 195.0,
            effectiveWhPerKm: 28.0,
            circumferenceMeters: 1.26,
            speedHistory: [14, 22, 31, 39, 46, 52, 49, 44, 48, 55, 62, 58, 51, 48],
            primaryOrigin: TelemetryOrigin(domain: .controller, pluginID: "ctrl.test", displayLabel: "电控 BLE"),
            speedKmh: speed,
            powerWatts: powerW,
            powerLevel: .sport,
            motorRPM: Int((speed * 1000.0 / (1.26 * 60.0)).rounded()),
            busVoltageVolts: 53.2,
            lineCurrentAmps: powerW / 53.2,
            controllerTempC: 34,
            motorTempC: 42,
            batteryPercent: 84,
            batteryVoltageVolts: 53.2,
            batteryIsEstimated: false,
            estimatedRangeKm: 56.4,
            altitudeMeters: 42,
            headingDegrees: 128,
            hasGPSFix: true,
            leanAngleDeg: 12,
            longitudinalG: 0.34,
            vehicleHeadConnected: true,
            controllerConnected: true,
            controllerDeviceName: "CTRL-X1",
            displayConnected: true,
            tirePressure: TirePressureReading(
                frontPressureBar: 2.4,
                frontTemperatureC: 26,
                rearPressureBar: 2.6,
                rearTemperatureC: 29
            ),
            navigation: NavigationHUDState(
                status: .navigating,
                simpleMode: simpleNav,
                destinationName: "科技园南区",
                maneuver: .turnLeft,
                nextRoadName: "阜荣街辅路",
                instruction: "左转进入阜荣街辅路",
                distanceToManeuverMeters: 100,
                remainingDistanceMeters: 7500,
                remainingDurationSeconds: 23 * 60,
                headingDegrees: 128,
                projectedRoutePoints: [
                    .init(x: 0.0, y: -0.65),
                    .init(x: 0.0, y: 0.32),
                    .init(x: -0.5, y: 0.35),
                    .init(x: -0.5, y: 0.72)
                ],
                isRerouting: false,
                darkMapImageData: nil
            ),
            weather: WeatherReading(
                conditionText: "小雨",
                temperatureC: 17,
                alertLevel: .rainingNow,
                alertText: "正在下小雨 · 注意路滑",
                alertSinceUptime: 200.0
            )
        )
    }

    func testAll11ThemesAcrossAll4ScreenProfilesWithRichAndNilHardwareSnapshots() throws {
        let renderer = DashboardRenderer()
        let richSnap = makeRichSnapshot()
        let emptySnap = UnifiedRideSnapshot(
            timestamp: Date(timeIntervalSince1970: 1_700_000_000),
            uptime: 10.0,
            isSimulated: false
        )

        var cruiseFX = RenderPowerFX()
        cruiseFX.displayedSpeed = 48.2
        cruiseFX.displayedPowerW = 1520
        cruiseFX.displayedG = 0.34
        cruiseFX.powerFraction = 1520.0 / 3000.0
        cruiseFX.peakHoldFraction = 0.85
        cruiseFX.powerLevel = .sport
        cruiseFX.animTime = 1.6

        let nilFX = RenderPowerFX()

        for profile in DashScreenProfiles.allPresets {
            for descriptor in ThemeRegistry.allDescriptors {
                // 1. Rich telemetry + keepout debug
                let richSignals = RenderSignals(
                    snapshot: richSnap,
                    maxSpeedScale: 80,
                    maxPowerWatts: 3000,
                    keepoutDebug: true,
                    nowUptime: 205.0
                )
                let richRC = DashRenderContext(screenProfile: profile, signals: richSignals, fx: cruiseFX)

                let richPB = try XCTUnwrap(
                    renderer.renderPixelBuffer(themeID: descriptor.id, context: richRC),
                    "Rich CVPixelBuffer failed for \(descriptor.id) @ \(profile.id)"
                )
                XCTAssertEqual(CVPixelBufferGetWidth(richPB), profile.width)
                XCTAssertEqual(CVPixelBufferGetHeight(richPB), profile.height)

                let richImg = try XCTUnwrap(
                    renderer.renderCGImage(themeID: descriptor.id, context: richRC),
                    "Rich CGImage failed for \(descriptor.id) @ \(profile.id)"
                )
                XCTAssertEqual(richImg.width, profile.width)
                XCTAssertEqual(richImg.height, profile.height)

                // 2. All-nil hardware fixed-skeleton placeholder snapshot
                let emptySignals = RenderSignals(
                    snapshot: emptySnap,
                    maxSpeedScale: 80,
                    maxPowerWatts: 3000,
                    keepoutDebug: false,
                    nowUptime: 10.0
                )
                let emptyRC = DashRenderContext(screenProfile: profile, signals: emptySignals, fx: nilFX)

                let emptyPB = try XCTUnwrap(
                    renderer.renderPixelBuffer(themeID: descriptor.id, context: emptyRC),
                    "Empty CVPixelBuffer failed for \(descriptor.id) @ \(profile.id)"
                )
                XCTAssertEqual(CVPixelBufferGetWidth(emptyPB), profile.width)
                XCTAssertEqual(CVPixelBufferGetHeight(emptyPB), profile.height)

                let emptyImg = try XCTUnwrap(
                    renderer.renderCGImage(themeID: descriptor.id, context: emptyRC),
                    "Empty CGImage failed for \(descriptor.id) @ \(profile.id)"
                )
                XCTAssertEqual(emptyImg.width, profile.width)
                XCTAssertEqual(emptyImg.height, profile.height)

                if profile.id == DashScreenProfiles.standard848x480.id {
                    let png = try XCTUnwrap(DashboardRenderer.encodePNG(richImg))
                    XCTAssertGreaterThan(png.count, 4_000, "Theme \(descriptor.id) PNG unexpectedly tiny")
                    let jpg = try XCTUnwrap(DashboardRenderer.encodeJPEG(richImg, quality: 0.8))
                    XCTAssertGreaterThan(jpg.count, 2_500, "Theme \(descriptor.id) JPEG unexpectedly tiny")
                }
            }
        }
    }

    func testRedlineSimpleNavAndWeatherTPMSSmoke() throws {
        let renderer = DashboardRenderer()
        let redSnap = makeRichSnapshot(speed: 74.0, powerW: 3150, simpleNav: false, uptime: 205.0)
        var redFX = RenderPowerFX()
        redFX.displayedSpeed = 74.0
        redFX.displayedPowerW = 3150
        redFX.displayedG = 0.62
        redFX.powerFraction = 1.0
        redFX.redlineActive = true
        redFX.redlineGlow = 1.0
        redFX.powerLevel = .max
        redFX.animTime = 2.4

        let redSignals = RenderSignals(snapshot: redSnap, maxSpeedScale: 80, maxPowerWatts: 3000, keepoutDebug: true, nowUptime: 205.0)
        let redImg = try XCTUnwrap(renderer.renderCGImage(themeID: "cockpit", context: DashRenderContext(signals: redSignals, fx: redFX)))
        XCTAssertEqual(redImg.width, 848)
        XCTAssertEqual(redImg.height, 480)

        let simpleSnap = makeRichSnapshot(speed: 43.0, powerW: 1620, simpleNav: true, uptime: 205.0)
        let simpleSignals = RenderSignals(snapshot: simpleSnap, maxSpeedScale: 80, maxPowerWatts: 3000, keepoutDebug: false, nowUptime: 205.0)
        for themeID in ["navhud", "cockpit", "purespeed", "daylight"] {
            let img = try XCTUnwrap(renderer.renderCGImage(themeID: themeID, signals: simpleSignals))
            XCTAssertEqual(img.width, 848)
            XCTAssertEqual(img.height, 480)
        }
    }

    func testDisplayFrameCVPixelBufferRoundTripAndDynamicResizing() throws {
        let renderer = DashboardRenderer()
        let signals = RenderSignals(snapshot: makeRichSnapshot(), nowUptime: 205.0)

        for profile in DashScreenProfiles.allPresets {
            let frame = try XCTUnwrap(renderer.renderFrame(themeID: "motopro", signals: signals, screenProfile: profile))
            XCTAssertEqual(frame.width, profile.width)
            XCTAssertEqual(frame.height, profile.height)
            XCTAssertEqual(frame.pixelFormat, .bgra32)

            let extracted = try XCTUnwrap(DashboardRenderer.pixelBuffer(from: frame))
            XCTAssertEqual(CVPixelBufferGetWidth(extracted), profile.width)
            XCTAssertEqual(CVPixelBufferGetHeight(extracted), profile.height)
        }

        // Non-CVPixelBuffer AnyObject must safely return nil without crashing.
        let invalidFrame = DisplayFrame(
            width: 100,
            height: 100,
            bytesPerRow: 400,
            timestampUptime: 1.0,
            nativeBuffer: NSString(string: "not-a-pixel-buffer")
        )
        XCTAssertNil(DashboardRenderer.pixelBuffer(from: invalidFrame))
    }

    func testExtremeFiniteAndNonFiniteTelemetryAcrossAll11ThemesDoesNotCrash() throws {
        let renderer = DashboardRenderer()
        let extremeSnap = UnifiedRideSnapshot(
            timestamp: Date(timeIntervalSince1970: 1_700_000_000),
            uptime: 100.0,
            isSimulated: false,
            tripDistanceKm: 1e20,
            tripDurationSec: 1e20,
            maxSpeedKmh: 1e25,
            avgSpeedKmh: 1e20,
            peakPowerWatts: 1e25,
            peakRegenWatts: 1e20,
            tripEnergyWh: 1e20,
            effectiveWhPerKm: 1e20,
            circumferenceMeters: 2.0,
            speedHistory: [0, 1e20, .nan, .infinity, 1e25],
            primaryOrigin: TelemetryOrigin(domain: .controller, pluginID: "ctrl.extreme", displayLabel: "EXTREME"),
            speedKmh: 1e25,
            powerWatts: 1e25,
            powerLevel: .max,
            motorRPM: Int.max,
            busVoltageVolts: 1e20,
            lineCurrentAmps: 1e20,
            controllerTempC: 1e20,
            motorTempC: 1e20,
            batteryPercent: 100.0,
            batteryVoltageVolts: 1e20,
            estimatedRangeKm: 1e20,
            altitudeMeters: 1e20,
            headingDegrees: 359.0,
            longitudinalG: 1e20,
            vehicleHeadConnected: true,
            controllerConnected: true
        )

        let nonFiniteSnap = UnifiedRideSnapshot(
            timestamp: Date(timeIntervalSince1970: 1_700_000_000),
            uptime: .nan,
            isSimulated: false,
            tripDistanceKm: .infinity,
            tripDurationSec: .nan,
            maxSpeedKmh: .nan,
            avgSpeedKmh: -.infinity,
            peakPowerWatts: .infinity,
            peakRegenWatts: .nan,
            speedHistory: [.nan, .infinity, -.infinity],
            speedKmh: .infinity,
            powerWatts: .nan,
            busVoltageVolts: .nan,
            lineCurrentAmps: -.infinity,
            controllerTempC: .infinity,
            motorTempC: -.infinity,
            batteryPercent: .nan,
            estimatedRangeKm: .infinity,
            altitudeMeters: .nan,
            headingDegrees: .nan,
            longitudinalG: .infinity
        )

        let profiles = [DashScreenProfiles.standard848x480, DashScreenProfiles.compact480x272]
        for profile in profiles {
            for descriptor in ThemeRegistry.allDescriptors {
                let extremeSignals = RenderSignals(
                    snapshot: extremeSnap,
                    maxSpeedScale: Int.max,
                    maxPowerWatts: 1e25,
                    keepoutDebug: true,
                    nowUptime: 100.0
                )
                var extremeFX = RenderPowerFX()
                extremeFX.displayedSpeed = 1e25
                extremeFX.displayedPowerW = 1e25
                extremeFX.displayedG = 1e20
                extremeFX.powerFraction = 1.0
                extremeFX.peakHoldFraction = 1.0
                extremeFX.redlineActive = true
                extremeFX.redlineGlow = 1.0
                let extremeRC = DashRenderContext(screenProfile: profile, signals: extremeSignals, fx: extremeFX)

                let pb1 = try XCTUnwrap(
                    renderer.renderPixelBuffer(themeID: descriptor.id, context: extremeRC),
                    "Extreme finite pixel buffer failed for \(descriptor.id) @ \(profile.id)"
                )
                XCTAssertEqual(CVPixelBufferGetWidth(pb1), profile.width)
                XCTAssertEqual(CVPixelBufferGetHeight(pb1), profile.height)

                let img1 = try XCTUnwrap(
                    renderer.renderCGImage(themeID: descriptor.id, context: extremeRC),
                    "Extreme finite CGImage failed for \(descriptor.id) @ \(profile.id)"
                )
                XCTAssertEqual(img1.width, profile.width)
                XCTAssertEqual(img1.height, profile.height)

                // Also exercise step() path with extreme values and non-finite values.
                let pbStepped = try XCTUnwrap(
                    renderer.renderPixelBuffer(themeID: descriptor.id, signals: extremeSignals, screenProfile: profile),
                    "Stepped extreme render failed for \(descriptor.id) @ \(profile.id)"
                )
                XCTAssertEqual(CVPixelBufferGetWidth(pbStepped), profile.width)

                let nonFiniteSignals = RenderSignals(
                    snapshot: nonFiniteSnap,
                    maxSpeedScale: 0,
                    maxPowerWatts: .infinity,
                    keepoutDebug: false,
                    nowUptime: .nan
                )
                var nanFX = RenderPowerFX()
                nanFX.displayedSpeed = .nan
                nanFX.displayedPowerW = .infinity
                nanFX.displayedG = -.infinity
                let nanRC = DashRenderContext(screenProfile: profile, signals: nonFiniteSignals, fx: nanFX)

                let img2 = try XCTUnwrap(
                    renderer.renderCGImage(themeID: descriptor.id, context: nanRC),
                    "Non-finite CGImage failed for \(descriptor.id) @ \(profile.id)"
                )
                XCTAssertEqual(img2.width, profile.width)
                XCTAssertEqual(img2.height, profile.height)

                let pb2 = try XCTUnwrap(
                    renderer.renderPixelBuffer(themeID: descriptor.id, signals: nonFiniteSignals, screenProfile: profile),
                    "Non-finite stepped render failed for \(descriptor.id) @ \(profile.id)"
                )
                XCTAssertEqual(CVPixelBufferGetWidth(pb2), profile.width)
            }
        }
    }

    func testGradientTextCoreTextMemorySafetyStress() throws {
        let renderer = DashboardRenderer()
        let richSnap = makeRichSnapshot()
        let profile = DashScreenProfiles.standard848x480

        // Repeatedly exercise drawGradientText through default & aurora themes (regression for CTRun ARC over-release).
        for frameIdx in 0..<80 {
            let signals = RenderSignals(
                snapshot: richSnap,
                maxSpeedScale: 80,
                maxPowerWatts: 3000,
                keepoutDebug: false,
                nowUptime: 205.0 + Double(frameIdx) * 0.033
            )
            let themeID = frameIdx.isMultiple(of: 2) ? "cockpit" : "aurora"
            let pb = try XCTUnwrap(renderer.renderPixelBuffer(themeID: themeID, signals: signals, screenProfile: profile))
            XCTAssertEqual(CVPixelBufferGetWidth(pb), profile.width)
            XCTAssertEqual(CVPixelBufferGetHeight(pb), profile.height)
        }

        // Directly exercise multi-run CTLine (mixed CJK + digits + ASCII) through CoreGraphicsDashCanvas.drawGradientText.
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        let ctx = try XCTUnwrap(CGContext(
            data: nil,
            width: 400,
            height: 200,
            bitsPerComponent: 8,
            bytesPerRow: 400 * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ))
        ctx.translateBy(x: 0, y: 200)
        ctx.scaleBy(x: 1, y: -1)
        let canvas = CoreGraphicsDashCanvas(ctx: ctx, screen: CanvasScreenProfile.standard5Inch)
        let colors = [rgba(0, 240, 255, 1), rgba(255, 120, 40, 1)]
        for i in 0..<100 {
            canvas.drawGradientText(
                text: "极速 \(i) km/h BOOST",
                x: 200,
                y: 100,
                size: 36,
                colors: colors,
                glowColor: rgba(0, 240, 255, 0.5),
                skew: 0.12,
                align: .center,
                kern: 1.5,
                horizontal: i.isMultiple(of: 2)
            )
        }
        let img = try XCTUnwrap(ctx.makeImage())
        XCTAssertEqual(img.width, 400)
        XCTAssertEqual(img.height, 200)

        // Non-finite headingDegrees must not trap compassLabel.
        var nonFiniteSnap = CanvasTelemetrySnapshot(signals: RenderSignals(snapshot: richSnap, nowUptime: 205.0))
        nonFiniteSnap.headingDegrees = .nan
        XCTAssertEqual(nonFiniteSnap.compassLabel, "N")
        nonFiniteSnap.headingDegrees = .infinity
        XCTAssertEqual(nonFiniteSnap.compassLabel, "N")
        nonFiniteSnap.headingDegrees = -45.0
        XCTAssertEqual(nonFiniteSnap.compassLabel, "NW")
    }

    // MARK: - Monotonic Render Clock, Keepout Rect Subtraction, Lossless Vector Cache & Frame Reuse

    func testMonotonicRenderUptimeClockPreventsAnimationSnapsAndAlignsWeatherBanner() {
        let fixedWallDate = Date(timeIntervalSince1970: 1_700_000_000)
        let ride = UnifiedRideSnapshot(
            timestamp: fixedWallDate,
            uptime: 100.0,
            speedKmh: 36.0,
            powerWatts: 950.0,
            weather: WeatherReading(
                conditionText: "小雨",
                temperatureC: 20.0,
                alertLevel: .rainLater,
                alertText: "10分钟后有雨",
                alertSinceUptime: 98.0
            ),
            boost: BoostReading(isEnabled: true, isActive: true, intensity: 1.0, strobeDelaySec: 0.4)
        )

        let canvas = NoOpDashCanvas(screen: .standard5Inch)
        let reactiveState = ReactiveThemeState()
        let powerState = CanvasPowerFXState()
        let boostState = BoostOverlayFXState()

        // Frame 0 snaps cleanly to initial values.
        let snap0 = CanvasTelemetrySnapshot(signals: RenderSignals(snapshot: ride, nowUptime: 100.0))
        XCTAssertEqual(snapshotClockSec(snap0), 100.0, accuracy: 1e-6)
        XCTAssertGreaterThan(weatherAlertBannerAlpha(s: snap0), 0.99)
        _ = beginReactiveThemeFrame(themeKey: "cockpit", canvas: canvas, state: reactiveState, powerFX: powerState, s: snap0)
        stepBoostOverlayFX(fx: boostState, s: snap0, themeKey: "cockpit")
        XCTAssertTrue(reactiveState.didSnap)

        // Subsequent 30 FPS frames with CONSTANT wall-clock `ride.timestamp` MUST advance smoothly (`didSnap == false`).
        for idx in 1...10 {
            let t = 100.0 + Double(idx) * (1.0 / 30.0)
            var movingRide = ride
            movingRide.speedKmh = 36.0 + Double(idx) * 1.5
            let snap = CanvasTelemetrySnapshot(signals: RenderSignals(snapshot: movingRide, nowUptime: t))
            _ = beginReactiveThemeFrame(themeKey: "cockpit", canvas: canvas, state: reactiveState, powerFX: powerState, s: snap)
            stepBoostOverlayFX(fx: boostState, s: snap, themeKey: "cockpit")
            XCTAssertFalse(reactiveState.didSnap, "Frame \(idx) snapped unexpectedly despite monotonic renderUptime")
            XCTAssertEqual(reactiveState.dt, 1.0 / 30.0, accuracy: 1e-4)
            XCTAssertFalse(boostState.didSnap)
        }

        // Fallback when nowUptime == 0 preserves wall-clock timestamp semantics.
        let fallbackSnap = CanvasTelemetrySnapshot(signals: RenderSignals(snapshot: ride, nowUptime: 0.0))
        XCTAssertEqual(snapshotClockSec(fallbackSnap), fixedWallDate.timeIntervalSinceReferenceDate, accuracy: 1e-6)
    }

    func testSubtractKeepoutRectsIsExactAndDisjoint() {
        let safe = CGRect(x: 0, y: 44, width: 848, height: 436)
        let k1 = CGRect(x: 642, y: 44, width: 202, height: 216)
        let k2 = CGRect(x: 100, y: 120, width: 80, height: 60)

        let regions = CoreGraphicsDashCanvas.subtractKeepoutRects(safeRect: safe, keepouts: [k1, k2])
        XCTAssertFalse(regions.isEmpty)
        XCTAssertLessThanOrEqual(regions.count, 16)

        // All output rectangles must be mutually disjoint and contained in `safe`.
        var totalArea: CGFloat = 0
        for i in 0..<regions.count {
            let r = regions[i]
            XCTAssertTrue(safe.contains(r))
            totalArea += r.width * r.height
            XCTAssertTrue(r.intersection(k1).isEmpty || r.intersection(k1).width == 0 || r.intersection(k1).height == 0)
            XCTAssertTrue(r.intersection(k2).isEmpty || r.intersection(k2).width == 0 || r.intersection(k2).height == 0)
            for j in (i + 1)..<regions.count {
                let inter = r.intersection(regions[j])
                XCTAssertTrue(inter.isNull || inter.width == 0 || inter.height == 0)
            }
        }
        let expectedArea = safe.width * safe.height - k1.width * k1.height - k2.width * k2.height
        XCTAssertEqual(totalArea, expectedArea, accuracy: 1e-3)

        // Full coverage yields empty region list cleanly.
        let covered = CoreGraphicsDashCanvas.subtractKeepoutRects(safeRect: safe, keepouts: [safe])
        XCTAssertTrue(covered.isEmpty)
    }

    func testLosslessVectorCachePixelParityAndClear() throws {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        let width = 320
        let height = 180

        func renderPass(cache: DashVectorRenderCache?) throws -> [UInt8] {
            var pixels = [UInt8](repeating: 0, count: width * height * 4)
            let ok = pixels.withUnsafeMutableBytes { buf -> Bool in
                guard let base = buf.baseAddress,
                      let ctx = CGContext(
                          data: base,
                          width: width,
                          height: height,
                          bitsPerComponent: 8,
                          bytesPerRow: width * 4,
                          space: colorSpace,
                          bitmapInfo: bitmapInfo
                      ) else { return false }
                ctx.translateBy(x: 0, y: CGFloat(height))
                ctx.scaleBy(x: 1, y: -1)
                ctx.setAllowsAntialiasing(true)
                ctx.setShouldAntialias(true)
                ctx.setAllowsFontSmoothing(true)
                ctx.setShouldSmoothFonts(true)

                let canvas = CoreGraphicsDashCanvas(
                    ctx: ctx,
                    screen: .standard5Inch,
                    colorSpace: colorSpace,
                    vectorCache: cache
                )
                canvas.fillRect(rect: DashRect(x: 0, y: 0, width: Double(width), height: Double(height)), color: rgba(0, 0, 0, 1))
                canvas.drawGradientText(
                    text: "88",
                    x: 100,
                    y: 62,
                    size: 56,
                    colors: [rgba(255, 255, 255, 1), rgba(246, 28, 48, 1)],
                    glowColor: rgba(246, 28, 48, 0.55),
                    skew: 0.08,
                    align: .center,
                    kern: -1.2,
                    horizontal: false
                )
                let pfx = CanvasPowerFXState()
                let snap = CanvasTelemetrySnapshot(signals: RenderSignals(snapshot: UnifiedRideSnapshot(speedKmh: 45, powerWatts: 1200), nowUptime: 5.0))
                let reading = computePowerReading(state: pfx, s: snap)
                drawPowerBar(
                    canvas: canvas,
                    rect: DashRect(x: 20, y: 120, width: 200, height: 34),
                    segments: 14,
                    reading: reading,
                    dark: true
                )
                ThemeClusterHelpers.drawMachinedChromeBezel(
                    canvas: canvas,
                    cx: 255,
                    cy: 72,
                    radius: 46,
                    outerWidth: 4.0,
                    withTopBloom: true,
                    alpha: 1.0
                )
                return true
            }
            XCTAssertTrue(ok)
            return pixels
        }

        let cache = DashVectorRenderCache()
        let directPixels = try renderPass(cache: nil)
        let missPixels = try renderPass(cache: cache)
        let hitPixels = try renderPass(cache: cache)

        XCTAssertGreaterThan(cache.totalEntryCount, 0)
        XCTAssertGreaterThan(cache.totalByteCount, 0)
        XCTAssertEqual(missPixels, hitPixels, "Cache hit must be bit-for-bit identical to cache miss")

        // Pixel parity between cached offscreen composite and direct draw (allowing <=3 LSB premultiply rounding).
        func maxPixelChannelDiff(
            _ a: [UInt8],
            _ b: [UInt8],
            width w: Int
        ) -> (diff: Int, x: Int, y: Int, ch: Int, av: UInt8, bv: UInt8) {
            var best = (diff: 0, x: 0, y: 0, ch: 0, av: UInt8(0), bv: UInt8(0))
            for i in 0..<min(a.count, b.count) {
                let d = abs(Int(a[i]) - Int(b[i]))
                if d > best.diff {
                    let px = i / 4
                    best = (d, px % w, px / w, i % 4, a[i], b[i])
                }
            }
            return best
        }

        let combinedDiff = maxPixelChannelDiff(directPixels, hitPixels, width: width)
        XCTAssertLessThanOrEqual(
            combinedDiff.diff,
            3,
            "Combined cache mismatch at (\(combinedDiff.x),\(combinedDiff.y)) ch=\(combinedDiff.ch): direct=\(combinedDiff.av) cached=\(combinedDiff.bv)"
        )

        // Verify individual primitives at fractional coordinates AND 2x HiDPI scale.
        func assertSinglePrimitiveParity(
            label: String,
            scale: CGFloat,
            draw: (CoreGraphicsDashCanvas) -> Void
        ) throws {
            let pw = Int(CGFloat(width) * scale)
            let ph = Int(CGFloat(height) * scale)
            func renderOne(cache: DashVectorRenderCache?) -> [UInt8] {
                var pixels = [UInt8](repeating: 0, count: pw * ph * 4)
                let ok = pixels.withUnsafeMutableBytes { buf -> Bool in
                    guard let base = buf.baseAddress,
                          let ctx = CGContext(
                              data: base,
                              width: pw,
                              height: ph,
                              bitsPerComponent: 8,
                              bytesPerRow: pw * 4,
                              space: colorSpace,
                              bitmapInfo: bitmapInfo
                          ) else { return false }
                    ctx.translateBy(x: 0, y: CGFloat(ph))
                    ctx.scaleBy(x: scale, y: -scale)
                    ctx.setAllowsAntialiasing(true)
                    ctx.setShouldAntialias(true)
                    ctx.setAllowsFontSmoothing(true)
                    ctx.setShouldSmoothFonts(true)
                    let canvas = CoreGraphicsDashCanvas(
                        ctx: ctx,
                        screen: .standard5Inch,
                        colorSpace: colorSpace,
                        vectorCache: cache,
                        shadowScale: scale
                    )
                    canvas.fillRect(rect: DashRect(x: 0, y: 0, width: Double(width), height: Double(height)), color: rgba(0, 0, 0, 1))
                    draw(canvas)
                    return true
                }
                XCTAssertTrue(ok)
                return pixels
            }
            let localCache = DashVectorRenderCache()
            let direct = renderOne(cache: nil)
            let miss = renderOne(cache: localCache)
            let hit = renderOne(cache: localCache)
            XCTAssertGreaterThan(localCache.totalEntryCount, 0, "\(label): expected cache population")
            XCTAssertEqual(miss, hit, "\(label): cache hit must be bit-identical to miss")
            let delta = maxPixelChannelDiff(direct, hit, width: pw)
            XCTAssertLessThanOrEqual(
                delta.diff,
                3,
                "\(label) (scale=\(scale)) mismatch at (\(delta.x),\(delta.y)) ch=\(delta.ch): direct=\(delta.av) cached=\(delta.bv)"
            )
        }

        try assertSinglePrimitiveParity(label: "gradientText-fractional-1x", scale: 1.0) { canvas in
            canvas.drawGradientText(
                text: "88",
                x: 100.37,
                y: 62.64,
                size: 56,
                colors: [rgba(255, 255, 255, 1), rgba(246, 28, 48, 1)],
                glowColor: rgba(246, 28, 48, 0.55),
                skew: 0.08,
                align: .center,
                kern: -1.2,
                horizontal: false
            )
        }
        try assertSinglePrimitiveParity(label: "gradientText-fractional-2x", scale: 2.0) { canvas in
            canvas.drawGradientText(
                text: "128",
                x: 160.25,
                y: 88.75,
                size: 48,
                colors: [rgba(255, 255, 255, 1), rgba(40, 210, 255, 1)],
                glowColor: rgba(40, 210, 255, 0.50),
                skew: 0.05,
                align: .center,
                kern: -1.0,
                horizontal: true
            )
        }
        try assertSinglePrimitiveParity(label: "powerBar-fractional-1x", scale: 1.0) { canvas in
            let pfx = CanvasPowerFXState()
            let snap = CanvasTelemetrySnapshot(signals: RenderSignals(snapshot: UnifiedRideSnapshot(speedKmh: 45, powerWatts: 1200), nowUptime: 5.0))
            let reading = computePowerReading(state: pfx, s: snap)
            drawPowerBar(
                canvas: canvas,
                rect: DashRect(x: 20.4, y: 120.7, width: 200, height: 34),
                segments: 14,
                reading: reading,
                dark: true
            )
        }
        try assertSinglePrimitiveParity(label: "chromeBezel-fractional-2x", scale: 2.0) { canvas in
            ThemeClusterHelpers.drawMachinedChromeBezel(
                canvas: canvas,
                cx: 160.35,
                cy: 90.65,
                radius: 46,
                outerWidth: 4.0,
                withTopBloom: true,
                alpha: 1.0
            )
        }

        cache.clear()
        XCTAssertEqual(cache.totalEntryCount, 0)
        XCTAssertEqual(cache.totalByteCount, 0)
    }

    func testWholeFrameReuseAndInvalidationOnTelemetryOrCacheClear() throws {
        let renderer = DashboardRenderer()
        let surface = RenderSurfaceContext()
        let profile = DashScreenProfiles.standard848x480
        let baseRide = UnifiedRideSnapshot(
            timestamp: Date(timeIntervalSince1970: 1_700_000_000),
            uptime: 10.0,
            speedKmh: 0.0,
            powerWatts: 0.0,
            batteryPercent: 85.0
        )

        // Render initial frame (populates settled state + whole-frame cache).
        let pb1 = try XCTUnwrap(renderer.renderPixelBuffer(
            themeID: "cockpit",
            signals: RenderSignals(snapshot: baseRide, nowUptime: 10.0),
            screenProfile: profile,
            surface: surface
        ))
        // Second identical stationary frame at later uptime -> whole-frame cache HIT!
        let pb2 = try XCTUnwrap(renderer.renderPixelBuffer(
            themeID: "cockpit",
            signals: RenderSignals(snapshot: baseRide, nowUptime: 10.033),
            screenProfile: profile,
            surface: surface
        ))
        XCTAssertGreaterThanOrEqual(surface.cachedFrameHitCount, 1)
        XCTAssertTrue((pb1 as AnyObject) === (pb2 as AnyObject), "Stationary settled frame should reuse cached CVPixelBuffer directly")

        // Changing telemetry (including battery % easing) MUST invalidate whole-frame reuse and keep animating until settled.
        var movedRide = baseRide
        movedRide.speedKmh = 18.0
        movedRide.batteryPercent = 40.0
        let hitsBeforeMove = surface.cachedFrameHitCount
        _ = try XCTUnwrap(renderer.renderPixelBuffer(
            themeID: "cockpit",
            signals: RenderSignals(snapshot: movedRide, nowUptime: 10.066),
            screenProfile: profile,
            surface: surface
        ))
        // Immediately next frame with same movedRide is still easing speedFrac/batFrac -> MUST NOT reuse yet.
        _ = try XCTUnwrap(renderer.renderPixelBuffer(
            themeID: "cockpit",
            signals: RenderSignals(snapshot: movedRide, nowUptime: 10.099),
            screenProfile: profile,
            surface: surface
        ))
        XCTAssertEqual(surface.cachedFrameHitCount, hitsBeforeMove)

        // Clearing transient caches drops cached vector, sprite, and surface buffers cleanly.
        renderer.clearTransientCaches(surface: surface)
        XCTAssertEqual(renderer.vectorCacheEntryCount, 0)
        XCTAssertEqual(renderer.spriteCacheEntryCount, 0)
    }

    func testFrameGateBeatJitterFreeNextFrameDelay() {
        var gate = DashboardFrameGate()
        let moving = UnifiedRideSnapshot(speedKmh: 25.0, powerWatts: 800.0)
        XCTAssertTrue(gate.shouldRenderVisualState(
            at: 100.0,
            targetFPS: 30,
            idleGateEnabled: true,
            snapshot: moving,
            themeID: "cockpit",
            themeHasAmbientAnimation: false
        ))
        // 5ms after frame start at 30 FPS (33.33ms period) -> next delay ~28.33ms (exact, no 16ms quantization).
        let delay = gate.nextFrameDelay(at: 100.005)
        XCTAssertEqual(delay, (1.0 / 30.0) - 0.005, accuracy: 0.001)
    }

    func testDashSpriteCacheTwoHitPromotionAndPerSpriteCap() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ERideRenderingSpriteTests_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: tempDir)
        }

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        let ctx = try XCTUnwrap(CGContext(
            data: nil,
            width: 128,
            height: 128,
            bitsPerComponent: 8,
            bytesPerRow: 128 * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ))
        ctx.setFillColor(CGColor(srgbRed: 0.2, green: 0.7, blue: 0.95, alpha: 1.0))
        ctx.fill(CGRect(x: 0, y: 0, width: 128, height: 128))
        let baseCG = try XCTUnwrap(ctx.makeImage())
        let pngData = try XCTUnwrap(DashboardRenderer.encodePNG(baseCG))
        let pngURL = tempDir.appendingPathComponent("mascot.png")
        try pngData.write(to: pngURL)

        let spriteKey = "__hot__/test.sprite/mascot"
        let cache = DashSpriteCache(byteLimit: 512 * 1024)
        cache.setAssetURLResolver { key in
            key == spriteKey ? pngURL : nil
        }

        // 1. Varying pixel dimensions every call (animated breathing sprite) MUST NOT create scaled entries or evict raw.
        for dim in stride(from: 120, through: 81, by: -1) {
            let img = try XCTUnwrap(cache.loadScaledImage(named: spriteKey, pixelWidth: dim, pixelHeight: dim))
            XCTAssertEqual(img.width, 128)
            XCTAssertEqual(img.height, 128)
            XCTAssertEqual(cache.rawEntryCount, 1)
            XCTAssertEqual(cache.scaledEntryCount, 0)
        }

        // 2. Repeating the same downscaled size promotes on the 2nd consecutive call and hits cache thereafter.
        let first64 = try XCTUnwrap(cache.loadScaledImage(named: spriteKey, pixelWidth: 64, pixelHeight: 64))
        XCTAssertEqual(first64.width, 128)
        XCTAssertEqual(cache.scaledEntryCount, 0)
        XCTAssertEqual(cache.rawEntryCount, 1)

        let second64 = try XCTUnwrap(cache.loadScaledImage(named: spriteKey, pixelWidth: 64, pixelHeight: 64))
        XCTAssertEqual(second64.width, 64)
        XCTAssertEqual(second64.height, 64)
        XCTAssertEqual(cache.scaledEntryCount, 1)
        XCTAssertEqual(cache.rawEntryCount, 1)

        let third64 = try XCTUnwrap(cache.loadScaledImage(named: spriteKey, pixelWidth: 64, pixelHeight: 64))
        XCTAssertTrue((third64 as AnyObject) === (second64 as AnyObject))
        XCTAssertEqual(cache.scaledEntryCount, 1)

        // 3. Per-sprite cap of at most 2 cached scaled variants per sprite name.
        _ = try XCTUnwrap(cache.loadScaledImage(named: spriteKey, pixelWidth: 48, pixelHeight: 48))
        let second48 = try XCTUnwrap(cache.loadScaledImage(named: spriteKey, pixelWidth: 48, pixelHeight: 48))
        XCTAssertEqual(second48.width, 48)
        XCTAssertEqual(cache.scaledEntryCount, 2)

        _ = try XCTUnwrap(cache.loadScaledImage(named: spriteKey, pixelWidth: 32, pixelHeight: 32))
        let second32 = try XCTUnwrap(cache.loadScaledImage(named: spriteKey, pixelWidth: 32, pixelHeight: 32))
        XCTAssertEqual(second32.width, 32)
        XCTAssertEqual(cache.scaledEntryCount, 2)

        // Oldest variant (64x64) was evicted to enforce the 2-variant cap -> returns base on 1st re-sight.
        let reSight64 = try XCTUnwrap(cache.loadScaledImage(named: spriteKey, pixelWidth: 64, pixelHeight: 64))
        XCTAssertEqual(reSight64.width, 128)
        XCTAssertEqual(cache.scaledEntryCount, 2)

        // 4. Evicting hot theme sprites clears lastScaledCandidate too so post-eviction requires 2 hits again.
        cache.evictHotThemeSprites(installId: "test.sprite")
        XCTAssertEqual(cache.rawEntryCount, 0)
        XCTAssertEqual(cache.scaledEntryCount, 0)

        let postEvict1 = try XCTUnwrap(cache.loadScaledImage(named: spriteKey, pixelWidth: 64, pixelHeight: 64))
        XCTAssertEqual(postEvict1.width, 128)
        XCTAssertEqual(cache.scaledEntryCount, 0)

        let postEvict2 = try XCTUnwrap(cache.loadScaledImage(named: spriteKey, pixelWidth: 64, pixelHeight: 64))
        XCTAssertEqual(postEvict2.width, 64)
        XCTAssertEqual(cache.scaledEntryCount, 1)

        cache.clear()
        XCTAssertEqual(cache.entryCount, 0)
        XCTAssertEqual(cache.byteCount, 0)

        // 5. Tight budget: oversized scaled variant (> byteLimit / 2) never populates scaled cache or evicts raw entry.
        let tightCache = DashSpriteCache(byteLimit: 96 * 1024)
        tightCache.setAssetURLResolver { key in
            key == spriteKey ? pngURL : nil
        }
        // 112x112x4 = 50,176 > 48 KB (byteLimit / 2): repeated calls must return base without caching scaled entries.
        for _ in 0..<4 {
            let img = try XCTUnwrap(tightCache.loadScaledImage(named: spriteKey, pixelWidth: 112, pixelHeight: 112))
            XCTAssertEqual(img.width, 128)
            XCTAssertEqual(tightCache.rawEntryCount, 1)
            XCTAssertEqual(tightCache.scaledEntryCount, 0)
        }
    }

    func testStaticSpriteCacheKeyDifferentiatesFontDesign() throws {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        let ctx = try XCTUnwrap(CGContext(
            data: nil,
            width: 200,
            height: 200,
            bitsPerComponent: 8,
            bytesPerRow: 200 * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ))
        ctx.translateBy(x: 0, y: 200)
        ctx.scaleBy(x: 1, y: -1)

        let vectorCache = DashVectorRenderCache()
        let canvas = CoreGraphicsDashCanvas(
            ctx: ctx,
            screen: .standard5Inch,
            colorSpace: colorSpace,
            vectorCache: vectorCache
        )

        canvas.setFontDesign(design: .standard)
        canvas.drawCachedTransparentSprite(cacheKey: "dial_scale", cx: 100, cy: 100, halfExtent: 40) { c, cx, cy in
            c.drawText(text: "80", x: cx, y: cy, size: 16, weight: .bold, color: rgba(255, 255, 255, 1), align: .center)
        }
        XCTAssertEqual(vectorCache.totalEntryCount, 1)

        canvas.setFontDesign(design: .mecha)
        canvas.drawCachedTransparentSprite(cacheKey: "dial_scale", cx: 100, cy: 100, halfExtent: 40) { c, cx, cy in
            c.drawText(text: "80", x: cx, y: cy, size: 16, weight: .bold, color: rgba(255, 255, 255, 1), align: .center)
        }
        XCTAssertEqual(vectorCache.totalEntryCount, 2)

        canvas.drawCachedTransparentSprite(cacheKey: "dial_scale", cx: 100, cy: 100, halfExtent: 56) { c, cx, cy in
            c.drawText(text: "80", x: cx, y: cy, size: 16, weight: .bold, color: rgba(255, 255, 255, 1), align: .center)
        }
        XCTAssertEqual(vectorCache.totalEntryCount, 3)
    }

    func testCockpitFullFrameAndClippedTranslatedNonIntegerScalePixelParity() throws {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue

        func maxChannelDiff(_ a: [UInt8], _ b: [UInt8], width w: Int) -> (diff: Int, x: Int, y: Int, ch: Int, av: UInt8, bv: UInt8) {
            var best = (diff: 0, x: 0, y: 0, ch: 0, av: UInt8(0), bv: UInt8(0))
            for i in 0..<min(a.count, b.count) {
                let d = abs(Int(a[i]) - Int(b[i]))
                if d > best.diff {
                    let px = i / 4
                    best = (d, px % w, px / w, i % 4, a[i], b[i])
                }
            }
            return best
        }

        // 1. Full CockpitThemeRenderer frame parity (exercises drawCachedTransparentSprite +
        //    drawGradientText + drawMachinedChromeBezel + drawPowerBar together).
        let snap = CanvasTelemetrySnapshot(
            signals: RenderSignals(
                snapshot: UnifiedRideSnapshot(speedKmh: 62.0, powerWatts: 1350.0, batteryPercent: 82),
                nowUptime: 25.0
            )
        )
        for scale in [CGFloat(1.0), CGFloat(2.0)] {
            let lw = 848
            let lh = 480
            let pw = Int(CGFloat(lw) * scale)
            let ph = Int(CGFloat(lh) * scale)
            func renderCockpit(cache: DashVectorRenderCache?) -> [UInt8] {
                var pixels = [UInt8](repeating: 0, count: pw * ph * 4)
                let ok = pixels.withUnsafeMutableBytes { buf -> Bool in
                    guard let base = buf.baseAddress,
                          let ctx = CGContext(
                              data: base,
                              width: pw,
                              height: ph,
                              bitsPerComponent: 8,
                              bytesPerRow: pw * 4,
                              space: colorSpace,
                              bitmapInfo: bitmapInfo
                          ) else { return false }
                    ctx.translateBy(x: 0, y: CGFloat(ph))
                    ctx.scaleBy(x: scale, y: -scale)
                    ctx.setAllowsAntialiasing(true)
                    ctx.setShouldAntialias(true)
                    ctx.setAllowsFontSmoothing(true)
                    ctx.setShouldSmoothFonts(true)
                    let canvas = CoreGraphicsDashCanvas(
                        ctx: ctx,
                        screen: .standard5Inch,
                        colorSpace: colorSpace,
                        vectorCache: cache,
                        shadowScale: scale
                    )
                    let pfx = CanvasPowerFXState()
                    let rfx = ReactiveThemeState()
                    CockpitThemeRenderer.render(canvas: canvas, powerFX: pfx, reactiveFX: rfx, snapshot: snap)
                    return true
                }
                XCTAssertTrue(ok)
                return pixels
            }

            let localCache = DashVectorRenderCache()
            let direct = renderCockpit(cache: nil)
            let miss = renderCockpit(cache: localCache)
            let hit = renderCockpit(cache: localCache)
            XCTAssertGreaterThan(localCache.totalEntryCount, 0)
            XCTAssertEqual(miss, hit, "Cockpit cache hit must be bit-identical to miss at scale=\(scale)")
            let delta = maxChannelDiff(direct, hit, width: pw)
            XCTAssertLessThanOrEqual(
                delta.diff,
                3,
                "Cockpit full-frame parity mismatch at scale=\(scale) (\(delta.x),\(delta.y)) ch=\(delta.ch): direct=\(delta.av) cached=\(delta.bv)"
            )
        }

        // 2. Active translate + clipOutKeepouts() + non-integer scale (1280 / 848) parity.
        let nonIntScale = CGFloat(1280.0 / 848.0)
        let pw = 1280
        let ph = 720
        let keepoutProfile = CanvasScreenProfile(
            id: "test_keepout",
            displayName: "Keepout Test",
            width: 848,
            height: 480,
            physicalInches: 5.0,
            topInset: 24,
            bottomInset: 16,
            leftInset: 12,
            rightInset: 12,
            floatingAnchor: .topRight,
            floatingKeepout: DashRect(x: 340, y: 120, width: 120, height: 90),
            extraKeepouts: [],
            backingScale: Double(nonIntScale)
        )
        func renderClipped(cache: DashVectorRenderCache?) -> [UInt8] {
            var pixels = [UInt8](repeating: 0, count: pw * ph * 4)
            let ok = pixels.withUnsafeMutableBytes { buf -> Bool in
                guard let base = buf.baseAddress,
                      let ctx = CGContext(
                          data: base,
                          width: pw,
                          height: ph,
                          bitsPerComponent: 8,
                          bytesPerRow: pw * 4,
                          space: colorSpace,
                          bitmapInfo: bitmapInfo
                      ) else { return false }
                ctx.translateBy(x: 0, y: CGFloat(ph))
                ctx.scaleBy(x: nonIntScale, y: -nonIntScale)
                ctx.setAllowsAntialiasing(true)
                ctx.setShouldAntialias(true)
                ctx.setAllowsFontSmoothing(true)
                ctx.setShouldSmoothFonts(true)
                let canvas = CoreGraphicsDashCanvas(
                    ctx: ctx,
                    screen: keepoutProfile,
                    colorSpace: colorSpace,
                    vectorCache: cache,
                    shadowScale: nonIntScale
                )
                canvas.fillRect(rect: DashRect(x: 0, y: 0, width: 848, height: 480), color: rgba(4, 8, 16, 1))
                canvas.save()
                canvas.clipOutKeepouts()
                canvas.translate(dx: 17.35, dy: 9.65)
                canvas.drawGradientText(
                    text: "98",
                    x: 360.2,
                    y: 155.4,
                    size: 64,
                    colors: [rgba(255, 255, 255, 1), rgba(246, 28, 48, 1)],
                    glowColor: rgba(246, 28, 48, 0.55),
                    skew: 0.08,
                    align: .center,
                    kern: -1.0,
                    horizontal: false
                )
                canvas.drawCachedTransparentSprite(cacheKey: "clipped_dial", cx: 360.2, cy: 155.4, halfExtent: 85.0) { c, cx, cy in
                    c.drawArc(cx: cx, cy: cy, radius: 72, startDeg: 0, endDeg: 360, color: rgba(120, 210, 255, 0.9), lineWidth: 2.5, cap: .round)
                    c.drawText(text: "80", x: cx, y: cy - 45, size: 16, weight: .bold, color: rgba(240, 245, 255, 1), align: .center)
                }
                canvas.restore()
                return true
            }
            XCTAssertTrue(ok)
            return pixels
        }
        let clipCache = DashVectorRenderCache()
        let clipDirect = renderClipped(cache: nil)
        let clipMiss = renderClipped(cache: clipCache)
        let clipHit = renderClipped(cache: clipCache)
        XCTAssertGreaterThan(clipCache.totalEntryCount, 0)
        XCTAssertEqual(clipMiss, clipHit)

        // Verify exact keepout masking (interior untouched) and exact <= 3 LSB parity everywhere
        // outside the 1-pixel fractional device-space clip seam where multi-pass direct drawing
        // double-blends the fractional clip alpha vs single-pass cached compositing.
        let kMinX = 340.0 * Double(nonIntScale)
        let kMaxX = 460.0 * Double(nonIntScale)
        let kMinY = 120.0 * Double(nonIntScale)
        let kMaxY = 210.0 * Double(nonIntScale)
        var nonBgPixels = 0
        var interiorChecked = 0
        var worstOutsideSeam = (diff: 0, x: 0, y: 0, ch: 0, av: UInt8(0), bv: UInt8(0))
        for y in 0..<ph {
            let nearHorizontalEdge = abs(Double(y) - kMinY) <= 1.5 || abs(Double(y) - kMaxY) <= 1.5
            for x in 0..<pw {
                let idx = (y * pw + x) * 4
                let inInterior = Double(x) > (kMinX + 1.5) && Double(x) < (kMaxX - 1.5)
                    && Double(y) > (kMinY + 1.5) && Double(y) < (kMaxY - 1.5)
                if inInterior {
                    interiorChecked += 1
                    XCTAssertEqual(clipHit[idx], 16, "Keepout interior B channel corrupted at (\(x),\(y))")
                    XCTAssertEqual(clipHit[idx + 1], 8, "Keepout interior G channel corrupted at (\(x),\(y))")
                    XCTAssertEqual(clipHit[idx + 2], 4, "Keepout interior R channel corrupted at (\(x),\(y))")
                    continue
                }
                if clipHit[idx] != 16 || clipHit[idx + 1] != 8 || clipHit[idx + 2] != 4 {
                    nonBgPixels += 1
                }
                let nearVerticalEdge = abs(Double(x) - kMinX) <= 1.5 || abs(Double(x) - kMaxX) <= 1.5
                let onKeepoutSeam = (nearVerticalEdge && Double(y) >= kMinY - 1.5 && Double(y) <= kMaxY + 1.5)
                    || (nearHorizontalEdge && Double(x) >= kMinX - 1.5 && Double(x) <= kMaxX + 1.5)
                if onKeepoutSeam { continue }
                for c in 0..<4 {
                    let d = abs(Int(clipDirect[idx + c]) - Int(clipHit[idx + c]))
                    if d > worstOutsideSeam.diff {
                        worstOutsideSeam = (d, x, y, c, clipDirect[idx + c], clipHit[idx + c])
                    }
                }
            }
        }
        XCTAssertGreaterThan(interiorChecked, 10_000)
        XCTAssertGreaterThan(nonBgPixels, 2_000)
        XCTAssertLessThanOrEqual(
            worstOutsideSeam.diff,
            3,
            "Clipped+translated non-integer scale parity mismatch at (\(worstOutsideSeam.x),\(worstOutsideSeam.y)) ch=\(worstOutsideSeam.ch): direct=\(worstOutsideSeam.av) cached=\(worstOutsideSeam.bv)"
        )
    }

    func testVectorCacheSafelyHandlesNonFiniteAndExtremeCoordinates() throws {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        let ctx = try XCTUnwrap(CGContext(
            data: nil,
            width: 128,
            height: 128,
            bitsPerComponent: 8,
            bytesPerRow: 128 * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ))
        ctx.translateBy(x: 0, y: 128)
        ctx.scaleBy(x: 1, y: -1)
        let cache = DashVectorRenderCache()
        let canvas = CoreGraphicsDashCanvas(ctx: ctx, screen: .standard5Inch, colorSpace: colorSpace, vectorCache: cache)

        canvas.drawGradientText(
            text: "88", x: 1e20, y: 1e20, size: 1e18,
            colors: [rgba(255, 255, 255, 1), rgba(255, 0, 0, 1)],
            glowColor: rgba(255, 0, 0, 0.5), skew: 1e18, align: .center, kern: 1e18, horizontal: false
        )
        let badReading = CanvasPowerReading(
            watts: 1200, outputScale: 2000, regenScale: 1000,
            outputFrac: .nan, regenFrac: .infinity, holdFrac: 0.5,
            level: .sport, flash: .nan
        )
        XCTAssertFalse(canvas.tryDrawCachedPowerBar(
            rect: DashRect(x: .nan, y: 10, width: 100, height: 24),
            segments: 10, reading: badReading, dark: true, regenShare: .infinity, skew: 1e20
        ))
        XCTAssertFalse(canvas.tryDrawCachedChromeBezel(
            cx: 1e20, cy: 1e20, radius: 1e18, outerWidth: 1e18, withTopBloom: true, alpha: 1.0
        ))
        canvas.drawCachedTransparentSprite(cacheKey: "extreme", cx: 1e20, cy: 1e20, halfExtent: 1e18) { _, _, _ in }
        canvas.drawImage(
            name: "missing", cx: 0, cy: 0, width: 1e20, height: 1e20,
            anchorX: 0.5, anchorY: 0.5, rotationDeg: 0, scaleX: 1e10, scaleY: 1e10, alpha: 1.0, additive: false
        )
        XCTAssertEqual(cache.totalEntryCount, 0)
    }

    func testWholeFrameReuseDoesNotFreezePendingVirtualPowerGearShift() throws {
        let renderer = DashboardRenderer()
        let surface = RenderSurfaceContext()
        let profile = DashScreenProfiles.standard848x480
        let fixedDate = Date(timeIntervalSince1970: 1_700_000_000)

        // Start steady at 500W (virtual gear 1) with peakPowerWatts=3000 so steady 1500W settles in .sport (not 3Hz .max flash).
        let ride500 = UnifiedRideSnapshot(timestamp: fixedDate, peakPowerWatts: 3000.0, speedKmh: 20.0, powerWatts: 500.0)
        var t = 10.0
        for _ in 0..<20 {
            t += 1.0 / 30.0
            _ = try XCTUnwrap(renderer.renderPixelBuffer(
                themeID: "cockpit",
                signals: RenderSignals(snapshot: ride500, nowUptime: t),
                screenProfile: profile,
                surface: surface
            ))
        }

        // First jump to 1200W to trigger gear 1 -> 2 (resetting `powerDialGearHoldSec` to 0.0).
        let ride1200 = UnifiedRideSnapshot(timestamp: fixedDate, peakPowerWatts: 3000.0, speedKmh: 20.0, powerWatts: 1200.0)
        for _ in 0..<12 {
            t += 1.0 / 30.0
            _ = try XCTUnwrap(renderer.renderPixelBuffer(
                themeID: "cockpit",
                signals: RenderSignals(snapshot: ride1200, nowUptime: t),
                screenProfile: profile,
                surface: surface
            ))
        }

        // Immediately hold steady at 2500W: `powerDialWattsSmooth` converges while `powerDialGearHoldSec < 0.50s`
        // (waiting to shift gear 2 -> 3). Whole-frame reuse MUST NOT freeze `powerDialGearHoldSec` before shift.
        let ride2500 = UnifiedRideSnapshot(timestamp: fixedDate, peakPowerWatts: 3000.0, speedKmh: 20.0, powerWatts: 2500.0)
        let hitsAtHoldStart = surface.cachedFrameHitCount
        for _ in 0..<12 {
            t += 1.0 / 30.0
            _ = try XCTUnwrap(renderer.renderPixelBuffer(
                themeID: "cockpit",
                signals: RenderSignals(snapshot: ride2500, nowUptime: t),
                screenProfile: profile,
                surface: surface
            ))
        }
        XCTAssertEqual(
            surface.cachedFrameHitCount,
            hitsAtHoldStart,
            "Whole-frame reuse must not engage while virtual power gear upshift is still pending"
        )

        // Continue stepping until gear 2 -> 3 + spring-drop needle reset + rheo peak hold settle.
        for _ in 0..<90 {
            t += 1.0 / 30.0
            _ = try XCTUnwrap(renderer.renderPixelBuffer(
                themeID: "cockpit",
                signals: RenderSignals(snapshot: ride2500, nowUptime: t),
                screenProfile: profile,
                surface: surface
            ))
        }
        // Now drop back to steady 1500W (below 2200W peak burst threshold and in .sport) and verify reuse resumes after settle.
        let ride1500 = UnifiedRideSnapshot(timestamp: fixedDate, peakPowerWatts: 3000.0, speedKmh: 20.0, powerWatts: 1500.0)
        for _ in 0..<90 {
            t += 1.0 / 30.0
            _ = try XCTUnwrap(renderer.renderPixelBuffer(
                themeID: "cockpit",
                signals: RenderSignals(snapshot: ride1500, nowUptime: t),
                screenProfile: profile,
                surface: surface
            ))
        }
        let hitsAfterSettle = surface.cachedFrameHitCount
        for _ in 0..<10 {
            t += 1.0 / 30.0
            _ = try XCTUnwrap(renderer.renderPixelBuffer(
                themeID: "cockpit",
                signals: RenderSignals(snapshot: ride1500, nowUptime: t),
                screenProfile: profile,
                surface: surface
            ))
        }
        XCTAssertGreaterThan(
            surface.cachedFrameHitCount,
            hitsAfterSettle,
            "Steady 1500W should engage whole-frame reuse once virtual gear shift & needle fully settle"
        )
    }
}
