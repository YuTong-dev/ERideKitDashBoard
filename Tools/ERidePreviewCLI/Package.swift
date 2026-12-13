// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "ERidePreviewCLI",
    platforms: [
        .macOS(.v13)
    ],
    dependencies: [
        .package(path: "../../Packages/ERideKit")
    ],
    targets: [
        .executableTarget(
            name: "ERidePreviewCLI",
            dependencies: [
                .product(name: "ERideDomain", package: "ERideKit"),
                .product(name: "ERideCore", package: "ERideKit"),
                .product(name: "ERideRendering", package: "ERideKit"),
                .product(name: "ERideNavigation", package: "ERideKit"),
                .product(name: "ERideThemeEngine", package: "ERideKit"),
                .product(name: "PluginDisplayNinebot", package: "ERideKit"),
                .product(name: "PluginDisplayZeeho", package: "ERideKit"),
                .product(name: "PluginThemeMarketNinebot", package: "ERideKit")
            ]
        )
    ]
)
