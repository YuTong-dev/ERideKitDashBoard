import CoreGraphics
import ERideDomain
import Foundation

/// Placement strategy for the compact turn-by-turn navigation overlay.
public enum NavOverlayPlacement: Sendable, Equatable {
    /// Theme integrates navigation directly inside its own canvas layout.
    case embedded
    /// Renderer draws the standard top-left compact navigation card when navigating.
    case topLeftCompact
}

/// Placement strategy for the TPMS tire pressure pill overlay.
public enum TPMSOverlayPlacement: Sendable, Equatable {
    /// Theme renders TPMS inside its own layout cards.
    case embedded
    /// Standard safe slot directly below the top-right keepout zone.
    case belowKeepout
    /// Adaptive left placement depending on active navigation state.
    case adaptiveLeft
}

/// Declarative registration entry pairing a `ThemeDescriptor` with its overlay metadata and reactive `DashCanvas` renderer.
struct RegisteredTheme: Sendable {
    let descriptor: ThemeDescriptor
    let navOverlayPlacement: NavOverlayPlacement
    let tpmsOverlayPlacement: TPMSOverlayPlacement
    let render: @Sendable (DashCanvas, CanvasPowerFXState, ReactiveThemeState, CanvasTelemetrySnapshot) -> Void
}

/// Declarative registry for all 11 built-in reactive `DashCanvas` dashboard themes.
public enum ThemeRegistry {
    public static let defaultThemeID = "cockpit"

    private static let entries: [RegisteredTheme] = [
        RegisteredTheme(
            descriptor: ThemeDescriptor(
                id: "navhud",
                displayName: "战机导航",
                subtitle: "NAV HUD · 对称掠翼与导航视口",
                shortBadge: "NAV",
                supportsEmbeddedNav: true,
                supportsEmbeddedTPMS: true,
                hasAmbientAnimation: true,
                isLightAppearance: false,
                isReactiveLayout: true,
                supportsCustomWallpaper: true,
                usesGear: true,
                styleTags: ["hud", "navigation", "sci-fi"]
            ),
            navOverlayPlacement: .embedded,
            tpmsOverlayPlacement: .belowKeepout,
            render: { canvas, pfx, rfx, s in NavHudThemeRenderer.render(canvas: canvas, powerFX: pfx, reactiveFX: rfx, snapshot: s) }
        ),
        RegisteredTheme(
            descriptor: ThemeDescriptor(
                id: "cockpit",
                displayName: "超跑座舱",
                subtitle: "VIRTUAL COCKPIT · 金属双表红针",
                shortBadge: "GT",
                supportsEmbeddedNav: true,
                supportsEmbeddedTPMS: true,
                hasAmbientAnimation: false,
                isLightAppearance: false,
                isReactiveLayout: true,
                supportsCustomWallpaper: true,
                usesGear: true,
                styleTags: ["mechanical", "racing"]
            ),
            navOverlayPlacement: .embedded,
            tpmsOverlayPlacement: .embedded,
            render: { canvas, pfx, rfx, s in CockpitThemeRenderer.render(canvas: canvas, powerFX: pfx, reactiveFX: rfx, snapshot: s) }
        ),
        RegisteredTheme(
            descriptor: ThemeDescriptor(
                id: "kinetik",
                displayName: "动能竞速",
                subtitle: "KINETIK RACE · 红白中置功率弧环",
                shortBadge: "RACE",
                supportsEmbeddedNav: true,
                supportsEmbeddedTPMS: true,
                hasAmbientAnimation: false,
                isLightAppearance: false,
                isReactiveLayout: true,
                supportsCustomWallpaper: true,
                usesGear: true,
                styleTags: ["racing", "sport"]
            ),
            navOverlayPlacement: .topLeftCompact,
            tpmsOverlayPlacement: .belowKeepout,
            render: { canvas, pfx, rfx, s in KinetikThemeRenderer.render(canvas: canvas, powerFX: pfx, reactiveFX: rfx, snapshot: s) }
        ),
        RegisteredTheme(
            descriptor: ThemeDescriptor(
                id: "blade",
                displayName: "锋线竞速",
                subtitle: "BLADE SPORT · 橙黑折线能量条",
                shortBadge: "BLADE",
                supportsEmbeddedNav: true,
                supportsEmbeddedTPMS: true,
                hasAmbientAnimation: false,
                isLightAppearance: false,
                isReactiveLayout: true,
                supportsCustomWallpaper: true,
                usesGear: true,
                styleTags: ["racing", "sport"]
            ),
            navOverlayPlacement: .topLeftCompact,
            tpmsOverlayPlacement: .belowKeepout,
            render: { canvas, pfx, rfx, s in BladeThemeRenderer.render(canvas: canvas, powerFX: pfx, reactiveFX: rfx, snapshot: s) }
        ),
        RegisteredTheme(
            descriptor: ThemeDescriptor(
                id: "aurora",
                displayName: "极光机甲",
                subtitle: "AURORA MECH · 能量翼展动态座舱",
                shortBadge: "MECH",
                supportsEmbeddedNav: true,
                supportsEmbeddedTPMS: true,
                hasAmbientAnimation: true,
                isLightAppearance: false,
                isReactiveLayout: true,
                supportsCustomWallpaper: true,
                usesGear: true,
                styleTags: ["sci-fi", "dynamic"]
            ),
            navOverlayPlacement: .topLeftCompact,
            tpmsOverlayPlacement: .belowKeepout,
            render: { canvas, pfx, rfx, s in AuroraThemeRenderer.render(canvas: canvas, powerFX: pfx, reactiveFX: rfx, snapshot: s) }
        ),
        RegisteredTheme(
            descriptor: ThemeDescriptor(
                id: "hyper",
                displayName: "超维引擎",
                subtitle: "HYPERDRIVE · 60段霓虹环与星流",
                shortBadge: "WARP",
                supportsEmbeddedNav: true,
                supportsEmbeddedTPMS: true,
                hasAmbientAnimation: true,
                isLightAppearance: false,
                isReactiveLayout: true,
                supportsCustomWallpaper: false,
                usesGear: true,
                styleTags: ["sci-fi", "dynamic"]
            ),
            navOverlayPlacement: .topLeftCompact,
            tpmsOverlayPlacement: .belowKeepout,
            render: { canvas, pfx, rfx, s in HyperThemeRenderer.render(canvas: canvas, powerFX: pfx, reactiveFX: rfx, snapshot: s) }
        ),
        RegisteredTheme(
            descriptor: ThemeDescriptor(
                id: "motopro",
                displayName: "竞速机车",
                subtitle: "MOTO PRO · 爬坡推进带与倾角仪",
                shortBadge: "PRO",
                supportsEmbeddedNav: true,
                supportsEmbeddedTPMS: true,
                hasAmbientAnimation: false,
                isLightAppearance: false,
                isReactiveLayout: true,
                supportsCustomWallpaper: true,
                usesGear: true,
                styleTags: ["racing", "moto"]
            ),
            navOverlayPlacement: .topLeftCompact,
            tpmsOverlayPlacement: .belowKeepout,
            render: { canvas, pfx, rfx, s in MotoProThemeRenderer.render(canvas: canvas, powerFX: pfx, reactiveFX: rfx, snapshot: s) }
        ),
        RegisteredTheme(
            descriptor: ThemeDescriptor(
                id: "cyber",
                displayName: "运动霓虹",
                subtitle: "CYBER NEON · 赛博实时速度曲线",
                shortBadge: "NEON",
                supportsEmbeddedNav: true,
                supportsEmbeddedTPMS: true,
                hasAmbientAnimation: false,
                isLightAppearance: false,
                isReactiveLayout: true,
                supportsCustomWallpaper: true,
                usesGear: true,
                styleTags: ["cyber", "neon"]
            ),
            navOverlayPlacement: .topLeftCompact,
            tpmsOverlayPlacement: .belowKeepout,
            render: { canvas, pfx, rfx, s in CyberThemeRenderer.render(canvas: canvas, powerFX: pfx, reactiveFX: rfx, snapshot: s) }
        ),
        RegisteredTheme(
            descriptor: ThemeDescriptor(
                id: "track",
                displayName: "赛道遥测",
                subtitle: "TRACK · 赛道转速条与十分位车速",
                shortBadge: "GP",
                supportsEmbeddedNav: true,
                supportsEmbeddedTPMS: true,
                hasAmbientAnimation: false,
                isLightAppearance: false,
                isReactiveLayout: true,
                supportsCustomWallpaper: true,
                usesGear: true,
                styleTags: ["racing", "telemetry"]
            ),
            navOverlayPlacement: .topLeftCompact,
            tpmsOverlayPlacement: .belowKeepout,
            render: { canvas, pfx, rfx, s in TrackThemeRenderer.render(canvas: canvas, powerFX: pfx, reactiveFX: rfx, snapshot: s) }
        ),
        RegisteredTheme(
            descriptor: ThemeDescriptor(
                id: "daylight",
                displayName: "极简高亮",
                subtitle: "DAYLIGHT · 白底黑字强光可读",
                shortBadge: "SUN",
                supportsEmbeddedNav: true,
                supportsEmbeddedTPMS: true,
                hasAmbientAnimation: false,
                isLightAppearance: true,
                isReactiveLayout: true,
                supportsCustomWallpaper: false,
                usesGear: true,
                styleTags: ["minimal", "daylight"]
            ),
            navOverlayPlacement: .embedded,
            tpmsOverlayPlacement: .embedded,
            render: { canvas, pfx, rfx, s in DaylightThemeRenderer.render(canvas: canvas, powerFX: pfx, reactiveFX: rfx, snapshot: s) }
        ),
        RegisteredTheme(
            descriptor: ThemeDescriptor(
                id: "purespeed",
                displayName: "纯净大字",
                subtitle: "PURE SPEED · 居中巨字真速与电控",
                shortBadge: "PURE",
                supportsEmbeddedNav: true,
                supportsEmbeddedTPMS: true,
                hasAmbientAnimation: false,
                isLightAppearance: false,
                isReactiveLayout: true,
                supportsCustomWallpaper: true,
                usesGear: true,
                styleTags: ["minimal", "hud"]
            ),
            navOverlayPlacement: .embedded,
            tpmsOverlayPlacement: .adaptiveLeft,
            render: { canvas, pfx, rfx, s in PureSpeedThemeRenderer.render(canvas: canvas, powerFX: pfx, reactiveFX: rfx, snapshot: s) }
        )
    ]

    private static let entriesByID: [String: RegisteredTheme] = Dictionary(
        uniqueKeysWithValues: entries.map { ($0.descriptor.id, $0) }
    )

    /// Ordered metadata for all 11 registered themes.
    public static let allDescriptors: [ThemeDescriptor] = entries.map(\.descriptor)

    /// Normalizes a theme identifier (e.g., `"motoPro"` -> `"motopro"`).
    public static func canonicalID(_ rawID: String) -> String {
        rawID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// Looks up a theme descriptor case-insensitively, returning `nil` if unknown.
    public static func descriptor(forID id: String) -> ThemeDescriptor? {
        entriesByID[canonicalID(id)]?.descriptor
    }

    /// Looks up a theme descriptor case-insensitively, falling back to `defaultThemeID`.
    public static func resolvedDescriptor(forID id: String) -> ThemeDescriptor {
        resolvedEntry(forID: id).descriptor
    }

    /// Returns the overlay placement metadata for a theme ID (falling back to `defaultThemeID`).
    public static func overlayPlacement(forID id: String) -> (nav: NavOverlayPlacement, tpms: TPMSOverlayPlacement) {
        let entry = resolvedEntry(forID: id)
        return (entry.navOverlayPlacement, entry.tpmsOverlayPlacement)
    }

    static func resolvedEntry(forID id: String) -> RegisteredTheme {
        let key = canonicalID(id)
        if let hit = entriesByID[key] {
            return hit
        }
        return entriesByID[defaultThemeID] ?? entries[1]
    }
}
