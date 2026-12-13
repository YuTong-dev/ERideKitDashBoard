import Foundation

/// Rectangular host constant contributed by an external theme-market dialect plugin.
public struct DialectRectConstant: Codable, Equatable, Hashable, Sendable {
    public var name: String
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(name: String, x: Double, y: Double, width: Double, height: Double) {
        self.name = name
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }
}

/// Maps a native `DashScreenProfile` (by ID or pixel dimensions) to an external theme dialect's `screen.id`.
public struct DialectScreenAlias: Codable, Equatable, Hashable, Sendable {
    public var aliasID: String
    public var physicalInches: Double
    public var matchProfileIDs: [String]
    public var matchWidth: Int
    public var matchHeight: Int
    public var maxHeightTolerance: Int
    public var viewportCrop: ViewportCropSpec?

    public init(
        aliasID: String,
        physicalInches: Double,
        matchProfileIDs: [String] = [],
        matchWidth: Int,
        matchHeight: Int,
        maxHeightTolerance: Int = 0,
        viewportCrop: ViewportCropSpec? = nil
    ) {
        self.aliasID = aliasID
        self.physicalInches = physicalInches
        self.matchProfileIDs = matchProfileIDs
        self.matchWidth = matchWidth
        self.matchHeight = matchHeight
        self.maxHeightTolerance = max(0, maxHeightTolerance)
        self.viewportCrop = viewportCrop
    }

    public func matches(_ profile: DashScreenProfile) -> Bool {
        let normalizedID = profile.id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if matchProfileIDs.contains(where: { $0.lowercased() == normalizedID }) {
            return true
        }
        return profile.width == matchWidth && abs(profile.height - matchHeight) <= maxHeightTolerance
    }
}

/// Remote decentralized theme-market index source contributed by a dialect plugin.
public struct DialectRegistrySource: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: String
    public var displayName: String
    public var repository: String
    public var primaryBranch: String
    public var fallbackBranch: String
    public var indexPath: String
    public var mirrors: [String]

    public init(
        id: String,
        displayName: String,
        repository: String,
        primaryBranch: String = "registry-dist",
        fallbackBranch: String = "main",
        indexPath: String = "dist/index.v1.json",
        mirrors: [String] = []
    ) {
        self.id = id
        self.displayName = displayName
        self.repository = repository
        self.primaryBranch = primaryBranch
        self.fallbackBranch = fallbackBranch
        self.indexPath = indexPath
        self.mirrors = mirrors
    }
}

/// Compile-time and runtime alias bundle keeping vendor-specific theme-market identifiers out of `KERNEL_MODULES`.
public struct DialectHostAliasTable: Codable, Equatable, Hashable, Sendable {
    /// Named rectangle constants resolved at compile time (e.g., vendor top bar / floating box rects).
    public var constantRects: [DialectRectConstant]
    /// Canvas method name aliases (`aliasName -> canonicalCanvasMethodName`).
    public var canvasMethodAliases: [String: String]
    /// Enum member aliases (`"EnumType.aliasCase"` or `"aliasCase"` -> `"EnumType.canonicalCase"`).
    public var enumCaseAliases: [String: String]
    /// Host function name aliases (`aliasFunc -> canonicalFunc`).
    public var functionAliases: [String: String]
    /// Manifest / registry capability JSON key aliases (`vendorCapKey -> canonicalCapKey`).
    public var capabilityKeyAliases: [String: String]
    /// Screen profile ID aliases for themes branching on `ctx.screen.id`.
    public var screenAliases: [DialectScreenAlias]

    public init(
        constantRects: [DialectRectConstant] = [],
        canvasMethodAliases: [String: String] = [:],
        enumCaseAliases: [String: String] = [:],
        functionAliases: [String: String] = [:],
        capabilityKeyAliases: [String: String] = [:],
        screenAliases: [DialectScreenAlias] = []
    ) {
        self.constantRects = constantRects
        self.canvasMethodAliases = canvasMethodAliases
        self.enumCaseAliases = enumCaseAliases
        self.functionAliases = functionAliases
        self.capabilityKeyAliases = capabilityKeyAliases
        self.screenAliases = screenAliases
    }

    public func resolveScreenAlias(for profile: DashScreenProfile) -> DialectScreenAlias? {
        screenAliases.first { $0.matches(profile) }
    }
}

/// Pure-Foundation extension point for external theme-market dialects (separate from the 4 hardware `PluginSlotKind` slots).
public protocol ThemeMarketDialectPlugin: Sendable {
    var dialectID: String { get }
    var displayName: String { get }
    var headerMarkers: [String] { get }
    var monorepoIndexFilenames: [String] { get }
    var registrySources: [DialectRegistrySource] { get }
    var aliases: DialectHostAliasTable { get }
}
