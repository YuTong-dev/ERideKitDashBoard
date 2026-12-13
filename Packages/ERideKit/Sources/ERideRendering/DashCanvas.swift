import ERideDomain
import Foundation

// MARK: - Platform-Agnostic DashCanvas Primitives

public let DASH_WIDTH: Double = 848.0
public let DASH_HEIGHT: Double = 480.0
public let DASH_PI: Double = 3.141592653589793

/// RGBA color where `r`, `g`, `b` are in `0.0...255.0` and `a` is in `0.0...1.0`.
public struct DashColor: Equatable, Hashable, Sendable {
    public let r: Double
    public let g: Double
    public let b: Double
    public let a: Double

    public init(r: Double, g: Double, b: Double, a: Double = 1.0) {
        self.r = r
        self.g = g
        self.b = b
        self.a = a
    }
}

public struct DashPoint: Equatable, Hashable, Sendable {
    public let x: Double
    public let y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }
}

public struct DashRect: Equatable, Hashable, Sendable {
    public let x: Double
    public let y: Double
    public let width: Double
    public let height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public var minX: Double { x }
    public var minY: Double { y }
    public var maxX: Double { x + width }
    public var maxY: Double { y + height }
    public var midX: Double { x + width * 0.5 }
    public var midY: Double { y + height * 0.5 }

    public func insetBy(dx: Double, dy: Double) -> DashRect {
        DashRect(x: x + dx, y: y + dy, width: width - dx * 2.0, height: height - dy * 2.0)
    }
}

/// 5-case floating keepout anchor used by the responsive layout solver and theme scripts.
public enum CanvasKeepoutAnchor: String, Equatable, Hashable, Sendable {
    case none
    case topRight
    case topLeft
    case bottomRight
    case bottomLeft

    public init(domainAnchor: KeepoutAnchor?) {
        switch domainAnchor {
        case .topRight: self = .topRight
        case .topLeft: self = .topLeft
        case .bottomRight: self = .bottomRight
        case .bottomLeft: self = .bottomLeft
        default: self = .none
        }
    }
}

/// Double-precision screen topology projection passed to `DashCanvas` renderers.
public struct CanvasScreenProfile: Equatable, Hashable, Sendable {
    public let id: String
    public let displayName: String
    public let width: Double
    public let height: Double
    public let physicalInches: Double
    public let topInset: Double
    public let bottomInset: Double
    public let leftInset: Double
    public let rightInset: Double
    public let floatingAnchor: CanvasKeepoutAnchor
    public let floatingKeepout: DashRect?
    public let extraKeepouts: [DashRect]
    public let backingScale: Double
    public let viewportCrop: ViewportCropSpec?

    public var normalizedBackingScale: Double {
        (backingScale.isFinite && backingScale > 0.0) ? min(3.0, max(1.0, backingScale)) : 1.0
    }

    public var backingPixelWidth: Int {
        max(64, Int(((width * normalizedBackingScale) / 2.0).rounded()) * 2)
    }

    public var backingPixelHeight: Int {
        max(64, Int(((height * normalizedBackingScale) / 2.0).rounded()) * 2)
    }

    public init(
        id: String,
        displayName: String,
        width: Double,
        height: Double,
        physicalInches: Double = 5.0,
        topInset: Double = 0.0,
        bottomInset: Double = 0.0,
        leftInset: Double = 0.0,
        rightInset: Double = 0.0,
        floatingAnchor: CanvasKeepoutAnchor = .none,
        floatingKeepout: DashRect? = nil,
        extraKeepouts: [DashRect] = [],
        backingScale: Double = 1.0,
        viewportCrop: ViewportCropSpec? = nil
    ) {
        self.id = id
        self.displayName = displayName
        self.width = max(64.0, width.isFinite ? width : DASH_WIDTH)
        self.height = max(64.0, height.isFinite ? height : DASH_HEIGHT)
        self.physicalInches = (physicalInches.isFinite && physicalInches > 1.0) ? physicalInches : 5.0
        self.topInset = max(0.0, topInset.isFinite ? topInset : 0.0)
        self.bottomInset = max(0.0, bottomInset.isFinite ? bottomInset : 0.0)
        self.leftInset = max(0.0, leftInset.isFinite ? leftInset : 0.0)
        self.rightInset = max(0.0, rightInset.isFinite ? rightInset : 0.0)
        self.floatingAnchor = floatingAnchor
        self.floatingKeepout = floatingKeepout
        self.extraKeepouts = extraKeepouts
        self.backingScale = (backingScale.isFinite && backingScale > 0.0) ? min(3.0, max(1.0, backingScale)) : 1.0
        self.viewportCrop = viewportCrop
    }

    /// Projects a domain `DashScreenProfile` into canvas double-precision geometry,
    /// optionally applying a dialect `screen.id` and `physicalInches` override.
    public init(
        from profile: DashScreenProfile,
        overrideID: String? = nil,
        overridePhysicalInches: Double? = nil,
        overrideViewportCrop: ViewportCropSpec? = nil
    ) {
        let fk: DashRect?
        let anchor: CanvasKeepoutAnchor
        if let zone = profile.floatingKeepout, zone.width > 0.5, zone.height > 0.5 {
            fk = DashRect(x: zone.x, y: zone.y, width: zone.width, height: zone.height)
            anchor = CanvasKeepoutAnchor(domainAnchor: zone.anchor)
        } else {
            fk = nil
            anchor = .none
        }

        var topIn = max(0.0, profile.insets.top)
        var botIn = max(0.0, profile.insets.bottom)
        var leftIn = max(0.0, profile.insets.left)
        var rightIn = max(0.0, profile.insets.right)
        var extras: [DashRect] = []

        for zone in profile.extraKeepouts where zone.width > 0.5 && zone.height > 0.5 {
            switch zone.anchor {
            case .topBar:
                topIn = max(topIn, zone.y + zone.height)
            case .bottomBar:
                botIn = max(botIn, Double(profile.height) - zone.y)
            case .leftEdge:
                leftIn = max(leftIn, zone.x + zone.width)
            case .rightEdge:
                rightIn = max(rightIn, Double(profile.width) - zone.x)
            default:
                extras.append(DashRect(x: zone.x, y: zone.y, width: zone.width, height: zone.height))
            }
        }

        self.init(
            id: overrideID ?? profile.id,
            displayName: profile.displayName,
            width: Double(profile.width),
            height: Double(profile.height),
            physicalInches: overridePhysicalInches ?? profile.physicalInches,
            topInset: topIn,
            bottomInset: botIn,
            leftInset: leftIn,
            rightInset: rightIn,
            floatingAnchor: anchor,
            floatingKeepout: fk,
            extraKeepouts: extras,
            backingScale: profile.normalizedBackingScale,
            viewportCrop: overrideViewportCrop ?? profile.viewportCrop
        )
    }

    public static let standard5Inch = CanvasScreenProfile(from: .standard848x480)
}

public enum DashFontWeight: String, Sendable, Hashable {
    case medium
    case semibold
    case bold
    case heavy
}

public enum DashFontDesign: String, Sendable, Hashable {
    case standard
    case mecha
    case serifOS
}

public enum DashTextAlign: String, Sendable, Hashable {
    case left
    case center
    case right
}

public enum DashLineCap: String, Sendable, Hashable {
    case butt
    case round
    case square
}

public enum DashLineJoin: String, Sendable, Hashable {
    case miter
    case round
    case bevel
}

public enum DashPathOp: Sendable {
    case moveTo(x: Double, y: Double)
    case lineTo(x: Double, y: Double)
    case quadTo(cpx: Double, cpy: Double, x: Double, y: Double)
    case addRect(rect: DashRect)
    case addRoundedRect(rect: DashRect, radius: Double)
    case close
}

public final class DashPath {
    public private(set) var ops: [DashPathOp] = []

    public init() {}

    public func moveTo(_ x: Double, _ y: Double) {
        ops.append(.moveTo(x: x, y: y))
    }

    public func lineTo(_ x: Double, _ y: Double) {
        ops.append(.lineTo(x: x, y: y))
    }

    public func quadTo(_ cpx: Double, _ cpy: Double, _ x: Double, _ y: Double) {
        ops.append(.quadTo(cpx: cpx, cpy: cpy, x: x, y: y))
    }

    public func addRect(_ rect: DashRect) {
        ops.append(.addRect(rect: rect))
    }

    public func addRoundedRect(_ rect: DashRect, _ radius: Double) {
        ops.append(.addRoundedRect(rect: rect, radius: radius))
    }

    public func addPath(_ other: DashPath) {
        ops.append(contentsOf: other.ops)
    }

    public func close() {
        ops.append(.close)
    }
}

/// Platform-agnostic 2D vector canvas protocol shared by built-in reactive themes and hot-loaded themes.
public protocol DashCanvas: AnyObject {
    var screen: CanvasScreenProfile { get set }
    func save()
    func restore()
    func translate(dx: Double, dy: Double)
    func scale(sx: Double, sy: Double)
    func clipRect(rect: DashRect)
    func clipPath(path: DashPath, evenOdd: Bool)
    func clipStrokedPath(path: DashPath, lineWidth: Double, cap: DashLineCap, join: DashLineJoin)
    func clipOutKeepouts()
    func setShadow(blur: Double, color: DashColor)
    func clearShadow()
    func setFontDesign(design: DashFontDesign)
    func fillRect(rect: DashRect, color: DashColor)
    func fillPath(path: DashPath, color: DashColor)
    func strokePath(path: DashPath, color: DashColor, lineWidth: Double, cap: DashLineCap, join: DashLineJoin, dash: [Double]?)
    func fillCircle(cx: Double, cy: Double, radius: Double, color: DashColor)
    func drawLine(x1: Double, y1: Double, x2: Double, y2: Double, color: DashColor, width: Double, cap: DashLineCap)
    func drawArc(cx: Double, cy: Double, radius: Double, startDeg: Double, endDeg: Double, color: DashColor, lineWidth: Double, cap: DashLineCap)
    func drawPill(rect: DashRect, fill: DashColor, stroke: DashColor, radius: Double)
    func drawSolidCard(rect: DashRect, fill: DashColor, stroke: DashColor, radius: Double)
    func drawGlassCard(rect: DashRect)
    func fillLinearGradient(rect: DashRect, x1: Double, y1: Double, x2: Double, y2: Double, colors: [DashColor], locations: [Double]?)
    func drawRadialGlow(cx: Double, cy: Double, radius: Double, innerColor: DashColor, outerColor: DashColor)
    func drawRadialGradient(cx: Double, cy: Double, radius: Double, colors: [DashColor], locations: [Double])
    func drawText(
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
    )
    func drawGradientText(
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
    )
    func drawImage(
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
    )
    var hasCustomWallpaper: Bool { get }
    func drawCustomWallpaper(rect: DashRect)
    func tryDrawCachedPowerBar(
        rect: DashRect,
        segments: Int,
        reading: CanvasPowerReading,
        dark: Bool,
        regenShare: Double,
        skew: Double
    ) -> Bool
    func tryDrawCachedChromeBezel(
        cx: Double,
        cy: Double,
        radius: Double,
        outerWidth: Double,
        withTopBloom: Bool,
        alpha: Double
    ) -> Bool
}

public extension DashCanvas {
    func setFontDesign(design: DashFontDesign) {}

    func clipPath(path: DashPath) {
        clipPath(path: path, evenOdd: false)
    }

    func clipStrokedPath(path: DashPath, lineWidth: Double, cap: DashLineCap = .butt, join: DashLineJoin = .miter) {
        clipStrokedPath(path: path, lineWidth: lineWidth, cap: cap, join: join)
    }

    func strokePath(path: DashPath, color: DashColor, lineWidth: Double, cap: DashLineCap = .butt, join: DashLineJoin = .miter, dash: [Double]? = nil) {
        strokePath(path: path, color: color, lineWidth: lineWidth, cap: cap, join: join, dash: dash)
    }

    func drawLine(x1: Double, y1: Double, x2: Double, y2: Double, color: DashColor, width: Double) {
        drawLine(x1: x1, y1: y1, x2: x2, y2: y2, color: color, width: width, cap: .round)
    }

    func drawSolidCard(rect: DashRect, fill: DashColor, stroke: DashColor) {
        drawSolidCard(rect: rect, fill: fill, stroke: stroke, radius: 14.0)
    }

    func fillLinearGradient(rect: DashRect, x1: Double, y1: Double, x2: Double, y2: Double, colors: [DashColor]) {
        fillLinearGradient(rect: rect, x1: x1, y1: y1, x2: x2, y2: y2, colors: colors, locations: nil)
    }

    func drawText(
        text: String,
        x: Double,
        y: Double,
        size: Double,
        weight: DashFontWeight,
        color: DashColor,
        align: DashTextAlign,
        monoDigits: Bool = false,
        glowColor: DashColor? = nil,
        skew: Double = 0.0,
        kern: Double = 0.0,
        strokeColor: DashColor? = nil,
        strokeWidthPercent: Double = 0.0
    ) {
        drawText(
            text: text, x: x, y: y, size: size, weight: weight, color: color, align: align,
            monoDigits: monoDigits, glowColor: glowColor, skew: skew, kern: kern,
            strokeColor: strokeColor, strokeWidthPercent: strokeWidthPercent
        )
    }

    func drawGradientText(
        text: String,
        x: Double,
        y: Double,
        size: Double,
        colors: [DashColor],
        glowColor: DashColor,
        skew: Double = 0.0,
        align: DashTextAlign = .center,
        kern: Double = 0.0,
        horizontal: Bool = false
    ) {
        drawGradientText(
            text: text, x: x, y: y, size: size, colors: colors, glowColor: glowColor,
            skew: skew, align: align, kern: kern, horizontal: horizontal
        )
    }

    func drawImage(
        name: String,
        cx: Double,
        cy: Double,
        width: Double,
        height: Double,
        anchorX: Double = 0.5,
        anchorY: Double = 0.5,
        rotationDeg: Double = 0.0,
        scaleX: Double = 1.0,
        scaleY: Double = 1.0,
        alpha: Double = 1.0,
        additive: Bool = false
    ) {
        drawImage(
            name: name, cx: cx, cy: cy, width: width, height: height,
            anchorX: anchorX, anchorY: anchorY, rotationDeg: rotationDeg,
            scaleX: scaleX, scaleY: scaleY, alpha: alpha, additive: additive
        )
    }

    var hasCustomWallpaper: Bool { false }
    func drawCustomWallpaper(rect: DashRect) {}
    func tryDrawCachedPowerBar(
        rect: DashRect,
        segments: Int,
        reading: CanvasPowerReading,
        dark: Bool,
        regenShare: Double,
        skew: Double
    ) -> Bool { false }
    func tryDrawCachedChromeBezel(
        cx: Double,
        cy: Double,
        radius: Double,
        outerWidth: Double,
        withTopBloom: Bool,
        alpha: Double
    ) -> Bool { false }
}

/// Zero-allocation no-op `DashCanvas` used for install-time theme smoke validation and dry-runs.
public final class NoOpDashCanvas: DashCanvas {
    public var screen: CanvasScreenProfile
    public var hasCustomWallpaper: Bool = false

    public init(screen: CanvasScreenProfile = .standard5Inch) {
        self.screen = screen
    }

    public func save() {}
    public func restore() {}
    public func translate(dx: Double, dy: Double) {}
    public func scale(sx: Double, sy: Double) {}
    public func clipRect(rect: DashRect) {}
    public func clipPath(path: DashPath, evenOdd: Bool) {}
    public func clipStrokedPath(path: DashPath, lineWidth: Double, cap: DashLineCap, join: DashLineJoin) {}
    public func clipOutKeepouts() {}
    public func setShadow(blur: Double, color: DashColor) {}
    public func clearShadow() {}
    public func setFontDesign(design: DashFontDesign) {}
    public func fillRect(rect: DashRect, color: DashColor) {}
    public func fillPath(path: DashPath, color: DashColor) {}
    public func strokePath(path: DashPath, color: DashColor, lineWidth: Double, cap: DashLineCap, join: DashLineJoin, dash: [Double]?) {}
    public func fillCircle(cx: Double, cy: Double, radius: Double, color: DashColor) {}
    public func drawLine(x1: Double, y1: Double, x2: Double, y2: Double, color: DashColor, width: Double, cap: DashLineCap) {}
    public func drawArc(cx: Double, cy: Double, radius: Double, startDeg: Double, endDeg: Double, color: DashColor, lineWidth: Double, cap: DashLineCap) {}
    public func drawPill(rect: DashRect, fill: DashColor, stroke: DashColor, radius: Double) {}
    public func drawSolidCard(rect: DashRect, fill: DashColor, stroke: DashColor, radius: Double) {}
    public func drawGlassCard(rect: DashRect) {}
    public func fillLinearGradient(rect: DashRect, x1: Double, y1: Double, x2: Double, y2: Double, colors: [DashColor], locations: [Double]?) {}
    public func drawRadialGlow(cx: Double, cy: Double, radius: Double, innerColor: DashColor, outerColor: DashColor) {}
    public func drawRadialGradient(cx: Double, cy: Double, radius: Double, colors: [DashColor], locations: [Double]) {}
    public func drawText(text: String, x: Double, y: Double, size: Double, weight: DashFontWeight, color: DashColor, align: DashTextAlign, monoDigits: Bool, glowColor: DashColor?, skew: Double, kern: Double, strokeColor: DashColor?, strokeWidthPercent: Double) {}
    public func drawGradientText(text: String, x: Double, y: Double, size: Double, colors: [DashColor], glowColor: DashColor, skew: Double, align: DashTextAlign, kern: Double, horizontal: Bool) {}
    public func drawImage(name: String, cx: Double, cy: Double, width: Double, height: Double, anchorX: Double, anchorY: Double, rotationDeg: Double, scaleX: Double, scaleY: Double, alpha: Double, additive: Bool) {}
    public func drawCustomWallpaper(rect: DashRect) {}
}

// MARK: - Cross-Platform Math, Color & Format Helpers

public func rgba(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1.0) -> DashColor {
    DashColor(r: r, g: g, b: b, a: a)
}

public func withAlpha(_ c: DashColor, _ a: Double) -> DashColor {
    DashColor(r: c.r, g: c.g, b: c.b, a: a)
}

public func mixColor(_ a: DashColor, _ b: DashColor, _ k: Double) -> DashColor {
    let t = dClamp(k, 0.0, 1.0)
    return DashColor(
        r: a.r + (b.r - a.r) * t,
        g: a.g + (b.g - a.g) * t,
        b: a.b + (b.b - a.b) * t,
        a: a.a + (b.a - a.a) * t
    )
}

public func lightenColor(_ c: DashColor, _ k: Double) -> DashColor {
    let t = dClamp(k, 0.0, 1.0)
    return DashColor(
        r: c.r + (255.0 - c.r) * t,
        g: c.g + (255.0 - c.g) * t,
        b: c.b + (255.0 - c.b) * t,
        a: c.a
    )
}

public func dMin(_ a: Double, _ b: Double) -> Double {
    let sa = a.isFinite ? a : 0.0
    let sb = b.isFinite ? b : 0.0
    return min(sa, sb)
}

public func dMax(_ a: Double, _ b: Double) -> Double {
    let sa = a.isFinite ? a : 0.0
    let sb = b.isFinite ? b : 0.0
    return max(sa, sb)
}

public func dClamp(_ v: Double, _ lo: Double, _ hi: Double) -> Double {
    let safeLo = lo.isFinite ? lo : 0.0
    let safeHi = hi.isFinite ? max(safeLo, hi) : safeLo
    guard v.isFinite else { return safeLo }
    return min(max(v, safeLo), safeHi)
}

public func dLerp(_ a: Double, _ b: Double, _ t: Double) -> Double {
    let sa = a.isFinite ? a : 0.0
    let sb = b.isFinite ? b : sa
    return sa + (sb - sa) * dClamp(t, 0.0, 1.0)
}

public func smoothstep(_ t: Double) -> Double {
    let u = dClamp(t, 0.0, 1.0)
    return u * u * (3.0 - 2.0 * u)
}

public func lerpPoint(_ a: DashPoint, _ b: DashPoint, _ t: Double) -> DashPoint {
    DashPoint(x: dLerp(a.x, b.x, t), y: dLerp(a.y, b.y, t))
}

public func lerpRect(_ a: DashRect, _ b: DashRect, _ t: Double) -> DashRect {
    DashRect(
        x: dLerp(a.x, b.x, t),
        y: dLerp(a.y, b.y, t),
        width: dLerp(a.width, b.width, t),
        height: dLerp(a.height, b.height, t)
    )
}

public func strLen(_ s: String) -> Int { s.count }
public func iMin(_ a: Int, _ b: Int) -> Int { min(a, b) }
public func iMax(_ a: Int, _ b: Int) -> Int { max(a, b) }
public func iClamp(_ v: Int, _ lo: Int, _ hi: Int) -> Int { min(max(v, lo), hi) }
public func dAbs(_ v: Double) -> Double { v.isFinite ? abs(v) : 0.0 }
public func dSin(_ rad: Double) -> Double { rad.isFinite ? sin(rad) : 0.0 }
public func dCos(_ rad: Double) -> Double { rad.isFinite ? cos(rad) : 1.0 }
public func dExp(_ v: Double) -> Double { v.isFinite ? exp(max(-700.0, min(700.0, v))) : 0.0 }

public func dRem(_ a: Double, _ b: Double) -> Double {
    guard a.isFinite, b.isFinite, b != 0.0 else { return 0.0 }
    return a.truncatingRemainder(dividingBy: b)
}

public func roundInt(_ v: Double) -> Int {
    guard v.isFinite else { return 0 }
    let clamped = max(-999_999_999.0, min(999_999_999.0, v.rounded()))
    return Int(clamped)
}

public func ceilInt(_ v: Double) -> Int {
    guard v.isFinite else { return 0 }
    let clamped = max(-999_999_999.0, min(999_999_999.0, v.rounded(.up)))
    return Int(clamped)
}

public func ceilDouble(_ v: Double) -> Double {
    v.isFinite ? v.rounded(.up) : 0.0
}

public func floorInt(_ v: Double) -> Int {
    guard v.isFinite else { return 0 }
    let clamped = max(-999_999_999.0, min(999_999_999.0, floor(v)))
    return Int(clamped)
}

public func toDouble(_ v: Int) -> Double { Double(v) }

public func toInt(_ v: Double) -> Int {
    guard v.isFinite else { return 0 }
    return Int(max(-999_999_999.0, min(999_999_999.0, v)))
}

public func fmt0(_ v: Double) -> String {
    v.isFinite ? String(format: "%.0f", max(-999_999_999.0, min(999_999_999.0, v))) : "0"
}

public func fmt1(_ v: Double) -> String {
    v.isFinite ? String(format: "%.1f", max(-999_999_999.0, min(999_999_999.0, v))) : "0.0"
}

public func fmt2(_ v: Double) -> String {
    v.isFinite ? String(format: "%.2f", max(-999_999_999.0, min(999_999_999.0, v))) : "0.00"
}

public func fmtSigned2(_ v: Double) -> String {
    v.isFinite ? String(format: "%+.2f", max(-999_999_999.0, min(999_999_999.0, v))) : "+0.00"
}

public func fmtInt2(_ v: Int) -> String { String(format: "%02d", v) }

public func fmtDeg3(_ v: Double) -> String {
    guard v.isFinite else { return "000" }
    let norm = dRem(dRem(v, 360.0) + 360.0, 360.0)
    return String(format: "%03.0f", norm)
}

public func formatPowerCompact(_ watts: Double?) -> String {
    guard let w = watts, w.isFinite else { return "--" }
    let rw = roundInt(w)
    if abs(rw) >= 1000 {
        return String(format: "%.1fkW", Double(rw) / 1000.0)
    }
    return "\(rw)W"
}

public func listMaxDouble(_ values: [Double], _ fallback: Double) -> Double {
    values.filter(\.isFinite).max() ?? fallback
}

public func truncateLabel(_ text: String, _ maxChars: Int) -> String {
    guard maxChars > 1, text.count > maxChars else { return text }
    return String(text.prefix(maxChars - 1)) + "…"
}

/// Deterministic hash in `[0, 1)` matching cross-platform 32-bit unsigned wrapping math.
public func hashUnit(_ i: Int, _ salt: Int) -> Double {
    var x = UInt32(truncatingIfNeeded: i &* 374_761_393 &+ salt &* 668_265_263)
    x = (x ^ (x >> 13)) &* 1_274_126_177
    x = x ^ (x >> 16)
    return Double(x & 0xFFFF) / 65_536.0
}

/// Computes a bounded AspectFill destination rectangle for drawing a static custom wallpaper
/// inside `target` with `zoom` in `[1, 4]` and normalized pan `offsetX`/`offsetY` in `[-1, 1]`.
public func computeWallpaperDrawRect(
    imageWidth: Double,
    imageHeight: Double,
    target: DashRect,
    zoom: Double,
    offsetX: Double,
    offsetY: Double
) -> DashRect {
    let safeImgW = dMax(1.0, imageWidth.isFinite ? imageWidth : 1.0)
    let safeImgH = dMax(1.0, imageHeight.isFinite ? imageHeight : 1.0)
    let safeTargetW = dMax(1.0, target.width.isFinite ? target.width : 1.0)
    let safeTargetH = dMax(1.0, target.height.isFinite ? target.height : 1.0)
    let safeZoom = dClamp(zoom.isFinite ? zoom : 1.0, CustomWallpaperConfig.minZoom, CustomWallpaperConfig.maxZoom)
    let safeOx = dClamp(offsetX.isFinite ? offsetX : 0.0, -1.0, 1.0)
    let safeOy = dClamp(offsetY.isFinite ? offsetY : 0.0, -1.0, 1.0)
    let baseScale = dMax(safeTargetW / safeImgW, safeTargetH / safeImgH)
    let scale = baseScale * safeZoom
    let drawW = safeImgW * scale
    let drawH = safeImgH * scale
    let maxShiftX = dMax(0.0, (drawW - safeTargetW) * 0.5)
    let maxShiftY = dMax(0.0, (drawH - safeTargetH) * 0.5)
    let drawX = target.minX + (safeTargetW - drawW) * 0.5 + safeOx * maxShiftX
    let drawY = target.minY + (safeTargetH - drawH) * 0.5 + safeOy * maxShiftY
    return DashRect(x: drawX, y: drawY, width: drawW, height: drawH)
}
