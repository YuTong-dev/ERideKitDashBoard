import ERideDomain
import Foundation

/// Theme-market compatibility dialect plugin for NinebotDash community themes (`FluxSwift v1` / `.ndtheme`).
/// Supplies vendor-specific screen aliases, legacy keepout constants, canvas/enum/capability aliases,
/// header markers, monorepo index filenames, and the `zyfzsi/NinebotDash-Themes` registry source
/// while keeping `ERideThemeEngine` strictly vendor-neutral.
public struct NinebotThemeMarketDialect: ThemeMarketDialectPlugin, Sendable {
    public static let pluginID = "market.ninebot"

    public var dialectID: String { Self.pluginID }
    public var displayName: String { "NinebotDash 社区主题市场" }

    public var headerMarkers: [String] {
        ["// @ninebot-theme"]
    }

    public var monorepoIndexFilenames: [String] {
        ["ninebot-themes.json"]
    }

    public var registrySources: [DialectRegistrySource] {
        [
            DialectRegistrySource(
                id: "ninebot.official",
                displayName: "NinebotDash 官方主题库",
                repository: "zyfzsi/NinebotDash-Themes",
                primaryBranch: "registry-dist",
                fallbackBranch: "main",
                indexPath: "dist/index.v1.json",
                mirrors: []
            )
        ]
    }

    public var aliases: DialectHostAliasTable {
        DialectHostAliasTable(
            constantRects: [
                DialectRectConstant(name: "NINEBOT_TOP_BAR", x: 0.0, y: 0.0, width: 848.0, height: 44.0),
                DialectRectConstant(name: "NINEBOT_RIGHT_BOX", x: 642.0, y: 44.0, width: 202.0, height: 216.0),
                DialectRectConstant(name: "NINEBOT_LEFT_NAV_BOX", x: 10.0, y: 44.0, width: 228.0, height: 220.0)
            ],
            canvasMethodAliases: [
                "clipOutNinebotKeepouts": "clipOutKeepouts"
            ],
            enumCaseAliases: [
                "VehicleGearSource.ninebotBLE": "VehicleGearSource.vehicleHead",
                "ninebotBLE": "VehicleGearSource.vehicleHead",
                "BatterySourceKind.xiaohaBLE": "BatterySourceKind.passiveBLE",
                "xiaohaBLE": "BatterySourceKind.passiveBLE"
            ],
            functionAliases: [:],
            capabilityKeyAliases: [
                "requiresNinebotBLE": "requiresVehicleTelemetry"
            ],
            screenAliases: [
                DialectScreenAlias(
                    aliasID: "4.3inch",
                    physicalInches: 4.3,
                    matchProfileIDs: ["display.ninebot.4_3inch", "display.ninebot.480x272", "screen.480x272"],
                    matchWidth: 480,
                    matchHeight: 272
                ),
                DialectScreenAlias(
                    aliasID: "5inch",
                    physicalInches: 5.0,
                    matchProfileIDs: ["display.ninebot.5inch", "display.ninebot.848x480", "screen.848x480"],
                    matchWidth: 848,
                    matchHeight: 480
                ),
                DialectScreenAlias(
                    aliasID: "7inch",
                    physicalInches: 7.0,
                    matchProfileIDs: ["display.ninebot.7inch", "display.ninebot.1024x600", "screen.1024x600"],
                    matchWidth: 1024,
                    matchHeight: 600
                ),
                DialectScreenAlias(
                    aliasID: "zeeho_6.2inch",
                    physicalInches: 6.2,
                    matchProfileIDs: ["display.zeeho.1024x480", "display.zeeho.1024x484", "screen.1024x480"],
                    matchWidth: 1024,
                    matchHeight: 480,
                    maxHeightTolerance: 4,
                    viewportCrop: ViewportCropSpec(sourceWidth: 848.0, sourceHeight: 480.0, cropTop: 48.0)
                ),
                DialectScreenAlias(
                    aliasID: "zeeho_ae3",
                    physicalInches: 7.0,
                    matchProfileIDs: ["display.zeeho.1600x770"],
                    matchWidth: 1600,
                    matchHeight: 770
                ),
                DialectScreenAlias(
                    aliasID: "phone_full",
                    physicalInches: 6.1,
                    matchProfileIDs: ["phone_full"],
                    matchWidth: 960,
                    matchHeight: 540,
                    maxHeightTolerance: 40
                )
            ]
        )
    }

    public init() {}
}
