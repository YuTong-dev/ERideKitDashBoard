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
        func profile(_ id: String, _ w: Int, _ h: Int) -> DashScreenProfile {
            DashScreenProfile(id: id, displayName: id, width: w, height: h)
        }

        let s43 = aliases.resolveScreenAlias(for: profile("display.ninebot.4_3inch", 480, 272))
        XCTAssertEqual(s43?.aliasID, "4.3inch")
        XCTAssertEqual(s43?.physicalInches, 4.3)

        let s5 = aliases.resolveScreenAlias(for: profile("display.ninebot.5inch", 848, 480))
        XCTAssertEqual(s5?.aliasID, "5inch")
        XCTAssertEqual(s5?.physicalInches, 5.0)

        let s7 = aliases.resolveScreenAlias(for: profile("display.ninebot.7inch", 1024, 600))
        XCTAssertEqual(s7?.aliasID, "7inch")

        let s62Exact = aliases.resolveScreenAlias(for: profile("display.zeeho.1024x480", 1024, 480))
        XCTAssertEqual(s62Exact?.aliasID, "zeeho_6.2inch")
        XCTAssertEqual(s62Exact?.viewportCrop, ViewportCropSpec(sourceWidth: 848.0, sourceHeight: 480.0, cropTop: 48.0))

        // 1024x484 within height tolerance of 4px
        let s62Tol = aliases.resolveScreenAlias(for: profile("custom.unknown", 1024, 484))
        XCTAssertEqual(s62Tol?.aliasID, "zeeho_6.2inch")

        let sAE3 = aliases.resolveScreenAlias(for: profile("display.zeeho.1600x770", 1600, 770))
        XCTAssertEqual(sAE3?.aliasID, "zeeho_ae3")

        let sPhone = aliases.resolveScreenAlias(for: profile("phone_full", 1200, 600))
        XCTAssertEqual(sPhone?.aliasID, "phone_full")

        // Unrelated arbitrary geometry should return nil (no false collision)
        XCTAssertNil(aliases.resolveScreenAlias(for: profile("display.custom.1920x1080", 1920, 1080)))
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
            "display.ninebot.5inch",
            "display.zeeho.1024x480",
            "phone_full",
            "screen.480x272",
            "unknown.panel",
            "../weird/id"
        ]

        var matchedCount = 0
        for _ in 0..<10_000 {
            let id = sampleIDs[Int(nextUInt64() % UInt64(sampleIDs.count))]
            let w = Int(nextUInt64() % 2048) + 64
            let h = Int(nextUInt64() % 1200) + 64
            let p = DashScreenProfile(id: id, displayName: id, width: w, height: h)
            if let resolved = aliases.resolveScreenAlias(for: p) {
                matchedCount += 1
                XCTAssertFalse(resolved.aliasID.isEmpty)
            }
        }
        XCTAssertGreaterThan(matchedCount, 0)
    }
}
