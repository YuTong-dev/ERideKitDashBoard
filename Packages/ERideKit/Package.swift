// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "ERideKit",
    platforms: [
        .iOS(.v16),
        .macOS(.v13)
    ],
    products: [
        .library(name: "CKCP", targets: ["CKCP"]),
        .library(name: "ERideDomain", targets: ["ERideDomain"]),
        .library(name: "ERideRadio", targets: ["ERideRadio"]),
        .library(name: "ERideCore", targets: ["ERideCore"]),
        .library(name: "ERideRendering", targets: ["ERideRendering"]),
        .library(name: "ERideNavigation", targets: ["ERideNavigation"]),
        .library(name: "ERidePreviewServer", targets: ["ERidePreviewServer"]),
        .library(name: "ERideThemeEngine", targets: ["ERideThemeEngine"]),
        .library(name: "PluginBatteryANTBMS", targets: ["PluginBatteryANTBMS"]),
        .library(name: "PluginBatteryDalyBMS", targets: ["PluginBatteryDalyBMS"]),
        .library(name: "PluginBatteryJBDBMS", targets: ["PluginBatteryJBDBMS"]),
        .library(name: "PluginBatteryJKBMS", targets: ["PluginBatteryJKBMS"]),
        .library(name: "PluginBatteryLanbaoBMS", targets: ["PluginBatteryLanbaoBMS"]),
        .library(name: "PluginBatteryLuxingBMS", targets: ["PluginBatteryLuxingBMS"]),
        .library(name: "PluginBatteryTianPowerBMS", targets: ["PluginBatteryTianPowerBMS"]),
        .library(name: "PluginBatteryXiaohaBLE", targets: ["PluginBatteryXiaohaBLE"]),
        .library(name: "PluginBatteryYanyangBMS", targets: ["PluginBatteryYanyangBMS"]),
        .library(name: "PluginControllerAPT", targets: ["PluginControllerAPT"]),
        .library(name: "PluginControllerAUSI", targets: ["PluginControllerAUSI"]),
        .library(name: "PluginControllerBST", targets: ["PluginControllerBST"]),
        .library(name: "PluginControllerFarDriver", targets: ["PluginControllerFarDriver"]),
        .library(name: "PluginControllerLingbo", targets: ["PluginControllerLingbo"]),
        .library(name: "PluginControllerSPD", targets: ["PluginControllerSPD"]),
        .library(name: "PluginControllerSuniu", targets: ["PluginControllerSuniu"]),
        .library(name: "PluginControllerYanxin", targets: ["PluginControllerYanxin"]),
        .library(name: "PluginVehicleNinebot", targets: ["PluginVehicleNinebot"]),
        .library(name: "PluginVehicleM365", targets: ["PluginVehicleM365"]),
        .library(name: "PluginVehicleOpenCAN", targets: ["PluginVehicleOpenCAN"]),
        .library(name: "PluginDisplayNinebot", targets: ["PluginDisplayNinebot"]),
        .library(name: "PluginDisplayZeeho", targets: ["PluginDisplayZeeho"]),
        .library(name: "PluginDisplayOpenCast", targets: ["PluginDisplayOpenCast"]),
        .library(name: "PluginThemeMarketNinebot", targets: ["PluginThemeMarketNinebot"])
    ],
    targets: [
        .target(
            name: "CKCP",
            path: "Sources/CKCP",
            resources: [
                .copy("KCP-LICENSE.txt")
            ],
            publicHeadersPath: "include"
        ),
        .target(
            name: "ERideDomain"
        ),
        .target(
            name: "ERideRadio",
            dependencies: ["ERideDomain"]
        ),
        .target(
            name: "ERideCore",
            dependencies: ["ERideDomain"]
        ),
        .target(
            name: "ERideRendering",
            dependencies: ["ERideDomain"],
            resources: [
                .copy("Resources")
            ]
        ),
        .target(
            name: "ERideNavigation",
            dependencies: ["ERideDomain"]
        ),
        .target(
            name: "ERidePreviewServer",
            dependencies: ["ERideDomain"]
        ),
        .target(
            name: "ERideThemeEngine",
            dependencies: ["ERideDomain", "ERideRendering"]
        ),
        .target(
            name: "PluginBatteryANTBMS",
            dependencies: ["ERideDomain"]
        ),
        .target(
            name: "PluginBatteryDalyBMS",
            dependencies: ["ERideDomain"]
        ),
        .target(
            name: "PluginBatteryJBDBMS",
            dependencies: ["ERideDomain"]
        ),
        .target(
            name: "PluginBatteryJKBMS",
            dependencies: ["ERideDomain"]
        ),
        .target(
            name: "PluginBatteryLanbaoBMS",
            dependencies: ["ERideDomain"]
        ),
        .target(
            name: "PluginBatteryLuxingBMS",
            dependencies: ["ERideDomain"]
        ),
        .target(
            name: "PluginBatteryTianPowerBMS",
            dependencies: ["ERideDomain"]
        ),
        .target(
            name: "PluginBatteryXiaohaBLE",
            dependencies: ["ERideDomain"]
        ),
        .target(
            name: "PluginBatteryYanyangBMS",
            dependencies: ["ERideDomain"]
        ),
        .target(
            name: "PluginControllerAPT",
            dependencies: ["ERideDomain"]
        ),
        .target(
            name: "PluginControllerAUSI",
            dependencies: ["ERideDomain"]
        ),
        .target(
            name: "PluginControllerBST",
            dependencies: ["ERideDomain"]
        ),
        .target(
            name: "PluginControllerFarDriver",
            dependencies: ["ERideDomain"]
        ),
        .target(
            name: "PluginControllerLingbo",
            dependencies: ["ERideDomain"]
        ),
        .target(
            name: "PluginControllerSPD",
            dependencies: ["ERideDomain"]
        ),
        .target(
            name: "PluginControllerSuniu",
            dependencies: ["ERideDomain"]
        ),
        .target(
            name: "PluginControllerYanxin",
            dependencies: ["ERideDomain"]
        ),
        .target(
            name: "PluginVehicleNinebot",
            dependencies: ["ERideDomain"]
        ),
        .target(
            name: "PluginVehicleM365",
            dependencies: ["ERideDomain"]
        ),
        .target(
            name: "PluginVehicleOpenCAN",
            dependencies: ["ERideDomain"]
        ),
        .target(
            name: "PluginDisplayNinebot",
            dependencies: ["ERideDomain", "CKCP"]
        ),
        .target(
            name: "PluginDisplayZeeho",
            dependencies: ["ERideDomain"]
        ),
        .target(
            name: "PluginDisplayOpenCast",
            dependencies: ["ERideDomain"]
        ),
        .target(
            name: "PluginThemeMarketNinebot",
            dependencies: ["ERideDomain"]
        ),
        .testTarget(
            name: "ERideDomainTests",
            dependencies: ["ERideDomain"]
        ),
        .testTarget(
            name: "ERideRadioTests",
            dependencies: ["ERideRadio", "ERideDomain"]
        ),
        .testTarget(
            name: "ERideCoreTests",
            dependencies: ["ERideCore", "ERideDomain"]
        ),
        .testTarget(
            name: "ERideRenderingTests",
            dependencies: ["ERideRendering", "ERideDomain"]
        ),
        .testTarget(
            name: "ERideNavigationTests",
            dependencies: ["ERideNavigation", "ERideDomain"]
        ),
        .testTarget(
            name: "ERidePreviewServerTests",
            dependencies: ["ERidePreviewServer", "ERideDomain"]
        ),
        .testTarget(
            name: "ERideThemeEngineTests",
            dependencies: ["ERideThemeEngine", "ERideRendering", "ERideDomain", "PluginThemeMarketNinebot"]
        ),
        .testTarget(
            name: "PluginBatteryANTBMSTests",
            dependencies: ["PluginBatteryANTBMS", "ERideDomain"]
        ),
        .testTarget(
            name: "PluginBatteryDalyBMSTests",
            dependencies: ["PluginBatteryDalyBMS", "ERideDomain"]
        ),
        .testTarget(
            name: "PluginBatteryJBDBMSTests",
            dependencies: ["PluginBatteryJBDBMS", "ERideDomain"]
        ),
        .testTarget(
            name: "PluginBatteryJKBMSTests",
            dependencies: ["PluginBatteryJKBMS", "ERideDomain"]
        ),
        .testTarget(
            name: "PluginBatteryLanbaoBMSTests",
            dependencies: ["PluginBatteryLanbaoBMS", "ERideDomain"]
        ),
        .testTarget(
            name: "PluginBatteryLuxingBMSTests",
            dependencies: ["PluginBatteryLuxingBMS", "ERideDomain"]
        ),
        .testTarget(
            name: "PluginBatteryTianPowerBMSTests",
            dependencies: ["PluginBatteryTianPowerBMS", "ERideDomain"]
        ),
        .testTarget(
            name: "PluginBatteryXiaohaBLETests",
            dependencies: ["PluginBatteryXiaohaBLE", "ERideDomain"]
        ),
        .testTarget(
            name: "PluginBatteryYanyangBMSTests",
            dependencies: ["PluginBatteryYanyangBMS", "ERideDomain"]
        ),
        .testTarget(
            name: "PluginControllerAPTTests",
            dependencies: ["PluginControllerAPT", "ERideDomain"]
        ),
        .testTarget(
            name: "PluginControllerAUSITests",
            dependencies: ["PluginControllerAUSI", "ERideDomain"]
        ),
        .testTarget(
            name: "PluginControllerBSTTests",
            dependencies: ["PluginControllerBST", "ERideDomain"]
        ),
        .testTarget(
            name: "PluginControllerFarDriverTests",
            dependencies: ["PluginControllerFarDriver", "ERideDomain"]
        ),
        .testTarget(
            name: "PluginControllerLingboTests",
            dependencies: ["PluginControllerLingbo", "ERideDomain"]
        ),
        .testTarget(
            name: "PluginControllerSPDTests",
            dependencies: ["PluginControllerSPD", "ERideDomain"]
        ),
        .testTarget(
            name: "PluginControllerSuniuTests",
            dependencies: ["PluginControllerSuniu", "ERideDomain"]
        ),
        .testTarget(
            name: "PluginControllerYanxinTests",
            dependencies: ["PluginControllerYanxin", "ERideDomain"]
        ),
        .testTarget(
            name: "PluginVehicleNinebotTests",
            dependencies: ["PluginVehicleNinebot", "ERideDomain"]
        ),
        .testTarget(
            name: "PluginVehicleM365Tests",
            dependencies: ["PluginVehicleM365", "ERideDomain"]
        ),
        .testTarget(
            name: "PluginVehicleOpenCANTests",
            dependencies: ["PluginVehicleOpenCAN", "ERideDomain"]
        ),
        .testTarget(
            name: "PluginDisplayNinebotTests",
            dependencies: ["PluginDisplayNinebot", "ERideDomain", "CKCP"]
        ),
        .testTarget(
            name: "PluginDisplayZeehoTests",
            dependencies: ["PluginDisplayZeeho", "ERideDomain"]
        ),
        .testTarget(
            name: "PluginDisplayOpenCastTests",
            dependencies: ["PluginDisplayOpenCast", "ERideDomain"]
        ),
        .testTarget(
            name: "PluginThemeMarketNinebotTests",
            dependencies: ["PluginThemeMarketNinebot", "ERideDomain"]
        )
    ]
)
