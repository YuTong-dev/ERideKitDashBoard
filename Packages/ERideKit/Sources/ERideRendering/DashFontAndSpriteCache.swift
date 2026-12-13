import CoreGraphics
import CoreText
import Foundation
import ImageIO

/// Pure CoreText font cache (zero UIKit/AppKit dependency) providing tabular-digit system fonts,
/// bundled `ChakraPetch-Bold.ttf` mecha numerals via `CGFont`, and serif OS display styling.
public final class DashFontCache: @unchecked Sendable {
    private struct Key: Hashable {
        let sizeTenths: Int
        let weight: DashFontWeight
        let monoDigits: Bool
        let design: DashFontDesign
    }

    private let lock = NSLock()
    private var cache: [Key: CTFont] = [:]
    private var mechaLoaded = false
    private var mechaCGFont: CGFont?

    public static let shared = DashFontCache()

    public init() {}

    public func font(
        size: CGFloat,
        weight: DashFontWeight,
        monoDigits: Bool,
        design: DashFontDesign = .standard
    ) -> CTFont {
        let safeSize = size.isFinite ? max(1.0, min(500.0, size)) : 14.0
        let sizeTenths = max(10, min(5000, Int((safeSize * 10.0).rounded())))
        let key = Key(sizeTenths: sizeTenths, weight: weight, monoDigits: monoDigits, design: design)

        if let hit = lock.withLock({ cache[key] }) {
            return hit
        }

        let pt = CGFloat(sizeTenths) / 10.0
        let created: CTFont
        switch design {
        case .mecha:
            if let cgFont = lock.withLock({ loadMechaCGFontLocked() }) {
                created = CTFontCreateWithGraphicsFont(cgFont, pt, nil, nil)
            } else {
                created = CTFontCreateWithName("DINCondensed-Bold" as CFString, pt, nil)
            }
        case .serifOS:
            created = CTFontCreateWithName("TimesNewRomanPS-BoldMT" as CFString, pt, nil)
        case .standard:
            created = makeSystemCTFont(size: pt, weight: weight, monoDigits: monoDigits)
        }

        lock.withLock {
            if cache.count > 384 {
                cache.removeAll(keepingCapacity: true)
            }
            cache[key] = created
        }
        return created
    }

    /// Two-step CoreText derivation so both weight trait and tabular numeral feature survive on iOS 16–18 and macOS 13–15.
    private func makeSystemCTFont(size: CGFloat, weight: DashFontWeight, monoDigits: Bool) -> CTFont {
        let weightTrait: CGFloat
        switch weight {
        case .medium:   weightTrait = 0.23
        case .semibold: weightTrait = 0.30
        case .bold:     weightTrait = 0.40
        case .heavy:    weightTrait = 0.56
        }

        let base: CTFont
        if let uiSystem = CTFontCreateUIFontForLanguage(.system, size, nil) {
            let baseDesc = CTFontCopyFontDescriptor(uiSystem)
            let weightedAttrs: [CFString: Any] = [
                kCTFontTraitsAttribute: [kCTFontWeightTrait: weightTrait] as CFDictionary
            ]
            let weightedDesc = CTFontDescriptorCreateCopyWithAttributes(baseDesc, weightedAttrs as CFDictionary)
            base = CTFontCreateWithFontDescriptor(weightedDesc, size, nil)
        } else {
            let fallbackName = (weight == .heavy || weight == .bold) ? "HelveticaNeue-Bold" : "HelveticaNeue-Medium"
            base = CTFontCreateWithName(fallbackName as CFString, size, nil)
        }

        guard monoDigits else { return base }

        let featureSetting: [CFString: Any] = [
            kCTFontFeatureTypeIdentifierKey: kNumberSpacingType,
            kCTFontFeatureSelectorIdentifierKey: kMonospacedNumbersSelector
        ]
        let monoAttrs: [CFString: Any] = [
            kCTFontFeatureSettingsAttribute: [featureSetting as CFDictionary] as CFArray
        ]
        let baseDesc = CTFontCopyFontDescriptor(base)
        let monoDesc = CTFontDescriptorCreateCopyWithAttributes(baseDesc, monoAttrs as CFDictionary)
        return CTFontCreateWithFontDescriptor(monoDesc, size, nil)
    }

    private func loadMechaCGFontLocked() -> CGFont? {
        if mechaLoaded {
            return mechaCGFont
        }
        mechaLoaded = true

        var candidateBundles: [Bundle] = []
        #if SWIFT_PACKAGE
        candidateBundles.append(Bundle.module)
        #endif
        candidateBundles.append(Bundle.main)
        candidateBundles.append(Bundle(for: DashFontCache.self))

        let fm = FileManager.default
        var fontURL: URL?
        for bundle in candidateBundles {
            if let resRoot = bundle.url(forResource: "Resources", withExtension: nil),
               let enumerator = fm.enumerator(
                   at: resRoot,
                   includingPropertiesForKeys: [.isRegularFileKey],
                   options: [.skipsHiddenFiles]
               ) {
                for case let url as URL in enumerator where url.lastPathComponent == "ChakraPetch-Bold.ttf" {
                    fontURL = url
                    break
                }
            }
            if fontURL != nil { break }
            if let direct = bundle.url(forResource: "ChakraPetch-Bold", withExtension: "ttf") {
                fontURL = direct
                break
            }
        }

        if let url = fontURL,
           let data = try? Data(contentsOf: url),
           let provider = CGDataProvider(data: data as CFData),
           let cgFont = CGFont(provider) {
            mechaCGFont = cgFont
        }
        return mechaCGFont
    }
}

/// Thread-safe byte-budgeted LRU `CGImage` sprite cache shared across rendering surfaces.
/// Supports in-memory `"__nav_map_backdrop"`, bundled resources, and `"__hot__/<installId>/<name>"` assets.
public final class DashSpriteCache: @unchecked Sendable {
    public static let defaultByteLimit = 28 * 1024 * 1024
    public static let navMapBackdropKey = "__nav_map_backdrop"

    private struct Entry {
        let image: CGImage
        let bytes: Int
        var lastTick: UInt64
    }

    private let lock = NSLock()
    private let byteLimit: Int
    private var entries: [String: Entry] = [:]
    private var totalBytes: Int = 0
    private var accessTick: UInt64 = 0
    private var bundleIndex: [String: URL]?
    private var missingKeys: Set<String> = []
    private var dynamicMapBackdrop: CGImage?
    private var assetURLResolver: (@Sendable (String) -> URL?)?

    public init(byteLimit: Int = DashSpriteCache.defaultByteLimit) {
        self.byteLimit = max(1, byteLimit)
    }

    public var byteCount: Int {
        lock.withLock { totalBytes }
    }

    public var entryCount: Int {
        lock.withLock { entries.count }
    }

    public func setAssetURLResolver(_ resolver: (@Sendable (String) -> URL?)?) {
        lock.withLock {
            assetURLResolver = resolver
            missingKeys = missingKeys.filter { !$0.hasPrefix("__hot__/") }
        }
    }

    public func setDynamicMapBackdrop(_ image: CGImage?) {
        lock.withLock {
            dynamicMapBackdrop = image
        }
    }

    public func clear() {
        lock.withLock {
            entries.removeAll(keepingCapacity: false)
            totalBytes = 0
            missingKeys.removeAll(keepingCapacity: false)
        }
    }

    public func evictSprites(withPrefix prefix: String) {
        lock.withLock {
            for key in entries.keys where key.hasPrefix(prefix) {
                if let removed = entries.removeValue(forKey: key) {
                    totalBytes = max(0, totalBytes - removed.bytes)
                }
            }
            missingKeys = missingKeys.filter { !$0.hasPrefix(prefix) }
        }
    }

    public func evictHotThemeSprites(installId: String) {
        evictSprites(withPrefix: "__hot__/\(installId)/")
    }

    public func loadImage(named name: String) -> CGImage? {
        if name == Self.navMapBackdropKey {
            return lock.withLock { dynamicMapBackdrop }
        }

        let lookup: (hit: CGImage?, missing: Bool, url: URL?, indexed: Bool, resolver: (@Sendable (String) -> URL?)?) = lock.withLock {
            if var entry = entries[name] {
                accessTick &+= 1
                entry.lastTick = accessTick
                entries[name] = entry
                return (entry.image, false, nil, true, nil)
            }
            if missingKeys.contains(name) {
                return (nil, true, nil, true, nil)
            }
            if name.hasPrefix("__hot__/") {
                return (nil, false, nil, true, assetURLResolver)
            }
            if let index = bundleIndex {
                return (nil, false, index[name], true, nil)
            }
            return (nil, false, nil, false, nil)
        }

        if let hit = lookup.hit { return hit }
        if lookup.missing { return nil }

        var foundURL = lookup.url
        if name.hasPrefix("__hot__/") {
            foundURL = lookup.resolver?(name)
        } else if !lookup.indexed {
            let built = Self.buildBundleSpriteIndex()
            foundURL = lock.withLock {
                if bundleIndex == nil {
                    bundleIndex = built
                }
                return bundleIndex?[name]
            }
        }

        guard let url = foundURL,
              let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let cg = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
            lock.withLock {
                if missingKeys.count > 256 {
                    missingKeys.removeAll(keepingCapacity: true)
                }
                missingKeys.insert(name)
            }
            return nil
        }

        let approxBytes = max(1, max(cg.bytesPerRow * cg.height, cg.width * cg.height * 4))
        lock.withLock {
            accessTick &+= 1
            if let prev = entries[name] {
                totalBytes = max(0, totalBytes - prev.bytes)
            }
            entries[name] = Entry(image: cg, bytes: approxBytes, lastTick: accessTick)
            totalBytes += approxBytes

            while totalBytes > byteLimit && entries.count > 1 {
                var oldestKey: String?
                var oldestTick: UInt64 = .max
                for (k, v) in entries where k != name {
                    if v.lastTick < oldestTick {
                        oldestTick = v.lastTick
                        oldestKey = k
                    }
                }
                guard let evictKey = oldestKey, let removed = entries.removeValue(forKey: evictKey) else {
                    break
                }
                totalBytes = max(0, totalBytes - removed.bytes)
            }
        }
        return cg
    }

    private static func buildBundleSpriteIndex() -> [String: URL] {
        var index: [String: URL] = [:]
        var candidateBundles: [Bundle] = []
        #if SWIFT_PACKAGE
        candidateBundles.append(Bundle.module)
        #endif
        candidateBundles.append(Bundle.main)
        candidateBundles.append(Bundle(for: DashSpriteCache.self))

        let fm = FileManager.default
        let exts: Set<String> = ["png", "jpg", "jpeg", "webp"]
        for bundle in candidateBundles {
            if let resRoot = bundle.url(forResource: "Resources", withExtension: nil),
               let enumerator = fm.enumerator(
                   at: resRoot,
                   includingPropertiesForKeys: [.isRegularFileKey],
                   options: [.skipsHiddenFiles]
               ) {
                for case let url as URL in enumerator where exts.contains(url.pathExtension.lowercased()) {
                    let key = url.deletingPathExtension().lastPathComponent
                    if index[key] == nil {
                        index[key] = url
                    }
                }
            }
        }
        return index
    }
}
