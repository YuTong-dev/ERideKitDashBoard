import CoreVideo
import CryptoKit
import ERideDomain
import ERideRendering
import ERideThemeEngine
import Foundation
import PluginThemeMarketNinebot
import XCTest

final class FluxVMAndSecurityTests: XCTestCase {

    // MARK: - Test Helpers

    private final class RecordingDashCanvas: DashCanvas {
        var screen: CanvasScreenProfile
        var hasCustomWallpaper: Bool = false
        var drawnTexts: [String] = []
        var drawnImageKeys: [String] = []
        var clipKeepoutsCount: Int = 0
        var saveCount: Int = 0
        var restoreCount: Int = 0
        var fillRectCount: Int = 0
        var strokePathCount: Int = 0

        init(screen: CanvasScreenProfile = .standard5Inch) {
            self.screen = screen
        }

        func save() { saveCount += 1 }
        func restore() { restoreCount += 1 }
        func translate(dx: Double, dy: Double) {}
        func scale(sx: Double, sy: Double) {}
        func clipRect(rect: DashRect) {}
        func clipPath(path: DashPath, evenOdd: Bool) {}
        func clipStrokedPath(path: DashPath, lineWidth: Double, cap: DashLineCap, join: DashLineJoin) {}
        func clipOutKeepouts() { clipKeepoutsCount += 1 }
        func setShadow(blur: Double, color: DashColor) {}
        func clearShadow() {}
        func setFontDesign(design: DashFontDesign) {}
        func fillRect(rect: DashRect, color: DashColor) { fillRectCount += 1 }
        func fillPath(path: DashPath, color: DashColor) {}
        func strokePath(path: DashPath, color: DashColor, lineWidth: Double, cap: DashLineCap, join: DashLineJoin, dash: [Double]?) {
            strokePathCount += 1
        }
        func fillCircle(cx: Double, cy: Double, radius: Double, color: DashColor) {}
        func drawLine(x1: Double, y1: Double, x2: Double, y2: Double, color: DashColor, width: Double, cap: DashLineCap) {}
        func drawArc(cx: Double, cy: Double, radius: Double, startDeg: Double, endDeg: Double, color: DashColor, lineWidth: Double, cap: DashLineCap) {}
        func drawPill(rect: DashRect, fill: DashColor, stroke: DashColor, radius: Double) {}
        func drawSolidCard(rect: DashRect, fill: DashColor, stroke: DashColor, radius: Double) {}
        func drawGlassCard(rect: DashRect) {}
        func fillLinearGradient(rect: DashRect, x1: Double, y1: Double, x2: Double, y2: Double, colors: [DashColor], locations: [Double]?) {}
        func drawRadialGlow(cx: Double, cy: Double, radius: Double, innerColor: DashColor, outerColor: DashColor) {}
        func drawRadialGradient(cx: Double, cy: Double, radius: Double, colors: [DashColor], locations: [Double]) {}
        func drawText(text: String, x: Double, y: Double, size: Double, weight: DashFontWeight, color: DashColor, align: DashTextAlign, monoDigits: Bool, glowColor: DashColor?, skew: Double, kern: Double, strokeColor: DashColor?, strokeWidthPercent: Double) {
            drawnTexts.append(text)
        }
        func drawGradientText(text: String, x: Double, y: Double, size: Double, colors: [DashColor], glowColor: DashColor, skew: Double, align: DashTextAlign, kern: Double, horizontal: Bool) {
            drawnTexts.append(text)
        }
        func drawImage(name: String, cx: Double, cy: Double, width: Double, height: Double, anchorX: Double, anchorY: Double, rotationDeg: Double, scaleX: Double, scaleY: Double, alpha: Double, additive: Bool) {
            drawnImageKeys.append(name)
        }
        func drawCustomWallpaper(rect: DashRect) {}
    }

    /// Minimal valid 1x1 RGBA PNG header + IHDR + IDAT + IEND for deterministic offline tests.
    private static func makeMinimalPNGData() -> Data {
        // 1x1 red pixel PNG (67 bytes, valid CRC)
        let bytes: [UInt8] = [
            0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
            0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
            0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
            0x08, 0x02, 0x00, 0x00, 0x00, 0x90, 0x77, 0x53,
            0xDE, 0x00, 0x00, 0x00, 0x0C, 0x49, 0x44, 0x41,
            0x54, 0x08, 0xD7, 0x63, 0xF8, 0xCF, 0xC0, 0x00,
            0x00, 0x03, 0x01, 0x01, 0x00, 0x18, 0xDD, 0x8D,
            0xB0, 0x00, 0x00, 0x00, 0x00, 0x49, 0x45, 0x4E,
            0x44, 0xAE, 0x42, 0x60, 0x82
        ]
        return Data(bytes)
    }

    private struct ZipEntrySpec {
        let name: String
        let data: Data
        let versionMadeBy: UInt16
        let externalAttr: UInt32
        let overrideCRC: UInt32?

        init(
            name: String,
            data: Data,
            versionMadeBy: UInt16 = 0x031E,
            externalAttr: UInt32 = 0x81A4_0000,
            overrideCRC: UInt32? = nil
        ) {
            self.name = name
            self.data = data
            self.versionMadeBy = versionMadeBy
            self.externalAttr = externalAttr
            self.overrideCRC = overrideCRC
        }
    }

    /// Pure-Swift Store (method 0) ZIP builder for deterministic offline security & integration tests.
    private static func buildStoreZip(entries: [ZipEntrySpec]) -> Data {
        func appendU16(_ buf: inout Data, _ v: UInt16) {
            var le = v.littleEndian
            buf.append(Data(bytes: &le, count: 2))
        }
        func appendU32(_ buf: inout Data, _ v: UInt32) {
            var le = v.littleEndian
            buf.append(Data(bytes: &le, count: 4))
        }

        var body = Data()
        var central = Data()

        for entry in entries {
            let nameData = Data(entry.name.utf8)
            let crc = entry.overrideCRC ?? SafeZipExtractor.crc32(entry.data)
            let size = UInt32(entry.data.count)
            let localOffset = UInt32(body.count)

            // Local file header
            appendU32(&body, 0x04034b50)
            appendU16(&body, 20)
            appendU16(&body, 0)
            appendU16(&body, 0) // Store
            appendU16(&body, 0)
            appendU16(&body, 0)
            appendU32(&body, crc)
            appendU32(&body, size)
            appendU32(&body, size)
            appendU16(&body, UInt16(nameData.count))
            appendU16(&body, 0)
            body.append(nameData)
            body.append(entry.data)

            // Central directory header
            appendU32(&central, 0x02014b50)
            appendU16(&central, entry.versionMadeBy)
            appendU16(&central, 20)
            appendU16(&central, 0)
            appendU16(&central, 0) // Store
            appendU16(&central, 0)
            appendU16(&central, 0)
            appendU32(&central, crc)
            appendU32(&central, size)
            appendU32(&central, size)
            appendU16(&central, UInt16(nameData.count))
            appendU16(&central, 0)
            appendU16(&central, 0)
            appendU16(&central, 0)
            appendU16(&central, 0)
            appendU32(&central, entry.externalAttr)
            appendU32(&central, localOffset)
            central.append(nameData)
        }

        let cdOffset = UInt32(body.count)
        let cdSize = UInt32(central.count)

        var out = Data()
        out.append(body)
        out.append(central)

        // EOCD
        appendU32(&out, 0x06054b50)
        appendU16(&out, 0)
        appendU16(&out, 0)
        appendU16(&out, UInt16(entries.count))
        appendU16(&out, UInt16(entries.count))
        appendU32(&out, cdSize)
        appendU32(&out, cdOffset)
        appendU16(&out, 0)
        return out
    }

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ERideThemeEngineTests_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: dir)
        }
        return dir
    }

    // MARK: - 1. End-to-End NinebotDash Dialect Compatibility + Store + DashboardRenderer

    func testNinebotDialectEndToEndInstallCacheAndRender() throws {
        let tempDir = try makeTempDir()
        let dialect = NinebotThemeMarketDialect()
        let store = HotThemeStore(baseDirectory: tempDir, dialects: [dialect])

        let manifestJSON = """
        {
          "schemaVersion": 1,
          "engine": "flux-swift-v1",
          "id": "orbital_post",
          "name": "Orbital Post",
          "subtitle": "Community dialect compatibility test",
          "version": "1.2.3",
          "author": "community",
          "entryFile": "theme.swift",
          "entry": "drawOrbitalTheme",
          "nitroEntry": "drawOrbitalBoost",
          "assets": ["assets/badge.png"],
          "capabilities": {
            "requiresNinebotBLE": true,
            "supportsMap": false,
            "supportsNitro": true,
            "supportsWallpaper": false
          }
        }
        """

        let themeSwift = """
        // @ninebot-theme
        // id: orbital_post
        // name: Orbital Post
        // entry: drawOrbitalTheme
        func drawOrbitalTheme(canvas: DashCanvas, powerFX: PowerFXState, reactiveFX: ReactiveThemeState, s: TelemetrySnapshot) {
            let m = computeScaleMetrics(screen: canvas.screen)
            let bounds = DashRect(x: 0.0, y: 0.0, width: canvas.screen.width, height: canvas.screen.height)
            let topBar = NINEBOT_TOP_BAR
            let rightBox = NINEBOT_RIGHT_BOX
            let leftBox = NINEBOT_LEFT_NAV_BOX
            canvas.save()
            canvas.clipOutNinebotKeepouts()
            canvas.fillRect(rect: bounds, color: rgba(8.0, 12.0, 20.0, 1.0))

            let screenLabel = canvas.screen.id == "5inch" ? "SCREEN_5INCH_OK" : canvas.screen.id
            canvas.drawText(text: screenLabel, x: topBar.midX, y: mHy(m, 20.0), size: mSp(m, 16.0), weight: .bold, color: rgba(255.0, 255.0, 255.0, 1.0), align: .center)

            let gearTag = s.vehicleGear.source == .ninebotBLE ? "GEAR_BLE_OK" : "GEAR_OTHER"
            canvas.drawText(text: gearTag, x: rightBox.midX, y: 80.0, size: 14.0, weight: .semibold, color: rgba(0.0, 220.0, 255.0, 1.0), align: .center)

            let batTag = s.batterySourceKind == BatterySourceKind.xiaohaBLE ? "BAT_PASSIVE_OK" : "BAT_OTHER"
            canvas.drawText(text: batTag, x: leftBox.midX, y: 80.0, size: 14.0, weight: .semibold, color: rgba(120.0, 255.0, 160.0, 1.0), align: .center)

            let pwrText = TelemetrySnapshot.formatPower(s.vehiclePowerWatts, compact: true)
            canvas.drawText(text: pwrText, x: 424.0, y: 200.0, size: 24.0, weight: .heavy, color: rgba(255.0, 180.0, 40.0, 1.0), align: .center)

            canvas.drawImage(name: "badge", cx: 200.0, cy: 200.0, width: 32.0, height: 32.0)
            canvas.restore()
        }

        func drawOrbitalBoost(canvas: DashCanvas, ctx: NitroEffectContext) {
            let label = ctx.s.nitro.isActive ? "BOOST_CUSTOM_ACTIVE" : "BOOST_IDLE"
            canvas.drawText(text: label, x: 424.0, y: 360.0, size: 22.0, weight: .heavy, color: rgba(0.0, 255.0, 220.0, 1.0), align: .center)
        }
        """

        let zipData = Self.buildStoreZip(entries: [
            ZipEntrySpec(name: "orbital-post-main/theme.json", data: Data(manifestJSON.utf8)),
            ZipEntrySpec(name: "orbital-post-main/theme.swift", data: Data(themeSwift.utf8)),
            ZipEntrySpec(name: "orbital-post-main/assets/badge.png", data: Self.makeMinimalPNGData())
        ])

        let installed = try store.installFromZipData(
            zipData,
            sourceKind: .zip,
            sourceURL: "https://github.com/community/orbital-post",
            ownerSlug: "community"
        )
        XCTAssertEqual(installed.installId, "hot.community.orbital_post")
        XCTAssertTrue(installed.manifest.capabilities.requiresVehicleTelemetry)
        XCTAssertTrue(installed.manifest.hasCustomBoostEffect)

        // Verify descriptor and sprite URL resolver
        let desc = installed.toThemeDescriptor()
        XCTAssertEqual(desc.id, "hot.community.orbital_post")
        XCTAssertTrue(desc.hasCustomBoostEffect)
        let scopedKey = "__hot__/\(installed.installId)/badge"
        let resolvedAsset = store.resolveAssetURL(scopedKey: scopedKey)
        XCTAssertNotNil(resolvedAsset)

        // Reload from disk in a fresh HotThemeStore to verify .fluxbc bytecode cache
        let reloadedStore = HotThemeStore(baseDirectory: tempDir, dialects: [dialect])
        XCTAssertEqual(reloadedStore.installedThemes().count, 1)
        XCTAssertNotNil(reloadedStore.executable(for: installed.installId))

        // Render end-to-end through DashboardRenderer + RecordingDashCanvas
        let renderer = DashboardRenderer()
        renderer.hotThemeDelegate = reloadedStore
        renderer.spriteCache.setAssetURLResolver { key in
            reloadedStore.resolveAssetURL(scopedKey: key)
        }

        let ride = UnifiedRideSnapshot(
            timestamp: Date(timeIntervalSince1970: 1_700_000_000),
            uptime: 42.0,
            speedKmh: 62.0,
            powerWatts: 2400.0,
            batteryPercent: 84.0,
            vehicleHeadConnected: true,
            vehicleGear: VehicleGearReading(rawValue: 3, label: "S", source: .vehicleHead),
            boost: BoostReading(isEnabled: true, hasTank: true, isOpen: true, isActive: true, levelPercent: 80.0, intensity: 0.9, isHardwareSource: false, colorId: "cyan", strobeDelaySec: 0.0)
        )
        let signals = RenderSignals(snapshot: ride, nowUptime: 42.0)

        let canvas = RecordingDashCanvas(screen: CanvasScreenProfile(from: .standard848x480))
        renderer.renderCanvasTheme(themeID: installed.installId, canvas: canvas, signals: signals)

        XCTAssertGreaterThanOrEqual(canvas.clipKeepoutsCount, 1)
        XCTAssertTrue(canvas.drawnTexts.contains("SCREEN_5INCH_OK"), "Expected dialect screen.id='5inch', got \(canvas.drawnTexts)")
        XCTAssertTrue(canvas.drawnTexts.contains("GEAR_BLE_OK"), "Expected VehicleGearSource.ninebotBLE -> .vehicleHead, got \(canvas.drawnTexts)")
        XCTAssertTrue(canvas.drawnTexts.contains("2.4kW"), "Expected TelemetrySnapshot.formatPower compact output, got \(canvas.drawnTexts)")
        XCTAssertTrue(canvas.drawnTexts.contains("BOOST_CUSTOM_ACTIVE"), "Expected custom nitroEntry execution, got \(canvas.drawnTexts)")
        XCTAssertTrue(canvas.drawnImageKeys.contains(scopedKey), "Expected scoped sprite key \(scopedKey), got \(canvas.drawnImageKeys)")
        XCTAssertEqual(canvas.saveCount, canvas.restoreCount)

        // Verify actual CoreGraphics CGImage + PNG export succeeds with zero errors
        let cgImage = renderer.renderCGImage(themeID: installed.installId, signals: signals, screenProfile: .standard848x480)
        XCTAssertNotNil(cgImage)
        if let cgImage {
            let png = DashboardRenderer.encodePNG(cgImage)
            XCTAssertNotNil(png)
            XCTAssertGreaterThan(png?.count ?? 0, 100)
        }
    }

    // MARK: - 2. Header Markers, Monorepo Detection & Reserved ID Checks

    func testHeaderMarkerRequiresMatchingDialectAndReservedIdRejected() throws {
        let singleFileNinebot = """
        // @ninebot-theme id=community_asuka name="Asuka" entry=drawTheme version="1.0.0" author="fan"
        func drawTheme(canvas: DashCanvas, powerFX: PowerFXState, reactiveFX: ReactiveThemeState, s: TelemetrySnapshot) {
            canvas.fillRect(rect: DashRect(x: 0.0, y: 0.0, width: 100.0, height: 100.0), color: rgba(0.0, 0.0, 0.0, 1.0))
        }
        """

        // Without Ninebot dialect registered, // @ninebot-theme is rejected
        XCTAssertThrowsError(try HotThemePackageParser.parse(files: ["asuka.swift": Data(singleFileNinebot.utf8)], dialects: []))

        // With Ninebot dialect registered, community ID "community_asuka" (and "asuka") is accepted
        let parsed = try HotThemePackageParser.parse(
            files: ["asuka.swift": Data(singleFileNinebot.utf8)],
            dialects: [NinebotThemeMarketDialect()]
        )
        XCTAssertEqual(parsed.manifest.id, "community_asuka")

        // Reserved built-in IDs ("cockpit", "bmw", "purespeed", etc.) MUST be rejected
        for reserved in ["cockpit", "bmw", "purespeed", "aurora", "track"] {
            let src = """
            // @eride-theme id=\(reserved) name="Conflict" entry=drawTheme
            func drawTheme(canvas: DashCanvas, powerFX: PowerFXState, reactiveFX: ReactiveThemeState, s: TelemetrySnapshot) {}
            """
            XCTAssertThrowsError(try HotThemePackageParser.parse(files: ["theme.swift": Data(src.utf8)])) { err in
                XCTAssertEqual(err as? HotThemePackageError, .reservedThemeId(reserved))
            }
        }

        // Community IDs like "asuka" or "firefly" are NOT reserved by ERideKitDashBoard
        let communitySrc = """
        // @eride-theme id=asuka name="Community Theme" entry=drawTheme
        func drawTheme(canvas: DashCanvas, powerFX: PowerFXState, reactiveFX: ReactiveThemeState, s: TelemetrySnapshot) {}
        """
        let communityParsed = try HotThemePackageParser.parse(files: ["theme.swift": Data(communitySrc.utf8)])
        XCTAssertEqual(communityParsed.manifest.id, "asuka")
    }

    func testMonorepoIndexDetectionAndSubpathSlicing() throws {
        let indexJSON = #"{"themes": ["themes/alpha", "themes/beta"]}"#
        let alphaSwift = """
        // @eride-theme id=alpha_dash name="Alpha" entry=drawTheme
        func drawTheme(canvas: DashCanvas, powerFX: PowerFXState, reactiveFX: ReactiveThemeState, s: TelemetrySnapshot) {}
        """
        let files: [String: Data] = [
            "ninebot-themes.json": Data(indexJSON.utf8),
            "themes/alpha/theme.swift": Data(alphaSwift.utf8)
        ]

        XCTAssertThrowsError(
            try HotThemePackageParser.parse(files: files, dialects: [NinebotThemeMarketDialect()])
        ) { err in
            XCTAssertEqual(err as? HotThemePackageError, .monorepoRequiresSelection(["themes/alpha", "themes/beta"]))
        }

        let parsed = try HotThemePackageParser.parse(
            files: files,
            subpath: "themes/alpha",
            dialects: [NinebotThemeMarketDialect()]
        )
        XCTAssertEqual(parsed.manifest.id, "alpha_dash")
    }

    // MARK: - 3. ZIP Sandbox Security Gates

    func testSafeZipBlocksZipSlipSymlinksFontsAndCRCMismatch() {
        // 1. Zip-Slip traversal
        let slipZip = Self.buildStoreZip(entries: [
            ZipEntrySpec(name: "../evil.swift", data: Data("print(1)".utf8))
        ])
        XCTAssertThrowsError(try SafeZipExtractor.extractFiles(from: slipZip)) { err in
            guard case SafeZipError.unsafePath = err else {
                XCTFail("Expected unsafePath, got \(err)")
                return
            }
        }

        // 2. Unix Symlink (S_IFLNK = 0xA000 << 16)
        let symlinkZip = Self.buildStoreZip(entries: [
            ZipEntrySpec(name: "theme.swift", data: Data("/etc/passwd".utf8), versionMadeBy: 0x031E, externalAttr: 0xA1FF_0000)
        ])
        XCTAssertThrowsError(try SafeZipExtractor.extractFiles(from: symlinkZip)) { err in
            guard case SafeZipError.symlinkRejected = err else {
                XCTFail("Expected symlinkRejected, got \(err)")
                return
            }
        }

        // 3. Forbidden font extension (.ttf / .otf)
        let fontZip = Self.buildStoreZip(entries: [
            ZipEntrySpec(name: "assets/custom.ttf", data: Data([0x00, 0x01, 0x00, 0x00]))
        ])
        XCTAssertThrowsError(try SafeZipExtractor.extractFiles(from: fontZip)) { err in
            guard case SafeZipError.forbiddenFileType = err else {
                XCTFail("Expected forbiddenFileType, got \(err)")
                return
            }
        }

        // 4. CRC-32 corruption
        let badCrcZip = Self.buildStoreZip(entries: [
            ZipEntrySpec(name: "theme.swift", data: Data("hello".utf8), overrideCRC: 0xDEADBEEF)
        ])
        XCTAssertThrowsError(try SafeZipExtractor.extractFiles(from: badCrcZip)) { err in
            guard case SafeZipError.crcMismatch = err else {
                XCTFail("Expected crcMismatch, got \(err)")
                return
            }
        }
    }

    // MARK: - 4. FluxVM Resource Quotas, Save-Depth Unwinding & Fail-Safe HUD

    func testFluxVMBudgetCapsAndSaveUnwindingFailSafeHUD() throws {
        // 1. Infinite loop hits instruction fuel cap, unwinds unbalanced saves, and draws fail-safe HUD
        let infiniteLoopSrc = """
        func drawTheme(canvas: DashCanvas, powerFX: PowerFXState, reactiveFX: ReactiveThemeState, s: TelemetrySnapshot) {
            canvas.save()
            canvas.save()
            var i = 0
            while true {
                i = i + 1
            }
        }
        """
        let loopProgram = try FluxCompiler.compile(source: infiniteLoopSrc, entryName: "drawTheme")
        let loopInst = try FluxRuntime.instantiate(program: loopProgram)
        let canvas = RecordingDashCanvas()
        let snap = CanvasTelemetrySnapshot(signals: RenderSignals(snapshot: UnifiedRideSnapshot(speedKmh: 52.0), nowUptime: 1.0))

        let err = FluxRuntime.renderTheme(
            instance: loopInst,
            installId: "hot.test.loop",
            canvas: canvas,
            powerFX: CanvasPowerFXState(),
            reactiveFX: ReactiveThemeState(),
            snapshot: snap
        )
        XCTAssertNotNil(err)
        XCTAssertEqual(canvas.saveCount, canvas.restoreCount, "Unbalanced saves MUST be unwound on VM fault")
        XCTAssertTrue(canvas.drawnTexts.contains("52"), "Fail-safe HUD should render fallback speed")

        // 2. Recursion depth > 32 triggers callDepthExceeded
        let recurseSrc = """
        func dive(_ n: Int) -> Int {
            return dive(n + 1)
        }
        func drawTheme(canvas: DashCanvas, powerFX: PowerFXState, reactiveFX: ReactiveThemeState, s: TelemetrySnapshot) {
            let _ = dive(0)
        }
        """
        let recProgram = try FluxCompiler.compile(source: recurseSrc, entryName: "drawTheme")
        let recInst = try FluxRuntime.instantiate(program: recProgram)
        let recCanvas = RecordingDashCanvas()
        let recErr = FluxRuntime.renderTheme(
            instance: recInst,
            installId: "hot.test.rec",
            canvas: recCanvas,
            powerFX: CanvasPowerFXState(),
            reactiveFX: ReactiveThemeState(),
            snapshot: snap
        )
        XCTAssertEqual(recErr, .callDepthExceeded(limit: FluxRuntime.maxCallDepth))

        // 3. Draw call limit caps excessive fillRect calls at maxDrawCallsPerFrame (8192)
        let scoped = ScopedHotDashCanvas(base: RecordingDashCanvas(), installId: "hot.test.cap", maxDrawCalls: 50)
        for _ in 0..<80 {
            scoped.fillRect(rect: DashRect(x: 0, y: 0, width: 10, height: 10), color: rgba(255, 0, 0, 1))
        }
        XCTAssertTrue(scoped.hitDrawLimit)
        XCTAssertGreaterThan(scoped.drawCallCount, 50)
    }

    // MARK: - 5. GitRepoLocator & ThemeArchiveFetcher Security (HTML Hijack + SHA-256 + Failover)

    func testGitRepoLocatorAndArchiveFetcherFailoverAndSHA256() async throws {
        // GitRepoLocator URL & shorthand parsing
        let gh = try GitRepoLocator.parse("zyfzsi/NinebotDash-Themes@registry-dist#themes/cyber")
        XCTAssertEqual(gh.platform, .github)
        XCTAssertEqual(gh.owner, "zyfzsi")
        XCTAssertEqual(gh.repo, "NinebotDash-Themes")
        XCTAssertEqual(gh.ref, "registry-dist")
        XCTAssertEqual(gh.subpath, "themes/cyber")

        let gitee = try GitRepoLocator.parse("https://gitee.com/demo/my-themes/tree/main/pack1")
        XCTAssertEqual(gitee.platform, .gitee)
        XCTAssertEqual(gitee.ref, "main")
        XCTAssertEqual(gitee.subpath, "pack1")

        let direct = try GitRepoLocator.parse("https://example.com/releases/custom.ndtheme")
        XCTAssertEqual(direct.platform, .directArchive)

        XCTAssertThrowsError(try GitRepoLocator.parse("https://github.com/a/b/tree/main/../../etc"))

        // ThemeArchiveFetcher: node 1 returns HTML captive portal (HTTP 200), node 2 returns wrong SHA-256, node 3 succeeds
        let goodPayload = Data(#"{"schemaVersion":1,"themes":[]}"#.utf8)
        let goodHash = ThemeArchiveFetcher.sha256Hex(goodPayload)
        let wrongPayload = Data(#"{"schemaVersion":1,"themes":["tampered"]}"#.utf8)
        let htmlHijack = Data("<!DOCTYPE html><html><body>Captive Portal</body></html>".utf8)

        let fetcher = ThemeArchiveFetcher(transport: { url, _ in
            if url.absoluteString.contains("node1") {
                return (htmlHijack, 200)
            }
            if url.absoluteString.contains("node2") {
                return (wrongPayload, 200)
            }
            return (goodPayload, 200)
        })

        let url1 = try XCTUnwrap(URL(string: "https://node1.example/index.json"))
        let url2 = try XCTUnwrap(URL(string: "https://node2.example/index.json"))
        let url3 = try XCTUnwrap(URL(string: "https://node3.example/index.json"))
        let candidates = [
            GitAccelerationCandidate(nodeId: "n1", displayName: "Node1", priorityTier: 0, url: url1),
            GitAccelerationCandidate(nodeId: "n2", displayName: "Node2", priorityTier: 1, url: url2),
            GitAccelerationCandidate(nodeId: "n3", displayName: "Node3", priorityTier: 2, url: url3)
        ]

        let result = try await fetcher.fetchWithFailover(
            candidates: candidates,
            expected: .json,
            expectedSha256: goodHash
        )
        XCTAssertEqual(result.nodeId, "n3")
        XCTAssertEqual(result.data, goodPayload)
    }

    // MARK: - 6. 10,000-Iteration Fuzz Test (FluxParser, SafeZipExtractor, ImageHeaderInspector + Non-Zero StartIndex)

    func testFuzzParserZipAndImageHeader10000Iterations() {
        var state: UInt64 = 0xD1B5_4A32_D192_ED03
        func nextUInt64() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }

        let tokens = [
            "func ", "let ", "var ", "if ", "else ", "for ", "in ", "while ", "switch ", "case ",
            "return ", "struct ", "(", ")", "{", "}", "[", "]", ":", ",", ".", "+", "-", "*", "/",
            "==", "!=", "&&", "||", "?", "??", "0", "42.5", "\"str\\(x)\"", "x", "canvas", "\n"
        ]

        for i in 0..<10_000 {
            let mode = i % 3
            if mode == 0 {
                // Fuzz FluxParser with random token sequences + deeply nested parens
                let count = Int(nextUInt64() % 28) + 1
                var src = ""
                src.reserveCapacity(count * 6)
                for _ in 0..<count {
                    src += tokens[Int(nextUInt64() % UInt64(tokens.count))]
                }
                _ = try? FluxParser.parse(source: src)
            } else if mode == 1 {
                // Fuzz SafeZipExtractor with random bytes & non-zero startIndex Data slices
                let len = Int(nextUInt64() % 96) + 4
                var raw = [UInt8](repeating: 0, count: len)
                for j in 0..<len {
                    raw[j] = UInt8(nextUInt64() & 0xFF)
                }
                if (nextUInt64() & 1) == 0 && len >= 6 {
                    // Inject PK header occasionally
                    raw[2] = 0x50; raw[3] = 0x4B; raw[4] = 0x03; raw[5] = 0x04
                }
                let sliced = Data(raw).dropFirst(2)
                _ = try? SafeZipExtractor.extractFiles(from: sliced)
            } else {
                // Fuzz ImageHeaderInspector with random bytes & non-zero startIndex Data slices
                let len = Int(nextUInt64() % 48) + 4
                var raw = [UInt8](repeating: 0, count: len)
                for j in 0..<len {
                    raw[j] = UInt8(nextUInt64() & 0xFF)
                }
                let sliced = Data(raw).dropFirst(1)
                _ = ImageHeaderInspector.inspect(sliced)
            }
        }
    }

    func testDuplicateStructFieldAndIntMinDivisionOverflowDoNotTrap() throws {
        // 1. Duplicate stored field in a struct with computed property must fail compilation cleanly (no Dictionary fatalError).
        let dupStructSrc = """
        struct BadStruct {
            var x: Int = 1
            var x: Int = 2
            var doubled: Int { x + x }
        }
        func drawTheme(canvas: DashCanvas, powerFX: PowerFXState, reactiveFX: ReactiveThemeState, s: TelemetrySnapshot) {
            let b = BadStruct()
            let _ = b.doubled
        }
        """
        XCTAssertThrowsError(try FluxCompiler.compile(source: dupStructSrc, entryName: "drawTheme")) { err in
            guard case FluxVMError.compileError = err else {
                XCTFail("Expected FluxVMError.compileError, got \(err)")
                return
            }
        }

        // 2. Int.min / -1 must return FluxVMError.runtimeError cleanly instead of trapping.
        let intMinDivSrc = """
        func drawTheme(canvas: DashCanvas, powerFX: PowerFXState, reactiveFX: ReactiveThemeState, s: TelemetrySnapshot) {
            let minVal = (0 - 9223372036854775807) - 1
            let negOne = 0 - 1
            let _ = minVal / negOne
        }
        """
        let divProg = try FluxCompiler.compile(source: intMinDivSrc, entryName: "drawTheme")
        let divInst = try FluxRuntime.instantiate(program: divProg)
        let snap = CanvasTelemetrySnapshot(signals: RenderSignals(snapshot: UnifiedRideSnapshot(speedKmh: 10.0), nowUptime: 1.0))
        let divErr = FluxRuntime.renderTheme(
            instance: divInst,
            installId: "hot.test.intmindiv",
            canvas: RecordingDashCanvas(),
            powerFX: CanvasPowerFXState(),
            reactiveFX: ReactiveThemeState(),
            snapshot: snap
        )
        let unwrappedDivErr = try XCTUnwrap(divErr)
        guard case .runtimeError = unwrappedDivErr else {
            XCTFail("Expected FluxVMError.runtimeError for Int.min / -1, got \(unwrappedDivErr)")
            return
        }

        // 3. Int.min % -1 must evaluate cleanly to 0 without trapping.
        let intMinModSrc = """
        func drawTheme(canvas: DashCanvas, powerFX: PowerFXState, reactiveFX: ReactiveThemeState, s: TelemetrySnapshot) {
            let minVal = (0 - 9223372036854775807) - 1
            let negOne = 0 - 1
            let rem = minVal % negOne
            if rem == 0 {
                canvas.drawText(text: "MOD_ZERO_OK", x: 10.0, y: 10.0, size: 12.0, weight: .bold, color: rgba(255.0, 255.0, 255.0, 1.0), align: .left)
            }
        }
        """
        let modProg = try FluxCompiler.compile(source: intMinModSrc, entryName: "drawTheme")
        let modInst = try FluxRuntime.instantiate(program: modProg)
        let modCanvas = RecordingDashCanvas()
        let modErr = FluxRuntime.renderTheme(
            instance: modInst,
            installId: "hot.test.intminmod",
            canvas: modCanvas,
            powerFX: CanvasPowerFXState(),
            reactiveFX: ReactiveThemeState(),
            snapshot: snap
        )
        XCTAssertNil(modErr)
        XCTAssertTrue(modCanvas.drawnTexts.contains("MOD_ZERO_OK"))

        // 4. Unary -Int.min and half-open range 0..<Int.min must not trap.
        let intMinNegAndRangeSrc = """
        func drawTheme(canvas: DashCanvas, powerFX: PowerFXState, reactiveFX: ReactiveThemeState, s: TelemetrySnapshot) {
            let minVal = (0 - 9223372036854775807) - 1
            let wrapped = -minVal
            var count = 0
            for i in 0..<minVal {
                count = count + 1
            }
            if wrapped == minVal && count == 0 {
                canvas.drawText(text: "NEG_RANGE_OK", x: 10.0, y: 10.0, size: 12.0, weight: .bold, color: rgba(255.0, 255.0, 255.0, 1.0), align: .left)
            }
        }
        """
        let negProg = try FluxCompiler.compile(source: intMinNegAndRangeSrc, entryName: "drawTheme")
        let negInst = try FluxRuntime.instantiate(program: negProg)
        let negCanvas = RecordingDashCanvas()
        let negErr = FluxRuntime.renderTheme(
            instance: negInst,
            installId: "hot.test.intminneg",
            canvas: negCanvas,
            powerFX: CanvasPowerFXState(),
            reactiveFX: ReactiveThemeState(),
            snapshot: snap
        )
        XCTAssertNil(negErr)
        XCTAssertTrue(negCanvas.drawnTexts.contains("NEG_RANGE_OK"))
    }

    // MARK: - Bytecode VM, Memory Layout, Dual-Entry Static Layer & Isolated Preview Tests

    func testFluxValueAndHostObjectCompactMemoryLayout() {
        // Guard against regressions back to multi-kilobyte enum strides under Debug `-Onone`.
        XCTAssertLessThanOrEqual(MemoryLayout<FluxHostObject>.stride, 32)
        XCTAssertLessThanOrEqual(MemoryLayout<FluxValue>.stride, 48)
    }

    func testDeepElseIfChainBytecodeEquivalenceAndV3CacheRoundTrip() throws {
        var branches: [String] = []
        branches.append("if code == 0 { out = 100 }")
        for i in 1..<65 {
            branches.append("else if code == \(i) { out = \(100 + i) }")
        }
        branches.append("else { out = -1 }")

        let src = """
        struct Vec2 {
            var x: Double = 1.0
            var y: Double = 2.0
            var magSq: Double { x * x + y * y }
        }
        enum Zone {
            case low
            case high
            var tag: String {
                switch self {
                case .low: return "LO"
                case .high: return "HI"
                }
            }
        }
        func pickBranch(code: Int) -> Int {
            var out = 0
            \(branches.joined(separator: " "))
            return out
        }
        func drawTheme(canvas: DashCanvas, powerFX: PowerFXState, reactiveFX: ReactiveThemeState, s: TelemetrySnapshot) {
            let b = pickBranch(code: 63)
            let v = Vec2(x: 3.0, y: 4.0)
            var sum = 0
            for i in 0...5 {
                if i == 2 { continue }
                if i == 5 { break }
                sum += i
            }
            let arr = [10, 20, 30]
            var arrSum = 0
            for item in arr {
                arrSum += item
            }
            var charCount = 0
            for ch in "AB" {
                if ch == "A" || ch == "B" { charCount += 1 }
            }
            let z = Zone.high
            let fallback: Int? = nil
            let picked = fallback ?? 7
            if b == 163 && v.magSq == 25.0 && sum == 8 && arrSum == 60 && charCount == 2 && z.tag == "HI" && picked == 7 {
                canvas.drawText(text: "BYTECODE_VM_OK", x: 10.0, y: 10.0, size: 14.0, weight: .bold, color: rgba(255.0, 255.0, 255.0, 1.0), align: .left)
            }
        }
        """

        let program = try FluxCompiler.compile(source: src, entryName: "drawTheme")
        XCTAssertEqual(program.engineVersion, 3)

        // Verify v3 `.fluxbc` encode/decode round-trip and rejection of stale v2 cache header.
        let cacheBytes = try program.encodeCacheData()
        let decoded = try XCTUnwrap(FluxProgram.decodeCacheData(cacheBytes, expectedSha256: program.sourceSha256))
        XCTAssertEqual(decoded, program)

        var staleV2 = [UInt8](cacheBytes)
        staleV2[4] = 2
        XCTAssertNil(FluxProgram.decodeCacheData(Data(staleV2), expectedSha256: program.sourceSha256))

        let instance = try FluxRuntime.instantiate(program: decoded)
        let canvas = RecordingDashCanvas()
        let snap = CanvasTelemetrySnapshot(signals: RenderSignals(snapshot: UnifiedRideSnapshot(speedKmh: 30.0), nowUptime: 2.0))
        let err = FluxRuntime.renderTheme(
            instance: instance,
            installId: "hot.test.bytecode",
            canvas: canvas,
            powerFX: CanvasPowerFXState(),
            reactiveFX: ReactiveThemeState(),
            snapshot: snap
        )
        XCTAssertNil(err)
        XCTAssertTrue(canvas.drawnTexts.contains("BYTECODE_VM_OK"))
    }

    func testStaticEntryDualLayerAndIsolatedPreviewDelegate() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("eride_static_entry_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let src = """
        // @eride-theme
        // id: dual_layer_demo
        // name: Dual Layer Demo
        // entry: drawDynamic
        // staticEntry: drawStatic
        // reactive: true
        func drawStatic(canvas: DashCanvas) {
            canvas.fillRect(rect: DashRect(x: 0.0, y: 0.0, width: canvas.screen.width, height: canvas.screen.height), color: rgba(8.0, 10.0, 16.0, 1.0))
            canvas.drawText(text: "STATIC_BG", x: 40.0, y: 40.0, size: 16.0, weight: .bold, color: rgba(180.0, 200.0, 255.0, 1.0), align: .left)
        }
        func drawDynamic(canvas: DashCanvas, powerFX: PowerFXState, reactiveFX: ReactiveThemeState, s: TelemetrySnapshot) {
            canvas.drawText(text: "DYN_\\(roundInt(s.speedKmh))", x: 100.0, y: 100.0, size: 28.0, weight: .heavy, color: rgba(255.0, 255.0, 255.0, 1.0), align: .center)
        }
        """

        let store = HotThemeStore(baseDirectory: tempDir)
        let installed = try store.installFromFileMap(
            ["theme.swift": Data(src.utf8)],
            sourceKind: .directory,
            ownerSlug: "tester"
        )
        XCTAssertEqual(installed.manifest.staticEntry, "drawStatic")
        XCTAssertTrue(installed.manifest.hasStaticLayerEntry)
        XCTAssertTrue(store.hasStaticLayer(forInstallID: installed.installId))

        // 1. Render via DashboardRenderer on RecordingDashCanvas -> both static and dynamic run.
        let renderer = DashboardRenderer()
        renderer.hotThemeDelegate = store
        let recCanvas = RecordingDashCanvas()
        let signals = RenderSignals(snapshot: UnifiedRideSnapshot(speedKmh: 54.0), nowUptime: 10.0)
        renderer.renderCanvasTheme(themeID: installed.installId, canvas: recCanvas, signals: signals)
        XCTAssertTrue(recCanvas.drawnTexts.contains("STATIC_BG"))
        XCTAssertTrue(recCanvas.drawnTexts.contains("DYN_54"))

        // 2. Render via CGImage twice (exercises offscreen static layer cache hit on second frame).
        let img1 = try XCTUnwrap(renderer.renderCGImage(themeID: installed.installId, signals: signals))
        let signals2 = RenderSignals(snapshot: UnifiedRideSnapshot(speedKmh: 58.0), nowUptime: 10.033)
        let img2 = try XCTUnwrap(renderer.renderCGImage(themeID: installed.installId, signals: signals2))
        XCTAssertEqual(img1.width, DashScreenProfiles.standard848x480.width)
        XCTAssertEqual(img2.height, DashScreenProfiles.standard848x480.height)

        // 3. Isolated preview delegate renders cleanly & independently from HotThemeStore's casting instances.
        let previewDelegate = store.makeIsolatedPreviewDelegate()
        XCTAssertTrue(previewDelegate.hasStaticLayer(forInstallID: installed.installId))
        let previewRenderer = DashboardRenderer()
        previewRenderer.hotThemeDelegate = previewDelegate
        let previewImg = try XCTUnwrap(previewRenderer.renderCGImage(themeID: installed.installId, signals: signals2))
        XCTAssertEqual(previewImg.width, DashScreenProfiles.standard848x480.width)

        // 4. Evicting inactive runtime instances preserves active theme and allows reload on demand.
        store.evictInactiveRuntimeInstances(keeping: nil)
        XCTAssertNotNil(store.executable(for: installed.installId))
    }

    func testWholeFrameReuseGuardForDynamicClockMutableGlobalsAndPureHotThemes() throws {
        let tempDir = try makeTempDir()
        let store = HotThemeStore(baseDirectory: tempDir)
        let renderer = DashboardRenderer()
        renderer.hotThemeDelegate = store
        let profile = DashScreenProfiles.standard848x480
        let baseRide = UnifiedRideSnapshot(
            timestamp: Date(timeIntervalSince1970: 1_700_000_000),
            uptime: 10.0,
            speedKmh: 0.0,
            powerWatts: 0.0,
            batteryPercent: 85.0
        )

        // (a1) Hot theme with continuousDynamic=false calling snapshotClockSec(s) must NOT reuse whole frames.
        let clockSrc = """
        // @eride-theme
        // id: clock_pulse_theme
        // name: Clock Pulse Theme
        // entry: drawTheme
        // continuousDynamic: false
        func drawTheme(canvas: DashCanvas, powerFX: PowerFXState, reactiveFX: ReactiveThemeState, s: TelemetrySnapshot) {
            let t = snapshotClockSec(s)
            let pulse = 0.5 + 0.5 * dSin(t * 2.0)
            canvas.fillRect(rect: DashRect(x: 0.0, y: 0.0, width: 100.0, height: 40.0), color: rgba(255.0, 80.0, 80.0, pulse))
        }
        """
        let clockInstalled = try store.installFromFileMap(
            ["theme.swift": Data(clockSrc.utf8)],
            sourceKind: .directory,
            ownerSlug: "tester"
        )
        XCTAssertFalse(clockInstalled.manifest.capabilities.continuousDynamic)
        let clockProg = try XCTUnwrap(store.compiledProgram(for: clockInstalled.installId))
        XCTAssertTrue(clockProg.bytecode.usesDynamicClockOrMutableState)
        XCTAssertFalse(store.allowsWholeFrameReuse(forInstallID: clockInstalled.installId))
        XCTAssertFalse(store.makeIsolatedPreviewDelegate().allowsWholeFrameReuse(forInstallID: clockInstalled.installId))

        let clockSurface = RenderSurfaceContext()
        let clockPB1 = try XCTUnwrap(renderer.renderPixelBuffer(
            themeID: clockInstalled.installId,
            signals: RenderSignals(snapshot: baseRide, nowUptime: 10.0),
            screenProfile: profile,
            surface: clockSurface
        ))
        let clockPB2 = try XCTUnwrap(renderer.renderPixelBuffer(
            themeID: clockInstalled.installId,
            signals: RenderSignals(snapshot: baseRide, nowUptime: 10.033),
            screenProfile: profile,
            surface: clockSurface
        ))
        XCTAssertEqual(clockSurface.cachedFrameHitCount, 0)
        XCTAssertTrue((clockPB1 as AnyObject) !== (clockPB2 as AnyObject))

        // (a2) Hot theme with continuousDynamic=false mutating a global must NOT reuse whole frames.
        let mutableGlobalSrc = """
        // @eride-theme
        // id: mutable_global_theme
        // name: Mutable Global Theme
        // entry: drawTheme
        // continuousDynamic: false
        var tickCounter: Int = 0
        func drawTheme(canvas: DashCanvas, powerFX: PowerFXState, reactiveFX: ReactiveThemeState, s: TelemetrySnapshot) {
            tickCounter += 1
            canvas.drawText(text: "\\(tickCounter)", x: 100.0, y: 100.0, size: 24.0, weight: .bold, color: rgba(255.0, 255.0, 255.0, 1.0), align: .center)
        }
        """
        let mutInstalled = try store.installFromFileMap(
            ["theme.swift": Data(mutableGlobalSrc.utf8)],
            sourceKind: .directory,
            ownerSlug: "tester"
        )
        XCTAssertFalse(mutInstalled.manifest.capabilities.continuousDynamic)
        XCTAssertEqual(store.compiledProgram(for: mutInstalled.installId)?.bytecode.usesDynamicClockOrMutableState, true)
        XCTAssertFalse(store.allowsWholeFrameReuse(forInstallID: mutInstalled.installId))

        let mutSurface = RenderSurfaceContext()
        let mutPB1 = try XCTUnwrap(renderer.renderPixelBuffer(
            themeID: mutInstalled.installId,
            signals: RenderSignals(snapshot: baseRide, nowUptime: 10.0),
            screenProfile: profile,
            surface: mutSurface
        ))
        let mutPB2 = try XCTUnwrap(renderer.renderPixelBuffer(
            themeID: mutInstalled.installId,
            signals: RenderSignals(snapshot: baseRide, nowUptime: 10.033),
            screenProfile: profile,
            surface: mutSurface
        ))
        XCTAssertEqual(mutSurface.cachedFrameHitCount, 0)
        XCTAssertTrue((mutPB1 as AnyObject) !== (mutPB2 as AnyObject))

        // (a3) Hot theme reading s.renderUptime directly gets monotonic uptime and disables whole-frame reuse.
        let renderUptimeSrc = """
        // @eride-theme
        // id: render_uptime_theme
        // name: Render Uptime Theme
        // entry: drawTheme
        // continuousDynamic: false
        func drawTheme(canvas: DashCanvas, powerFX: PowerFXState, reactiveFX: ReactiveThemeState, s: TelemetrySnapshot) {
            canvas.drawText(text: fmt1(s.renderUptime), x: 100.0, y: 100.0, size: 18.0, weight: .bold, color: rgba(255.0, 255.0, 255.0, 1.0), align: .center)
        }
        """
        let uptimeInstalled = try store.installFromFileMap(
            ["theme.swift": Data(renderUptimeSrc.utf8)],
            sourceKind: .directory,
            ownerSlug: "tester"
        )
        XCTAssertEqual(store.compiledProgram(for: uptimeInstalled.installId)?.bytecode.usesDynamicClockOrMutableState, true)
        XCTAssertFalse(store.allowsWholeFrameReuse(forInstallID: uptimeInstalled.installId))
        let recCanvas = RecordingDashCanvas()
        renderer.renderCanvasTheme(
            themeID: uptimeInstalled.installId,
            canvas: recCanvas,
            signals: RenderSignals(snapshot: baseRide, nowUptime: 12.5)
        )
        XCTAssertTrue(recCanvas.drawnTexts.contains("12.5"), "Expected s.renderUptime=12.5, got \(recCanvas.drawnTexts)")

        // (a4) Hot theme reading ctx.now from beginReactiveThemeFrame with continuousDynamic=false must NOT reuse whole frames.
        let ctxNowSrc = """
        // @eride-theme
        // id: ctx_now_theme
        // name: Ctx Now Theme
        // entry: drawTheme
        // continuousDynamic: false
        func drawTheme(canvas: DashCanvas, powerFX: PowerFXState, reactiveFX: ReactiveThemeState, s: TelemetrySnapshot) {
            let ctx = beginReactiveThemeFrame(themeKey: "ctx_now_theme", canvas: canvas, state: reactiveFX, powerFX: powerFX, s: s)
            let alpha = 0.5 + 0.5 * dSin(ctx.now * 3.0)
            canvas.fillRect(rect: DashRect(x: 0.0, y: 0.0, width: 60.0, height: 20.0), color: rgba(0.0, 220.0, 255.0, alpha))
        }
        """
        let ctxNowProg = try FluxCompiler.compile(source: ctxNowSrc, entryName: "drawTheme")
        XCTAssertTrue(ctxNowProg.bytecode.usesDynamicClockOrMutableState)

        // (a5) Hot theme mutating a global class via local alias OR helper function parameter must NOT reuse whole frames.
        let localAliasSrc = """
        class AnimBox {
            var phase: Double = 0.0
        }
        let sharedBox = AnimBox()
        func drawTheme(canvas: DashCanvas, powerFX: PowerFXState, reactiveFX: ReactiveThemeState, s: TelemetrySnapshot) {
            let alias = sharedBox
            alias.phase += 0.05
            canvas.fillRect(rect: DashRect(x: 0.0, y: 0.0, width: 40.0, height: 20.0), color: rgba(255.0, 200.0, 0.0, 1.0))
        }
        """
        let localAliasProg = try FluxCompiler.compile(source: localAliasSrc, entryName: "drawTheme")
        XCTAssertTrue(localAliasProg.bytecode.usesDynamicClockOrMutableState)

        let helperMutSrc = """
        class AnimBox {
            var phase: Double = 0.0
        }
        let sharedBox = AnimBox()
        func stepInner(_ b: AnimBox) {
            b.phase += 0.1
        }
        func stepOuter(_ b: AnimBox) {
            stepInner(b)
        }
        func drawTheme(canvas: DashCanvas, powerFX: PowerFXState, reactiveFX: ReactiveThemeState, s: TelemetrySnapshot) {
            stepOuter(sharedBox)
            canvas.fillRect(rect: DashRect(x: 0.0, y: 0.0, width: 40.0, height: 20.0), color: rgba(255.0, 200.0, 0.0, 1.0))
        }
        """
        let helperMutProg = try FluxCompiler.compile(source: helperMutSrc, entryName: "drawTheme")
        XCTAssertTrue(helperMutProg.bytecode.usesDynamicClockOrMutableState)

        // (a6) Direct mutation of persistent host reactiveFX state must NOT reuse whole frames.
        let hostMutSrc = """
        func drawTheme(canvas: DashCanvas, powerFX: PowerFXState, reactiveFX: ReactiveThemeState, s: TelemetrySnapshot) {
            reactiveFX.rollOffset = 0.2
            canvas.fillRect(rect: DashRect(x: 0.0, y: 0.0, width: 20.0, height: 20.0), color: rgba(255.0, 255.0, 255.0, 1.0))
        }
        """
        let hostMutProg = try FluxCompiler.compile(source: hostMutSrc, entryName: "drawTheme")
        XCTAssertTrue(hostMutProg.bytecode.usesDynamicClockOrMutableState)

        // (b) Pure telemetry hot theme (even with immutable top-level constants) allows whole-frame reuse.
        let pureSrc = """
        // @eride-theme
        // id: pure_telemetry_theme
        // name: Pure Telemetry Theme
        // entry: drawTheme
        // continuousDynamic: false
        let ACCENT_COLOR = rgba(56.0, 189.0, 248.0, 1.0)
        func drawTheme(canvas: DashCanvas, powerFX: PowerFXState, reactiveFX: ReactiveThemeState, s: TelemetrySnapshot) {
            canvas.fillRect(rect: DashRect(x: 0.0, y: 0.0, width: canvas.screen.width, height: canvas.screen.height), color: rgba(10.0, 14.0, 22.0, 1.0))
            canvas.drawText(text: dashboardSpeedText(s), x: 200.0, y: 140.0, size: 64.0, weight: .heavy, color: ACCENT_COLOR, align: .center)
        }
        """
        let pureInstalled = try store.installFromFileMap(
            ["theme.swift": Data(pureSrc.utf8)],
            sourceKind: .directory,
            ownerSlug: "tester"
        )
        XCTAssertFalse(pureInstalled.manifest.capabilities.continuousDynamic)
        let pureProg = try XCTUnwrap(store.compiledProgram(for: pureInstalled.installId))
        XCTAssertFalse(pureProg.bytecode.usesDynamicClockOrMutableState)
        XCTAssertTrue(store.allowsWholeFrameReuse(forInstallID: pureInstalled.installId))
        XCTAssertTrue(store.makeIsolatedPreviewDelegate().allowsWholeFrameReuse(forInstallID: pureInstalled.installId))

        // Verify v3 .fluxbc disk cache round-trip preserves usesDynamicClockOrMutableState accurately.
        let clockCache = try clockProg.encodeCacheData()
        let clockDecoded = try XCTUnwrap(FluxProgram.decodeCacheData(clockCache, expectedSha256: clockProg.sourceSha256))
        XCTAssertTrue(clockDecoded.bytecode.usesDynamicClockOrMutableState)
        let pureCache = try pureProg.encodeCacheData()
        let pureDecoded = try XCTUnwrap(FluxProgram.decodeCacheData(pureCache, expectedSha256: pureProg.sourceSha256))
        XCTAssertFalse(pureDecoded.bytecode.usesDynamicClockOrMutableState)

        let pureSurface = RenderSurfaceContext()
        let purePB1 = try XCTUnwrap(renderer.renderPixelBuffer(
            themeID: pureInstalled.installId,
            signals: RenderSignals(snapshot: baseRide, nowUptime: 10.0),
            screenProfile: profile,
            surface: pureSurface
        ))
        let purePB2 = try XCTUnwrap(renderer.renderPixelBuffer(
            themeID: pureInstalled.installId,
            signals: RenderSignals(snapshot: baseRide, nowUptime: 10.033),
            screenProfile: profile,
            surface: pureSurface
        ))
        XCTAssertEqual(pureSurface.cachedFrameHitCount, 1)
        XCTAssertTrue((purePB1 as AnyObject) === (purePB2 as AnyObject))

        // (b2) Pure reactive hot theme using beginReactiveThemeFrame with its own script themeKey
        // allows whole-frame reuse once settled, yet MUST NOT freeze mid-easing on speed changes.
        let reactivePureSrc = """
        // @eride-theme
        // id: smooth_reactive_pure
        // name: Smooth Reactive Pure
        // entry: drawTheme
        // continuousDynamic: false
        func drawTheme(canvas: DashCanvas, powerFX: PowerFXState, reactiveFX: ReactiveThemeState, s: TelemetrySnapshot) {
            let ctx = beginReactiveThemeFrame(themeKey: "custom_script_key", canvas: canvas, state: reactiveFX, powerFX: powerFX, s: s)
            let barW = 10.0 + ctx.fx.speedFrac * 200.0
            canvas.fillRect(rect: DashRect(x: 20.0, y: 20.0, width: barW, height: 24.0), color: rgba(56.0, 189.0, 248.0, 1.0))
        }
        """
        let reactiveInstalled = try store.installFromFileMap(
            ["theme.swift": Data(reactivePureSrc.utf8)],
            sourceKind: .directory,
            ownerSlug: "tester"
        )
        XCTAssertTrue(store.allowsWholeFrameReuse(forInstallID: reactiveInstalled.installId))
        let reactiveSurface = RenderSurfaceContext()
        _ = try XCTUnwrap(renderer.renderPixelBuffer(
            themeID: reactiveInstalled.installId,
            signals: RenderSignals(snapshot: baseRide, nowUptime: 10.0),
            screenProfile: profile,
            surface: reactiveSurface
        ))
        _ = try XCTUnwrap(renderer.renderPixelBuffer(
            themeID: reactiveInstalled.installId,
            signals: RenderSignals(snapshot: baseRide, nowUptime: 10.033),
            screenProfile: profile,
            surface: reactiveSurface
        ))
        XCTAssertEqual(reactiveSurface.cachedFrameHitCount, 1)

        var fasterRide = baseRide
        fasterRide.speedKmh = 45.0
        _ = try XCTUnwrap(renderer.renderPixelBuffer(
            themeID: reactiveInstalled.installId,
            signals: RenderSignals(snapshot: fasterRide, nowUptime: 10.066),
            screenProfile: profile,
            surface: reactiveSurface
        ))
        _ = try XCTUnwrap(renderer.renderPixelBuffer(
            themeID: reactiveInstalled.installId,
            signals: RenderSignals(snapshot: fasterRide, nowUptime: 10.099),
            screenProfile: profile,
            surface: reactiveSurface
        ))
        XCTAssertEqual(reactiveSurface.cachedFrameHitCount, 1, "Reactive hot theme must not freeze mid-easing when script themeKey != installID")

        // (c) Pre-Round-2 v3 .fluxbc cache missing `usesDynamicClockOrMutableState` cleanly returns nil to force recompile.
        let rawCacheBytes = [UInt8](clockCache)
        let jsonBody = Data(rawCacheBytes[5..<rawCacheBytes.count])
        var jsonObj = try XCTUnwrap(try JSONSerialization.jsonObject(with: jsonBody) as? [String: Any])
        var bcObj = try XCTUnwrap(jsonObj["bytecode"] as? [String: Any])
        bcObj.removeValue(forKey: "usesDynamicClockOrMutableState")
        jsonObj["bytecode"] = bcObj
        let strippedJSON = try JSONSerialization.data(withJSONObject: jsonObj)
        var legacyV3 = Data(rawCacheBytes[0..<5])
        legacyV3.append(strippedJSON)
        XCTAssertNil(FluxProgram.decodeCacheData(legacyV3, expectedSha256: clockProg.sourceSha256))
    }

    func testSwitchNonFinalDefaultDoesNotShadowSubsequentCases() throws {
        let src = """
        func classify(_ x: Int) -> String {
            var label = "INIT"
            switch x {
            default:
                label = "DEFAULT"
                break
                label = "UNREACHABLE"
            case 1:
                label = "ONE"
                break
                label = "UNREACHABLE_1"
            case 2, 3:
                return "TWO_OR_THREE"
            }
            return label
        }
        func drawTheme(canvas: DashCanvas, powerFX: PowerFXState, reactiveFX: ReactiveThemeState, s: TelemetrySnapshot) {
            let r1 = classify(1)
            let r2 = classify(3)
            let r3 = classify(99)
            canvas.drawText(text: "\\(r1)_\\(r2)_\\(r3)", x: 10.0, y: 10.0, size: 14.0, weight: .bold, color: rgba(255.0, 255.0, 255.0, 1.0), align: .left)
        }
        """
        let prog = try FluxCompiler.compile(source: src, entryName: "drawTheme")
        let inst = try FluxRuntime.instantiate(program: prog)
        let canvas = RecordingDashCanvas()
        let snap = CanvasTelemetrySnapshot(signals: RenderSignals(snapshot: UnifiedRideSnapshot(speedKmh: 0.0), nowUptime: 1.0))
        let err = FluxRuntime.renderTheme(
            instance: inst,
            installId: "hot.test.switchdefault",
            canvas: canvas,
            powerFX: CanvasPowerFXState(),
            reactiveFX: ReactiveThemeState(),
            snapshot: snap
        )
        XCTAssertNil(err)
        XCTAssertTrue(canvas.drawnTexts.contains("ONE_TWO_OR_THREE_DEFAULT"), "Unexpected switch result: \(canvas.drawnTexts)")
    }

    func testStructComputedPropertyValueSemanticsAliasPassThroughAndCorruptedBytecodeValidation() throws {
        // 1. Pass-through alias function & wrapper struct/array taint must disable whole-frame reuse.
        let aliasSrc = """
        class Counter {
            var n: Int = 0
        }
        struct Wrap {
            var box: Counter
        }
        let gCounter = Counter(n: 0)
        func passThrough(_ c: Counter) -> Counter {
            return c
        }
        func drawTheme(canvas: DashCanvas, powerFX: PowerFXState, reactiveFX: ReactiveThemeState, s: TelemetrySnapshot) {
            let w = Wrap(box: passThrough(gCounter))
            let arr = [w.box]
            arr[0].n += 1
            canvas.drawText(text: "N=\\(gCounter.n)", x: 10.0, y: 10.0, size: 14.0, weight: .bold, color: rgba(255.0, 255.0, 255.0, 1.0), align: .left)
        }
        """
        let aliasProg = try FluxCompiler.compile(source: aliasSrc, entryName: "drawTheme")
        XCTAssertTrue(
            aliasProg.bytecode.usesDynamicClockOrMutableState,
            "Pass-through helper + wrapper struct/array mutation of global box must mark program as stateful"
        )

        // 2. Struct computed property receives a value copy of `self` (no mutation leak to caller).
        let valueSemSrc = """
        struct Pair {
            var a: Int = 10
            var bumped: Int { bumpCopy(self) }
        }
        func bumpCopy(_ p: Pair) -> Int {
            p.a = 999
            return p.a
        }
        func drawTheme(canvas: DashCanvas, powerFX: PowerFXState, reactiveFX: ReactiveThemeState, s: TelemetrySnapshot) {
            let p = Pair(a: 42)
            let b = p.bumped
            canvas.drawText(text: "A=\\(p.a)_B=\\(b)", x: 10.0, y: 10.0, size: 14.0, weight: .bold, color: rgba(255.0, 255.0, 255.0, 1.0), align: .left)
        }
        """
        let valProg = try FluxCompiler.compile(source: valueSemSrc, entryName: "drawTheme")
        let valInst = try FluxRuntime.instantiate(program: valProg)
        let canvas = RecordingDashCanvas()
        let snap = CanvasTelemetrySnapshot(signals: RenderSignals(snapshot: UnifiedRideSnapshot(speedKmh: 0.0), nowUptime: 1.0))
        let err = FluxRuntime.renderTheme(
            instance: valInst,
            installId: "hot.test.valsem",
            canvas: canvas,
            powerFX: CanvasPowerFXState(),
            reactiveFX: ReactiveThemeState(),
            snapshot: snap
        )
        XCTAssertNil(err)
        XCTAssertTrue(canvas.drawnTexts.contains("A=42_B=999"), "Struct computed property leaked mutation: \(canvas.drawnTexts)")

        // 3. Corrupted `.fluxbc` with out-of-bounds constant index / jump target must be rejected safely.
        let badFn = FluxBytecodeFunction(
            name: "drawTheme",
            paramCount: 4,
            localCount: 4,
            code: [.loadConst(9999), .ret],
            lines: [1, 1]
        )
        let badProg = FluxProgram(
            sourceSha256: valProg.sourceSha256,
            structs: [],
            enums: [],
            globalCount: 0,
            bytecode: FluxBytecodeModule(
                constants: [],
                names: [],
                literalSpriteNames: [],
                initGlobals: FluxBytecodeFunction(name: "$initGlobals", paramCount: 0, localCount: 0, code: [.loadNull, .ret], lines: [0, 0]),
                functions: [badFn],
                usesDynamicClockOrMutableState: false
            ),
            entryFunctionId: 0
        )
        let badCache = try badProg.encodeCacheData()
        XCTAssertNil(FluxProgram.decodeCacheData(badCache, expectedSha256: valProg.sourceSha256))
    }
}
