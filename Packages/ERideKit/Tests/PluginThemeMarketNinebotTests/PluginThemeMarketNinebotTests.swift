import ERideDomain
import Foundation
import PluginThemeMarketNinebot
import XCTest

final class PluginThemeMarketNinebotTests: XCTestCase {
    func testDialectMetadataAndRegistrySource() {
        let dialect = NinebotThemeMarketDialect()
        XCTAssertEqual(dialect.dialectID, "market.ninebot")
        XCTAssertTrue(dialect.headerMarkers.contains("// @ninebot-theme"))
        XCTAssertTrue(dialect.monorepoIndexFilenames.contains("ninebot-themes.json"))
        XCTAssertEqual(dialect.registrySources.count, 1)

        let source = dialect.registrySources[0]
        XCTAssertEqual(source.repository, "zyfzsi/NinebotDash-Themes")
        XCTAssertEqual(source.primaryBranch, "registry-dist")
        XCTAssertEqual(source.fallbackBranch, "main")
        XCTAssertEqual(source.indexPath, "dist/index.v1.json")
    }

    func testDialectAliasesCoverLegacyKeepoutsEnumsAndCapabilities() {
        let aliases = NinebotThemeMarketDialect().aliases
        let rectMap = Dictionary(uniqueKeysWithValues: aliases.constantRects.map { ($0.name, $0) })

        XCTAssertEqual(rectMap["NINEBOT_TOP_BAR"], DialectRectConstant(name: "NINEBOT_TOP_BAR", x: 0, y: 0, width: 848, height: 44))
        XCTAssertEqual(rectMap["NINEBOT_RIGHT_BOX"], DialectRectConstant(name: "NINEBOT_RIGHT_BOX", x: 642, y: 44, width: 202, height: 216))
        XCTAssertEqual(rectMap["NINEBOT_LEFT_NAV_BOX"], DialectRectConstant(name: "NINEBOT_LEFT_NAV_BOX", x: 10, y: 44, width: 228, height: 220))

        XCTAssertEqual(aliases.canvasMethodAliases["clipOutNinebotKeepouts"], "clipOutKeepouts")
        XCTAssertEqual(aliases.enumCaseAliases["VehicleGearSource.ninebotBLE"], "VehicleGearSource.vehicleHead")
        XCTAssertEqual(aliases.enumCaseAliases["ninebotBLE"], "VehicleGearSource.vehicleHead")
        XCTAssertEqual(aliases.enumCaseAliases["BatterySourceKind.xiaohaBLE"], "BatterySourceKind.passiveBLE")
        XCTAssertEqual(aliases.enumCaseAliases["xiaohaBLE"], "BatterySourceKind.passiveBLE")
        XCTAssertEqual(aliases.capabilityKeyAliases["requiresNinebotBLE"], "requiresVehicleTelemetry")
    }

    func testScreenAliasMatchingAcrossDisplayProfiles() {
        let aliases = NinebotThemeMarketDialect().aliases

        let s43 = aliases.resolveScreenAlias(profileID: "display.ninebot.480x272", width: 480, height: 272)
        XCTAssertEqual(s43?.aliasID, "4.3inch")
        XCTAssertEqual(s43?.physicalInches, 4.3)

        let s5 = aliases.resolveScreenAlias(profileID: "display.ninebot.848x480", width: 848, height: 480)
        XCTAssertEqual(s5?.aliasID, "5inch")
        XCTAssertEqual(s5?.physicalInches, 5.0)

        let s7 = aliases.resolveScreenAlias(profileID: "display.ninebot.1024x600", width: 1024, height: 600)
        XCTAssertEqual(s7?.aliasID, "7inch")

        let s62Exact = aliases.resolveScreenAlias(profileID: "display.zeeho.1024x480", width: 1024, height: 480)
        XCTAssertEqual(s62Exact?.aliasID, "zeeho_6.2inch")
        XCTAssertEqual(s62Exact?.viewportCrop, ViewportCropSpec(sourceWidth: 848.0, sourceHeight: 480.0, cropTop: 48.0))

        // 1024x484 within height tolerance of 4px
        let s62Tol = aliases.resolveScreenAlias(profileID: "custom.unknown", width: 1024, height: 484)
        XCTAssertEqual(s62Tol?.aliasID, "zeeho_6.2inch")

        let sAE3 = aliases.resolveScreenAlias(profileID: "display.zeeho.1600x770", width: 1600, height: 770)
        XCTAssertEqual(sAE3?.aliasID, "zeeho_ae3")

        let sPhone = aliases.resolveScreenAlias(profileID: "phone_full", width: 1200, height: 600)
        XCTAssertEqual(sPhone?.aliasID, "phone_full")

        // Unrelated arbitrary geometry should return nil (no false collision)
        XCTAssertNil(aliases.resolveScreenAlias(profileID: "display.custom.1920x1080", width: 1920, height: 1080))
    }

    func testFuzzScreenAliasResolution10000Iterations() {
        let aliases = NinebotThemeMarketDialect().aliases
        var state: UInt64 = 0x9E37_79B9_7F4A_7C15
        func nextUInt64() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }

        let sampleIDs = [
            "",
            "display.ninebot.848x480",
            "display.zeeho.1024x480",
            "phone_full",
            "screen.480x272",
            "unknown.panel",
            "../weird/id"
        ]

        var matchedCount = 0
        for _ in 0..<10_000 {
            let id = sampleIDs[Int(nextUInt64() % UInt64(sampleIDs.count))]
            let w = Int(nextUInt64() % 2048)
            let h = Int(nextUInt64() % 1200)
            if let resolved = aliases.resolveScreenAlias(profileID: id, width: w, height: h) {
                matchedCount += 1
                XCTAssertFalse(resolved.aliasID.isEmpty)
            }
        }
        XCTAssertGreaterThan(matchedCount, 0)
    }
}
