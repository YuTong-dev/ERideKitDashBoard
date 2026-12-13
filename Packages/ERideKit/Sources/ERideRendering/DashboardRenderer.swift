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

/// Isolated per-surface animation & FX state bundle so hardware casting, phone fullscreen HiDPI,
/// and theme gallery live previews never contend or stomp each other's `activeScreenId`.
public final class RenderSurfaceContext: @unchecked Sendable {
    fileprivate let lock = NSLock()
    fileprivate var legacyFX = RenderPowerFX()
    fileprivate let powerFX = CanvasPowerFXState()
    fileprivate let reactiveFX = ReactiveThemeState()
    fileprivate let boostFX = BoostOverlayFXState()

    public init() {}

    public func reset() {
        lock.withLock {
            legacyFX = RenderPowerFX()
            powerFX.reset()
            reactiveFX.reset()
            boostFX.reset()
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
        _ = pool(for: SizeKey(width: DashScreenProfiles.standard848x480.width, height: DashScreenProfiles.standard848x480.height))
    }

    public var boostEffectOverride: BoostEffectOverride? {
        get { assetLock.withLock { boostOverrideStorage } }
        set { assetLock.withLock { boostOverrideStorage = newValue } }
    }

    public var hotThemeDelegate: (any HotThemeRenderDelegate)? {
        get { assetLock.withLock { hotThemeDelegateStorage } }
        set { assetLock.withLock { hotThemeDelegateStorage = newValue } }
    }

    public var spriteCacheByteCount: Int { spriteCache.byteCount }
    public var spriteCacheEntryCount: Int { spriteCache.entryCount }

    public func resetFX(surface: RenderSurfaceContext? = nil) {
        (surface ?? defaultSurface).reset()
    }

    public func clearSpriteCache() {
        spriteCache.clear()
    }

    public func evictHotThemeSprites(installId: String) {
        spriteCache.evictHotThemeSprites(installId: installId)
    }

    public func setDynamicMapBackdrop(_ image: CGImage?) {
        spriteCache.setDynamicMapBackdrop(image)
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

            renderIntoContext(
                themeID: themeID,
                ctx: ctx,
                logicalWidth: backing.logicalW,
                logicalHeight: backing.logicalH,
                shadowScale: CGFloat(min(backing.scaleX, backing.scaleY)),
                rc: rc,
                surface: surface
            )

            let preview = capturePreviewImage ? ctx.makeImage() : nil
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
            renderIntoContext(
                themeID: themeID,
                ctx: ctx,
                logicalWidth: backing.logicalW,
                logicalHeight: backing.logicalH,
                shadowScale: CGFloat(min(backing.scaleX, backing.scaleY)),
                rc: rc,
                surface: activeSurface
            )
            ctx.restoreGState()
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
        let hotDelegate = hotThemeDelegate
        let canonical = ThemeRegistry.canonicalID(themeID)

        if let delegate = hotDelegate,
           ThemeRegistry.descriptor(forID: canonical) == nil,
           let hotDesc = delegate.descriptor(forInstallID: themeID) {
            activeSurface.lock.withLock {
                dispatchCanvasPipeline(
                    themeKey: themeID,
                    descriptor: hotDesc,
                    canvas: canvas,
                    snapshot: snap,
                    surface: activeSurface,
                    drawKeepoutGuides: drawKeepoutGuides,
                    drawBody: { c, pfx, rfx, s in
                        delegate.renderTheme(installID: themeID, canvas: c, powerFX: pfx, reactiveFX: rfx, snapshot: s)
                    },
                    drawCustomBoost: hotDesc.hasCustomBoostEffect ? { c, bctx in
                        delegate.renderBoost(installID: themeID, canvas: c, context: bctx)
                    } : nil
                )
            }
            return
        }

        let entry = ThemeRegistry.resolvedEntry(forID: themeID)
        activeSurface.lock.withLock {
            dispatchCanvasPipeline(
                themeKey: entry.descriptor.id,
                descriptor: entry.descriptor,
                canvas: canvas,
                snapshot: snap,
                surface: activeSurface,
                drawKeepoutGuides: drawKeepoutGuides,
                drawBody: entry.render,
                drawCustomBoost: nil
            )
        }
    }

    // MARK: - Private Pipeline

    private func backingDimensions(for profile: DashScreenProfile) -> (logicalW: Int, logicalH: Int, pixelW: Int, pixelH: Int, scaleX: Double, scaleY: Double) {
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
        return (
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

    private func renderIntoContext(
        themeID: String,
        ctx: CGContext,
        logicalWidth: Int,
        logicalHeight: Int,
        shadowScale: CGFloat,
        rc: DashRenderContext,
        surface: RenderSurfaceContext
    ) {
        let canonical = ThemeRegistry.canonicalID(themeID)
        let hotDelegate = hotThemeDelegate

        // 1. Hot-loaded theme via ERideThemeEngine delegate
        if let delegate = hotDelegate,
           ThemeRegistry.descriptor(forID: canonical) == nil,
           let hotDesc = delegate.descriptor(forInstallID: themeID) {
            renderWithDashCanvas(
                themeKey: themeID,
                descriptor: hotDesc,
                ctx: ctx,
                logicalWidth: logicalWidth,
                logicalHeight: logicalHeight,
                shadowScale: shadowScale,
                rc: rc,
                surface: surface,
                drawBody: { c, pfx, rfx, s in
                    delegate.renderTheme(installID: themeID, canvas: c, powerFX: pfx, reactiveFX: rfx, snapshot: s)
                },
                drawCustomBoost: hotDesc.hasCustomBoostEffect ? { c, bctx in
                    delegate.renderBoost(installID: themeID, canvas: c, context: bctx)
                } : nil
            )
            return
        }

        // 2. Built-in registered reactive DashCanvas theme
        let entry = ThemeRegistry.resolvedEntry(forID: themeID)
        renderWithDashCanvas(
            themeKey: entry.descriptor.id,
            descriptor: entry.descriptor,
            ctx: ctx,
            logicalWidth: logicalWidth,
            logicalHeight: logicalHeight,
            shadowScale: shadowScale,
            rc: rc,
            surface: surface,
            drawBody: entry.render,
            drawCustomBoost: nil
        )
    }

    private func renderWithDashCanvas(
        themeKey: String,
        descriptor: ThemeDescriptor,
        ctx: CGContext,
        logicalWidth: Int,
        logicalHeight: Int,
        shadowScale: CGFloat,
        rc: DashRenderContext,
        surface: RenderSurfaceContext,
        drawBody: (DashCanvas, CanvasPowerFXState, ReactiveThemeState, CanvasTelemetrySnapshot) -> Void,
        drawCustomBoost: ((DashCanvas, BoostEffectContext) -> Bool)?
    ) {
        let bgFill = descriptor.isLightAppearance
            ? CGColor(srgbRed: 241.0 / 255.0, green: 245.0 / 255.0, blue: 249.0 / 255.0, alpha: 1.0)
            : CGColor(srgbRed: 0.0, green: 0.0, blue: 0.0, alpha: 1.0)
        ctx.setFillColor(bgFill)
        ctx.fill(CGRect(x: 0, y: 0, width: CGFloat(logicalWidth), height: CGFloat(logicalHeight)))

        let boundWallpaper: (image: CGImage, config: CustomWallpaperConfig)? = assetLock.withLock {
            guard descriptor.supportsCustomWallpaper,
                  customWallpaperThemeID == themeKey,
                  customWallpaperConfig.isEnabled,
                  let img = customWallpaperImage else {
                return nil
            }
            return (img, customWallpaperConfig)
        }

        var snap = CanvasTelemetrySnapshot(signals: rc.signals)
        if let wp = boundWallpaper {
            if !snap.wallpaper.hasWallpaper {
                snap.wallpaper = wp.config.toPresentation(hasImage: true)
            }
        } else if snap.wallpaper.hasWallpaper {
            snap.wallpaper.hasWallpaper = false
        }
        snap = snap.withDashboardSpeedLimit()

        let canvasProfile = CanvasScreenProfile(from: rc.screenProfile)
        let canvas = CoreGraphicsDashCanvas(
            ctx: ctx,
            screen: canvasProfile,
            colorSpace: colorSpace,
            fontCache: fontCache,
            spriteCache: spriteCache,
            shadowScale: shadowScale,
            customWallpaperImage: boundWallpaper?.image,
            customWallpaperConfig: boundWallpaper?.config
        )

        surface.lock.withLock {
            dispatchCanvasPipeline(
                themeKey: themeKey,
                descriptor: descriptor,
                canvas: canvas,
                snapshot: snap,
                surface: surface,
                drawKeepoutGuides: rc.keepoutDebug,
                drawBody: drawBody,
                drawCustomBoost: drawCustomBoost
            )
        }
    }

    private func dispatchCanvasPipeline(
        themeKey: String,
        descriptor: ThemeDescriptor,
        canvas: DashCanvas,
        snapshot: CanvasTelemetrySnapshot,
        surface: RenderSurfaceContext,
        drawKeepoutGuides: Bool,
        drawBody: (DashCanvas, CanvasPowerFXState, ReactiveThemeState, CanvasTelemetrySnapshot) -> Void,
        drawCustomBoost: ((DashCanvas, BoostEffectContext) -> Bool)?
    ) {
        let originalScreen = canvas.screen
        let boostOverride = boostEffectOverride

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
            }

            drawBody(canvas, surface.powerFX, surface.reactiveFX, snapshot)
            drawWeatherAlertBanner(canvas: canvas, s: snapshot)

            if hasViewportCrop || needsLegacyViewport {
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
    }
}
