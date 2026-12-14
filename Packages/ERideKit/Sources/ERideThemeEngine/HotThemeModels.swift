import ERideDomain
import ERideRendering
import Foundation

/// Identifies either a statically compiled built-in theme ID or a dynamically installed hot theme.
public enum ThemeSelection: Equatable, Hashable, Sendable {
    case builtin(String)
    case hot(String)

    public static let hotPrefix = "hot."

    public var storageKey: String {
        switch self {
        case .builtin(let id): return id
        case .hot(let installId): return installId
        }
    }

    public var hotInstallId: String? {
        if case .hot(let id) = self { return id }
        return nil
    }

    public var isHotLoaded: Bool {
        if case .hot = self { return true }
        return false
    }

    public static func fromSaved(
        _ raw: String?,
        isInstalledHotTheme: (String) -> Bool = { _ in false }
    ) -> ThemeSelection {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return .builtin(ThemeRegistry.defaultThemeID)
        }
        let lower = trimmed.lowercased()
        if ThemeRegistry.descriptor(forID: lower) != nil {
            return .builtin(lower)
        }
        if trimmed.hasPrefix(hotPrefix), isInstalledHotTheme(trimmed) {
            return .hot(trimmed)
        }
        return .builtin(ThemeRegistry.defaultThemeID)
    }
}

/// Origin channel of an installed hot-loaded theme.
public enum HotThemeSourceKind: String, Codable, Equatable, Sendable {
    case registry = "registry"
    case git = "git"
    case zip = "zip"
    case directory = "directory"

    public var displayName: String {
        switch self {
        case .registry: return "主题市场"
        case .git: return "Git 仓库"
        case .zip: return "ZIP 离线包"
        case .directory: return "本地目录"
        }
    }
}

/// Dynamic coding key capturing dialect-specific capability alias keys without embedding vendor words in kernel.
private struct AnyCapabilityCodingKey: CodingKey {
    var stringValue: String
    var intValue: Int? { nil }
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { nil }
}

/// Vendor-neutral capability flags declared by a hot theme package (`theme.json` or header comments).
/// Preserves unknown boolean flags in `extraFlags` so dialect plugins can alias keys cleanly.
public struct HotThemeCapabilityFlags: Codable, Equatable, Sendable {
    public let reactive: Bool
    public let navigation: Bool
    public let mapBackdrop: Bool
    public let continuousDynamic: Bool
    public let fullScreenMap: Bool
    public let requiresVehicleTelemetry: Bool
    public let usesGear: Bool
    public let boostOpaqueTakeover: Bool
    public let customWallpaper: Bool
    public let extraFlags: [String: Bool]

    public init(
        reactive: Bool = true,
        navigation: Bool = true,
        mapBackdrop: Bool = true,
        continuousDynamic: Bool = false,
        fullScreenMap: Bool = false,
        requiresVehicleTelemetry: Bool = false,
        usesGear: Bool = false,
        boostOpaqueTakeover: Bool = false,
        customWallpaper: Bool = false,
        extraFlags: [String: Bool] = [:]
    ) {
        self.reactive = reactive
        self.navigation = navigation
        self.mapBackdrop = mapBackdrop
        self.continuousDynamic = continuousDynamic
        self.fullScreenMap = fullScreenMap
        self.requiresVehicleTelemetry = requiresVehicleTelemetry
        self.usesGear = usesGear
        self.boostOpaqueTakeover = boostOpaqueTakeover
        self.customWallpaper = customWallpaper
        self.extraFlags = extraFlags
    }

    public func resolvedRequiresVehicleTelemetry(aliases: [String: String] = [:]) -> Bool {
        if requiresVehicleTelemetry { return true }
        for (vendorKey, canonical) in aliases where canonical == "requiresVehicleTelemetry" {
            if extraFlags[vendorKey] == true { return true }
        }
        return false
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: AnyCapabilityCodingKey.self)
        var reactive = true
        var navigation = true
        var mapBackdrop = true
        var continuousDynamic = false
        var fullScreenMap = false
        var requiresVehicleTelemetry = false
        var usesGear = false
        var boostOpaqueTakeover = false
        var customWallpaper = false
        var extras: [String: Bool] = [:]

        for key in container.allKeys {
            guard let val = try? container.decode(Bool.self, forKey: key) else { continue }
            switch key.stringValue {
            case "reactive": reactive = val
            case "navigation": navigation = val
            case "mapBackdrop": mapBackdrop = val
            case "continuousDynamic": continuousDynamic = val
            case "fullScreenMap": fullScreenMap = val
            case "requiresVehicleTelemetry": requiresVehicleTelemetry = val
            case "usesGear": usesGear = val
            case "boostOpaqueTakeover", "nitroOpaqueTakeover": boostOpaqueTakeover = val
            case "customWallpaper": customWallpaper = val
            default: extras[key.stringValue] = val
            }
        }
        self.reactive = reactive
        self.navigation = navigation
        self.mapBackdrop = mapBackdrop
        self.continuousDynamic = continuousDynamic
        self.fullScreenMap = fullScreenMap
        self.requiresVehicleTelemetry = requiresVehicleTelemetry
        self.usesGear = usesGear
        self.boostOpaqueTakeover = boostOpaqueTakeover
        self.customWallpaper = customWallpaper
        self.extraFlags = extras
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: AnyCapabilityCodingKey.self)
        func put(_ k: String, _ v: Bool) throws {
            if let key = AnyCapabilityCodingKey(stringValue: k) {
                try container.encode(v, forKey: key)
            }
        }
        try put("reactive", reactive)
        try put("navigation", navigation)
        try put("mapBackdrop", mapBackdrop)
        try put("continuousDynamic", continuousDynamic)
        try put("fullScreenMap", fullScreenMap)
        try put("requiresVehicleTelemetry", requiresVehicleTelemetry)
        try put("usesGear", usesGear)
        try put("boostOpaqueTakeover", boostOpaqueTakeover)
        try put("customWallpaper", customWallpaper)
        for (k, v) in extraFlags {
            try put(k, v)
        }
    }
}

/// Normalized manifest describing a hot-loadable theme package (`theme.json` Schema v1 or header metadata).
public struct HotThemeManifest: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1

    public let schemaVersion: Int
    public let id: String
    public let version: String
    public let minAppVersion: String?
    public let name: String
    public let shortTag: String
    public let subtitle: String
    public let description: String
    public let author: String
    public let authorUrl: String?
    public let license: String
    public let appearance: String
    public let brands: [String]
    public let screens: [String]
    public let tags: [String]
    public let entryFile: String
    public let entry: String
    public let nitroEntry: String?
    public let staticEntry: String?
    public let preview: String?
    public let assets: [String]
    public let capabilities: HotThemeCapabilityFlags
    public let mirrors: [String]

    public init(
        schemaVersion: Int = HotThemeManifest.currentSchemaVersion,
        id: String,
        version: String = "1.0.0",
        minAppVersion: String? = nil,
        name: String,
        shortTag: String,
        subtitle: String,
        description: String,
        author: String,
        authorUrl: String? = nil,
        license: String = "GPL-3.0-or-later",
        appearance: String = "dark",
        brands: [String] = ["all"],
        screens: [String] = ["all"],
        tags: [String] = [],
        entryFile: String,
        entry: String,
        nitroEntry: String? = nil,
        staticEntry: String? = nil,
        preview: String? = nil,
        assets: [String] = [],
        capabilities: HotThemeCapabilityFlags = HotThemeCapabilityFlags(),
        mirrors: [String] = []
    ) {
        self.schemaVersion = schemaVersion
        self.id = id
        self.version = version
        self.minAppVersion = minAppVersion
        self.name = name
        self.shortTag = shortTag
        self.subtitle = subtitle
        self.description = description
        self.author = author
        self.authorUrl = authorUrl
        self.license = license
        self.appearance = appearance
        self.brands = brands
        self.screens = screens
        self.tags = tags
        self.entryFile = entryFile
        self.entry = entry
        self.nitroEntry = nitroEntry
        self.staticEntry = staticEntry
        self.preview = preview
        self.assets = assets
        self.capabilities = capabilities
        self.mirrors = mirrors
    }

    public var isLightAppearance: Bool {
        appearance.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "light"
    }

    public var hasCustomBoostEffect: Bool {
        nitroEntry?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
    }

    public var hasStaticLayerEntry: Bool {
        staticEntry?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
    }
}

/// Installed hot theme record persisted by `HotThemeStore`.
public struct InstalledHotTheme: Codable, Equatable, Sendable, Identifiable {
    public let installId: String
    public let manifest: HotThemeManifest
    public let sourceKind: HotThemeSourceKind
    public let sourceURL: String?
    public let sourceSubpath: String?
    public let sourceRef: String?
    public let commitSha: String?
    public let sourceSha256: String
    public let installedAtEpochSec: Double
    public let packageByteSize: Int

    public var id: String { installId }

    public init(
        installId: String,
        manifest: HotThemeManifest,
        sourceKind: HotThemeSourceKind,
        sourceURL: String? = nil,
        sourceSubpath: String? = nil,
        sourceRef: String? = nil,
        commitSha: String? = nil,
        sourceSha256: String,
        installedAtEpochSec: Double,
        packageByteSize: Int
    ) {
        self.installId = installId
        self.manifest = manifest
        self.sourceKind = sourceKind
        self.sourceURL = sourceURL
        self.sourceSubpath = sourceSubpath
        self.sourceRef = sourceRef
        self.commitSha = commitSha
        self.sourceSha256 = sourceSha256
        self.installedAtEpochSec = installedAtEpochSec
        self.packageByteSize = packageByteSize
    }

    public func toThemeDescriptor() -> ThemeDescriptor {
        let m = manifest
        let badge = String(m.shortTag.prefix(6)).uppercased()
        return ThemeDescriptor(
            id: installId,
            displayName: m.name,
            subtitle: m.subtitle,
            shortBadge: badge.isEmpty ? "HOT" : badge,
            supportsEmbeddedNav: m.capabilities.navigation,
            supportsEmbeddedTPMS: true,
            hasAmbientAnimation: m.capabilities.continuousDynamic,
            isLightAppearance: m.isLightAppearance,
            isReactiveLayout: m.capabilities.reactive,
            supportsCustomWallpaper: m.capabilities.customWallpaper,
            usesGear: m.capabilities.usesGear,
            hasCustomBoostEffect: m.hasCustomBoostEffect,
            boostOpaqueTakeover: m.hasCustomBoostEffect && m.capabilities.boostOpaqueTakeover,
            styleTags: m.tags,
            isHotLoaded: true,
            author: m.author,
            version: m.version
        )
    }
}

/// Verified per-file digest entry published inside a remote registry `dist/index.v1.json`.
public struct ThemeRegistryFileDigest: Codable, Equatable, Sendable {
    public let path: String
    public let sha256: String
    public let size: Int

    public init(path: String, sha256: String, size: Int) {
        self.path = path
        self.sha256 = sha256
        self.size = size
    }
}

/// Single theme catalog entry aggregated in a remote theme registry `dist/index.v1.json`.
public struct ThemeRegistryEntry: Codable, Equatable, Sendable, Identifiable {
    public let installId: String
    public let id: String
    public let name: String
    public let shortTag: String
    public let subtitle: String
    public let description: String
    public let author: String
    public let authorUrl: String?
    public let license: String
    public let version: String
    public let minAppVersion: String?
    public let appearance: String
    public let brands: [String]
    public let screens: [String]
    public let tags: [String]
    public let repo: String
    public let subpath: String
    public let mirrors: [String]
    public let ref: String
    public let commitSha: String
    public let entryFile: String
    public let entry: String
    public let nitroEntry: String?
    public let staticEntry: String?
    public let previewPath: String?
    public let packageSizeBytes: Int
    public let capabilities: HotThemeCapabilityFlags
    public let files: [ThemeRegistryFileDigest]

    public var stableKey: String { installId }

    public init(
        installId: String,
        id: String,
        name: String,
        shortTag: String,
        subtitle: String,
        description: String,
        author: String,
        authorUrl: String? = nil,
        license: String = "GPL-3.0-or-later",
        version: String = "1.0.0",
        minAppVersion: String? = nil,
        appearance: String = "dark",
        brands: [String] = ["all"],
        screens: [String] = ["all"],
        tags: [String] = [],
        repo: String,
        subpath: String = "",
        mirrors: [String] = [],
        ref: String = "main",
        commitSha: String = "",
        entryFile: String,
        entry: String,
        nitroEntry: String? = nil,
        staticEntry: String? = nil,
        previewPath: String? = nil,
        packageSizeBytes: Int = 0,
        capabilities: HotThemeCapabilityFlags = HotThemeCapabilityFlags(),
        files: [ThemeRegistryFileDigest] = []
    ) {
        self.installId = installId
        self.id = id
        self.name = name
        self.shortTag = shortTag
        self.subtitle = subtitle
        self.description = description
        self.author = author
        self.authorUrl = authorUrl
        self.license = license
        self.version = version
        self.minAppVersion = minAppVersion
        self.appearance = appearance
        self.brands = brands
        self.screens = screens
        self.tags = tags
        self.repo = repo
        self.subpath = subpath
        self.mirrors = mirrors
        self.ref = ref
        self.commitSha = commitSha
        self.entryFile = entryFile
        self.entry = entry
        self.nitroEntry = nitroEntry
        self.staticEntry = staticEntry
        self.previewPath = previewPath
        self.packageSizeBytes = packageSizeBytes
        self.capabilities = capabilities
        self.files = files
    }
}

/// Top-level JSON index document served by a remote theme market registry.
public struct ThemeRegistryIndex: Codable, Equatable, Sendable {
    public let schemaVersion: Int
    public let generatedAt: String
    public let registryRepo: String
    public let themes: [ThemeRegistryEntry]

    public init(
        schemaVersion: Int = 1,
        generatedAt: String = "",
        registryRepo: String = "",
        themes: [ThemeRegistryEntry] = []
    ) {
        self.schemaVersion = schemaVersion
        self.generatedAt = generatedAt
        self.registryRepo = registryRepo
        self.themes = themes
    }
}

/// Hard resource & security limits shared across ZIP extraction, Git downloads, and local imports.
public enum HotThemeQuota {
    public static let maxZipBytes: Int = 12 * 1024 * 1024
    public static let maxExtractedBytes: Int = 25 * 1024 * 1024
    public static let maxFileCount: Int = 64
    public static let maxSwiftSourceBytes: Int = 1_572_864
    public static let maxSingleImageBytes: Int = 2 * 1024 * 1024
    public static let maxImageDimension: Int = 2048
    public static let maxTotalDecodedImageRGBABytes: Int = 24 * 1024 * 1024

    public static let allowedImageExtensions: Set<String> = ["png", "jpg", "jpeg", "webp"]
    public static let forbiddenFontExtensions: Set<String> = ["ttf", "otf", "ttc", "woff", "woff2"]
}

/// Canonical install ID generator protecting ERide's 11 built-in IDs and isolating multi-author namespaces.
public enum HotThemeNaming {
    /// Reserves only ERide's built-in theme IDs plus legacy alias `"bmw"` so external community themes never collide.
    private static let reservedBuiltinIds: Set<String> = {
        var set = Set(ThemeRegistry.allDescriptors.map { $0.id.lowercased() })
        set.insert("bmw")
        return set
    }()

    public static func isValidShortThemeId(_ id: String) -> Bool {
        guard id.count >= 2 && id.count <= 32 else { return false }
        let scalars = Array(id.unicodeScalars)
        guard let first = scalars.first, first.value >= 97 && first.value <= 122 else { return false }
        for s in scalars {
            let v = s.value
            let ok = (v >= 97 && v <= 122) || (v >= 48 && v <= 57) || v == 95
            if !ok { return false }
        }
        return true
    }

    public static func isReservedBuiltinId(_ id: String) -> Bool {
        reservedBuiltinIds.contains(id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }

    public static func sanitizeOwnerSlug(_ raw: String?) -> String {
        guard let raw else { return "local" }
        var out = ""
        for ch in raw.lowercased() {
            if (ch >= "a" && ch <= "z") || (ch >= "0" && ch <= "9") || ch == "_" || ch == "-" {
                out.append(ch)
            }
            if out.count >= 24 { break }
        }
        let trimmed = out.trimmingCharacters(in: CharacterSet(charactersIn: "-_"))
        return trimmed.isEmpty ? "local" : trimmed
    }

    public static func makeInstallId(ownerSlug: String?, shortId: String) -> String {
        let owner = sanitizeOwnerSlug(ownerSlug)
        let cleanId = shortId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return "\(ThemeSelection.hotPrefix)\(owner).\(cleanId)"
    }
}

/// Lightweight semantic version parser for `minAppVersion` & update comparison.
public struct ThemeSemanticVersion: Comparable, Equatable, Sendable {
    public let major: Int
    public let minor: Int
    public let patch: Int

    public init(major: Int, minor: Int, patch: Int) {
        self.major = major
        self.minor = minor
        self.patch = patch
    }

    public static func parse(_ raw: String) -> ThemeSemanticVersion? {
        let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "v", with: "", options: [.anchored, .caseInsensitive])
            .split(separator: "-").first.map(String.init) ?? ""
        let parts = clean.split(separator: ".").compactMap { Int($0) }
        guard !parts.isEmpty else { return nil }
        return ThemeSemanticVersion(
            major: parts[0],
            minor: parts.count > 1 ? parts[1] : 0,
            patch: parts.count > 2 ? parts[2] : 0
        )
    }

    public static func < (lhs: ThemeSemanticVersion, rhs: ThemeSemanticVersion) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        return lhs.patch < rhs.patch
    }
}
