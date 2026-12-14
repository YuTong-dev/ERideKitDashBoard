import CoreGraphics
import CoreVideo
import ERideDomain
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Hook allowing `ERideThemeEngine` to render dynamically installed hot themes through `DashboardRenderer`
/// without introducing a circular dependency from `ERideRendering` onto `ERideThemeEngine`.
public protocol HotThemeRenderDelegate: AnyObject, Sendable {
    func descriptor(forInstallID installID: String) -> ThemeDescriptor?
    func hasStaticLayer(forInstallID installID: String) -> Bool
    func allowsWholeFrameReuse(forInstallID installID: String) -> Bool
    func renderStaticTheme(
        installID: String,
        canvas: DashCanvas,
        powerFX: CanvasPowerFXState,
        reactiveFX: ReactiveThemeState,
        snapshot: CanvasTelemetrySnapshot
    ) -> Bool
    func renderTheme(
        installID: String,
        canvas: DashCanvas,
        powerFX: CanvasPowerFXState,
        reactiveFX: ReactiveThemeState,
        snapshot: CanvasTelemetrySnapshot
    )
    func renderBoost(
        installID: String,
        canvas: DashCanvas,
        context: BoostEffectContext
    ) -> Bool
}

public extension HotThemeRenderDelegate {
    func hasStaticLayer(forInstallID installID: String) -> Bool { false }

    func allowsWholeFrameReuse(forInstallID installID: String) -> Bool { false }

    func renderStaticTheme(
        installID: String,
        canvas: DashCanvas,
        powerFX: CanvasPowerFXState,
        reactiveFX: ReactiveThemeState,
        snapshot: CanvasTelemetrySnapshot
    ) -> Bool { false }
}

/// Optional per-renderer boost visual override (defaults to `nil`, which dispatches each theme's
/// custom boost handler or the built-in 3-stage warp overlay).
public struct BoostEffectOverride: @unchecked Sendable {
    public let opaqueTakeover: Bool
    public let draw: (DashCanvas, BoostEffectContext) -> Void

    public init(
        opaqueTakeover: Bool = false,
        draw: @escaping (DashCanvas, BoostEffectContext) -> Void
    ) {
        self.opaqueTakeover = opaqueTakeover
        self.draw = draw
    }
}

/// Isolated per-surface animation, static-layer, and whole-frame reuse cache bundle so hardware
/// casting, phone fullscreen HiDPI, and theme gallery live previews never contend or stomp each other.
public final class RenderSurfaceContext: @unchecked Sendable {
    fileprivate struct HotStaticLayerKey: Equatable {
        let themeKey: String
        let pixelW: Int
        let pixelH: Int
        let screenProfile: CanvasScreenProfile
        let isLightAppearance: Bool
        let maxScaleKmh: Int
        let assetRevision: UInt64
        let hasWallpaper: Bool
    }

    fileprivate struct WholeFrameCacheKey: Equatable {
        let themeKey: String
        let pixelW: Int
        let pixelH: Int
        let screenProfile: CanvasScreenProfile
        let keepoutDebug: Bool
        let assetRevision: UInt64
        let clockMinuteText: String
        let normalizedSnapshot: CanvasTelemetrySnapshot
    }

    fileprivate let lock = NSLock()
    fileprivate var legacyFX = RenderPowerFX()
    fileprivate let powerFX = CanvasPowerFXState()
    fileprivate let reactiveFX = ReactiveThemeState()
    fileprivate let boostFX = BoostOverlayFXState()

    fileprivate var hotStaticLayerKey: HotStaticLayerKey?
    fileprivate var hotStaticLayerImage: CGImage?

    fileprivate var lastRenderedThemeKey: String = ""
    fileprivate var lastRenderedScreenID: String = ""
    fileprivate var lastRenderedUsedReactiveFX: Bool = false
    fileprivate var lastFrameKey: WholeFrameCacheKey?
    fileprivate var lastPixelBuffer: CVPixelBuffer?
    fileprivate var lastPreviewImage: CGImage?
    fileprivate var wholeFrameReuseCount: Int = 0

    public init() {}

    /// Number of whole-frame cache hits observed on this surface (diagnostic & test metric).
    public var cachedFrameHitCount: Int {
        lock.withLock { wholeFrameReuseCount }
    }

    public func clearStaticCaches() {
        lock.withLock {
            hotStaticLayerKey = nil
            hotStaticLayerImage = nil
            lastFrameKey = nil
            lastPixelBuffer = nil
            lastPreviewImage = nil
        }
    }

    public func clearTransientCaches() {
        lock.withLock {
            hotStaticLayerKey = nil
            hotStaticLayerImage = nil
            lastFrameKey = nil
            lastPixelBuffer = nil
            lastPreviewImage = nil
        }
    }

    public func reset() {
        lock.withLock {
            legacyFX = RenderPowerFX()
            powerFX.reset()
            reactiveFX.reset()
            boostFX.reset()
            hotStaticLayerKey = nil
            hotStaticLayerImage = nil
            lastRenderedThemeKey = ""
            lastRenderedScreenID = ""
            lastRenderedUsedReactiveFX = false
            lastFrameKey = nil
            lastPixelBuffer = nil
            lastPreviewImage = nil
        }
    }
}

/// Thread-safe multi-surface CoreGraphics + CoreText dashboard rendering engine.
/// Supports reactive `DashCanvas` themes, HiDPI `backingScale` phone surfaces, data-driven `ViewportCropSpec`
/// virtual-viewport projection, dynamic dark map backdrops, custom wallpapers, boost overlays, and hot themes.
public final class DashboardRenderer: @unchecked Sendable {
    public static let referenceWidth = 848
    public static let referenceHeight = 480

    private struct SizeKey: Hashable {
        let width: Int
        let height: Int
    }

    private let colorSpace = CGColorSpaceCreateDeviceRGB()
    private let poolLock = NSLock()
    private let previewContextLock = NSLock()
    private let assetLock = NSLock()

    private var pools: [SizeKey: CVPixelBufferPool] = [:]
    private var previewContexts: [SizeKey: CGContext] = [:]
    private let defaultSurface = RenderSurfaceContext()

    public let fontCache: DashFontCache
    public let spriteCache: DashSpriteCache
    public let vectorCache: DashVectorRenderCache

    private var assetRevision: UInt64 = 1
    private var customWallpaperThemeID: String?
    private var customWallpaperImage: CGImage?
    private var customWallpaperConfig: CustomWallpaperConfig = CustomWallpaperConfig()
    private var boostOverrideStorage: BoostEffectOverride?
    private weak var hotThemeDelegateStorage: (any HotThemeRenderDelegate)?

    public init(
        fontCache: DashFontCache = .shared,
        spriteCacheByteLimit: Int = DashSpriteCache.defaultByteLimit
    ) {
        self.fontCache = fontCache
        self.spriteCache = DashSpriteCache(byteLimit: spriteCacheByteLimit)
        self.vectorCache = DashVectorRenderCache()
        _ = pool(for: SizeKey(width: DashScreenProfiles.standard848x480.width, height: DashScreenProfiles.standard848x480.height))
    }

    public var boostEffectOverride: BoostEffectOverride? {
        get { assetLock.withLock { boostOverrideStorage } }
        set {
            assetLock.withLock {
                boostOverrideStorage = newValue
                assetRevision &+= 1
            }
        }
    }

    public var hotThemeDelegate: (any HotThemeRenderDelegate)? {
        get { assetLock.withLock { hotThemeDelegateStorage } }
        set {
            assetLock.withLock {
                hotThemeDelegateStorage = newValue
                assetRevision &+= 1
            }
        }
    }

    public var spriteCacheByteCount: Int { spriteCache.byteCount }
    public var spriteCacheEntryCount: Int { spriteCache.entryCount }
    public var vectorCacheByteCount: Int { vectorCache.totalByteCount }
    public var vectorCacheEntryCount: Int { vectorCache.totalEntryCount }

    public func resetFX(surface: RenderSurfaceContext? = nil) {
        (surface ?? defaultSurface).reset()
    }

    public func clearSpriteCache() {
        spriteCache.clear()
        assetLock.withLock { assetRevision &+= 1 }
    }

    /// Evicts static layer & vector caches (safe to invoke when switching themes or layout profiles).
    public func clearStaticCaches(surface: RenderSurfaceContext? = nil) {
        vectorCache.clear()
        (surface ?? defaultSurface).clearStaticCaches()
        assetLock.withLock { assetRevision &+= 1 }
    }

    /// Releases transient offscreen caches (sprite caches, vector caches, static hot-theme layers,
    /// whole-frame reuse buffers, preview contexts, and oversized HiDPI pools) on iOS memory warnings
    /// while preserving standard hardware casting pixel buffer pools.
    public func clearTransientCaches(surface: RenderSurfaceContext? = nil) {
        spriteCache.clear()
        vectorCache.clear()
        (surface ?? defaultSurface).clearTransientCaches()
        previewContextLock.withLock {
            previewContexts.removeAll(keepingCapacity: false)
        }
        releaseOversizedPixelBufferPools(maxPixels: 1280 * 720)
        assetLock.withLock { assetRevision &+= 1 }
    }

    public func evictHotThemeSprites(installId: String) {
        spriteCache.evictHotThemeSprites(installId: installId)
        assetLock.withLock { assetRevision &+= 1 }
    }

    public func setDynamicMapBackdrop(_ image: CGImage?) {
        spriteCache.setDynamicMapBackdrop(image)
        assetLock.withLock { assetRevision &+= 1 }
    }

    /// Binds a single active decoded wallpaper image for a specific theme ID.
    public func setCustomWallpaper(
        _ image: CGImage?,
        forThemeID themeID: String?,
        supportsCustomWallpaper: Bool,
        config: CustomWallpaperConfig = CustomWallpaperConfig()
    ) {
        let safeConfig = config.clamped()
        assetLock.withLock {
            if let image, let themeID, supportsCustomWallpaper {
                customWallpaperThemeID = themeID
                customWallpaperImage = image
                customWallpaperConfig = safeConfig
            } else {
                customWallpaperThemeID = nil
                customWallpaperImage = nil
                customWallpaperConfig = CustomWallpaperConfig(isEnabled: false)
            }
            assetRevision &+= 1
        }
    }

    /// Releases cached HiDPI pixel buffer pools and preview contexts above `maxPixels`
    /// (e.g., when leaving phone full-screen mode) while keeping standard casting pools hot.
    public func releaseOversizedPixelBufferPools(maxPixels: Int = 1280 * 720) {
        poolLock.withLock {
            pools = pools.filter { key, _ in (key.width * key.height) <= maxPixels }
        }
        previewContextLock.withLock {
            previewContexts = previewContexts.filter { key, _ in (key.width * key.height) <= maxPixels }
        }
    }

    /// Renders a frame wrapped in a Pure-Foundation `DisplayFrame` with zero-copy `CVPixelBuffer`.
    public func renderFrame(
        themeID: String,
        signals: RenderSignals,
        screenProfile: DashScreenProfile = .standard848x480,
        surface: RenderSurfaceContext? = nil
    ) -> DisplayFrame? {
        guard let buffer = renderPixelBuffer(
            themeID: themeID,
            signals: signals,
            screenProfile: screenProfile,
            surface: surface
        ) else {
            return nil
        }
        return Self.wrapPixelBuffer(buffer, timestampUptime: signals.nowUptime)
    }

    /// Wraps an existing `CVPixelBuffer` into a `DisplayFrame`.
    public static func wrapPixelBuffer(_ buffer: CVPixelBuffer, timestampUptime: TimeInterval) -> DisplayFrame {
        DisplayFrame(
            width: CVPixelBufferGetWidth(buffer),
            height: CVPixelBufferGetHeight(buffer),
            bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
            pixelFormat: .bgra32,
            timestampUptime: timestampUptime,
            nativeBuffer: buffer as AnyObject,
            pixelData: nil
        )
    }

    /// Safely extracts a `CVPixelBuffer` from `DisplayFrame.nativeBuffer` using CoreFoundation TypeID verification.
    public static func pixelBuffer(from frame: DisplayFrame) -> CVPixelBuffer? {
        guard let obj = frame.nativeBuffer else { return nil }
        let cfRef = obj as CFTypeRef
        guard CFGetTypeID(cfRef) == CVPixelBufferGetTypeID() else { return nil }
        return unsafeBitCast(cfRef, to: CVPixelBuffer.self)
    }

    /// Extracts a `CGImage` from a rendered 32BGRA `CVPixelBuffer`.
    public func makeCGImage(from pixelBuffer: CVPixelBuffer) -> CGImage? {
        guard CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pixelBuffer) else { return nil }
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let ctx = CGContext(
            data: base,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else { return nil }
        return ctx.makeImage()
    }

    /// Renders a frame to a pooled 32BGRA `CVPixelBuffer` at `screenProfile` backing pixel dimensions.
    public func renderPixelBuffer(
        themeID: String,
        signals: RenderSignals,
        screenProfile: DashScreenProfile = .standard848x480,
        surface: RenderSurfaceContext? = nil
    ) -> CVPixelBuffer? {
        renderPixelBufferWithOptionalPreview(
            themeID: themeID,
            signals: signals,
            screenProfile: screenProfile,
            capturePreviewImage: false,
            surface: surface
        )?.pixelBuffer
    }

    /// Renders a frame to a `CVPixelBuffer` and optionally captures a `CGImage` from the same pass.
    public func renderPixelBufferWithOptionalPreview(
        themeID: String,
        signals: RenderSignals,
        screenProfile: DashScreenProfile = .standard848x480,
        capturePreviewImage: Bool,
        surface: RenderSurfaceContext? = nil
    ) -> (pixelBuffer: CVPixelBuffer, previewImage: CGImage?)? {
        let activeSurface = surface ?? defaultSurface
        let fx: RenderPowerFX = activeSurface.lock.withLock {
            activeSurface.legacyFX.step(
                snapshot: signals.snapshot,
                maxSpeedScale: signals.maxSpeedScale,
                maxPowerWatts: signals.maxPowerWatts,
                nowUptime: signals.nowUptime
            )
            return activeSurface.legacyFX
        }
        let rc = DashRenderContext(screenProfile: screenProfile, signals: signals, fx: fx)
        return renderPixelBuffer(
            themeID: themeID,
            context: rc,
            capturePreviewImage: capturePreviewImage,
            surface: activeSurface
        )
    }

    /// Deterministic rendering entry point using an explicit `DashRenderContext`.
    public func renderPixelBuffer(
        themeID: String,
        context rc: DashRenderContext,
        surface: RenderSurfaceContext? = nil
    ) -> CVPixelBuffer? {
        renderPixelBuffer(
            themeID: themeID,
            context: rc,
            capturePreviewImage: false,
            surface: surface ?? defaultSurface
        )?.pixelBuffer
    }

    private func renderPixelBuffer(
        themeID: String,
        context rc: DashRenderContext,
        capturePreviewImage: Bool,
        surface: RenderSurfaceContext
    ) -> (pixelBuffer: CVPixelBuffer, previewImage: CGImage?)? {
        return autoreleasepool { () -> (pixelBuffer: CVPixelBuffer, previewImage: CGImage?)? in
            let backing = backingDimensions(for: rc.screenProfile)
            let resolved = resolveThemeTarget(themeID: themeID)
            let canvasProfile = CanvasScreenProfile(from: rc.screenProfile)
            let assetSnapshot = snapshotAssetState(themeKey: resolved.themeKey, descriptor: resolved.descriptor)
            let snap = prepareSnapshot(signals: rc.signals, boundWallpaper: assetSnapshot.wallpaper)

            // Conservative zero-change whole-frame CVPixelBuffer reuse (universal across Push & Pull outputs).
            let wholeFrameEligible = resolved.allowsWholeFrameReuse
                && !resolved.descriptor.hasAmbientAnimation
                && assetSnapshot.boostOverride == nil
                && !(snap.boost.isEnabled && snap.boost.isActive)
                && weatherAlertBannerAlpha(s: snap) <= 0.001
            let wholeFrameKey: RenderSurfaceContext.WholeFrameCacheKey? = wholeFrameEligible
                ? makeWholeFrameKey(
                    themeKey: resolved.themeKey,
                    backing: backing,
                    screenProfile: canvasProfile,
                    keepoutDebug: rc.keepoutDebug,
                    assetRevision: assetSnapshot.revision,
                    snapshot: snap
                )
                : nil
            let reuseCandidate: (buffer: CVPixelBuffer, preview: CGImage?)? = surface.lock.withLock {
                guard let wholeFrameKey,
                      !isBoostOverlayFXVisible(surface.boostFX),
                      surface.lastFrameKey == wholeFrameKey,
                      let cachedBuffer = surface.lastPixelBuffer,
                      isSurfaceAnimationSettledLocked(
                          surface: surface,
                          themeKey: resolved.themeKey,
                          screenID: canvasProfile.id,
                          snapshot: snap
                      ) else {
                    return nil
                }
                // Advance animation clock stamps monotonically so the next telemetry change glides smoothly without snapping.
                let now = snapshotClockSec(snap)
                if now > 0.0 {
                    if surface.reactiveFX.lastStamp > 0.0 && now > surface.reactiveFX.lastStamp {
                        surface.reactiveFX.lastStamp = now
                    }
                    if surface.powerFX.lastStamp > 0.0 && now > surface.powerFX.lastStamp {
                        surface.powerFX.lastStamp = now
                    }
                    if surface.boostFX.lastStamp > 0.0 && now > surface.boostFX.lastStamp {
                        surface.boostFX.lastStamp = now
                    }
                }
                surface.wholeFrameReuseCount += 1
                return (cachedBuffer, surface.lastPreviewImage)
            }
            if let hit = reuseCandidate {
                if capturePreviewImage {
                    let preview = hit.preview ?? makeCGImage(from: hit.buffer)
                    if let preview, hit.preview == nil, let wholeFrameKey {
                        surface.lock.withLock {
                            if surface.lastFrameKey == wholeFrameKey {
                                surface.lastPreviewImage = preview
                            }
                        }
                    }
                    return (hit.buffer, preview)
                }
                return (hit.buffer, nil)
            }

            let key = SizeKey(width: backing.pixelW, height: backing.pixelH)
            var buffer: CVPixelBuffer?
            if let activePool = pool(for: key) {
                CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, activePool, &buffer)
            }
            if buffer == nil {
                let attrs: [String: Any] = [
                    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                    kCVPixelBufferWidthKey as String: backing.pixelW,
                    kCVPixelBufferHeightKey as String: backing.pixelH,
                    kCVPixelBufferCGImageCompatibilityKey as String: true,
                    kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
                    kCVPixelBufferIOSurfacePropertiesKey as String: [:]
                ]
                CVPixelBufferCreate(
                    kCFAllocatorDefault,
                    backing.pixelW,
                    backing.pixelH,
                    kCVPixelFormatType_32BGRA,
                    attrs as CFDictionary,
                    &buffer
                )
            }
            guard let buffer else { return nil }

            guard CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess else { return nil }
            defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
            guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
            let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
            let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue

            guard let ctx = CGContext(
                data: base,
                width: backing.pixelW,
                height: backing.pixelH,
                bitsPerComponent: 8,
                bytesPerRow: bytesPerRow,
                space: colorSpace,
                bitmapInfo: bitmapInfo
            ) else { return nil }

            ctx.translateBy(x: 0, y: CGFloat(backing.pixelH))
            ctx.scaleBy(x: CGFloat(backing.scaleX), y: -CGFloat(backing.scaleY))
            ctx.setAllowsAntialiasing(true)
            ctx.setShouldAntialias(true)
            ctx.setAllowsFontSmoothing(true)
            ctx.setShouldSmoothFonts(true)

            renderResolvedIntoContext(
                resolved: resolved,
                ctx: ctx,
                backing: backing,
                canvasProfile: canvasProfile,
                assetSnapshot: assetSnapshot,
                snapshot: snap,
                keepoutDebug: rc.keepoutDebug,
                surface: surface
            )

            let preview = capturePreviewImage ? ctx.makeImage() : nil
            surface.lock.withLock {
                if let wholeFrameKey,
                   !isBoostOverlayFXVisible(surface.boostFX)
                {
                    surface.lastFrameKey = wholeFrameKey
                    surface.lastPixelBuffer = buffer
                    surface.lastPreviewImage = preview
                } else {
                    surface.lastFrameKey = nil
                    surface.lastPixelBuffer = nil
                    surface.lastPreviewImage = nil
                }
            }
            return (buffer, preview)
        }
    }

    /// Renders directly to a `CGImage` for UI preview or snapshot export using a pooled `CGContext`.
    public func renderCGImage(
        themeID: String,
        signals: RenderSignals,
        screenProfile: DashScreenProfile = .standard848x480,
        surface: RenderSurfaceContext? = nil
    ) -> CGImage? {
        let activeSurface = surface ?? defaultSurface
        let fx: RenderPowerFX = activeSurface.lock.withLock {
            activeSurface.legacyFX.step(
                snapshot: signals.snapshot,
                maxSpeedScale: signals.maxSpeedScale,
                maxPowerWatts: signals.maxPowerWatts,
                nowUptime: signals.nowUptime
            )
            return activeSurface.legacyFX
        }
        let rc = DashRenderContext(screenProfile: screenProfile, signals: signals, fx: fx)
        return renderCGImage(themeID: themeID, context: rc, surface: activeSurface)
    }

    /// Deterministic `CGImage` rendering using an explicit `DashRenderContext`.
    public func renderCGImage(
        themeID: String,
        context rc: DashRenderContext,
        surface: RenderSurfaceContext? = nil
    ) -> CGImage? {
        return autoreleasepool { () -> CGImage? in
            let backing = backingDimensions(for: rc.screenProfile)
            let key = SizeKey(width: backing.pixelW, height: backing.pixelH)
            let activeSurface = surface ?? defaultSurface
            let resolved = resolveThemeTarget(themeID: themeID)
            let canvasProfile = CanvasScreenProfile(from: rc.screenProfile)
            let assetSnapshot = snapshotAssetState(themeKey: resolved.themeKey, descriptor: resolved.descriptor)
            let snap = prepareSnapshot(signals: rc.signals, boundWallpaper: assetSnapshot.wallpaper)

            previewContextLock.lock()
            defer { previewContextLock.unlock() }

            let ctx: CGContext
            if let existing = previewContexts[key] {
                ctx = existing
            } else {
                let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
                guard let created = CGContext(
                    data: nil,
                    width: backing.pixelW,
                    height: backing.pixelH,
                    bitsPerComponent: 8,
                    bytesPerRow: backing.pixelW * 4,
                    space: colorSpace,
                    bitmapInfo: bitmapInfo
                ) else { return nil }
                created.setAllowsAntialiasing(true)
                created.setShouldAntialias(true)
                created.setAllowsFontSmoothing(true)
                created.setShouldSmoothFonts(true)
                if previewContexts.count >= 8 {
                    previewContexts.removeAll(keepingCapacity: true)
                }
                previewContexts[key] = created
                ctx = created
            }

            ctx.saveGState()
            ctx.translateBy(x: 0, y: CGFloat(backing.pixelH))
            ctx.scaleBy(x: CGFloat(backing.scaleX), y: -CGFloat(backing.scaleY))
            renderResolvedIntoContext(
                resolved: resolved,
                ctx: ctx,
                backing: backing,
                canvasProfile: canvasProfile,
                assetSnapshot: assetSnapshot,
                snapshot: snap,
                keepoutDebug: rc.keepoutDebug,
                surface: activeSurface
            )
            ctx.restoreGState()
            activeSurface.lock.withLock {
                activeSurface.lastFrameKey = nil
                activeSurface.lastPixelBuffer = nil
                activeSurface.lastPreviewImage = nil
            }
            return ctx.makeImage()
        }
    }

    public static func encodeJPEG(_ image: CGImage, quality: CGFloat = 0.82) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil) else {
            return nil
        }
        let opts: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: quality]
        CGImageDestinationAddImage(dest, image, opts as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }

    public static func encodePNG(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data as CFMutableData, UTType.png.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }

    /// Renders a reactive theme directly onto an arbitrary `DashCanvas` (useful for L1 `SpecAuditCanvas` tests).
    public func renderCanvasTheme(
        themeID: String,
        canvas: DashCanvas,
        signals: RenderSignals,
        surface: RenderSurfaceContext? = nil,
        drawKeepoutGuides: Bool = false
    ) {
        let activeSurface = surface ?? defaultSurface
        let snap = CanvasTelemetrySnapshot(signals: signals).withDashboardSpeedLimit()
        let resolved = resolveThemeTarget(themeID: themeID)
        let boostOverride = boostEffectOverride

        activeSurface.lock.withLock {
            dispatchCanvasPipeline(
                themeKey: resolved.themeKey,
                descriptor: resolved.descriptor,
                canvas: canvas,
                snapshot: snap,
                surface: activeSurface,
                boostOverride: boostOverride,
                drawKeepoutGuides: drawKeepoutGuides,
                preRenderedStaticBlit: nil,
                drawStaticLayer: resolved.drawStaticLayer,
                drawBody: resolved.drawBody,
                drawCustomBoost: resolved.drawCustomBoost
            )
            activeSurface.lastFrameKey = nil
            activeSurface.lastPixelBuffer = nil
            activeSurface.lastPreviewImage = nil
        }
    }

    // MARK: - Private Pipeline & Helpers

    private struct BackingInfo {
        let logicalW: Int
        let logicalH: Int
        let pixelW: Int
        let pixelH: Int
        let scaleX: Double
        let scaleY: Double
        var shadowScale: CGFloat { CGFloat(min(scaleX, scaleY)) }
    }

    private struct ResolvedThemeTarget {
        let themeKey: String
        let descriptor: ThemeDescriptor
        let allowsWholeFrameReuse: Bool
        let drawStaticLayer: ((DashCanvas, CanvasPowerFXState, ReactiveThemeState, CanvasTelemetrySnapshot) -> Bool)?
        let drawBody: (DashCanvas, CanvasPowerFXState, ReactiveThemeState, CanvasTelemetrySnapshot) -> Void
        let drawCustomBoost: ((DashCanvas, BoostEffectContext) -> Bool)?
    }

    private struct AssetSnapshot {
        let revision: UInt64
        let wallpaper: (image: CGImage, config: CustomWallpaperConfig)?
        let boostOverride: BoostEffectOverride?
    }

    private func resolveThemeTarget(themeID: String) -> ResolvedThemeTarget {
        let canonical = ThemeRegistry.canonicalID(themeID)
        if let delegate = hotThemeDelegate,
           ThemeRegistry.descriptor(forID: canonical) == nil,
           let hotDesc = delegate.descriptor(forInstallID: themeID) {
            let hasStatic = delegate.hasStaticLayer(forInstallID: themeID)
            let canReuseWholeFrame = delegate.allowsWholeFrameReuse(forInstallID: themeID)
            return ResolvedThemeTarget(
                themeKey: themeID,
                descriptor: hotDesc,
                allowsWholeFrameReuse: canReuseWholeFrame,
                drawStaticLayer: hasStatic ? { c, pfx, rfx, s in
                    delegate.renderStaticTheme(installID: themeID, canvas: c, powerFX: pfx, reactiveFX: rfx, snapshot: s)
                } : nil,
                drawBody: { c, pfx, rfx, s in
                    delegate.renderTheme(installID: themeID, canvas: c, powerFX: pfx, reactiveFX: rfx, snapshot: s)
                },
                drawCustomBoost: hotDesc.hasCustomBoostEffect ? { c, bctx in
                    delegate.renderBoost(installID: themeID, canvas: c, context: bctx)
                } : nil
            )
        }

        let entry = ThemeRegistry.resolvedEntry(forID: themeID)
        return ResolvedThemeTarget(
            themeKey: entry.descriptor.id,
            descriptor: entry.descriptor,
            allowsWholeFrameReuse: true,
            drawStaticLayer: nil,
            drawBody: entry.render,
            drawCustomBoost: nil
        )
    }

    private func snapshotAssetState(themeKey: String, descriptor: ThemeDescriptor) -> AssetSnapshot {
        assetLock.withLock {
            let wp: (image: CGImage, config: CustomWallpaperConfig)?
            if descriptor.supportsCustomWallpaper,
               customWallpaperThemeID == themeKey,
               customWallpaperConfig.isEnabled,
               let img = customWallpaperImage {
                wp = (img, customWallpaperConfig)
            } else {
                wp = nil
            }
            return AssetSnapshot(revision: assetRevision, wallpaper: wp, boostOverride: boostOverrideStorage)
        }
    }

    private func prepareSnapshot(
        signals: RenderSignals,
        boundWallpaper: (image: CGImage, config: CustomWallpaperConfig)?
    ) -> CanvasTelemetrySnapshot {
        var snap = CanvasTelemetrySnapshot(signals: signals)
        if let wp = boundWallpaper {
            if !snap.wallpaper.hasWallpaper {
                snap.wallpaper = wp.config.toPresentation(hasImage: true)
            }
        } else if snap.wallpaper.hasWallpaper {
            snap.wallpaper.hasWallpaper = false
        }
        return snap.withDashboardSpeedLimit()
    }

    private func makeWholeFrameKey(
        themeKey: String,
        backing: BackingInfo,
        screenProfile: CanvasScreenProfile,
        keepoutDebug: Bool,
        assetRevision: UInt64,
        snapshot: CanvasTelemetrySnapshot
    ) -> RenderSurfaceContext.WholeFrameCacheKey {
        var norm = snapshot
        norm.renderUptime = 0.0
        norm.timestamp = Date(timeIntervalSinceReferenceDate: 0.0)
        norm.weather = CanvasWeatherSnapshot(
            conditionText: snapshot.weather.conditionText,
            temperatureC: snapshot.weather.temperatureC,
            rainAlert: snapshot.weather.rainAlert,
            alertText: snapshot.weather.alertText,
            alertSinceSec: 0.0
        )
        return RenderSurfaceContext.WholeFrameCacheKey(
            themeKey: themeKey,
            pixelW: backing.pixelW,
            pixelH: backing.pixelH,
            screenProfile: screenProfile,
            keepoutDebug: keepoutDebug,
            assetRevision: assetRevision,
            clockMinuteText: snapshotClockText(snapshot),
            normalizedSnapshot: norm
        )
    }

    private func isSurfaceAnimationSettledLocked(
        surface: RenderSurfaceContext,
        themeKey: String,
        screenID: String,
        snapshot s: CanvasTelemetrySnapshot
    ) -> Bool {
        guard surface.lastRenderedThemeKey == themeKey,
              surface.lastRenderedScreenID == screenID else {
            return false
        }

        // Power peak-hold decay or MAX-power 3 Hz flash pulse must keep rendering.
        let pfx = surface.powerFX
        let curOutW = dMax(0.0, s.vehiclePowerWatts ?? 0.0)
        if pfx.holdWatts > curOutW + 0.5 { return false }
        if let cachedPower = pfx.cached, cachedPower.level == .max || cachedPower.flash > 0.001 {
            return false
        }

        // If the theme didn't use ReactiveThemeState (e.g., pure static hot theme), settled is true.
        // Do not compare `rfx.activeThemeKey == themeKey` because hot themes pass their own script
        // key to `beginReactiveThemeFrame` rather than their `"hot.<owner>.<id>"` installID.
        guard surface.lastRenderedUsedReactiveFX else { return true }
        let rfx = surface.reactiveFX

        let bat = resolveBatteryPresentation(s: s)
        let sig = evaluateReactiveSignals(s: s, bat: bat)
        let maxScale = dMax(25.0, s.maxScaleKmh)
        let speed = dMax(0.0, s.speedKmh)
        let targetSpeed = dClamp(speed / maxScale, 0.0, 1.0)
        let targetDelta = dClamp((speed - s.avgSpeedKmh) / 28.0, -1.0, 1.0)
        let targetNav = sig.isNavActive ? 1.0 : 0.0
        let targetPower = sig.hasPower ? 1.0 : 0.0
        let targetBLE = sig.hasBLEMode ? 1.0 : 0.0
        let targetBatMix = sig.hasVehicleBattery ? 1.0 : 0.0
        let targetTireMix = sig.hasTirePressure ? 1.0 : 0.0
        let targetGearMix = sig.hasVehicleGear ? 1.0 : 0.0
        let targetBoostMix = sig.isBoostActive ? 1.0 : 0.0

        let targetWallpaperRide: Double
        if !s.wallpaper.dynamicRidingVeil {
            targetWallpaperRide = 1.0
        } else if speed >= 3.0 {
            targetWallpaperRide = 1.0
        } else if speed <= 1.2 {
            targetWallpaperRide = 0.0
        } else {
            targetWallpaperRide = rfx.wallpaperRideTarget
        }

        let targetBatFrac: Double
        if let pct = bat.percent {
            targetBatFrac = dClamp(toDouble(pct) / 100.0, 0.0, 1.0)
        } else if let volt = bat.voltageVolts {
            let nom = toDouble(s.batteryNominalVoltage ?? 72)
            let lo = nom * 0.88
            let hi = nom * 1.14
            targetBatFrac = dClamp((volt - lo) / dMax(1.0, hi - lo), 0.0, 1.0)
        } else if s.batteryLevel >= 0.0 {
            targetBatFrac = dClamp(s.batteryLevel, 0.0, 1.0)
        } else {
            targetBatFrac = 0.0
        }

        let powerOut = pfx.cached?.outputFrac ?? 0.0
        let powerReg = pfx.cached?.regenFrac ?? 0.0
        let powerHold = pfx.cached?.holdFrac ?? 0.0
        let targetScaleKW = dMax(0.5, (pfx.cached?.outputScale ?? adaptivePowerOutputScale(s.peakPowerWatts)) / 1000.0)
        let gDead = 0.03
        let gSpan = 0.55
        let gPos = s.longitudinalG > gDead ? dClamp((s.longitudinalG - gDead) / gSpan, 0.0, 1.0) : 0.0
        let gNeg = s.longitudinalG < -gDead ? dClamp((-s.longitudinalG - gDead) / gSpan, 0.0, 1.0) : 0.0
        let targetOut = sig.hasPower ? powerOut : gPos
        let targetReg = sig.hasPower ? powerReg : gNeg
        let targetHold = sig.hasPower ? powerHold : 0.0
        let targetRedline = dClamp(dMax((targetSpeed - 0.78) / 0.22, (targetOut - 0.74) / 0.26), 0.0, 1.0)
        let targetSurge = dClamp(targetSpeed * 0.72 + targetOut * 0.42 - targetReg * 0.22, 0.0, 1.0)

        let headingNorm = dRem(dRem(s.headingDegrees, 360.0) + 360.0, 360.0)
        var headingDiff = abs(rfx.headingSmooth - headingNorm)
        if headingDiff > 180.0 { headingDiff = 360.0 - headingDiff }

        if abs(rfx.speedFrac - targetSpeed) > 0.0005 { return false }
        if abs(rfx.loadOutFrac - targetOut) > 0.001 { return false }
        if abs(rfx.loadRegenFrac - targetReg) > 0.001 { return false }
        if abs(rfx.loadHoldFrac - targetHold) > 0.001 { return false }
        if abs(rfx.scaleKW - targetScaleKW) > 0.005 { return false }
        if abs(rfx.redlineGlow - targetRedline) > 0.001 { return false }
        if abs(rfx.batFrac - targetBatFrac) > 0.001 { return false }
        if abs(rfx.deltaSpeedFrac - targetDelta) > 0.001 { return false }
        if abs(rfx.warpSurge - targetSurge) > 0.001 { return false }
        if abs(rfx.navMix - targetNav) > 0.001 { return false }
        if abs(rfx.powerMix - targetPower) > 0.001 { return false }
        if abs(rfx.bleMix - targetBLE) > 0.001 { return false }
        if abs(rfx.batteryMix - targetBatMix) > 0.001 { return false }
        if abs(rfx.tireMix - targetTireMix) > 0.001 { return false }
        if abs(rfx.gearMix - targetGearMix) > 0.001 { return false }
        if abs(rfx.boostMix - targetBoostMix) > 0.001 { return false }
        if abs(rfx.wallpaperRideMix - targetWallpaperRide) > 0.001 { return false }
        if headingDiff > 0.15 { return false }
        if rfx.gearShiftProgress < 0.999 || rfx.gearShiftPulse > 0.001 { return false }
        if rfx.gPeak > 0.001 || abs(rfx.rollOffset) > 0.001 { return false }

        // Power sub-dial & virtual gear needle convergence
        if rfx.powerDialShiftReset { return false }
        if abs(rfx.powerDialGSmooth - s.longitudinalG) > 0.005 { return false }
        if let liveWatts = s.vehiclePowerWatts {
            if abs(rfx.powerDialWattsSmooth - liveWatts) > 2.0 { return false }
            if rfx.powerDialRegenActive {
                if liveWatts > -20.0 && rfx.powerDialWattsSmooth > -20.0 { return false }
            } else if liveWatts < -60.0 && rfx.powerDialWattsSmooth < -45.0 {
                return false
            }
            let targetNeedle: Double
            if liveWatts <= 25.0 || rfx.powerDialWattsSmooth <= 15.0 {
                if rfx.virtualPowerGear != 1 { return false }
                targetNeedle = 0.0
            } else {
                let smoothDriveW = dMax(0.0, rfx.powerDialWattsSmooth)
                let activeGear = iMax(1, rfx.virtualPowerGear)
                let rawGear = iMax(1, floorInt(smoothDriveW / 1000.0) + 1)
                if rfx.powerDialNeedleFrac <= 0.04 && activeGear == 1 && rawGear > 1 { return false }
                if rawGear > activeGear && smoothDriveW >= toDouble(activeGear) * 1000.0 + 65.0 { return false }
                if rawGear < activeGear && smoothDriveW < toDouble(activeGear - 1) * 1000.0 - 65.0 { return false }
                let gearFloor = toDouble(activeGear - 1) * 1000.0
                targetNeedle = dClamp((smoothDriveW - gearFloor) / 1000.0, 0.0, 1.0)
            }
            if abs(rfx.powerDialNeedleFrac - targetNeedle) > 0.005 { return false }
        } else {
            if rfx.powerDialRegenActive { return false }
            let targetGNeedle = dClamp(dAbs(rfx.powerDialGSmooth), 0.0, 1.0)
            if abs(rfx.powerDialNeedleFrac - targetGNeedle) > 0.005 { return false }
        }

        // Rheo tier weights & slider convergence
        if rfx.rheoPeakHoldSec > 0.001 { return false }
        let expectedTier = speed >= 50.0 ? 3 : (speed >= 25.0 ? 2 : 1)
        if rfx.rheoActiveTier != expectedTier { return false }
        if abs(rfx.rheoW1 - (expectedTier == 1 ? 1.0 : 0.0)) > 0.005 { return false }
        if abs(rfx.rheoW2 - (expectedTier == 2 ? 1.0 : 0.0)) > 0.005 { return false }
        if abs(rfx.rheoW3 - (expectedTier == 3 ? 1.0 : 0.0)) > 0.005 { return false }
        var targetSlider = speed < 25.0
            ? ((speed / 25.0) / 3.0)
            : (speed < 50.0 ? ((1.0 + (speed - 25.0) / 25.0) / 3.0) : ((2.0 + dClamp((speed - 50.0) / 25.0, 0.0, 1.0)) / 3.0))
        if expectedTier == 3 && speed < 50.0 {
            targetSlider = dMax(targetSlider, 0.70 + 0.30 * targetOut)
        }
        if abs(rfx.rheoSliderPos - dClamp(targetSlider, 0.0, 1.0)) > 0.002 { return false }

        return true
    }

    private func backingDimensions(for profile: DashScreenProfile) -> BackingInfo {
        let logicalW = max(1, profile.width)
        let logicalH = max(1, profile.height)
        let scale = profile.normalizedBackingScale
        let pixelW: Int
        let pixelH: Int
        if abs(scale - 1.0) < 1e-6 {
            pixelW = logicalW
            pixelH = logicalH
        } else {
            pixelW = profile.backingPixelWidth
            pixelH = profile.backingPixelHeight
        }
        return BackingInfo(
            logicalW: logicalW,
            logicalH: logicalH,
            pixelW: pixelW,
            pixelH: pixelH,
            scaleX: Double(pixelW) / Double(logicalW),
            scaleY: Double(pixelH) / Double(logicalH)
        )
    }

    private func pool(for key: SizeKey) -> CVPixelBufferPool? {
        poolLock.withLock {
            if let existing = pools[key] {
                return existing
            }
            let minBuffers = (key.width * key.height) > (1280 * 720) ? 2 : 4
            let poolAttrs: [String: Any] = [
                kCVPixelBufferPoolMinimumBufferCountKey as String: minBuffers
            ]
            let pbAttrs: [String: Any] = [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: key.width,
                kCVPixelBufferHeightKey as String: key.height,
                kCVPixelBufferCGImageCompatibilityKey as String: true,
                kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
                kCVPixelBufferIOSurfacePropertiesKey as String: [:]
            ]
            var created: CVPixelBufferPool?
            if CVPixelBufferPoolCreate(kCFAllocatorDefault, poolAttrs as CFDictionary, pbAttrs as CFDictionary, &created) == kCVReturnSuccess,
               let created {
                if pools.count >= 8 {
                    pools.removeAll(keepingCapacity: true)
                }
                pools[key] = created
                return created
            }
            return nil
        }
    }

    private func renderResolvedIntoContext(
        resolved: ResolvedThemeTarget,
        ctx: CGContext,
        backing: BackingInfo,
        canvasProfile: CanvasScreenProfile,
        assetSnapshot: AssetSnapshot,
        snapshot snap: CanvasTelemetrySnapshot,
        keepoutDebug: Bool,
        surface: RenderSurfaceContext
    ) {
        let bgFill = resolved.descriptor.isLightAppearance
            ? CGColor(srgbRed: 241.0 / 255.0, green: 245.0 / 255.0, blue: 249.0 / 255.0, alpha: 1.0)
            : CGColor(srgbRed: 0.0, green: 0.0, blue: 0.0, alpha: 1.0)
        ctx.setFillColor(bgFill)
        ctx.fill(CGRect(x: 0, y: 0, width: CGFloat(backing.logicalW), height: CGFloat(backing.logicalH)))

        let canvas = CoreGraphicsDashCanvas(
            ctx: ctx,
            screen: canvasProfile,
            colorSpace: colorSpace,
            fontCache: fontCache,
            spriteCache: spriteCache,
            vectorCache: vectorCache,
            shadowScale: backing.shadowScale,
            customWallpaperImage: assetSnapshot.wallpaper?.image,
            customWallpaperConfig: assetSnapshot.wallpaper?.config
        )

        surface.lock.withLock {
            var staticBlit: (() -> Void)? = nil
            var fallbackStaticDraw: ((DashCanvas, CanvasPowerFXState, ReactiveThemeState, CanvasTelemetrySnapshot) -> Bool)? = nil

            if let drawStatic = resolved.drawStaticLayer {
                let staticKey = RenderSurfaceContext.HotStaticLayerKey(
                    themeKey: resolved.themeKey,
                    pixelW: backing.pixelW,
                    pixelH: backing.pixelH,
                    screenProfile: canvasProfile,
                    isLightAppearance: resolved.descriptor.isLightAppearance,
                    maxScaleKmh: Int(snap.maxScaleKmh.rounded()),
                    assetRevision: assetSnapshot.revision,
                    hasWallpaper: assetSnapshot.wallpaper != nil
                )
                let cachedImg: CGImage?
                if surface.hotStaticLayerKey == staticKey, let existing = surface.hotStaticLayerImage {
                    cachedImg = existing
                } else {
                    cachedImg = renderOffscreenHotStaticLayerLocked(
                        backing: backing,
                        bgFill: bgFill,
                        canvasProfile: canvasProfile,
                        descriptor: resolved.descriptor,
                        assetSnapshot: assetSnapshot,
                        snapshot: snap,
                        surface: surface,
                        drawStatic: drawStatic
                    )
                    if let cachedImg {
                        surface.hotStaticLayerKey = staticKey
                        surface.hotStaticLayerImage = cachedImg
                    }
                }
                if let cachedImg {
                    staticBlit = {
                        ctx.saveGState()
                        ctx.interpolationQuality = .high
                        ctx.translateBy(x: 0, y: CGFloat(backing.logicalH))
                        ctx.scaleBy(x: 1, y: -1)
                        ctx.draw(cachedImg, in: CGRect(x: 0, y: 0, width: CGFloat(backing.logicalW), height: CGFloat(backing.logicalH)))
                        ctx.restoreGState()
                    }
                } else {
                    fallbackStaticDraw = drawStatic
                }
            }

            dispatchCanvasPipeline(
                themeKey: resolved.themeKey,
                descriptor: resolved.descriptor,
                canvas: canvas,
                snapshot: snap,
                surface: surface,
                boostOverride: assetSnapshot.boostOverride,
                drawKeepoutGuides: keepoutDebug,
                preRenderedStaticBlit: staticBlit,
                drawStaticLayer: fallbackStaticDraw,
                drawBody: resolved.drawBody,
                drawCustomBoost: resolved.drawCustomBoost
            )
            surface.lastRenderedThemeKey = resolved.themeKey
            surface.lastRenderedScreenID = canvasProfile.id
        }
    }

    private func renderOffscreenHotStaticLayerLocked(
        backing: BackingInfo,
        bgFill: CGColor,
        canvasProfile: CanvasScreenProfile,
        descriptor: ThemeDescriptor,
        assetSnapshot: AssetSnapshot,
        snapshot snap: CanvasTelemetrySnapshot,
        surface: RenderSurfaceContext,
        drawStatic: (DashCanvas, CanvasPowerFXState, ReactiveThemeState, CanvasTelemetrySnapshot) -> Bool
    ) -> CGImage? {
        let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        guard let offCtx = CGContext(
            data: nil,
            width: backing.pixelW,
            height: backing.pixelH,
            bitsPerComponent: 8,
            bytesPerRow: backing.pixelW * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else { return nil }

        offCtx.translateBy(x: 0, y: CGFloat(backing.pixelH))
        offCtx.scaleBy(x: CGFloat(backing.scaleX), y: -CGFloat(backing.scaleY))
        offCtx.setAllowsAntialiasing(true)
        offCtx.setShouldAntialias(true)
        offCtx.setAllowsFontSmoothing(true)
        offCtx.setShouldSmoothFonts(true)
        offCtx.setFillColor(bgFill)
        offCtx.fill(CGRect(x: 0, y: 0, width: CGFloat(backing.logicalW), height: CGFloat(backing.logicalH)))

        let offCanvas = CoreGraphicsDashCanvas(
            ctx: offCtx,
            screen: canvasProfile,
            colorSpace: colorSpace,
            fontCache: fontCache,
            spriteCache: spriteCache,
            vectorCache: vectorCache,
            shadowScale: backing.shadowScale,
            customWallpaperImage: assetSnapshot.wallpaper?.image,
            customWallpaperConfig: assetSnapshot.wallpaper?.config
        )

        let pushedTransform = pushViewportTransformIfNeeded(canvas: offCanvas, descriptor: descriptor)
        let ok = drawStatic(offCanvas, CanvasPowerFXState(), ReactiveThemeState(), snap)
        if pushedTransform {
            offCanvas.restore()
            offCanvas.screen = canvasProfile
        }
        guard ok else { return nil }
        return offCtx.makeImage()
    }

    private func pushViewportTransformIfNeeded(canvas: DashCanvas, descriptor: ThemeDescriptor) -> Bool {
        let originalScreen = canvas.screen
        let logicalW = originalScreen.width
        let logicalH = originalScreen.height
        let hasViewportCrop = originalScreen.viewportCrop != nil
        let needsLegacyViewport = !hasViewportCrop
            && !descriptor.isReactiveLayout
            && (Int(logicalW.rounded()) != Self.referenceWidth || Int(logicalH.rounded()) != Self.referenceHeight)

        if let crop = originalScreen.viewportCrop {
            let srcW = crop.sourceWidth
            let srcH = crop.sourceHeight
            let cropTop = crop.cropTop
            let activeH = max(64.0, srcH - cropTop - crop.cropBottom)
            let s = min(logicalW / srcW, logicalH / activeH)
            let fitW = srcW * s
            let fitH = activeH * s
            let dx = (logicalW - fitW) * 0.5
            let dy = (logicalH - fitH) * 0.5
            let virtualProfile = CanvasScreenProfile(
                id: originalScreen.id,
                displayName: originalScreen.displayName,
                width: srcW,
                height: srcH,
                physicalInches: originalScreen.physicalInches,
                topInset: cropTop,
                bottomInset: crop.cropBottom,
                leftInset: 0.0,
                rightInset: 0.0,
                floatingAnchor: .none,
                floatingKeepout: nil,
                extraKeepouts: [],
                backingScale: originalScreen.backingScale,
                viewportCrop: nil
            )
            canvas.save()
            canvas.clipRect(rect: DashRect(x: dx, y: dy, width: fitW, height: fitH))
            canvas.translate(dx: dx, dy: dy - cropTop * s)
            canvas.scale(sx: s, sy: s)
            canvas.screen = virtualProfile
            return true
        } else if needsLegacyViewport {
            let srcW = Double(Self.referenceWidth)
            let srcH = Double(Self.referenceHeight)
            let s = min(logicalW / srcW, logicalH / srcH)
            let fitW = srcW * s
            let fitH = srcH * s
            let dx = (logicalW - fitW) * 0.5
            let dy = (logicalH - fitH) * 0.5
            canvas.save()
            canvas.clipRect(rect: DashRect(x: dx, y: dy, width: fitW, height: fitH))
            canvas.translate(dx: dx, dy: dy)
            canvas.scale(sx: s, sy: s)
            canvas.screen = CanvasScreenProfile(from: .standard848x480)
            return true
        }
        return false
    }

    private func dispatchCanvasPipeline(
        themeKey: String,
        descriptor: ThemeDescriptor,
        canvas: DashCanvas,
        snapshot: CanvasTelemetrySnapshot,
        surface: RenderSurfaceContext,
        boostOverride: BoostEffectOverride?,
        drawKeepoutGuides: Bool,
        preRenderedStaticBlit: (() -> Void)?,
        drawStaticLayer: ((DashCanvas, CanvasPowerFXState, ReactiveThemeState, CanvasTelemetrySnapshot) -> Bool)?,
        drawBody: (DashCanvas, CanvasPowerFXState, ReactiveThemeState, CanvasTelemetrySnapshot) -> Void,
        drawCustomBoost: ((DashCanvas, BoostEffectContext) -> Bool)?
    ) {
        let originalScreen = canvas.screen

        if !surface.lastRenderedThemeKey.isEmpty && surface.lastRenderedThemeKey != themeKey {
            surface.reactiveFX.reset()
            surface.lastRenderedUsedReactiveFX = false
        }

        stepBoostOverlayFX(fx: surface.boostFX, s: snapshot, themeKey: themeKey)
        let boostFullyOpaque: Bool
        if let boostOverride {
            boostFullyOpaque = boostOverride.opaqueTakeover && defaultBoostEffectIsFullyOpaque(surface.boostFX)
        } else if !descriptor.hasCustomBoostEffect {
            boostFullyOpaque = defaultBoostEffectIsFullyOpaque(surface.boostFX)
        } else {
            boostFullyOpaque = descriptor.boostOpaqueTakeover && defaultBoostEffectIsFullyOpaque(surface.boostFX)
        }

        if !boostFullyOpaque {
            if let preRenderedStaticBlit {
                preRenderedStaticBlit()
            }

            let pushedTransform = pushViewportTransformIfNeeded(canvas: canvas, descriptor: descriptor)

            if preRenderedStaticBlit == nil, let drawStaticLayer {
                _ = drawStaticLayer(canvas, CanvasPowerFXState(), ReactiveThemeState(), snapshot)
            }
            drawBody(canvas, surface.powerFX, surface.reactiveFX, snapshot)
            surface.lastRenderedUsedReactiveFX = !surface.reactiveFX.activeThemeKey.isEmpty
                || !surface.reactiveFX.activeScreenId.isEmpty
                || surface.reactiveFX.lastStamp >= 0.0
            drawWeatherAlertBanner(canvas: canvas, s: snapshot)

            if pushedTransform {
                canvas.restore()
                canvas.screen = originalScreen
            }
        }

        if isBoostOverlayFXVisible(surface.boostFX) {
            let boostCtx = makeBoostEffectContext(
                canvas: canvas,
                boostFX: surface.boostFX,
                powerFX: surface.powerFX,
                reactiveFX: surface.reactiveFX,
                s: snapshot,
                isLightTheme: descriptor.isLightAppearance
            )
            if let boostOverride {
                boostOverride.draw(canvas, boostCtx)
            } else if let drawCustomBoost, drawCustomBoost(canvas, boostCtx) {
                // Handled by custom theme boost overlay
            } else {
                drawDefaultBoostEffect(canvas: canvas, ctx: boostCtx)
            }
        }

        if drawKeepoutGuides {
            drawKeepoutDebugOverlay(canvas: canvas)
        }
        surface.lastRenderedThemeKey = themeKey
        surface.lastRenderedScreenID = originalScreen.id
    }
}
