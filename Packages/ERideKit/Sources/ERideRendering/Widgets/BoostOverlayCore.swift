import ERideDomain
import Foundation

// MARK: - Pluggable Boost / Overdrive Visual FX Core & Default 3-Stage Warp Overlay

public final class BoostOverlayFXState {
    public var lastStamp: Double = -1.0
    public var dt: Double = 0.0
    public var didSnap: Bool = true
    public var activeMix: Double = 0.0
    public var strobeMix: Double = 0.0
    public var edgeSteadyMix: Double = 0.0
    public var shuttleMix: Double = 0.0
    public var takeoverMix: Double = 0.0
    public var entryElapsed: Double = 0.0
    public var effectTime: Double = 0.0
    public var ignitionFlash: Double = 0.0
    public var shuttlePhase: Double = 0.37
    public var strobePhase: Double = 0.06
    public var smoothedIntensity: Double = 1.0
    public var wasActive: Bool = false
    public var lastThemeKey: String = ""

    public init() {}

    public func reset() {
        lastStamp = -1.0
        dt = 0.0
        didSnap = true
        activeMix = 0.0
        strobeMix = 0.0
        edgeSteadyMix = 0.0
        shuttleMix = 0.0
        takeoverMix = 0.0
        entryElapsed = 0.0
        effectTime = 0.0
        ignitionFlash = 0.0
        wasActive = false
        lastThemeKey = ""
    }
}

public struct BoostColorScheme: Equatable, Sendable {
    public let isPrism: Bool
    public let voidR: Double
    public let voidG: Double
    public let voidB: Double
    public let nebulaInner: DashColor
    public let strobeDeepDark: DashColor
    public let strobeDeepLight: DashColor
    public let strobeBloomDark: DashColor
    public let strobeBloomLight: DashColor
    public let strobeAuraDark: DashColor
    public let strobeAuraLight: DashColor
    public let strobeCoreDark: DashColor
    public let strobeCoreLight: DashColor
    public let streakDeepDark: DashColor
    public let streakDeepLight: DashColor
    public let streakSecDark: DashColor
    public let streakSecLight: DashColor
    public let streakPriDark: DashColor
    public let streakPriLight: DashColor
    public let streakCoreDark: DashColor
    public let streakCoreLight: DashColor
    public let speedGlow: DashColor
    public let powerText: DashColor
    public let powerGlow: DashColor
    public let regenText: DashColor
    public let regenGlow: DashColor
    public let gaugeStartDark: DashColor
    public let gaugeStartLight: DashColor
    public let gaugeEndDark: DashColor
    public let gaugeEndLight: DashColor
    public let gaugeAccumDark: DashColor
    public let gaugeAccumLight: DashColor
}

public struct BoostEffectContext {
    public let screen: CanvasScreenProfile
    public let metrics: DashScaleMetrics
    public let fx: BoostOverlayFXState
    public let powerFX: CanvasPowerFXState
    public let reactiveFX: ReactiveThemeState
    public let s: CanvasTelemetrySnapshot
    public let isLightTheme: Bool
    public let scheme: BoostColorScheme
    public let now: Double
}

public func makeBoostEffectContext(
    canvas: DashCanvas,
    boostFX: BoostOverlayFXState,
    powerFX: CanvasPowerFXState,
    reactiveFX: ReactiveThemeState,
    s: CanvasTelemetrySnapshot,
    isLightTheme: Bool
) -> BoostEffectContext {
    let sp = canvas.screen
    return BoostEffectContext(
        screen: sp,
        metrics: computeScaleMetrics(screen: sp),
        fx: boostFX,
        powerFX: powerFX,
        reactiveFX: reactiveFX,
        s: s,
        isLightTheme: isLightTheme,
        scheme: resolveBoostColorScheme(colorId: s.boost.colorId),
        now: snapshotClockSec(s)
    )
}

public func isBoostOverlayFXVisible(_ fx: BoostOverlayFXState) -> Bool {
    fx.activeMix > 0.006
        || fx.strobeMix > 0.006
        || fx.edgeSteadyMix > 0.006
        || fx.shuttleMix > 0.006
        || fx.takeoverMix > 0.006
}

public func defaultBoostEffectIsFullyOpaque(_ fx: BoostOverlayFXState) -> Bool {
    fx.takeoverMix >= 0.645
}

public func boostPrismColor(hueTurn: Double, sat: Double, bri: Double) -> DashColor {
    let h = dRem(dRem(hueTurn, 1.0) + 1.0, 1.0)
    let s = dClamp(sat, 0.0, 1.0)
    let v = dClamp(bri, 0.0, 1.0)
    let r0 = dClamp(dAbs(h * 6.0 - 3.0) - 1.0, 0.0, 1.0)
    let g0 = dClamp(2.0 - dAbs(h * 6.0 - 2.0), 0.0, 1.0)
    let b0 = dClamp(2.0 - dAbs(h * 6.0 - 4.0), 0.0, 1.0)
    let r = (1.0 - s + s * r0) * v * 255.0
    let g = (1.0 - s + s * g0) * v * 255.0
    let b = (1.0 - s + s * b0) * v * 255.0
    return rgba(r, g, b, 1.0)
}

public func boostStrobePulseWave(phase: Double) -> Double {
    let u = dRem(dRem(phase, 1.0) + 1.0, 1.0)
    return 0.5 - 0.5 * dCos(u * 2.0 * DASH_PI)
}

public func resolveBoostColorScheme(colorId: String) -> BoostColorScheme {
    let key = colorId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    let isPrism = (key == "prism")
    let primary: DashColor
    let secondary: DashColor
    let deep: DashColor
    let voidRGB: (Double, Double, Double)

    switch key {
    case "purple":
        primary = rgba(188.0, 92.0, 255.0); secondary = rgba(236.0, 148.0, 255.0); deep = rgba(96.0, 26.0, 178.0); voidRGB = (8.0, 3.0, 18.0)
    case "crimson":
        primary = rgba(255.0, 52.0, 74.0); secondary = rgba(255.0, 128.0, 92.0); deep = rgba(168.0, 18.0, 34.0); voidRGB = (18.0, 3.0, 6.0)
    case "gold":
        primary = rgba(255.0, 196.0, 42.0); secondary = rgba(255.0, 232.0, 130.0); deep = rgba(176.0, 108.0, 14.0); voidRGB = (16.0, 11.0, 2.0)
    case "emerald":
        primary = rgba(36.0, 238.0, 148.0); secondary = rgba(132.0, 255.0, 200.0); deep = rgba(12.0, 132.0, 82.0); voidRGB = (2.0, 14.0, 9.0)
    case "pink":
        primary = rgba(255.0, 76.0, 182.0); secondary = rgba(255.0, 154.0, 224.0); deep = rgba(174.0, 24.0, 112.0); voidRGB = (17.0, 3.0, 13.0)
    case "ice":
        primary = rgba(132.0, 218.0, 255.0); secondary = rgba(212.0, 242.0, 255.0); deep = rgba(46.0, 124.0, 204.0); voidRGB = (3.0, 10.0, 20.0)
    case "prism":
        primary = rgba(46.0, 226.0, 255.0); secondary = rgba(255.0, 108.0, 214.0); deep = rgba(98.0, 58.0, 224.0); voidRGB = (5.0, 5.0, 14.0)
    default: // "cyan"
        primary = rgba(18.0, 224.0, 255.0); secondary = rgba(124.0, 242.0, 255.0); deep = rgba(10.0, 108.0, 192.0); voidRGB = (2.0, 8.0, 18.0)
    }

    let core = lightenColor(secondary, 0.55)
    let regen = rgba(48.0, 236.0, 144.0)
    return BoostColorScheme(
        isPrism: isPrism,
        voidR: voidRGB.0, voidG: voidRGB.1, voidB: voidRGB.2,
        nebulaInner: withAlpha(primary, 0.34),
        strobeDeepDark: deep, strobeDeepLight: deep,
        strobeBloomDark: primary, strobeBloomLight: primary,
        strobeAuraDark: secondary, strobeAuraLight: primary,
        strobeCoreDark: core, strobeCoreLight: secondary,
        streakDeepDark: deep, streakDeepLight: deep,
        streakSecDark: secondary, streakSecLight: secondary,
        streakPriDark: primary, streakPriLight: primary,
        streakCoreDark: core, streakCoreLight: core,
        speedGlow: primary,
        powerText: secondary, powerGlow: primary,
        regenText: regen, regenGlow: regen,
        gaugeStartDark: primary, gaugeStartLight: deep,
        gaugeEndDark: secondary, gaugeEndLight: primary,
        gaugeAccumDark: rgba(255.0, 184.0, 44.0), gaugeAccumLight: rgba(214.0, 124.0, 16.0)
    )
}

public func stepBoostOverlayFX(
    fx: BoostOverlayFXState,
    s: CanvasTelemetrySnapshot,
    themeKey: String
) {
    let now = snapshotClockSec(s)
    let active = s.boost.isEnabled && s.boost.isActive
    let switched = fx.lastThemeKey != themeKey
    let rawDt = (fx.lastStamp > 0.0 && now > fx.lastStamp) ? (now - fx.lastStamp) : -1.0
    let snap = switched || rawDt <= 0.0 || rawDt > 2.0
    let dt = snap ? 0.0 : rawDt

    fx.lastThemeKey = themeKey
    fx.lastStamp = now
    fx.dt = dt
    fx.didSnap = snap

    let delay = dClamp(s.boost.strobeDelaySec, 0.0, 3.0)
    let targetInt = active ? dClamp(0.75 + 0.25 * s.boost.intensity, 0.75, 1.0) : 0.0

    if snap {
        fx.wasActive = active
        fx.activeMix = active ? 1.0 : 0.0
        fx.strobeMix = 0.0
        fx.edgeSteadyMix = active ? 1.0 : 0.0
        fx.shuttleMix = active ? 1.0 : 0.0
        fx.takeoverMix = active ? 1.0 : 0.0
        fx.entryElapsed = active ? (delay + 1.0) : 0.0
        fx.effectTime = active ? 1.0 : 0.0
        fx.ignitionFlash = 0.0
        fx.smoothedIntensity = active ? targetInt : 0.75
        return
    }

    if active && !fx.wasActive {
        fx.entryElapsed = 0.0
        fx.ignitionFlash = 1.0
    }
    fx.wasActive = active

    if active {
        fx.entryElapsed += dt
        fx.effectTime += dt
        fx.activeMix = reactiveExpEase(fx.activeMix, 1.0, dt, 0.10)
        fx.ignitionFlash = reactiveExpEase(fx.ignitionFlash, 0.0, dt, 0.16)
        fx.smoothedIntensity = reactiveExpEase(fx.smoothedIntensity, targetInt, dt, 0.14)

        let inStrobe = delay > 0.05 && fx.entryElapsed < delay
        let afterDelay = dMax(0.0, fx.entryElapsed - delay)
        fx.strobeMix = reactiveExpEase(fx.strobeMix, inStrobe ? 1.0 : 0.0, dt, 0.09)
        fx.edgeSteadyMix = reactiveExpEase(fx.edgeSteadyMix, inStrobe ? 0.0 : 1.0, dt, 0.14)
        fx.shuttleMix = reactiveExpEase(fx.shuttleMix, inStrobe ? 0.0 : dClamp(afterDelay / 0.35, 0.0, 1.0), dt, 0.12)
        fx.takeoverMix = reactiveExpEase(fx.takeoverMix, inStrobe ? 0.0 : dClamp(afterDelay / 0.55, 0.0, 1.0), dt, 0.14)
    } else {
        fx.activeMix = reactiveExpEase(fx.activeMix, 0.0, dt, 0.18)
        fx.strobeMix = reactiveExpEase(fx.strobeMix, 0.0, dt, 0.14)
        fx.edgeSteadyMix = reactiveExpEase(fx.edgeSteadyMix, 0.0, dt, 0.16)
        fx.shuttleMix = reactiveExpEase(fx.shuttleMix, 0.0, dt, 0.16)
        fx.takeoverMix = reactiveExpEase(fx.takeoverMix, 0.0, dt, 0.18)
        fx.ignitionFlash = reactiveExpEase(fx.ignitionFlash, 0.0, dt, 0.12)
        if !isBoostOverlayFXVisible(fx) {
            fx.activeMix = 0.0
            fx.strobeMix = 0.0
            fx.edgeSteadyMix = 0.0
            fx.shuttleMix = 0.0
            fx.takeoverMix = 0.0
            fx.entryElapsed = 0.0
            fx.effectTime = 0.0
        }
    }

    if isBoostOverlayFXVisible(fx) {
        fx.strobePhase = dRem(fx.strobePhase + dt * 5.6, 1.0)
        fx.shuttlePhase = dRem(fx.shuttlePhase + dt * (1.2 + 1.4 * fx.smoothedIntensity), 1.0)
    }
}

public func hasBoostTankWidget(s: CanvasTelemetrySnapshot) -> Bool {
    s.boost.isEnabled && s.boost.hasTank
}

/// Frameless 3-state boost tank gauge bar (accumulating / ready / active discharge).
public func drawBoostGaugeWidget(
    canvas: DashCanvas,
    rect: DashRect,
    ctx: DashThemeContext,
    pal: DashThemePalette
) {
    guard hasBoostTankWidget(s: ctx.s), rect.width > 40.0, rect.height > 8.0 else { return }
    let scheme = resolveBoostColorScheme(colorId: ctx.s.boost.colorId)
    let frac = dClamp(ctx.s.boost.levelPercent / 100.0, 0.0, 1.0)
    let active = ctx.s.boost.isActive
    let startCol = pal.isDark ? scheme.gaugeStartDark : scheme.gaugeStartLight
    let endCol = pal.isDark ? scheme.gaugeEndDark : scheme.gaugeEndLight
    let fillCol = active ? endCol : (ctx.s.boost.isOpen ? startCol : (pal.isDark ? scheme.gaugeAccumDark : scheme.gaugeAccumLight))

    let barH = dClamp(rect.height * 0.42, 4.0, 10.0)
    let barRect = DashRect(x: rect.x, y: rect.midY - barH * 0.5, width: rect.width, height: barH)
    canvas.fillRect(rect: barRect, color: pal.trackFill)
    if frac > 0.01 {
        let fillW = barRect.width * frac
        canvas.fillLinearGradient(
            rect: DashRect(x: barRect.x, y: barRect.y, width: fillW, height: barH),
            x1: barRect.x, y1: barRect.midY, x2: barRect.x + fillW, y2: barRect.midY,
            colors: [fillCol, endCol]
        )
    }
}

public func drawDefaultBoostEdgeStrobes(canvas: DashCanvas, ctx: BoostEffectContext) {
    let sMix = dClamp(ctx.fx.strobeMix, 0.0, 1.0)
    let eMix = dClamp(ctx.fx.edgeSteadyMix, 0.0, 1.0)
    let strength = dMax(sMix * (0.45 + 0.55 * boostStrobePulseWave(phase: ctx.fx.strobePhase)), eMix * 0.65)
    guard strength > 0.01 else { return }

    let sp = ctx.screen
    let bandW = dClamp(sp.width * 0.095, 28.0, 110.0)
    let baseCol = ctx.scheme.isPrism
        ? boostPrismColor(hueTurn: ctx.fx.effectTime * 0.45, sat: 0.92, bri: 1.0)
        : (ctx.isLightTheme ? ctx.scheme.strobeBloomLight : ctx.scheme.strobeBloomDark)

    canvas.fillLinearGradient(
        rect: DashRect(x: 0.0, y: 0.0, width: bandW, height: sp.height),
        x1: 0.0, y1: sp.height * 0.5, x2: bandW, y2: sp.height * 0.5,
        colors: [withAlpha(baseCol, 0.72 * strength), withAlpha(baseCol, 0.0)]
    )
    canvas.fillLinearGradient(
        rect: DashRect(x: sp.width - bandW, y: 0.0, width: bandW, height: sp.height),
        x1: sp.width, y1: sp.height * 0.5, x2: sp.width - bandW, y2: sp.height * 0.5,
        colors: [withAlpha(baseCol, 0.72 * strength), withAlpha(baseCol, 0.0)]
    )
}

/// Built-in default 3-stage boost visual takeover: edge strobe -> radial warp streaks -> bold overdrive HUD.
public func drawDefaultBoostEffect(canvas: DashCanvas, ctx: BoostEffectContext) {
    guard isBoostOverlayFXVisible(ctx.fx) else { return }
    let sp = ctx.screen
    let m = ctx.metrics
    let tMix = dClamp(ctx.fx.takeoverMix, 0.0, 1.0)
    let shMix = dClamp(ctx.fx.shuttleMix, 0.0, 1.0)

    let voidAlpha = smoothstep(dClamp(tMix / 0.64, 0.0, 1.0))
    if voidAlpha > 0.005 {
        canvas.fillRect(
            rect: DashRect(x: 0.0, y: 0.0, width: sp.width, height: sp.height),
            color: rgba(ctx.scheme.voidR, ctx.scheme.voidG, ctx.scheme.voidB, voidAlpha)
        )
    }

    drawDefaultBoostEdgeStrobes(canvas: canvas, ctx: ctx)

    if shMix > 0.01 {
        let cx = sp.width * 0.5
        let cy = sp.height * 0.48
        let maxR = dMax(sp.width, sp.height) * 0.68
        let streakCount = 48
        for i in 0..<streakCount {
            let h1 = hashUnit(i, 17)
            let h2 = hashUnit(i, 53)
            let angle = (toDouble(i) / toDouble(streakCount) + h1 * 0.02) * 2.0 * DASH_PI
            let prog = dRem(ctx.fx.shuttlePhase + h2, 1.0)
            let r0 = maxR * (0.14 + prog * 0.72)
            let r1 = r0 + maxR * (0.08 + prog * 0.16)
            let col = ctx.scheme.isPrism
                ? boostPrismColor(hueTurn: h1 + ctx.fx.effectTime * 0.35, sat: 0.88, bri: 1.0)
                : ctx.scheme.streakPriDark
            canvas.drawLine(
                x1: cx + dCos(angle) * r0, y1: cy + dSin(angle) * r0,
                x2: cx + dCos(angle) * r1, y2: cy + dSin(angle) * r1,
                color: withAlpha(col, (0.20 + 0.65 * prog) * shMix),
                width: mLine(m, 1.6 + 2.4 * prog),
                cap: .round
            )
        }
    }

    if tMix > 0.15 {
        let hudAlpha = smoothstep((tMix - 0.15) / 0.85)
        canvas.save()
        canvas.clipOutKeepouts()
        let cx = sp.width * 0.5
        let cy = sp.height * 0.48
        let speedStr = dashboardSpeedText(ctx.s)
        let glowCol = ctx.scheme.isPrism
            ? boostPrismColor(hueTurn: ctx.fx.effectTime * 0.4, sat: 0.9, bri: 1.0)
            : ctx.scheme.speedGlow
        canvas.drawGradientText(
            text: speedStr, x: cx, y: cy - mHy(m, 12.0), size: mSp(m, 152.0),
            colors: [rgba(255.0, 255.0, 255.0, hudAlpha), withAlpha(glowCol, hudAlpha)],
            glowColor: withAlpha(glowCol, 0.75 * hudAlpha),
            skew: 0.12, align: .center, kern: -2.0, horizontal: false
        )
        canvas.drawText(
            text: "OVERDRIVE · km/h",
            x: cx, y: cy + mHy(m, 76.0), size: mSp(m, 18.0), weight: .heavy,
            color: withAlpha(ctx.scheme.powerText, hudAlpha), align: .center, monoDigits: true, kern: 2.0
        )
        if let watts = ctx.s.vehiclePowerWatts {
            canvas.drawText(
                text: "\(roundInt(watts)) W",
                x: cx, y: cy + mHy(m, 110.0), size: mSp(m, 28.0), weight: .heavy,
                color: withAlpha(watts < -40 ? ctx.scheme.regenText : ctx.scheme.powerText, hudAlpha),
                align: .center, monoDigits: true, glowColor: withAlpha(ctx.scheme.powerGlow, 0.4 * hudAlpha)
            )
        }
        canvas.restore()
    }
}
