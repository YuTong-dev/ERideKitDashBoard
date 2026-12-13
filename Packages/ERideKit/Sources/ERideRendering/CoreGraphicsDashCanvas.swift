import CoreGraphics
import CoreText
import ERideDomain
import Foundation

/// Pure CoreGraphics + CoreText `DashCanvas` backend (zero UIKit/AppKit dependency).
/// Converts `DashColor` RGB channels from `0...255` to sRGB `0...1` and scales shadows for HiDPI parity.
public final class CoreGraphicsDashCanvas: DashCanvas {
    public var screen: CanvasScreenProfile
    private let ctx: CGContext
    private let colorSpace: CGColorSpace
    private let fontCache: DashFontCache
    private let spriteCache: DashSpriteCache
    private let shadowScale: CGFloat
    private let customWallpaperImage: CGImage?
    private let customWallpaperConfig: CustomWallpaperConfig?
    private var currentFontDesign: DashFontDesign = .standard
    private var fontDesignStack: [DashFontDesign] = []

    public init(
        ctx: CGContext,
        screen: CanvasScreenProfile,
        colorSpace: CGColorSpace = CGColorSpaceCreateDeviceRGB(),
        fontCache: DashFontCache = .shared,
        spriteCache: DashSpriteCache = DashSpriteCache(),
        shadowScale: CGFloat = 1.0,
        customWallpaperImage: CGImage? = nil,
        customWallpaperConfig: CustomWallpaperConfig? = nil
    ) {
        self.ctx = ctx
        self.screen = screen
        self.colorSpace = colorSpace
        self.fontCache = fontCache
        self.spriteCache = spriteCache
        self.shadowScale = max(1.0, shadowScale.isFinite ? shadowScale : 1.0)
        self.customWallpaperImage = customWallpaperImage
        self.customWallpaperConfig = customWallpaperConfig
    }

    public var hasCustomWallpaper: Bool {
        customWallpaperImage != nil && customWallpaperConfig != nil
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
    }

    public func restore() {
        ctx.restoreGState()
        if let prev = fontDesignStack.popLast() {
            currentFontDesign = prev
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
        ctx.clip(to: CGRect(x: sp.leftInset, y: sp.topInset, width: safeW, height: safeH))

        let fullCanvas = CGRect(x: 0, y: 0, width: sp.width, height: sp.height)
        func subtractRect(_ r: DashRect) {
            let clamped = cgRect(r).intersection(fullCanvas)
            guard !clamped.isNull, clamped.width > 0, clamped.height > 0 else { return }
            let p = CGMutablePath()
            p.addRect(fullCanvas)
            p.addRect(clamped)
            ctx.addPath(p)
            ctx.clip(using: .evenOdd)
        }

        if let fk = sp.floatingKeepout {
            subtractRect(fk)
        }
        for extra in sp.extraKeepouts {
            subtractRect(extra)
        }
    }

    private func scaledShadowBlur(_ logicalBlur: CGFloat) -> CGFloat {
        let safe = logicalBlur.isFinite ? max(0, logicalBlur) : 0
        return min(42.0, safe * shadowScale)
    }

    public func setShadow(blur: Double, color: DashColor) {
        ctx.setShadow(offset: .zero, blur: scaledShadowBlur(CGFloat(blur)), color: cgColor(color))
    }

    public func clearShadow() {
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
        let font = fontCache.font(size: CGFloat(size), weight: .heavy, monoDigits: true, design: currentFontDesign)
        let fallbackColor = colors.last ?? rgba(255.0, 255.0, 255.0)
        var attrs: [CFString: Any] = [
            kCTFontAttributeName: font,
            kCTForegroundColorAttributeName: cgColor(fallbackColor)
        ]
        if kern.isFinite && kern != 0.0 {
            attrs[kCTKernAttributeName] = kern as CFNumber
        }
        guard let attrStr = CFAttributedStringCreate(kCFAllocatorDefault, text as CFString, attrs as CFDictionary) else { return }
        let line = CTLineCreateWithAttributedString(attrStr)
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        var leading: CGFloat = 0
        var width = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))
        if kern.isFinite && kern != 0.0 {
            width -= CGFloat(kern)
        }
        let cap = CTFontGetCapHeight(font)
        let safeSkew = skew.isFinite ? CGFloat(skew) : 0

        let x0: CGFloat
        switch align {
        case .left:   x0 = CGFloat(x)
        case .center: x0 = CGFloat(x) - width * 0.5
        case .right:  x0 = CGFloat(x) - width
        }
        let baseline = CGFloat(y) + cap * 0.5
        let matrix = CGAffineTransform(a: 1, b: 0, c: safeSkew, d: -1, tx: 0, ty: 0)

        // Pass 1: Glow halo
        ctx.saveGState()
        if glowColor.a > 0.001 {
            ctx.setShadow(offset: .zero, blur: scaledShadowBlur(size > 60.0 ? 26 : 12), color: cgColor(glowColor))
        }
        ctx.textMatrix = matrix
        ctx.textPosition = CGPoint(x: x0, y: baseline)
        CTLineDraw(line, ctx)
        ctx.restoreGState()

        guard colors.count >= 2 else { return }
        let cgColors = colors.map { cgColor($0) } as CFArray
        guard let grad = CGGradient(colorsSpace: colorSpace, colors: cgColors, locations: nil) else { return }

        // Pass 2: Glyph outline path clip + linear gradient fill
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
        guard !glyphPath.isEmpty else { return }

        ctx.saveGState()
        ctx.addPath(glyphPath)
        ctx.clip()
        let start = horizontal ? CGPoint(x: x0, y: baseline) : CGPoint(x: x0, y: baseline - cap)
        let end = horizontal ? CGPoint(x: x0 + width, y: baseline) : CGPoint(x: x0, y: baseline)
        ctx.drawLinearGradient(grad, start: start, end: end, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        ctx.restoreGState()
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
              cx.isFinite, cy.isFinite,
              let img = spriteCache.loadImage(named: name) else { return }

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
        let sx = scaleX.isFinite ? scaleX : 1.0
        let sy = scaleY.isFinite ? scaleY : 1.0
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
