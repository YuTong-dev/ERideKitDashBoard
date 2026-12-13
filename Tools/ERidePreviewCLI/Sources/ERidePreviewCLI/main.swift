import CoreGraphics
import ERideCore
import ERideDomain
import ERideNavigation
import ERideRendering
import ERideThemeEngine
import Foundation
import PluginDisplayNinebot
import PluginDisplayZeeho
import PluginThemeMarketNinebot

/// Standalone macOS CLI for offline dashboard rendering verification, multi-screen & multi-state PNG export,
/// and live FluxSwift v1 hot-theme development with `--watch` mtime reload.
///
/// Usage:
///   swift run --package-path Tools/ERidePreviewCLI ERidePreviewCLI --self-test
///   swift run --package-path Tools/ERidePreviewCLI ERidePreviewCLI --dump-all /tmp/eride_all [--screen 5inch] [--keepout-overlay]
///   swift run --package-path Tools/ERidePreviewCLI ERidePreviewCLI --dump-screens /tmp/eride_screens [--theme cockpit] [--keepout-overlay]
///   swift run --package-path Tools/ERidePreviewCLI ERidePreviewCLI --dump-states /tmp/eride_states [--theme cockpit] [--screen 5inch]
///   swift run --package-path Tools/ERidePreviewCLI ERidePreviewCLI --hot-theme /path/to/theme_dir_or_zip --out /tmp/preview.png [--watch]

private struct ScreenPresetEntry {
    let key: String
    let profile: DashScreenProfile
}

private let allScreenPresets: [ScreenPresetEntry] = [
    ScreenPresetEntry(key: "4.3inch", profile: NinebotDashboardModel.fourThreeInch.screenProfile),
    ScreenPresetEntry(key: "5inch", profile: NinebotDashboardModel.fiveInch.screenProfile),
    ScreenPresetEntry(key: "7inch", profile: NinebotDashboardModel.sevenInch.screenProfile),
    ScreenPresetEntry(key: "zeeho_6.2inch", profile: ZeehoScreenProfiles.sixTwoInch1024x480),
    ScreenPresetEntry(key: "zeeho_ae3", profile: ZeehoScreenProfiles.ae3_1600x770),
    ScreenPresetEntry(
        key: "phone_full",
        profile: DashScreenProfile.phoneFullScreen(aspectRatio: 19.5 / 9.0, targetPixelHeight: 1080.0)
    )
]

private func parseArg(_ flag: String) -> String? {
    let args = CommandLine.arguments
    guard let idx = args.firstIndex(of: flag), idx + 1 < args.count else { return nil }
    return args[idx + 1]
}

private func hasFlag(_ flag: String) -> Bool {
    CommandLine.arguments.contains(flag)
}

private func resolveScreen(_ key: String?) -> ScreenPresetEntry {
    if let key, let hit = allScreenPresets.first(where: { $0.key.caseInsensitiveCompare(key) == .orderedSame }) {
        return hit
    }
    return allScreenPresets[1] // default 5inch (848x480)
}

private func makeSignals(stateName: String, drawKeepoutOverlay: Bool) -> RenderSignals {
    let baseDate = Date(timeIntervalSince1970: 1_700_000_000)
    let origin = TelemetryOrigin(slot: .vehicleHead, pluginID: "vehicle.preview", domain: .vehicleHead, label: "预览")
    let snap: UnifiedRideSnapshot

    switch stateName {
    case "idle":
        snap = UnifiedRideSnapshot(
            timestamp: baseDate,
            uptime: 10.0,
            isSimulated: true,
            tripDistanceKm: 0.0,
            tripDurationSec: 0.0,
            primaryOrigin: origin,
            speedKmh: 0.0,
            powerWatts: 0.0,
            powerLevel: .idle,
            batteryPercent: 92.0,
            batteryVoltageVolts: 78.4,
            batteryNominalVoltage: 72.0,
            batteryIsEstimated: false,
            estimatedRangeKm: 88.0,
            vehicleHeadConnected: true,
            tirePressure: .samplePreview,
            vehicleGear: VehicleGearReading(rawValue: 1, label: "P", source: .vehicleHead)
        )
    case "boost":
        snap = UnifiedRideSnapshot(
            timestamp: baseDate,
            uptime: 85.0,
            isSimulated: true,
            tripDistanceKm: 18.4,
            tripDurationSec: 1240.0,
            maxSpeedKmh: 94.0,
            avgSpeedKmh: 56.0,
            peakPowerWatts: 6200.0,
            speedHistory: [42, 48, 56, 65, 74, 82, 88, 92],
            primaryOrigin: origin,
            speedKmh: 88.0,
            powerWatts: 5800.0,
            powerLevel: .high,
            busVoltageVolts: 74.2,
            lineCurrentAmps: 78.0,
            controllerTempC: 54.0,
            motorTempC: 66.0,
            batteryPercent: 68.0,
            batteryVoltageVolts: 74.2,
            batteryNominalVoltage: 72.0,
            batteryIsEstimated: false,
            estimatedRangeKm: 54.0,
            altitudeMeters: 42.0,
            headingDegrees: 118.0,
            hasGPSFix: true,
            leanAngleDeg: 22.0,
            longitudinalG: 0.65,
            vehicleHeadConnected: true,
            controllerConnected: true,
            tirePressure: .samplePreview,
            maxLeftLeanDeg: 26.0,
            maxRightLeanDeg: 28.0,
            phoneBatteryLevel: 0.84,
            vehicleGear: VehicleGearReading(rawValue: 4, label: "X", source: .vehicleHead),
            boost: BoostReading(isEnabled: true, hasTank: true, isOpen: true, isActive: true, levelPercent: 78.0, intensity: 0.95, isHardwareSource: false, colorId: "cyan", strobeDelaySec: 0.0)
        )
    case "regen":
        snap = UnifiedRideSnapshot(
            timestamp: baseDate,
            uptime: 120.0,
            isSimulated: true,
            tripDistanceKm: 22.1,
            tripDurationSec: 1500.0,
            maxSpeedKmh: 94.0,
            avgSpeedKmh: 52.0,
            peakPowerWatts: 6200.0,
            peakRegenWatts: 1850.0,
            speedHistory: [78, 72, 65, 58, 50, 44, 38],
            primaryOrigin: origin,
            speedKmh: 38.0,
            powerWatts: -1420.0,
            powerLevel: .regen,
            batteryPercent: 70.0,
            batteryVoltageVolts: 76.1,
            batteryNominalVoltage: 72.0,
            batteryIsEstimated: false,
            estimatedRangeKm: 58.0,
            leanAngleDeg: -14.0,
            longitudinalG: -0.45,
            vehicleHeadConnected: true,
            tirePressure: .samplePreview,
            vehicleGear: VehicleGearReading(rawValue: 2, label: "D", source: .vehicleHead)
        )
    case "nav_rain":
        let routePoints: [ProjectedRoutePoint] = [
            ProjectedRoutePoint(x: 0.0, y: 0.0),
            ProjectedRoutePoint(x: 0.0, y: 0.45),
            ProjectedRoutePoint(x: 0.32, y: 0.85)
        ]
        let nav = NavigationHUDState(
            status: .navigating,
            travelMode: .ebike,
            destinationName: "科技园东门",
            maneuver: .turnRight,
            nextRoadName: "科苑北路",
            instruction: "前方 180 米右转进入科苑北路",
            distanceToManeuverMeters: 180.0,
            remainingDistanceMeters: 3420.0,
            remainingDurationSeconds: 480.0,
            projectedRoutePoints: routePoints,
            upcomingPoints: [
                ProjectedRoutePoint(x: 0.0, y: 0.0),
                ProjectedRoutePoint(x: 0.0, y: -90.0),
                ProjectedRoutePoint(x: 64.0, y: -170.0)
            ]
        )
        let weather = WeatherReading(
            conditionText: "小雨",
            temperatureC: 19.0,
            alertLevel: .rainingNow,
            alertText: "预计 10 分钟后有阵雨",
            alertSinceUptime: 150.0
        )
        snap = UnifiedRideSnapshot(
            timestamp: baseDate,
            uptime: 160.0,
            isSimulated: true,
            tripDistanceKm: 9.8,
            tripDurationSec: 810.0,
            maxSpeedKmh: 62.0,
            avgSpeedKmh: 41.0,
            speedHistory: [36, 40, 44, 46, 48, 45],
            primaryOrigin: origin,
            speedKmh: 45.0,
            powerWatts: 1350.0,
            powerLevel: .medium,
            batteryPercent: 61.0,
            batteryVoltageVolts: 73.8,
            batteryNominalVoltage: 72.0,
            batteryIsEstimated: false,
            estimatedRangeKm: 49.0,
            altitudeMeters: 28.0,
            headingDegrees: 64.0,
            hasGPSFix: true,
            vehicleHeadConnected: true,
            tirePressure: .samplePreview,
            navigation: nav,
            weather: weather,
            phoneBatteryLevel: 0.72,
            vehicleGear: VehicleGearReading(rawValue: 2, label: "D", source: .vehicleHead)
        )
    default: // "cruising"
        snap = UnifiedRideSnapshot(
            timestamp: baseDate,
            uptime: 48.0,
            isSimulated: true,
            tripDistanceKm: 12.6,
            tripDurationSec: 960.0,
            maxSpeedKmh: 76.0,
            avgSpeedKmh: 48.5,
            peakPowerWatts: 3800.0,
            speedHistory: [28, 35, 42, 48, 54, 58, 60, 62],
            primaryOrigin: origin,
            speedKmh: 62.0,
            powerWatts: 2150.0,
            powerLevel: .medium,
            busVoltageVolts: 75.6,
            lineCurrentAmps: 28.4,
            controllerTempC: 42.0,
            motorTempC: 51.0,
            batteryPercent: 78.0,
            batteryVoltageVolts: 75.6,
            batteryNominalVoltage: 72.0,
            batteryIsEstimated: false,
            estimatedRangeKm: 64.0,
            altitudeMeters: 35.0,
            headingDegrees: 225.0,
            hasGPSFix: true,
            leanAngleDeg: 11.5,
            longitudinalG: 0.18,
            vehicleHeadConnected: true,
            controllerConnected: true,
            tirePressure: .samplePreview,
            maxLeftLeanDeg: 18.0,
            maxRightLeanDeg: 21.0,
            phoneBatteryLevel: 0.91,
            vehicleGear: VehicleGearReading(rawValue: 3, label: "S", source: .vehicleHead)
        )
    }

    return RenderSignals(
        snapshot: snap,
        maxSpeedScale: 100,
        maxPowerWatts: 6000.0,
        keepoutDebug: drawKeepoutOverlay,
        nowUptime: snap.uptime
    )
}

private func writePNG(image: CGImage, to url: URL) throws -> Int {
    guard let data = DashboardRenderer.encodePNG(image) else {
        throw NSError(domain: "ERidePreviewCLI", code: 10, userInfo: [NSLocalizedDescriptionKey: "PNG encoding failed"])
    }
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try data.write(to: url, options: .atomic)
    return data.count
}

private func installHotTheme(from path: String, into store: HotThemeStore) throws -> InstalledHotTheme {
    let url = URL(fileURLWithPath: path)
    var isDir: ObjCBool = false
    guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else {
        throw NSError(domain: "ERidePreviewCLI", code: 20, userInfo: [NSLocalizedDescriptionKey: "Hot theme path not found: \(path)"])
    }
    if isDir.boolValue {
        return try store.installFromDirectory(url, ownerSlug: "cli")
    }
    let ext = url.pathExtension.lowercased()
    let data = try Data(contentsOf: url)
    if ext == "swift" {
        return try store.installFromFileMap(
            [url.lastPathComponent: data],
            sourceKind: .directory,
            sourceURL: url.path,
            ownerSlug: "cli"
        )
    }
    return try store.installFromZipData(data, sourceKind: .zip, sourceURL: url.path, ownerSlug: "cli")
}

private func runSelfTest() throws {
    let renderer = DashboardRenderer()
    let tempRoot = FileManager.default.temporaryDirectory
        .appendingPathComponent("ERidePreviewCLI_SelfTest_\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tempRoot) }

    let store = HotThemeStore(baseDirectory: tempRoot, dialects: [NinebotThemeMarketDialect()])
    renderer.hotThemeDelegate = store
    renderer.spriteCache.setAssetURLResolver { store.resolveAssetURL(scopedKey: $0) }

    // Install a smoke FluxSwift v1 hot theme using Ninebot dialect markers & aliases
    let smokeTheme = """
    // @ninebot-theme
    // id: cli_smoke
    // name: CLI Smoke
    // entry: drawTheme
    // version: 1.0.0
    // author: cli
    func drawTheme(canvas: DashCanvas, powerFX: PowerFXState, reactiveFX: ReactiveThemeState, s: TelemetrySnapshot) {
        let m = computeScaleMetrics(screen: canvas.screen)
        let bounds = DashRect(x: 0.0, y: 0.0, width: canvas.screen.width, height: canvas.screen.height)
        canvas.fillRect(rect: bounds, color: rgba(10.0, 14.0, 24.0, 1.0))
        canvas.save()
        canvas.clipOutNinebotKeepouts()
        canvas.drawText(
            text: dashboardSpeedText(s),
            x: bounds.midX,
            y: bounds.midY,
            size: mSp(m, 96.0),
            weight: .heavy,
            color: rgba(245.0, 248.0, 255.0, 1.0),
            align: .center,
            monoDigits: true
        )
        canvas.restore()
    }
    """
    let installedHot = try store.installFromFileMap(
        ["theme.swift": Data(smokeTheme.utf8)],
        sourceKind: .directory,
        ownerSlug: "cli"
    )

    let themeIDs = ThemeRegistry.allDescriptors.map(\.id) + [installedHot.installId]
    let signals = makeSignals(stateName: "cruising", drawKeepoutOverlay: false)
    var renderedFrames = 0

    for themeID in themeIDs {
        for preset in allScreenPresets {
            let surface = RenderSurfaceContext()
            guard let img = renderer.renderCGImage(
                themeID: themeID,
                signals: signals,
                screenProfile: preset.profile,
                surface: surface
            ) else {
                throw NSError(
                    domain: "ERidePreviewCLI",
                    code: 30,
                    userInfo: [NSLocalizedDescriptionKey: "Failed to render theme '\(themeID)' on '\(preset.key)'"]
                )
            }
            guard let png = DashboardRenderer.encodePNG(img), png.count > 100 else {
                throw NSError(
                    domain: "ERidePreviewCLI",
                    code: 31,
                    userInfo: [NSLocalizedDescriptionKey: "Empty PNG for theme '\(themeID)' on '\(preset.key)'"]
                )
            }
            renderedFrames += 1
        }
    }

    print("[ERidePreviewCLI --self-test] PASS: rendered \(renderedFrames) frames (\(themeIDs.count) themes x \(allScreenPresets.count) screens)")
}

private func latestMTime(at path: String) -> Date {
    let url = URL(fileURLWithPath: path)
    let fm = FileManager.default
    var newest = (try? fm.attributesOfItem(atPath: url.path)[.modificationDate] as? Date) ?? .distantPast
    var isDir: ObjCBool = false
    if fm.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue,
       let enumerator = fm.enumerator(at: url, includingPropertiesForKeys: [.contentModificationDateKey]) {
        for case let fileURL as URL in enumerator {
            if let d = (try? fileURL.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate, d > newest {
                newest = d
            }
        }
    }
    return newest
}

private func printHelp() {
    print(
        """
        ERidePreviewCLI — Offline Dashboard Renderer & FluxSwift v1 Hot-Reload Tool

        Commands:
          --self-test                                Render all 11 built-in themes + dialect hot theme across 6 screen presets
          --dump-all <dir> [--screen <key>]          Export PNGs for all built-in themes
          --dump-screens <dir> [--theme <id>]        Export PNGs across all 6 screen presets
          --dump-states <dir> [--theme <id>]         Export PNGs for 5 riding states (idle/cruising/boost/regen/nav_rain)
          --hot-theme <path> --out <file.png>        Render a local FluxSwift v1 theme folder, .zip/.ndtheme, or .swift
          --watch                                    Used with --hot-theme: poll every 0.5s and re-render on edits
          --keepout-overlay                          Draw hardware keepout debug overlay

        Screen keys: \(allScreenPresets.map(\.key).joined(separator: ", "))
        Built-in themes: \(ThemeRegistry.allDescriptors.map(\.id).joined(separator: ", "))
        """
    )
}

do {
    if hasFlag("--help") || hasFlag("-h") || CommandLine.arguments.count <= 1 {
        printHelp()
        exit(0)
    }

    if hasFlag("--self-test") {
        try runSelfTest()
        exit(0)
    }

    let keepoutOverlay = hasFlag("--keepout-overlay")
    let renderer = DashboardRenderer()
    let tempStoreDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("ERidePreviewCLI_Work_\(UUID().uuidString)", isDirectory: true)
    let store = HotThemeStore(baseDirectory: tempStoreDir, dialects: [NinebotThemeMarketDialect()])
    renderer.hotThemeDelegate = store
    renderer.spriteCache.setAssetURLResolver { store.resolveAssetURL(scopedKey: $0) }
    defer { try? FileManager.default.removeItem(at: tempStoreDir) }

    var activeThemeID = parseArg("--theme") ?? BuiltInThemeID.cockpit.rawValue
    let hotThemePath = parseArg("--hot-theme")
    if let hotThemePath {
        let installed = try installHotTheme(from: hotThemePath, into: store)
        activeThemeID = installed.installId
        print("[ERidePreviewCLI] Loaded hot theme: \(installed.manifest.name) (\(installed.installId))")
    }

    if let dumpAllDir = parseArg("--dump-all") {
        let screen = resolveScreen(parseArg("--screen"))
        let signals = makeSignals(stateName: "cruising", drawKeepoutOverlay: keepoutOverlay)
        for desc in ThemeRegistry.allDescriptors {
            if let img = renderer.renderCGImage(themeID: desc.id, signals: signals, screenProfile: screen.profile, surface: RenderSurfaceContext()) {
                let outURL = URL(fileURLWithPath: dumpAllDir).appendingPathComponent("\(desc.id)_\(screen.key).png")
                let bytes = try writePNG(image: img, to: outURL)
                print("  wrote \(outURL.path) (\(bytes) bytes)")
            }
        }
        exit(0)
    }

    if let dumpScreensDir = parseArg("--dump-screens") {
        let signals = makeSignals(stateName: "cruising", drawKeepoutOverlay: keepoutOverlay)
        for preset in allScreenPresets {
            if let img = renderer.renderCGImage(themeID: activeThemeID, signals: signals, screenProfile: preset.profile, surface: RenderSurfaceContext()) {
                let outURL = URL(fileURLWithPath: dumpScreensDir).appendingPathComponent("\(activeThemeID)_\(preset.key).png")
                let bytes = try writePNG(image: img, to: outURL)
                print("  wrote \(outURL.path) (\(bytes) bytes)")
            }
        }
        exit(0)
    }

    if let dumpStatesDir = parseArg("--dump-states") {
        let screen = resolveScreen(parseArg("--screen"))
        for state in ["idle", "cruising", "boost", "regen", "nav_rain"] {
            let signals = makeSignals(stateName: state, drawKeepoutOverlay: keepoutOverlay)
            if let img = renderer.renderCGImage(themeID: activeThemeID, signals: signals, screenProfile: screen.profile, surface: RenderSurfaceContext()) {
                let outURL = URL(fileURLWithPath: dumpStatesDir).appendingPathComponent("\(activeThemeID)_\(screen.key)_\(state).png")
                let bytes = try writePNG(image: img, to: outURL)
                print("  wrote \(outURL.path) (\(bytes) bytes)")
            }
        }
        exit(0)
    }

    if let outPath = parseArg("--out") {
        let screen = resolveScreen(parseArg("--screen"))
        let state = parseArg("--state") ?? "cruising"
        let signals = makeSignals(stateName: state, drawKeepoutOverlay: keepoutOverlay)
        let outURL = URL(fileURLWithPath: outPath)

        func renderOnce() throws {
            if let img = renderer.renderCGImage(themeID: activeThemeID, signals: signals, screenProfile: screen.profile, surface: RenderSurfaceContext()) {
                let bytes = try writePNG(image: img, to: outURL)
                print("[ERidePreviewCLI] Rendered \(activeThemeID) @ \(screen.key) -> \(outURL.path) (\(bytes) bytes)")
            }
        }

        try renderOnce()

        if hasFlag("--watch"), let hotThemePath {
            print("[ERidePreviewCLI] Watching \(hotThemePath) for changes (Ctrl+C to stop)...")
            var lastModified = latestMTime(at: hotThemePath)
            while true {
                Thread.sleep(forTimeInterval: 0.5)
                let current = latestMTime(at: hotThemePath)
                if current > lastModified {
                    lastModified = current
                    do {
                        let reloaded = try installHotTheme(from: hotThemePath, into: store)
                        activeThemeID = reloaded.installId
                        renderer.evictHotThemeSprites(installId: reloaded.installId)
                        try renderOnce()
                    } catch {
                        fputs("[ERidePreviewCLI] Reload error: \(error.localizedDescription)\n", stderr)
                    }
                }
            }
        }
        exit(0)
    }

    printHelp()
    exit(0)
} catch {
    fputs("[ERidePreviewCLI] ERROR: \(error.localizedDescription)\n", stderr)
    exit(1)
}
