import CoreGraphics
import CoreText
import ERideDomain
import Foundation

// MARK: - Lossless Bounded-LRU Vector Raster Cache (Pure-CPU CoreGraphics)

/// Thread-safe, byte-budgeted LRU bitmap cache for high-cost static & repeating CoreGraphics
/// vector primitives (`drawGradientText`, `drawPowerBar`, `drawMachinedChromeBezel`, and built-in
/// static dial scale layers). Preserves 100% pixel-identical shadows, glows, and `.high` filtering.
public final class DashVectorRenderCache: @unchecked Sendable {
    public struct QuantizedColor: Hashable, Sendable {
        let r: Int16
        let g: Int16
        let b: Int16
        let a: Int16

        init(_ c: DashColor) {
            let sr = c.r.isFinite ? max(0.0, min(255.0, c.r)) : 0.0
            let sg = c.g.isFinite ? max(0.0, min(255.0, c.g)) : 0.0
            let sb = c.b.isFinite ? max(0.0, min(255.0, c.b)) : 0.0
            let sa = c.a.isFinite ? max(0.0, min(1.0, c.a)) : 0.0
            self.r = Int16(sr.rounded())
            self.g = Int16(sg.rounded())
            self.b = Int16(sb.rounded())
            self.a = Int16((sa * 1000.0).rounded())
        }
    }

    internal struct GradientTextKey: Hashable {
        let text: String
        let sizeTenths: Int
        let design: DashFontDesign
        let colors: [QuantizedColor]
        let glowColor: QuantizedColor
        let skewMilli: Int
        let align: DashTextAlign
        let kernTenths: Int
        let horizontal: Bool
        let pxScaleMilli: Int
        let shadowBlurTenths: Int
        let subPxX64: Int
        let subPxY64: Int
    }

    internal struct GradientTextEntry {
        let image: CGImage
        let originPxX: Int
        let originPxY: Int
        let bytes: Int
        var lastTick: UInt64
    }

    internal struct PowerBarKey: Hashable {
        let wTenths: Int
        let hTenths: Int
        let segments: Int
        let dark: Bool
        let regenShareMilli: Int
        let skewTenths: Int
        let isOutput: Bool
        let hasRegenBar: Bool
        let lit: Int
        let holdIdx: Int
        let outputFracHalfPct: Int
        let regenFracHalfPct: Int
        let flashPct: Int
        let pxScaleMilli: Int
        let shadowScaleTenths: Int
        let subPxX64: Int
        let subPxY64: Int
    }

    internal struct ChromeBezelKey: Hashable {
        let radiusTenths: Int
        let outerWidthTenths: Int
        let withTopBloom: Bool
        let alphaMilli: Int
        let pxScaleMilli: Int
        let subPxX64: Int
        let subPxY64: Int
    }

    internal struct StaticSpriteKey: Hashable {
        let tag: String
        let design: DashFontDesign
        let halfExtentInt: Int
        let pxScaleMilli: Int
        let shadowScaleTenths: Int
        let subPxX64: Int
        let subPxY64: Int
    }

    internal struct BitmapEntry {
        let image: CGImage
        let originPxX: Int
        let originPxY: Int
        let bytes: Int
        var lastTick: UInt64
    }

    private let lock = NSLock()
    private let gradientTextByteLimit: Int
    private let powerBarByteLimit: Int
    private let chromeBezelByteLimit: Int
    private let staticSpriteByteLimit: Int

    private var accessTick: UInt64 = 0

    private var gradientTextMap: [GradientTextKey: GradientTextEntry] = [:]
    private var gradientTextBytes: Int = 0

    private var powerBarMap: [PowerBarKey: BitmapEntry] = [:]
    private var powerBarBytes: Int = 0

    private var chromeBezelMap: [ChromeBezelKey: BitmapEntry] = [:]
    private var chromeBezelBytes: Int = 0

    private var staticSpriteMap: [StaticSpriteKey: BitmapEntry] = [:]
    private var staticSpriteBytes: Int = 0

    public init(
        gradientTextByteLimit: Int = 4 * 1024 * 1024,
        powerBarByteLimit: Int = 2 * 1024 * 1024,
        chromeBezelByteLimit: Int = 2 * 1024 * 1024,
        staticSpriteByteLimit: Int = 4 * 1024 * 1024
    ) {
        self.gradientTextByteLimit = max(64 * 1024, gradientTextByteLimit)
        self.powerBarByteLimit = max(64 * 1024, powerBarByteLimit)
        self.chromeBezelByteLimit = max(64 * 1024, chromeBezelByteLimit)
        self.staticSpriteByteLimit = max(64 * 1024, staticSpriteByteLimit)
    }

    public var totalByteCount: Int {
        lock.withLock {
            gradientTextBytes + powerBarBytes + chromeBezelBytes + staticSpriteBytes
        }
    }

    public var totalEntryCount: Int {
        lock.withLock {
            gradientTextMap.count + powerBarMap.count + chromeBezelMap.count + staticSpriteMap.count
        }
    }

    public func clear() {
        lock.withLock {
            gradientTextMap.removeAll(keepingCapacity: false)
            gradientTextBytes = 0
            powerBarMap.removeAll(keepingCapacity: false)
            powerBarBytes = 0
            chromeBezelMap.removeAll(keepingCapacity: false)
            chromeBezelBytes = 0
            staticSpriteMap.removeAll(keepingCapacity: false)
            staticSpriteBytes = 0
        }
    }

    internal func lookupGradientText(_ key: GradientTextKey) -> GradientTextEntry? {
        lock.withLock {
            guard var hit = gradientTextMap[key] else { return nil }
            accessTick &+= 1
            hit.lastTick = accessTick
            gradientTextMap[key] = hit
            return hit
        }
    }

    internal func storeGradientText(_ key: GradientTextKey, entry: GradientTextEntry) {
        guard entry.bytes <= gradientTextByteLimit else { return }
        lock.withLock {
            accessTick &+= 1
            var item = entry
            item.lastTick = accessTick
            if let prev = gradientTextMap[key] {
                gradientTextBytes = max(0, gradientTextBytes - prev.bytes)
            }
            gradientTextMap[key] = item
            gradientTextBytes += item.bytes
            while gradientTextBytes > gradientTextByteLimit && gradientTextMap.count > 1 {
                var oldestKey: GradientTextKey?
                var oldestTick: UInt64 = .max
                for (k, v) in gradientTextMap where k != key {
                    if v.lastTick < oldestTick {
                        oldestTick = v.lastTick
                        oldestKey = k
                    }
                }
                guard let evict = oldestKey, let removed = gradientTextMap.removeValue(forKey: evict) else { break }
                gradientTextBytes = max(0, gradientTextBytes - removed.bytes)
            }
        }
    }

    internal func lookupPowerBar(_ key: PowerBarKey) -> BitmapEntry? {
        lock.withLock {
            guard var hit = powerBarMap[key] else { return nil }
            accessTick &+= 1
            hit.lastTick = accessTick
            powerBarMap[key] = hit
            return hit
        }
    }

    internal func storePowerBar(_ key: PowerBarKey, entry: BitmapEntry) {
        guard entry.bytes <= powerBarByteLimit else { return }
        lock.withLock {
            accessTick &+= 1
            var item = entry
            item.lastTick = accessTick
            if let prev = powerBarMap[key] {
                powerBarBytes = max(0, powerBarBytes - prev.bytes)
            }
            powerBarMap[key] = item
            powerBarBytes += item.bytes
            while powerBarBytes > powerBarByteLimit && powerBarMap.count > 1 {
                var oldestKey: PowerBarKey?
                var oldestTick: UInt64 = .max
                for (k, v) in powerBarMap where k != key {
                    if v.lastTick < oldestTick {
                        oldestTick = v.lastTick
                        oldestKey = k
                    }
                }
                guard let evict = oldestKey, let removed = powerBarMap.removeValue(forKey: evict) else { break }
                powerBarBytes = max(0, powerBarBytes - removed.bytes)
            }
        }
    }

    internal func lookupChromeBezel(_ key: ChromeBezelKey) -> BitmapEntry? {
        lock.withLock {
            guard var hit = chromeBezelMap[key] else { return nil }
            accessTick &+= 1
            hit.lastTick = accessTick
            chromeBezelMap[key] = hit
            return hit
        }
    }

    internal func storeChromeBezel(_ key: ChromeBezelKey, entry: BitmapEntry) {
        guard entry.bytes <= chromeBezelByteLimit else { return }
        lock.withLock {
            accessTick &+= 1
            var item = entry
            item.lastTick = accessTick
            if let prev = chromeBezelMap[key] {
                chromeBezelBytes = max(0, chromeBezelBytes - prev.bytes)
            }
            chromeBezelMap[key] = item
            chromeBezelBytes += item.bytes
            while chromeBezelBytes > chromeBezelByteLimit && chromeBezelMap.count > 1 {
                var oldestKey: ChromeBezelKey?
                var oldestTick: UInt64 = .max
                for (k, v) in chromeBezelMap where k != key {
                    if v.lastTick < oldestTick {
                        oldestTick = v.lastTick
                        oldestKey = k
                    }
                }
                guard let evict = oldestKey, let removed = chromeBezelMap.removeValue(forKey: evict) else { break }
                chromeBezelBytes = max(0, chromeBezelBytes - removed.bytes)
            }
        }
    }

    internal func lookupStaticSprite(_ key: StaticSpriteKey) -> BitmapEntry? {
        lock.withLock {
            guard var hit = staticSpriteMap[key] else { return nil }
            accessTick &+= 1
            hit.lastTick = accessTick
            staticSpriteMap[key] = hit
            return hit
        }
    }

    internal func storeStaticSprite(_ key: StaticSpriteKey, entry: BitmapEntry) {
        guard entry.bytes <= staticSpriteByteLimit else { return }
        lock.withLock {
            accessTick &+= 1
            var item = entry
            item.lastTick = accessTick
            if let prev = staticSpriteMap[key] {
                staticSpriteBytes = max(0, staticSpriteBytes - prev.bytes)
            }
            staticSpriteMap[key] = item
            staticSpriteBytes += item.bytes
            while staticSpriteBytes > staticSpriteByteLimit && staticSpriteMap.count > 1 {
                var oldestKey: StaticSpriteKey?
                var oldestTick: UInt64 = .max
                for (k, v) in staticSpriteMap where k != key {
                    if v.lastTick < oldestTick {
                        oldestTick = v.lastTick
                        oldestKey = k
                    }
                }
                guard let evict = oldestKey, let removed = staticSpriteMap.removeValue(forKey: evict) else { break }
                staticSpriteBytes = max(0, staticSpriteBytes - removed.bytes)
            }
        }
    }
}

/// Pure CoreGraphics + CoreText `DashCanvas` backend (zero UIKit/AppKit dependency).
/// Converts `DashColor` RGB channels from `0...255` to sRGB `0...1` and scales shadows for HiDPI parity.
public final class CoreGraphicsDashCanvas: DashCanvas {
    public var screen: CanvasScreenProfile
    private let ctx: CGContext
    private let colorSpace: CGColorSpace
    private let fontCache: DashFontCache
    private let spriteCache: DashSpriteCache
    private let vectorCache: DashVectorRenderCache?
    private let shadowScale: CGFloat
    private let customWallpaperImage: CGImage?
    private let customWallpaperConfig: CustomWallpaperConfig?
    private var currentFontDesign: DashFontDesign = .standard
    private var fontDesignStack: [DashFontDesign] = []
    private var hasActiveShadow: Bool = false
    private var shadowStateStack: [Bool] = []

    public init(
        ctx: CGContext,
        screen: CanvasScreenProfile,
        colorSpace: CGColorSpace = CGColorSpaceCreateDeviceRGB(),
        fontCache: DashFontCache = .shared,
        spriteCache: DashSpriteCache = DashSpriteCache(),
        vectorCache: DashVectorRenderCache? = nil,
        shadowScale: CGFloat = 1.0,
        customWallpaperImage: CGImage? = nil,
        customWallpaperConfig: CustomWallpaperConfig? = nil
    ) {
        self.ctx = ctx
        self.screen = screen
        self.colorSpace = colorSpace
        self.fontCache = fontCache
        self.spriteCache = spriteCache
        self.vectorCache = vectorCache
        self.shadowScale = max(1.0, shadowScale.isFinite ? shadowScale : 1.0)
        self.customWallpaperImage = customWallpaperImage
        self.customWallpaperConfig = customWallpaperConfig
    }

    public var hasCustomWallpaper: Bool {
        customWallpaperImage != nil && customWallpaperConfig != nil
    }

    /// Computes an exact disjoint decomposition of `safeRect \ union(keepouts)` into non-overlapping
    /// axis-aligned rectangles so `CGContext.clip(to: [CGRect])` avoids allocating an anti-aliased
    /// `.evenOdd` path alpha mask on every frame.
    public static func subtractKeepoutRects(safeRect: CGRect, keepouts: [CGRect]) -> [CGRect] {
        guard !safeRect.isNull, safeRect.width > 0, safeRect.height > 0 else { return [] }
        var regions: [CGRect] = [safeRect]
        for rawK in keepouts {
            let k = rawK.intersection(safeRect)
            guard !k.isNull, k.width > 0, k.height > 0 else { continue }
            var next: [CGRect] = []
            next.reserveCapacity(regions.count + 3)
            for r in regions {
                let inter = r.intersection(k)
                if inter.isNull || inter.width <= 0 || inter.height <= 0 {
                    next.append(r)
                    continue
                }
                // Top strip
                let topH = inter.minY - r.minY
                if topH > 0 {
                    next.append(CGRect(x: r.minX, y: r.minY, width: r.width, height: topH))
                }
                // Bottom strip
                let botH = r.maxY - inter.maxY
                if botH > 0 {
                    next.append(CGRect(x: r.minX, y: inter.maxY, width: r.width, height: botH))
                }
                // Left strip (clamped to inter's vertical span)
                let leftW = inter.minX - r.minX
                if leftW > 0 {
                    next.append(CGRect(x: r.minX, y: inter.minY, width: leftW, height: inter.height))
                }
                // Right strip (clamped to inter's vertical span)
                let rightW = r.maxX - inter.maxX
                if rightW > 0 {
                    next.append(CGRect(x: inter.maxX, y: inter.minY, width: rightW, height: inter.height))
                }
            }
            regions = next
            if regions.isEmpty { break }
        }
        return regions
    }

    public func drawCustomWallpaper(rect: DashRect) {
        guard let img = customWallpaperImage,
              let cfg = customWallpaperConfig,
              rect.width > 0.0, rect.height > 0.0 else { return }
        let dest = computeWallpaperDrawRect(
            imageWidth: Double(img.width),
            imageHeight: Double(img.height),
            target: rect,
            zoom: cfg.zoom,
            offsetX: cfg.offsetX,
            offsetY: cfg.offsetY
        )
        ctx.saveGState()
        ctx.clip(to: cgRect(rect))
        ctx.interpolationQuality = .high
        ctx.translateBy(x: CGFloat(dest.x), y: CGFloat(dest.y + dest.height))
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: CGFloat(dest.width), height: CGFloat(dest.height)))
        ctx.restoreGState()
    }

    public func save() {
        ctx.saveGState()
        fontDesignStack.append(currentFontDesign)
        shadowStateStack.append(hasActiveShadow)
    }

    public func restore() {
        ctx.restoreGState()
        if let prev = fontDesignStack.popLast() {
            currentFontDesign = prev
        }
        if let prevShadow = shadowStateStack.popLast() {
            hasActiveShadow = prevShadow
        }
    }

    public func setFontDesign(design: DashFontDesign) {
        currentFontDesign = design
    }

    public func translate(dx: Double, dy: Double) {
        guard dx.isFinite, dy.isFinite else { return }
        ctx.translateBy(x: CGFloat(dx), y: CGFloat(dy))
    }

    public func scale(sx: Double, sy: Double) {
        guard sx.isFinite, sy.isFinite, abs(sx) > 1e-6, abs(sy) > 1e-6 else { return }
        ctx.scaleBy(x: CGFloat(sx), y: CGFloat(sy))
    }

    public func clipRect(rect: DashRect) {
        ctx.clip(to: cgRect(rect))
    }

    public func clipPath(path: DashPath, evenOdd: Bool) {
        let p = cgPath(path)
        guard !p.isEmpty else { return }
        ctx.addPath(p)
        ctx.clip(using: evenOdd ? .evenOdd : .winding)
    }

    public func clipStrokedPath(path: DashPath, lineWidth: Double, cap: DashLineCap, join: DashLineJoin) {
        let p = cgPath(path)
        guard !p.isEmpty, lineWidth.isFinite, lineWidth > 0 else { return }
        ctx.addPath(p)
        ctx.setLineWidth(CGFloat(lineWidth))
        ctx.setLineCap(cgCap(cap))
        ctx.setLineJoin(cgJoin(join))
        ctx.replacePathWithStrokedPath()
        ctx.clip()
    }

    public func clipOutKeepouts() {
        let sp = screen
        let safeW = max(0.0, sp.width - sp.leftInset - sp.rightInset)
        let safeH = max(0.0, sp.height - sp.topInset - sp.bottomInset)
        let safeRect = CGRect(x: sp.leftInset, y: sp.topInset, width: safeW, height: safeH)

        var keepouts: [CGRect] = []
        if let fk = sp.floatingKeepout {
            keepouts.append(cgRect(fk))
        }
        if !sp.extraKeepouts.isEmpty {
            keepouts.reserveCapacity(keepouts.count + sp.extraKeepouts.count)
            for extra in sp.extraKeepouts {
                keepouts.append(cgRect(extra))
            }
        }

        if keepouts.isEmpty {
            ctx.clip(to: safeRect)
            return
        }

        let regions = Self.subtractKeepoutRects(safeRect: safeRect, keepouts: keepouts)
        if regions.isEmpty {
            ctx.clip(to: .zero)
            return
        }
        if regions.count <= 64 {
            ctx.clip(to: regions)
            return
        }

        // Fallback for extreme fragmented keepout sets (>64 strips)
        ctx.clip(to: safeRect)
        let fullCanvas = CGRect(x: 0, y: 0, width: sp.width, height: sp.height)
        for rawK in keepouts {
            let clamped = rawK.intersection(fullCanvas)
            guard !clamped.isNull, clamped.width > 0, clamped.height > 0 else { continue }
            let p = CGMutablePath()
            p.addRect(fullCanvas)
            p.addRect(clamped)
            ctx.addPath(p)
            ctx.clip(using: .evenOdd)
        }
    }

    private func scaledShadowBlur(_ logicalBlur: CGFloat) -> CGFloat {
        let safe = logicalBlur.isFinite ? max(0, logicalBlur) : 0
        return min(42.0, safe * shadowScale)
    }

    public func setShadow(blur: Double, color: DashColor) {
        let scaledBlur = scaledShadowBlur(CGFloat(blur))
        hasActiveShadow = scaledBlur > 0 && color.a > 0.001
        ctx.setShadow(offset: .zero, blur: scaledBlur, color: cgColor(color))
    }

    public func clearShadow() {
        hasActiveShadow = false
        ctx.setShadow(offset: .zero, blur: 0, color: nil)
    }

    public func fillRect(rect: DashRect, color: DashColor) {
        let r = cgRect(rect)
        guard r.width > 0, r.height > 0 else { return }
        ctx.saveGState()
        ctx.setFillColor(cgColor(color))
        ctx.fill(r)
        ctx.restoreGState()
    }

    public func fillPath(path: DashPath, color: DashColor) {
        let p = cgPath(path)
        guard !p.isEmpty else { return }
        ctx.saveGState()
        ctx.addPath(p)
        ctx.setFillColor(cgColor(color))
        ctx.fillPath()
        ctx.restoreGState()
    }

    public func strokePath(
        path: DashPath,
        color: DashColor,
        lineWidth: Double,
        cap: DashLineCap,
        join: DashLineJoin,
        dash: [Double]?
    ) {
        let p = cgPath(path)
        guard !p.isEmpty, lineWidth.isFinite, lineWidth > 0 else { return }
        ctx.saveGState()
        ctx.addPath(p)
        ctx.setStrokeColor(cgColor(color))
        ctx.setLineWidth(CGFloat(lineWidth))
        ctx.setLineCap(cgCap(cap))
        ctx.setLineJoin(cgJoin(join))
        if let dash, !dash.isEmpty {
            let lengths = dash.compactMap { ($0.isFinite && $0 > 0) ? CGFloat($0) : nil }
            if !lengths.isEmpty {
                ctx.setLineDash(phase: 0, lengths: lengths)
            }
        }
        ctx.strokePath()
        ctx.restoreGState()
    }

    public func fillCircle(cx: Double, cy: Double, radius: Double, color: DashColor) {
        guard cx.isFinite, cy.isFinite, radius.isFinite, radius > 0 else { return }
        ctx.saveGState()
        ctx.setFillColor(cgColor(color))
        let r = CGFloat(radius)
        ctx.fillEllipse(in: CGRect(x: CGFloat(cx) - r, y: CGFloat(cy) - r, width: r * 2, height: r * 2))
        ctx.restoreGState()
    }

    public func drawLine(x1: Double, y1: Double, x2: Double, y2: Double, color: DashColor, width: Double, cap: DashLineCap) {
        guard x1.isFinite, y1.isFinite, x2.isFinite, y2.isFinite, width.isFinite, width > 0 else { return }
        ctx.saveGState()
        ctx.setStrokeColor(cgColor(color))
        ctx.setLineWidth(CGFloat(width))
        ctx.setLineCap(cgCap(cap))
        ctx.move(to: CGPoint(x: x1, y: y1))
        ctx.addLine(to: CGPoint(x: x2, y: y2))
        ctx.strokePath()
        ctx.restoreGState()
    }

    public func drawArc(
        cx: Double,
        cy: Double,
        radius: Double,
        startDeg: Double,
        endDeg: Double,
        color: DashColor,
        lineWidth: Double,
        cap: DashLineCap
    ) {
        guard cx.isFinite, cy.isFinite, radius.isFinite, radius > 0,
              startDeg.isFinite, endDeg.isFinite, lineWidth.isFinite, lineWidth > 0,
              abs(endDeg - startDeg) > 0.01 else { return }
        ctx.saveGState()
        ctx.setStrokeColor(cgColor(color))
        ctx.setLineWidth(CGFloat(lineWidth))
        ctx.setLineCap(cgCap(cap))
        ctx.addArc(
            center: CGPoint(x: cx, y: cy),
            radius: CGFloat(radius),
            startAngle: CGFloat(startDeg * .pi / 180.0),
            endAngle: CGFloat(endDeg * .pi / 180.0),
            clockwise: endDeg < startDeg
        )
        ctx.strokePath()
        ctx.restoreGState()
    }

    public func drawPill(rect: DashRect, fill: DashColor, stroke: DashColor, radius: Double) {
        let r = cgRect(rect)
        guard r.width > 0, r.height > 0 else { return }
        let cr = safeCornerRadius(radius, for: r)
        let path: CGPath = cr > 0
            ? CGPath(roundedRect: r, cornerWidth: cr, cornerHeight: cr, transform: nil)
            : CGPath(rect: r, transform: nil)
        ctx.saveGState()
        ctx.addPath(path)
        ctx.setFillColor(cgColor(fill))
        ctx.fillPath()
        if stroke.a > 0.001 {
            ctx.addPath(path)
            ctx.setStrokeColor(cgColor(stroke))
            ctx.setLineWidth(1.2)
            ctx.strokePath()
        }
        ctx.restoreGState()
    }

    public func drawSolidCard(rect: DashRect, fill: DashColor, stroke: DashColor, radius: Double) {
        drawPill(rect: rect, fill: fill, stroke: stroke, radius: radius)
    }

    public func drawGlassCard(rect: DashRect) {
        drawSolidCard(
            rect: rect,
            fill: rgba(16.0, 24.0, 42.0, 0.78),
            stroke: rgba(95.0, 165.0, 255.0, 0.22),
            radius: 16.0
        )
    }

    public func fillLinearGradient(
        rect: DashRect,
        x1: Double,
        y1: Double,
        x2: Double,
        y2: Double,
        colors: [DashColor],
        locations: [Double]?
    ) {
        let r = cgRect(rect)
        guard r.width > 0, r.height > 0, colors.count >= 2,
              x1.isFinite, y1.isFinite, x2.isFinite, y2.isFinite else { return }
        let cgColors = colors.map { cgColor($0) } as CFArray
        let grad: CGGradient?
        if let locations, locations.count == colors.count {
            let locs = locations.map { CGFloat(dClamp($0, 0.0, 1.0)) }
            grad = CGGradient(colorsSpace: colorSpace, colors: cgColors, locations: locs)
        } else {
            grad = CGGradient(colorsSpace: colorSpace, colors: cgColors, locations: nil)
        }
        guard let grad else { return }
        ctx.saveGState()
        ctx.clip(to: r)
        ctx.drawLinearGradient(
            grad,
            start: CGPoint(x: x1, y: y1),
            end: CGPoint(x: x2, y: y2),
            options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
        )
        ctx.restoreGState()
    }

    public func drawRadialGlow(cx: Double, cy: Double, radius: Double, innerColor: DashColor, outerColor: DashColor) {
        drawRadialGradient(cx: cx, cy: cy, radius: radius, colors: [innerColor, outerColor], locations: [0.0, 1.0])
    }

    public func drawRadialGradient(cx: Double, cy: Double, radius: Double, colors: [DashColor], locations: [Double]) {
        guard cx.isFinite, cy.isFinite, radius.isFinite, radius > 0, colors.count >= 2 else { return }
        let cgColors = colors.map { cgColor($0) } as CFArray
        let locs: [CGFloat]? = (locations.count == colors.count) ? locations.map { CGFloat(dClamp($0, 0.0, 1.0)) } : nil
        guard let grad = CGGradient(colorsSpace: colorSpace, colors: cgColors, locations: locs) else { return }
        let center = CGPoint(x: cx, y: cy)
        ctx.saveGState()
        ctx.drawRadialGradient(grad, startCenter: center, startRadius: 0, endCenter: center, endRadius: CGFloat(radius), options: [])
        ctx.restoreGState()
    }

    public func drawText(
        text: String,
        x: Double,
        y: Double,
        size: Double,
        weight: DashFontWeight,
        color: DashColor,
        align: DashTextAlign,
        monoDigits: Bool,
        glowColor: DashColor?,
        skew: Double,
        kern: Double,
        strokeColor: DashColor?,
        strokeWidthPercent: Double
    ) {
        guard !text.isEmpty, x.isFinite, y.isFinite, size.isFinite, size > 0.5 else { return }
        let font = fontCache.font(size: CGFloat(size), weight: weight, monoDigits: monoDigits, design: currentFontDesign)
        var attrs: [CFString: Any] = [
            kCTFontAttributeName: font,
            kCTForegroundColorAttributeName: cgColor(color)
        ]
        if kern.isFinite && kern != 0.0 {
            attrs[kCTKernAttributeName] = kern as CFNumber
        }
        if let strokeColor, strokeWidthPercent.isFinite, strokeWidthPercent != 0.0 {
            attrs[kCTStrokeColorAttributeName] = cgColor(strokeColor)
            attrs[kCTStrokeWidthAttributeName] = strokeWidthPercent as CFNumber
        }
        guard let attrStr = CFAttributedStringCreate(kCFAllocatorDefault, text as CFString, attrs as CFDictionary) else { return }
        let line = CTLineCreateWithAttributedString(attrStr)
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        var leading: CGFloat = 0
        var lineWidth = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))
        if kern.isFinite && kern != 0.0 {
            lineWidth -= CGFloat(kern)
        }

        let drawX: CGFloat
        switch align {
        case .left:   drawX = CGFloat(x)
        case .center: drawX = CGFloat(x) - lineWidth * 0.5
        case .right:  drawX = CGFloat(x) - lineWidth
        }
        let capHeight = CTFontGetCapHeight(font)
        let baselineY = CGFloat(y) + capHeight * 0.5
        let safeSkew = skew.isFinite ? CGFloat(skew) : 0

        ctx.saveGState()
        if let glowColor, glowColor.a > 0.001 {
            ctx.setShadow(offset: .zero, blur: scaledShadowBlur(kern != 0.0 ? 12 : 14), color: cgColor(glowColor))
        }
        ctx.textMatrix = CGAffineTransform(a: 1, b: 0, c: safeSkew, d: -1, tx: 0, ty: 0)
        ctx.textPosition = CGPoint(x: drawX, y: baselineY)
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }

    public func drawGradientText(
        text: String,
        x: Double,
        y: Double,
        size: Double,
        colors: [DashColor],
        glowColor: DashColor,
        skew: Double,
        align: DashTextAlign,
        kern: Double,
        horizontal: Bool
    ) {
        guard !text.isEmpty, x.isFinite, y.isFinite, size.isFinite, size > 0.5 else { return }
        let safeSkew = skew.isFinite ? CGFloat(skew) : 0
        let safeKern = kern.isFinite ? kern : 0.0
        let blurPx = glowColor.a > 0.001 ? scaledShadowBlur(size > 60.0 ? 26 : 12) : 0

        // Lossless bitmap cache fast path for repeating gradient numerals/labels (100% identical glow + gradient)
        if let cache = vectorCache,
           text.count <= 32,
           abs(x) <= 100_000.0, abs(y) <= 100_000.0,
           size <= 1000.0, abs(safeSkew) <= 10.0, abs(safeKern) <= 1000.0,
           let pxScale = alignedUniformPixelScale(),
           let phase = pixelAnchorPhase(logicalX: CGFloat(x), logicalY: CGFloat(y), pxScale: pxScale) {
            let key = DashVectorRenderCache.GradientTextKey(
                text: text,
                sizeTenths: Int((size * 10.0).rounded()),
                design: currentFontDesign,
                colors: colors.map { DashVectorRenderCache.QuantizedColor($0) },
                glowColor: DashVectorRenderCache.QuantizedColor(glowColor),
                skewMilli: Int((safeSkew * 1000.0).rounded()),
                align: align,
                kernTenths: Int((safeKern * 10.0).rounded()),
                horizontal: horizontal,
                pxScaleMilli: Int((pxScale * 1000.0).rounded()),
                shadowBlurTenths: Int((blurPx * 10.0).rounded()),
                subPxX64: phase.subKeyX,
                subPxY64: phase.subKeyY
            )
            if let hit = cache.lookupGradientText(key) {
                blitPixelAlignedImage(hit.image, phase: phase, originPxX: hit.originPxX, originPxY: hit.originPxY)
                return
            }
            if let rendered = renderGradientTextBitmap(
                text: text,
                size: size,
                colors: colors,
                glowColor: glowColor,
                safeSkew: safeSkew,
                align: align,
                safeKern: safeKern,
                horizontal: horizontal,
                phase: phase,
                blurPx: blurPx
            ) {
                cache.storeGradientText(key, entry: rendered)
                blitPixelAlignedImage(rendered.image, phase: phase, originPxX: rendered.originPxX, originPxY: rendered.originPxY)
                return
            }
        }

        drawGradientTextDirect(
            into: ctx,
            text: text,
            x: CGFloat(x),
            y: CGFloat(y),
            size: size,
            colors: colors,
            glowColor: glowColor,
            safeSkew: safeSkew,
            align: align,
            safeKern: safeKern,
            horizontal: horizontal,
            blurPx: blurPx
        )
    }

    public func drawImage(
        name: String,
        cx: Double,
        cy: Double,
        width: Double,
        height: Double,
        anchorX: Double,
        anchorY: Double,
        rotationDeg: Double,
        scaleX: Double,
        scaleY: Double,
        alpha: Double,
        additive: Bool
    ) {
        guard alpha.isFinite, alpha > 0.004,
              width.isFinite, width > 0.0,
              height.isFinite, height > 0.0,
              cx.isFinite, cy.isFinite else { return }

        let sx = scaleX.isFinite ? scaleX : 1.0
        let sy = scaleY.isFinite ? scaleY : 1.0
        let isAxisAlignedSprite = !rotationDeg.isFinite || abs(rotationDeg) < 0.01

        let img: CGImage?
        if isAxisAlignedSprite {
            let ctm = ctx.ctm
            let ctmAxisAligned = abs(ctm.b) < 1e-4 && abs(ctm.c) < 1e-4
            if ctmAxisAligned {
                let effScaleX = Double(abs(ctm.a))
                let effScaleY = Double(abs(ctm.d))
                let scaledW = abs(width * sx) * effScaleX
                let scaledH = abs(height * sy) * effScaleY
                if scaledW.isFinite && scaledH.isFinite && scaledW >= 4.0 && scaledH >= 4.0 && scaledW <= 8192.0 && scaledH <= 8192.0 {
                    let targetPxW = Int(scaledW.rounded())
                    let targetPxH = Int(scaledH.rounded())
                    img = spriteCache.loadScaledImage(named: name, pixelWidth: targetPxW, pixelHeight: targetPxH)
                } else {
                    img = spriteCache.loadImage(named: name)
                }
            } else {
                img = spriteCache.loadImage(named: name)
            }
        } else {
            img = spriteCache.loadImage(named: name)
        }
        guard let img else { return }

        ctx.saveGState()
        ctx.setAlpha(CGFloat(dClamp(alpha, 0.0, 1.0)))
        if additive {
            ctx.setBlendMode(.plusLighter)
        }
        ctx.interpolationQuality = .high
        ctx.translateBy(x: CGFloat(cx), y: CGFloat(cy))
        if rotationDeg.isFinite && rotationDeg != 0.0 {
            ctx.rotate(by: CGFloat(rotationDeg * .pi / 180.0))
        }
        if sx != 1.0 || sy != 1.0 {
            ctx.scaleBy(x: CGFloat(sx), y: CGFloat(sy))
        }
        let ax = anchorX.isFinite ? anchorX : 0.5
        let ay = anchorY.isFinite ? anchorY : 0.5
        let x0 = -width * ax
        let y0 = -height * ay
        ctx.translateBy(x: CGFloat(x0), y: CGFloat(y0 + height))
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height)))
        ctx.restoreGState()
    }

    // MARK: - Lossless Cached Composite Primitives

    public func tryDrawCachedPowerBar(
        rect: DashRect,
        segments: Int,
        reading: CanvasPowerReading,
        dark: Bool,
        regenShare: Double,
        skew: Double
    ) -> Bool {
        guard let cache = vectorCache,
              rect.x.isFinite, rect.y.isFinite,
              abs(rect.x) <= 100_000.0, abs(rect.y) <= 100_000.0,
              rect.width.isFinite, rect.height.isFinite,
              rect.width > 4.0, rect.height > 4.0,
              rect.width <= 1200.0, rect.height <= 260.0,
              regenShare.isFinite, abs(regenShare) <= 10.0,
              skew.isFinite, abs(skew) <= 200.0,
              reading.outputFrac.isFinite, reading.regenFrac.isFinite,
              reading.holdFrac.isFinite, reading.flash.isFinite,
              abs(reading.outputFrac) <= 10.0, abs(reading.regenFrac) <= 10.0, abs(reading.flash) <= 10.0,
              let pxScale = alignedUniformPixelScale(),
              let phase = pixelAnchorPhase(logicalX: CGFloat(rect.x), logicalY: CGFloat(rect.y), pxScale: pxScale) else {
            return false
        }

        let safeSegments = max(1, segments)
        let regenW = rect.width * regenShare
        let outX0 = regenW + 3.0
        let gap = 3.0
        let blockW = dMax(2.0, (rect.width - outX0 - gap * toDouble(safeSegments - 1)) / toDouble(safeSegments))
        let totalOutSpan = outX0 + toDouble(safeSegments) * blockW + toDouble(safeSegments - 1) * gap
        guard totalOutSpan <= rect.width + 1.0 else {
            return false
        }
        let lit = reading.isOutput ? iMin(safeSegments, iMax(1, ceilInt(reading.outputFrac * toDouble(safeSegments)))) : 0
        let holdIdx = reading.holdFrac > 0.01 ? iMin(safeSegments - 1, ceilInt(reading.holdFrac * toDouble(safeSegments)) - 1) : -1

        let key = DashVectorRenderCache.PowerBarKey(
            wTenths: Int((rect.width * 10.0).rounded()),
            hTenths: Int((rect.height * 10.0).rounded()),
            segments: safeSegments,
            dark: dark,
            regenShareMilli: Int((regenShare * 1000.0).rounded()),
            skewTenths: Int((skew * 10.0).rounded()),
            isOutput: reading.isOutput,
            hasRegenBar: reading.regenFrac > 0.01,
            lit: lit,
            holdIdx: holdIdx,
            outputFracHalfPct: Int((reading.outputFrac * 200.0).rounded()),
            regenFracHalfPct: Int((reading.regenFrac * 200.0).rounded()),
            flashPct: Int((reading.flash * 100.0).rounded()),
            pxScaleMilli: Int((pxScale * 1000.0).rounded()),
            shadowScaleTenths: Int((shadowScale * 10.0).rounded()),
            subPxX64: phase.subKeyX,
            subPxY64: phase.subKeyY
        )

        if let hit = cache.lookupPowerBar(key) {
            blitPixelAlignedImage(hit.image, phase: phase, originPxX: hit.originPxX, originPxY: hit.originPxY)
            return true
        }

        let shadowPadLogical: Double
        if dark && lit > 0 {
            let blurPx = scaledShadowBlur(CGFloat(4.0 + 10.0 * reading.outputFrac))
            shadowPadLogical = ceil(max(20.0, abs(skew) + Double((blurPx * 2.0 + 4.0) / pxScale)))
        } else {
            shadowPadLogical = ceil(max(6.0, abs(skew) + 4.0))
        }

        let originPxX = Int(floor(phase.subPxX + CGFloat(-shadowPadLogical) * pxScale))
        let endPxX = Int(ceil(phase.subPxX + CGFloat(rect.width + shadowPadLogical) * pxScale))
        let originPxY = Int(floor(phase.subPxY + CGFloat(-shadowPadLogical) * pxScale))
        let endPxY = Int(ceil(phase.subPxY + CGFloat(rect.height + shadowPadLogical) * pxScale))
        let pixelW = endPxX - originPxX
        let pixelH = endPxY - originPxY
        guard pixelW > 0, pixelH > 0, pixelW <= 1600, pixelH <= 512,
              let offCtx = makeOffscreenYDownContext(pixelW: pixelW, pixelH: pixelH, pxScale: pxScale) else {
            return false
        }

        let subScreen = CanvasScreenProfile(
            id: screen.id,
            displayName: screen.displayName,
            width: Double(pixelW) / Double(pxScale),
            height: Double(pixelH) / Double(pxScale),
            physicalInches: screen.physicalInches,
            backingScale: Double(pxScale)
        )
        let subCanvas = CoreGraphicsDashCanvas(
            ctx: offCtx,
            screen: subScreen,
            colorSpace: colorSpace,
            fontCache: fontCache,
            spriteCache: spriteCache,
            vectorCache: nil,
            shadowScale: shadowScale
        )
        let offRectX = Double((phase.subPxX - CGFloat(originPxX)) / pxScale)
        let offRectY = Double((phase.subPxY - CGFloat(originPxY)) / pxScale)
        drawPowerBarVector(
            canvas: subCanvas,
            rect: DashRect(x: offRectX, y: offRectY, width: rect.width, height: rect.height),
            segments: safeSegments,
            reading: reading,
            dark: dark,
            regenShare: regenShare,
            skew: skew
        )
        guard let image = offCtx.makeImage() else { return false }

        let entry = DashVectorRenderCache.BitmapEntry(
            image: image,
            originPxX: originPxX,
            originPxY: originPxY,
            bytes: max(image.bytesPerRow * image.height, pixelW * pixelH * 4),
            lastTick: 0
        )
        cache.storePowerBar(key, entry: entry)
        blitPixelAlignedImage(entry.image, phase: phase, originPxX: entry.originPxX, originPxY: entry.originPxY)
        return true
    }

    public func tryDrawCachedChromeBezel(
        cx: Double,
        cy: Double,
        radius: Double,
        outerWidth: Double,
        withTopBloom: Bool,
        alpha: Double
    ) -> Bool {
        guard let cache = vectorCache,
              cx.isFinite, cy.isFinite, abs(cx) <= 100_000.0, abs(cy) <= 100_000.0,
              radius.isFinite, radius > 4.0, radius <= 2000.0,
              outerWidth.isFinite, outerWidth >= 0.0, outerWidth <= 200.0,
              alpha.isFinite, alpha > 0.004,
              let pxScale = alignedUniformPixelScale(),
              let phase = pixelAnchorPhase(logicalX: CGFloat(cx), logicalY: CGFloat(cy), pxScale: pxScale) else {
            return false
        }

        let lw = dMax(1.4, outerWidth)
        let halfExtent = ceil(radius + lw * (withTopBloom ? 4.4 : 1.3) + 2.0)
        let originPxX = Int(floor(phase.subPxX - CGFloat(halfExtent) * pxScale))
        let endPxX = Int(ceil(phase.subPxX + CGFloat(halfExtent) * pxScale))
        let originPxY = Int(floor(phase.subPxY - CGFloat(halfExtent) * pxScale))
        let endPxY = Int(ceil(phase.subPxY + CGFloat(halfExtent) * pxScale))
        let pixelW = endPxX - originPxX
        let pixelH = endPxY - originPxY
        guard pixelW > 8, pixelH > 8, pixelW <= 1400, pixelH <= 1400 else { return false }

        let key = DashVectorRenderCache.ChromeBezelKey(
            radiusTenths: Int((radius * 10.0).rounded()),
            outerWidthTenths: Int((lw * 10.0).rounded()),
            withTopBloom: withTopBloom,
            alphaMilli: Int((dClamp(alpha, 0.0, 1.0) * 1000.0).rounded()),
            pxScaleMilli: Int((pxScale * 1000.0).rounded()),
            subPxX64: phase.subKeyX,
            subPxY64: phase.subKeyY
        )
        if let hit = cache.lookupChromeBezel(key) {
            blitPixelAlignedImage(hit.image, phase: phase, originPxX: hit.originPxX, originPxY: hit.originPxY)
            return true
        }

        guard let offCtx = makeOffscreenYDownContext(pixelW: pixelW, pixelH: pixelH, pxScale: pxScale) else {
            return false
        }
        let subScreen = CanvasScreenProfile(
            id: screen.id,
            displayName: screen.displayName,
            width: Double(pixelW) / Double(pxScale),
            height: Double(pixelH) / Double(pxScale),
            physicalInches: screen.physicalInches,
            backingScale: Double(pxScale)
        )
        let subCanvas = CoreGraphicsDashCanvas(
            ctx: offCtx,
            screen: subScreen,
            colorSpace: colorSpace,
            fontCache: fontCache,
            spriteCache: spriteCache,
            vectorCache: nil,
            shadowScale: shadowScale
        )
        let offCx = Double((phase.subPxX - CGFloat(originPxX)) / pxScale)
        let offCy = Double((phase.subPxY - CGFloat(originPxY)) / pxScale)
        ThemeClusterHelpers.drawMachinedChromeBezelVector(
            canvas: subCanvas,
            cx: offCx,
            cy: offCy,
            radius: radius,
            outerWidth: lw,
            withTopBloom: withTopBloom,
            alpha: alpha
        )
        guard let image = offCtx.makeImage() else { return false }

        let entry = DashVectorRenderCache.BitmapEntry(
            image: image,
            originPxX: originPxX,
            originPxY: originPxY,
            bytes: max(image.bytesPerRow * image.height, pixelW * pixelH * 4),
            lastTick: 0
        )
        cache.storeChromeBezel(key, entry: entry)
        blitPixelAlignedImage(entry.image, phase: phase, originPxX: entry.originPxX, originPxY: entry.originPxY)
        return true
    }

    /// Caches an arbitrary transparent static layer centered at `(cx, cy)` (e.g. speedometer tick
    /// rings and scale numerals) at exact target pixel scale. Falls back to direct drawing when
    /// `vectorCache == nil` or transform is non-uniform/rotated.
    internal func drawCachedTransparentSprite(
        cacheKey: String,
        cx: Double,
        cy: Double,
        halfExtent: Double,
        draw: (DashCanvas, Double, Double) -> Void
    ) {
        guard let cache = vectorCache,
              cx.isFinite, cy.isFinite, abs(cx) <= 100_000.0, abs(cy) <= 100_000.0,
              halfExtent.isFinite, halfExtent > 4.0, halfExtent <= 2000.0,
              let pxScale = alignedUniformPixelScale(),
              let phase = pixelAnchorPhase(logicalX: CGFloat(cx), logicalY: CGFloat(cy), pxScale: pxScale) else {
            draw(self, cx, cy)
            return
        }

        let safeExtent = ceil(halfExtent)
        let originPxX = Int(floor(phase.subPxX - CGFloat(safeExtent) * pxScale))
        let endPxX = Int(ceil(phase.subPxX + CGFloat(safeExtent) * pxScale))
        let originPxY = Int(floor(phase.subPxY - CGFloat(safeExtent) * pxScale))
        let endPxY = Int(ceil(phase.subPxY + CGFloat(safeExtent) * pxScale))
        let pixelW = endPxX - originPxX
        let pixelH = endPxY - originPxY
        guard pixelW > 8, pixelH > 8, pixelW <= 1400, pixelH <= 1400 else {
            draw(self, cx, cy)
            return
        }

        let key = DashVectorRenderCache.StaticSpriteKey(
            tag: cacheKey,
            design: currentFontDesign,
            halfExtentInt: Int(safeExtent),
            pxScaleMilli: Int((pxScale * 1000.0).rounded()),
            shadowScaleTenths: Int((shadowScale * 10.0).rounded()),
            subPxX64: phase.subKeyX,
            subPxY64: phase.subKeyY
        )
        if let hit = cache.lookupStaticSprite(key) {
            blitPixelAlignedImage(hit.image, phase: phase, originPxX: hit.originPxX, originPxY: hit.originPxY)
            return
        }

        guard let offCtx = makeOffscreenYDownContext(pixelW: pixelW, pixelH: pixelH, pxScale: pxScale) else {
            draw(self, cx, cy)
            return
        }
        let subScreen = CanvasScreenProfile(
            id: screen.id,
            displayName: screen.displayName,
            width: Double(pixelW) / Double(pxScale),
            height: Double(pixelH) / Double(pxScale),
            physicalInches: screen.physicalInches,
            backingScale: Double(pxScale)
        )
        let subCanvas = CoreGraphicsDashCanvas(
            ctx: offCtx,
            screen: subScreen,
            colorSpace: colorSpace,
            fontCache: fontCache,
            spriteCache: spriteCache,
            vectorCache: nil,
            shadowScale: shadowScale
        )
        subCanvas.setFontDesign(design: currentFontDesign)
        let offCx = Double((phase.subPxX - CGFloat(originPxX)) / pxScale)
        let offCy = Double((phase.subPxY - CGFloat(originPxY)) / pxScale)
        draw(subCanvas, offCx, offCy)
        guard let image = offCtx.makeImage() else {
            draw(self, cx, cy)
            return
        }

        let entry = DashVectorRenderCache.BitmapEntry(
            image: image,
            originPxX: originPxX,
            originPxY: originPxY,
            bytes: max(image.bytesPerRow * image.height, pixelW * pixelH * 4),
            lastTick: 0
        )
        cache.storeStaticSprite(key, entry: entry)
        blitPixelAlignedImage(entry.image, phase: phase, originPxX: entry.originPxX, originPxY: entry.originPxY)
    }

    // MARK: - Gradient Text & Offscreen Bitmap Helpers

    private struct PixelAnchorPhase {
        let intDevX: CGFloat
        let intDevYUp: CGFloat
        let subPxX: CGFloat
        let subPxY: CGFloat
        let subKeyX: Int
        let subKeyY: Int
        let pxScale: CGFloat
    }

    private func alignedUniformPixelScale() -> CGFloat? {
        guard !hasActiveShadow else { return nil }
        let ctm = ctx.ctm
        guard abs(ctm.b) < 1e-4, abs(ctm.c) < 1e-4, ctm.a > 0, ctm.d < 0 else { return nil }
        let sx = ctm.a
        let sy = -ctm.d
        guard sx.isFinite, sy.isFinite, sx >= 0.25, sx <= 4.0, abs(sx - sy) < 1e-4 else { return nil }
        return sx
    }

    private func pixelAnchorPhase(logicalX: CGFloat, logicalY: CGFloat, pxScale: CGFloat) -> PixelAnchorPhase? {
        let ctm = ctx.ctm
        let devX = pxScale * logicalX + ctm.tx
        let devYUp = ctm.ty - pxScale * logicalY
        guard devX.isFinite, devYUp.isFinite, abs(devX) <= 1_000_000.0, abs(devYUp) <= 1_000_000.0 else {
            return nil
        }
        var intDevX = floor(devX)
        var subPxX = devX - intDevX
        var subKeyX = Int((subPxX * 64.0).rounded())
        if subKeyX >= 64 {
            intDevX += 1.0
            subPxX = 0.0
            subKeyX = 0
        }

        var intDevYUp = ceil(devYUp)
        var subPxY = intDevYUp - devYUp
        var subKeyY = Int((subPxY * 64.0).rounded())
        if subKeyY >= 64 {
            intDevYUp -= 1.0
            subPxY = 0.0
            subKeyY = 0
        }

        return PixelAnchorPhase(
            intDevX: intDevX,
            intDevYUp: intDevYUp,
            subPxX: subPxX,
            subPxY: subPxY,
            subKeyX: subKeyX,
            subKeyY: subKeyY,
            pxScale: pxScale
        )
    }

    private func makeOffscreenYDownContext(pixelW: Int, pixelH: Int, pxScale: CGFloat) -> CGContext? {
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let offCtx = CGContext(
            data: nil,
            width: pixelW,
            height: pixelH,
            bitsPerComponent: 8,
            bytesPerRow: pixelW * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else { return nil }
        offCtx.translateBy(x: 0, y: CGFloat(pixelH))
        offCtx.scaleBy(x: pxScale, y: -pxScale)
        offCtx.setAllowsAntialiasing(true)
        offCtx.setShouldAntialias(true)
        offCtx.setAllowsFontSmoothing(true)
        offCtx.setShouldSmoothFonts(true)
        return offCtx
    }

    private func blitPixelAlignedImage(
        _ image: CGImage,
        phase: PixelAnchorPhase,
        originPxX: Int,
        originPxY: Int
    ) {
        let destDevX = phase.intDevX + CGFloat(originPxX)
        let destDevYUpTop = phase.intDevYUp - CGFloat(originPxY)
        let w = CGFloat(image.width)
        let h = CGFloat(image.height)
        let inv = ctx.ctm.inverted()
        ctx.saveGState()
        ctx.concatenate(inv)
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: destDevX, y: destDevYUpTop - h, width: w, height: h))
        ctx.restoreGState()
    }

    private func buildGlyphOutlinePath(line: CTLine, x0: CGFloat, baseline: CGFloat, safeSkew: CGFloat) -> CGMutablePath {
        let glyphPath = CGMutablePath()
        let rawRuns = CTLineGetGlyphRuns(line)
        let runCount = CFArrayGetCount(rawRuns)
        for rIdx in 0..<runCount {
            guard let ptr = CFArrayGetValueAtIndex(rawRuns, rIdx) else { continue }
            let run = Unmanaged<CTRun>.fromOpaque(ptr).takeUnretainedValue()
            let count = CTRunGetGlyphCount(run)
            guard count > 0 else { continue }
            let runAttrs = CTRunGetAttributes(run)
            guard let fontPtr = CFDictionaryGetValue(
                runAttrs,
                Unmanaged.passUnretained(kCTFontAttributeName).toOpaque()
            ) else { continue }
            let cfFont = Unmanaged<AnyObject>.fromOpaque(fontPtr).takeUnretainedValue()
            guard CFGetTypeID(cfFont) == CTFontGetTypeID() else { continue }
            let runFont = Unmanaged<CTFont>.fromOpaque(fontPtr).takeUnretainedValue()

            var glyphs = [CGGlyph](repeating: 0, count: count)
            var positions = [CGPoint](repeating: .zero, count: count)
            CTRunGetGlyphs(run, CFRange(location: 0, length: count), &glyphs)
            CTRunGetPositions(run, CFRange(location: 0, length: count), &positions)
            for i in 0..<count {
                var t = CGAffineTransform(
                    a: 1, b: 0, c: safeSkew, d: -1,
                    tx: x0 + positions[i].x,
                    ty: baseline - positions[i].y
                )
                if let gp = CTFontCreatePathForGlyph(runFont, glyphs[i], &t) {
                    glyphPath.addPath(gp)
                }
            }
        }
        return glyphPath
    }

    private func renderGradientTextBitmap(
        text: String,
        size: Double,
        colors: [DashColor],
        glowColor: DashColor,
        safeSkew: CGFloat,
        align: DashTextAlign,
        safeKern: Double,
        horizontal: Bool,
        phase: PixelAnchorPhase,
        blurPx: CGFloat
    ) -> DashVectorRenderCache.GradientTextEntry? {
        let font = fontCache.font(size: CGFloat(size), weight: .heavy, monoDigits: true, design: currentFontDesign)
        let fallbackColor = colors.last ?? rgba(255.0, 255.0, 255.0)
        var attrs: [CFString: Any] = [
            kCTFontAttributeName: font,
            kCTForegroundColorAttributeName: cgColor(fallbackColor)
        ]
        if safeKern != 0.0 {
            attrs[kCTKernAttributeName] = safeKern as CFNumber
        }
        guard let attrStr = CFAttributedStringCreate(kCFAllocatorDefault, text as CFString, attrs as CFDictionary) else {
            return nil
        }
        let line = CTLineCreateWithAttributedString(attrStr)
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        var leading: CGFloat = 0
        var width = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))
        if safeKern != 0.0 {
            width -= CGFloat(safeKern)
        }
        let cap = CTFontGetCapHeight(font)

        let offsetX: CGFloat
        switch align {
        case .left:   offsetX = 0
        case .center: offsetX = -width * 0.5
        case .right:  offsetX = -width
        }
        let offsetY = cap * 0.5

        let measurePath = buildGlyphOutlinePath(line: line, x0: 0, baseline: 0, safeSkew: safeSkew)
        let skewPad = abs(safeSkew) * max(ascent, descent)
        var unionRect = CGRect(
            x: -skewPad,
            y: -ascent,
            width: max(1, width) + skewPad * 2.0,
            height: max(1, ascent + descent)
        )
        if !measurePath.isEmpty {
            let gBox = measurePath.boundingBoxOfPath
            if !gBox.isNull && !gBox.isInfinite {
                unionRect = unionRect.union(gBox)
            }
        }

        let pxScale = phase.pxScale
        let padLogical: CGFloat = blurPx > 0 ? ((blurPx * 2.0 + 4.0) / pxScale) : (4.0 / pxScale)
        let originPxX = Int(floor(phase.subPxX + (offsetX + unionRect.minX - padLogical) * pxScale))
        let endPxX = Int(ceil(phase.subPxX + (offsetX + unionRect.maxX + padLogical) * pxScale))
        let originPxY = Int(floor(phase.subPxY + (offsetY + unionRect.minY - padLogical) * pxScale))
        let endPxY = Int(ceil(phase.subPxY + (offsetY + unionRect.maxY + padLogical) * pxScale))
        let pixelW = endPxX - originPxX
        let pixelH = endPxY - originPxY
        guard pixelW > 0, pixelH > 0, pixelW <= 1600, pixelH <= 640,
              let offCtx = makeOffscreenYDownContext(pixelW: pixelW, pixelH: pixelH, pxScale: pxScale) else {
            return nil
        }

        let offX0 = (phase.subPxX - CGFloat(originPxX)) / pxScale + offsetX
        let offBaseline = (phase.subPxY - CGFloat(originPxY)) / pxScale + offsetY
        renderGradientTextPasses(
            into: offCtx,
            line: line,
            width: width,
            cap: cap,
            x0: offX0,
            baseline: offBaseline,
            colors: colors,
            glowColor: glowColor,
            safeSkew: safeSkew,
            horizontal: horizontal,
            blurPx: blurPx
        )

        guard let image = offCtx.makeImage() else { return nil }
        return DashVectorRenderCache.GradientTextEntry(
            image: image,
            originPxX: originPxX,
            originPxY: originPxY,
            bytes: max(image.bytesPerRow * image.height, pixelW * pixelH * 4),
            lastTick: 0
        )
    }

    private func drawGradientTextDirect(
        into targetCtx: CGContext,
        text: String,
        x: CGFloat,
        y: CGFloat,
        size: Double,
        colors: [DashColor],
        glowColor: DashColor,
        safeSkew: CGFloat,
        align: DashTextAlign,
        safeKern: Double,
        horizontal: Bool,
        blurPx: CGFloat
    ) {
        let font = fontCache.font(size: CGFloat(size), weight: .heavy, monoDigits: true, design: currentFontDesign)
        let fallbackColor = colors.last ?? rgba(255.0, 255.0, 255.0)
        var attrs: [CFString: Any] = [
            kCTFontAttributeName: font,
            kCTForegroundColorAttributeName: cgColor(fallbackColor)
        ]
        if safeKern != 0.0 {
            attrs[kCTKernAttributeName] = safeKern as CFNumber
        }
        guard let attrStr = CFAttributedStringCreate(kCFAllocatorDefault, text as CFString, attrs as CFDictionary) else { return }
        let line = CTLineCreateWithAttributedString(attrStr)
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        var leading: CGFloat = 0
        var width = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))
        if safeKern != 0.0 {
            width -= CGFloat(safeKern)
        }
        let cap = CTFontGetCapHeight(font)

        let x0: CGFloat
        switch align {
        case .left:   x0 = x
        case .center: x0 = x - width * 0.5
        case .right:  x0 = x - width
        }
        let baseline = y + cap * 0.5
        renderGradientTextPasses(
            into: targetCtx,
            line: line,
            width: width,
            cap: cap,
            x0: x0,
            baseline: baseline,
            colors: colors,
            glowColor: glowColor,
            safeSkew: safeSkew,
            horizontal: horizontal,
            blurPx: blurPx
        )
    }

    private func renderGradientTextPasses(
        into targetCtx: CGContext,
        line: CTLine,
        width: CGFloat,
        cap: CGFloat,
        x0: CGFloat,
        baseline: CGFloat,
        colors: [DashColor],
        glowColor: DashColor,
        safeSkew: CGFloat,
        horizontal: Bool,
        blurPx: CGFloat
    ) {
        let matrix = CGAffineTransform(a: 1, b: 0, c: safeSkew, d: -1, tx: 0, ty: 0)

        // Pass 1: Exact glow halo (preserves destination font smoothing state for 100% visual fidelity with direct rendering)
        targetCtx.saveGState()
        if glowColor.a > 0.001 {
            targetCtx.setShadow(offset: .zero, blur: blurPx, color: cgColor(glowColor))
        }
        targetCtx.textMatrix = matrix
        targetCtx.textPosition = CGPoint(x: x0, y: baseline)
        CTLineDraw(line, targetCtx)
        targetCtx.restoreGState()

        guard colors.count >= 2 else { return }
        let cgColors = colors.map { cgColor($0) } as CFArray
        guard let grad = CGGradient(colorsSpace: colorSpace, colors: cgColors, locations: nil) else { return }

        // Pass 2: Glyph outline path clip + linear gradient fill
        let glyphPath = buildGlyphOutlinePath(line: line, x0: x0, baseline: baseline, safeSkew: safeSkew)
        guard !glyphPath.isEmpty else { return }

        targetCtx.saveGState()
        targetCtx.addPath(glyphPath)
        targetCtx.clip()
        let start = horizontal ? CGPoint(x: x0, y: baseline) : CGPoint(x: x0, y: baseline - cap)
        let end = horizontal ? CGPoint(x: x0 + width, y: baseline) : CGPoint(x: x0, y: baseline)
        targetCtx.drawLinearGradient(grad, start: start, end: end, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        targetCtx.restoreGState()
    }

    // MARK: - Conversions

    private func cgColor(_ c: DashColor) -> CGColor {
        let r = CGFloat(dClamp(c.r / 255.0, 0.0, 1.0))
        let g = CGFloat(dClamp(c.g / 255.0, 0.0, 1.0))
        let b = CGFloat(dClamp(c.b / 255.0, 0.0, 1.0))
        let a = CGFloat(dClamp(c.a, 0.0, 1.0))
        return CGColor(srgbRed: r, green: g, blue: b, alpha: a)
    }

    private func cgRect(_ r: DashRect) -> CGRect {
        let x = r.x.isFinite ? r.x : 0.0
        let y = r.y.isFinite ? r.y : 0.0
        let w = r.width.isFinite ? max(0.0, r.width) : 0.0
        let h = r.height.isFinite ? max(0.0, r.height) : 0.0
        return CGRect(x: x, y: y, width: w, height: h)
    }

    private func cgCap(_ cap: DashLineCap) -> CGLineCap {
        switch cap {
        case .butt: return .butt
        case .round: return .round
        case .square: return .square
        }
    }

    private func cgJoin(_ join: DashLineJoin) -> CGLineJoin {
        switch join {
        case .miter: return .miter
        case .round: return .round
        case .bevel: return .bevel
        }
    }

    private func safeCornerRadius(_ radius: Double, for rect: CGRect) -> CGFloat {
        let minDim = min(rect.width, rect.height)
        guard minDim > 0, radius.isFinite, radius > 0 else { return 0 }
        let clamped = min(CGFloat(radius), minDim * 0.5)
        return (clamped * 2.0 > minDim) ? max(0, clamped.nextDown) : clamped
    }

    private func cgPath(_ path: DashPath) -> CGPath {
        let out = CGMutablePath()
        for op in path.ops {
            switch op {
            case .moveTo(let x, let y):
                guard x.isFinite, y.isFinite else { continue }
                out.move(to: CGPoint(x: x, y: y))
            case .lineTo(let x, let y):
                guard x.isFinite, y.isFinite else { continue }
                out.addLine(to: CGPoint(x: x, y: y))
            case .quadTo(let cpx, let cpy, let x, let y):
                guard cpx.isFinite, cpy.isFinite, x.isFinite, y.isFinite else { continue }
                out.addQuadCurve(to: CGPoint(x: x, y: y), control: CGPoint(x: cpx, y: cpy))
            case .addRect(let rect):
                let r = cgRect(rect)
                guard r.width > 0, r.height > 0 else { continue }
                out.addRect(r)
            case .addRoundedRect(let rect, let radius):
                let r = cgRect(rect)
                guard r.width > 0, r.height > 0 else { continue }
                let cr = safeCornerRadius(radius, for: r)
                if cr > 0 {
                    out.addRoundedRect(in: r, cornerWidth: cr, cornerHeight: cr)
                } else {
                    out.addRect(r)
                }
            case .close:
                out.closeSubpath()
            }
        }
        return out
    }
}
