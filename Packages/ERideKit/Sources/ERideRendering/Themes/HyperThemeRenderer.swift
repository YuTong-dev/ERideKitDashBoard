import ERideDomain
import Foundation

/// Theme 6: Hyperdrive 超维引擎 — continuous dynamic 3D starfield & perspective warp rings,
/// 60-segment concentric neon power ring, mecha gradient numerals, embedded Mercator nav & priority TPMS.
enum HyperThemeRenderer {
    private static let palette = DashThemePalette(
        isDark: true,
        bgPrimary: rgba(2.0, 3.0, 10.0),
        surfaceFill: rgba(10.0, 12.0, 26.0, 0.88),
        surfaceStroke: rgba(82.0, 186.0, 255.0, 0.45),
        trackFill: rgba(255.0, 255.0, 255.0, 0.10),
        textPrimary: rgba(248.0, 252.0, 255.0),
        textSecondary: rgba(180.0, 218.0, 255.0),
        textMuted: rgba(124.0, 148.0, 186.0),
        accentPrimary: rgba(54.0, 206.0, 255.0),
        accentSecondary: rgba(176.0, 92.0, 255.0),
        accentWarn: rgba(255.0, 186.0, 48.0),
        accentDanger: rgba(255.0, 52.0, 92.0),
        accentRegen: rgba(38.0, 238.0, 168.0)
    )

    static func render(
        canvas: DashCanvas,
        powerFX: CanvasPowerFXState,
        reactiveFX: ReactiveThemeState,
        snapshot s: CanvasTelemetrySnapshot
    ) {
        let ctx = beginReactiveThemeFrame(
            themeKey: "hyper",
            canvas: canvas,
            state: reactiveFX,
            powerFX: powerFX,
            s: s
        )
        let pal = palette
        let stage = resolveResponsiveStage(ctx: ctx, policy: .swapUpperLeftWidget)
        let m = ctx.metrics
        let sp = ctx.screen

        // 1. Continuous Dynamic Full-Bleed Starfield & Warp Rings (before keepout clip)
        canvas.fillRect(rect: DashRect(x: 0.0, y: 0.0, width: sp.width, height: sp.height), color: pal.bgPrimary)

        let vpX = sp.width * 0.5 + ctx.fx.rollOffset * mWx(m, 1.4)
        let vpY = sp.height * 0.44
        let maxR = dMax(sp.width, sp.height) * 0.65
        let surge = 0.25 + 0.75 * ctx.fx.warpSurge

        for i in 0..<36 {
            let h1 = hashUnit(i, 19)
            let h2 = hashUnit(i, 71)
            let angle = (toDouble(i) / 36.0 + h1 * 0.025) * 2.0 * DASH_PI
            let prog = dRem(ctx.fx.starPhase + h2, 1.0)
            let depth = prog * prog
            let r0 = maxR * (0.08 + depth * 0.76)
            let r1 = r0 + maxR * (0.02 + depth * 0.11 * surge)
            let col = mixColor(pal.accentPrimary, pal.accentSecondary, h1)
            canvas.drawLine(
                x1: vpX + dCos(angle) * r0, y1: vpY + dSin(angle) * r0,
                x2: vpX + dCos(angle) * r1, y2: vpY + dSin(angle) * r1,
                color: withAlpha(col, (0.10 + 0.36 * depth) * surge),
                width: mLine(m, 1.4 + 1.2 * depth), cap: .round
            )
        }

        for ringIdx in 0..<4 {
            let prog = dRem(ctx.fx.warpPhase + toDouble(ringIdx) * 0.25, 1.0)
            let r = maxR * (0.12 + prog * prog * 0.74)
            let alpha = dSin(prog * DASH_PI) * 0.18 * surge
            canvas.drawArc(
                cx: vpX, cy: vpY, radius: r, startDeg: 0.0, endDeg: 360.0,
                color: withAlpha(mixColor(pal.accentPrimary, pal.accentSecondary, prog), alpha),
                lineWidth: mLine(m, 1.5), cap: .butt
            )
        }

        // All foreground dial segments, widgets & text strictly inside keepout clip
        canvas.save()
        canvas.clipOutKeepouts()

        let work = stage.workRect
        let footerH = mHy(m, 50.0)
        let footerTop = work.maxY - footerH

        // 2. Navigation Viewport <-> Cruise Wing
        drawNavViewportWidget(
            canvas: canvas,
            slot: stage.navSlot,
            slideOffsetX: stage.navSlideOffsetX,
            ctx: ctx,
            pal: pal,
            frameStyle: .seamlessVignette
        )
        if stage.upperAltSlot.isVisible {
            drawCruiseWingWidget(canvas: canvas, slot: stage.upperAltSlot, ctx: ctx, pal: pal)
        }

        // 3. 60-Segment Concentric Neon Ring + Mecha Hero Speed
        let hero = stage.upperHeroSlot.rect
        let cx = hero.midX
        let cy = hero.midY + mHy(m, 8.0)
        let ringR = dMax(52.0, dMin(hero.width * 0.44, hero.height * 0.47))

        let totalSegs = 60
        let startDeg = 135.0
        let sweepDeg = 270.0
        let litFrac = dMax(ctx.fx.speedFrac, ctx.fx.loadOutFrac * 0.90)
        for i in 0..<totalSegs {
            let u = (toDouble(i) + 0.5) / toDouble(totalSegs)
            let deg = startDeg + sweepDeg * u
            let rad = deg * DASH_PI / 180.0
            let isLit = u <= litFrac
            let inner = ringR * (i % 5 == 0 ? 0.80 : 0.85)
            let outer = ringR * 0.96
            let col: DashColor
            if isLit {
                col = u >= 0.80
                    ? pal.accentDanger
                    : mixColor(pal.accentPrimary, pal.accentSecondary, u / 0.80)
            } else {
                col = rgba(255.0, 255.0, 255.0, 0.10)
            }
            canvas.drawLine(
                x1: cx + dCos(rad) * inner, y1: cy + dSin(rad) * inner,
                x2: cx + dCos(rad) * outer, y2: cy + dSin(rad) * outer,
                color: col, width: mLine(m, i % 5 == 0 ? 2.6 : 1.7), cap: .round
            )
        }

        canvas.save()
        canvas.setFontDesign(design: .mecha)
        let speedStr = dashboardSpeedText(s)
        canvas.drawGradientText(
            text: speedStr, x: cx, y: cy - mHy(m, 4.0),
            size: mSp(m, strLen(speedStr) >= 3 ? 84.0 : 98.0),
            colors: [rgba(255.0, 255.0, 255.0), pal.accentPrimary, pal.accentSecondary],
            glowColor: withAlpha(pal.accentPrimary, 0.60),
            skew: 0.12, align: .center, kern: -1.4, horizontal: false
        )
        canvas.restore()

        canvas.drawText(
            text: "HYPER · KM/H", x: cx, y: cy + ringR * 0.56,
            size: mSp(m, 12.5), weight: .heavy, color: pal.textSecondary, align: .center, kern: 1.8
        )
        drawMotoGearBadge(canvas: canvas, cx: cx, cy: cy - ringR * 0.58, size: mSp(m, 18.0), ctx: ctx, pal: pal)

        // 4. Mid Band: Power Bar + Unified Power/G Load Readout
        let mid = stage.midLoadSlot.rect
        let barRect = DashRect(x: mid.minX, y: mid.midY - mHy(m, 8.0), width: mid.width * 0.56, height: mHy(m, 16.0))
        drawPowerBar(canvas: canvas, rect: barRect, segments: 20, reading: ctx.power, dark: true, regenShare: 0.14, skew: 3.0)
        let loadSlot = SlotPlacement(
            rect: DashRect(x: barRect.maxX + mWx(m, 12.0), y: mid.y, width: dMax(80.0, mid.maxX - barRect.maxX - mWx(m, 12.0)), height: mid.height),
            alpha: 1.0, scale: 0.78
        )
        drawSharedLoadReadoutWidget(canvas: canvas, slot: loadSlot, ctx: ctx, pal: pal, skew: 0.10, showSubtitle: true)

        // 5. Lower Frameless Telemetry Deck
        let footerRect = DashRect(x: work.minX + mWx(m, 14.0), y: footerTop, width: work.width - mWx(m, 28.0), height: footerH)
        ThemeClusterHelpers.drawStandardFooterDeck(canvas: canvas, rect: footerRect, ctx: ctx, pal: pal, m: m, accent: pal.accentPrimary)

        canvas.restore()
    }
}
