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

    private struct ScaledKey: Hashable {
        let name: String
        let width: Int
        let height: Int
    }

    private let lock = NSLock()
    private let byteLimit: Int
    private var entries: [String: Entry] = [:]
    private var scaledEntries: [ScaledKey: Entry] = [:]
    private var lastScaledCandidate: [String: ScaledKey] = [:]
    private var totalBytes: Int = 0
    private var accessTick: UInt64 = 0
    private var evictionGeneration: UInt64 = 0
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
        lock.withLock { entries.count + scaledEntries.count }
    }

    internal var rawEntryCount: Int {
        lock.withLock { entries.count }
    }

    internal var scaledEntryCount: Int {
        lock.withLock { scaledEntries.count }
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
            evictionGeneration &+= 1
            entries.removeAll(keepingCapacity: false)
            scaledEntries.removeAll(keepingCapacity: false)
            lastScaledCandidate.removeAll(keepingCapacity: false)
            totalBytes = 0
            missingKeys.removeAll(keepingCapacity: false)
        }
    }

    public func evictSprites(withPrefix prefix: String) {
        lock.withLock {
            evictionGeneration &+= 1
            for key in entries.keys where key.hasPrefix(prefix) {
                if let removed = entries.removeValue(forKey: key) {
                    totalBytes = max(0, totalBytes - removed.bytes)
                }
            }
            for key in scaledEntries.keys where key.name.hasPrefix(prefix) {
                if let removed = scaledEntries.removeValue(forKey: key) {
                    totalBytes = max(0, totalBytes - removed.bytes)
                }
            }
            lastScaledCandidate = lastScaledCandidate.filter { !$0.key.hasPrefix(prefix) }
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

        let lookup: (hit: CGImage?, missing: Bool, url: URL?, indexed: Bool, resolver: (@Sendable (String) -> URL?)?, evictionGen: UInt64) = lock.withLock {
            if var entry = entries[name] {
                accessTick &+= 1
                entry.lastTick = accessTick
                entries[name] = entry
                return (entry.image, false, nil, true, nil, evictionGeneration)
            }
            if missingKeys.contains(name) {
                return (nil, true, nil, true, nil, evictionGeneration)
            }
            if name.hasPrefix("__hot__/") {
                return (nil, false, nil, true, assetURLResolver, evictionGeneration)
            }
            if let index = bundleIndex {
                return (nil, false, index[name], true, nil, evictionGeneration)
            }
            return (nil, false, nil, false, nil, evictionGeneration)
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
              let rawCG = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
            lock.withLock {
                guard evictionGeneration == lookup.evictionGen else { return }
                if missingKeys.count > 256 {
                    missingKeys.removeAll(keepingCapacity: true)
                }
                missingKeys.insert(name)
            }
            return nil
        }

        // Pre-rasterize into native 32BGRA premultipliedFirst DeviceRGB once on decode so
        // per-frame compositing avoids repeating PNG/JPEG decode & alpha premultiplication.
        let cg = Self.preRasterize32BGRA(rawCG)
        let approxBytes = max(1, max(cg.bytesPerRow * cg.height, cg.width * cg.height * 4))
        lock.withLock {
            guard evictionGeneration == lookup.evictionGen else { return }
            accessTick &+= 1
            if let prev = entries[name] {
                totalBytes = max(0, totalBytes - prev.bytes)
            }
            entries[name] = Entry(image: cg, bytes: approxBytes, lastTick: accessTick)
            totalBytes += approxBytes
            evictLRUIfNeededLocked(preservingRaw: name, preservingScaled: nil)
        }
        return cg
    }

    /// Returns a `.high`-interpolation pre-scaled 32BGRA `CGImage` cached at exact target pixel
    /// dimensions when downscaling static sprites, preserving 100% `.high` resampling fidelity
    /// while eliminating redundant per-frame Lanczos/bicubic work.
    public func loadScaledImage(named name: String, pixelWidth: Int, pixelHeight: Int) -> CGImage? {
        if name == Self.navMapBackdropKey {
            return loadImage(named: name)
        }
        guard pixelWidth >= 4, pixelHeight >= 4, pixelWidth <= 2048, pixelHeight <= 2048 else {
            return loadImage(named: name)
        }

        let key = ScaledKey(name: name, width: pixelWidth, height: pixelHeight)
        if let hit: CGImage = lock.withLock({
            if var entry = scaledEntries[key] {
                accessTick &+= 1
                entry.lastTick = accessTick
                scaledEntries[key] = entry
                return entry.image
            }
            return nil
        }) {
            return hit
        }

        guard let base = loadImage(named: name) else { return nil }
        // Exact size match or upscale -> use base directly without duplicating pixels.
        if base.width == pixelWidth && base.height == pixelHeight {
            return base
        }
        guard pixelWidth <= base.width && pixelHeight <= base.height else {
            return base
        }

        // Do not spend offscreen resampling work or blow the budget on an uncacheable variant
        // (accounting for 64-byte CoreGraphics row stride alignment on Apple Silicon).
        let alignedRowBytes = ((pixelWidth * 4) + 63) & ~63
        let estimatedBytes = max(1, alignedRowBytes * pixelHeight)
        guard estimatedBytes <= byteLimit / 2 else { return base }

        // Require two consecutive misses at the exact same `(name, w, h)` before resampling & caching
        // so animated-size sprites never allocate offscreen CGContexts every frame or evict raw PNGs.
        let promotion: (promote: Bool, evictionGen: UInt64) = lock.withLock {
            if lastScaledCandidate[name] == key {
                lastScaledCandidate.removeValue(forKey: name)
                return (true, evictionGeneration)
            }
            lastScaledCandidate[name] = key
            return (false, 0)
        }
        guard promotion.promote else {
            return base
        }

        let scaled = Self.resample32BGRA(base, width: pixelWidth, height: pixelHeight)
        let approxBytes = max(1, max(scaled.bytesPerRow * scaled.height, scaled.width * scaled.height * 4))
        guard approxBytes <= byteLimit / 2 else { return scaled }

        lock.withLock {
            guard evictionGeneration == promotion.evictionGen else { return }
            accessTick &+= 1
            if let prev = scaledEntries[key] {
                totalBytes = max(0, totalBytes - prev.bytes)
            } else {
                // Enforce a per-sprite cap of at most 2 cached scaled variants per `name`
                // so a single sprite can never crowd out other cached sprites.
                var sameNameEntries: [(key: ScaledKey, tick: UInt64)] = []
                for (sk, entry) in scaledEntries where sk.name == name {
                    sameNameEntries.append((sk, entry.lastTick))
                }
                if sameNameEntries.count >= 2 {
                    sameNameEntries.sort { $0.tick < $1.tick }
                    let evictCount = sameNameEntries.count - 1
                    for i in 0..<evictCount {
                        if let removed = scaledEntries.removeValue(forKey: sameNameEntries[i].key) {
                            totalBytes = max(0, totalBytes - removed.bytes)
                        }
                    }
                }
            }
            scaledEntries[key] = Entry(image: scaled, bytes: approxBytes, lastTick: accessTick)
            totalBytes += approxBytes
            evictLRUIfNeededLocked(preservingRaw: name, preservingScaled: key)
        }
        return scaled
    }

    private func evictLRUIfNeededLocked(preservingRaw: String?, preservingScaled: ScaledKey?) {
        while totalBytes > byteLimit && (entries.count + scaledEntries.count) > 1 {
            var oldestRawKey: String?
            var oldestRawTick: UInt64 = .max
            for (k, v) in entries where k != preservingRaw {
                if v.lastTick < oldestRawTick {
                    oldestRawTick = v.lastTick
                    oldestRawKey = k
                }
            }

            var oldestScaledKey: ScaledKey?
            var oldestScaledTick: UInt64 = .max
            for (k, v) in scaledEntries where k != preservingScaled {
                if v.lastTick < oldestScaledTick {
                    oldestScaledTick = v.lastTick
                    oldestScaledKey = k
                }
            }

            if let sk = oldestScaledKey, oldestScaledTick <= oldestRawTick {
                if let removed = scaledEntries.removeValue(forKey: sk) {
                    totalBytes = max(0, totalBytes - removed.bytes)
                    continue
                }
            }
            if let rk = oldestRawKey, let removed = entries.removeValue(forKey: rk) {
                totalBytes = max(0, totalBytes - removed.bytes)
                continue
            }
            if let sk = oldestScaledKey, let removed = scaledEntries.removeValue(forKey: sk) {
                totalBytes = max(0, totalBytes - removed.bytes)
                continue
            }
            break
        }
    }

    private static func preRasterize32BGRA(_ raw: CGImage) -> CGImage {
        resample32BGRA(raw, width: raw.width, height: raw.height)
    }

    private static func resample32BGRA(_ raw: CGImage, width: Int, height: Int) -> CGImage {
        guard width > 0, height > 0 else { return raw }
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return raw
        }
        ctx.interpolationQuality = .high
        ctx.draw(raw, in: CGRect(x: 0, y: 0, width: width, height: height))
        return ctx.makeImage() ?? raw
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
