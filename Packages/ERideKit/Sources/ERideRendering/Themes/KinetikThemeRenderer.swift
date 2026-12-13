import ERideDomain
import Foundation

/// Theme 3: Kinetik Race 动能竞速 — red-and-white center kinetic power arc ring, slanted gradient speed,
/// shift-light horizon strip, dual load readout, embedded Mercator nav, and priority TPMS.
enum KinetikThemeRenderer {
    private static let palette = DashThemePalette(
        isDark: true,
        bgPrimary: rgba(4.0, 5.0, 9.0),
        surfaceFill: rgba(14.0, 16.0, 24.0, 0.90),
        surfaceStroke: rgba(255.0, 52.0, 74.0, 0.45),
        trackFill: rgba(255.0, 255.0, 255.0, 0.11),
        textPrimary: rgba(252.0, 252.0, 255.0),
        textSecondary: rgba(214.0, 220.0, 234.0),
        textMuted: rgba(142.0, 150.0, 170.0),
        accentPrimary: rgba(255.0, 44.0, 68.0),
        accentSecondary: rgba(255.0, 134.0, 52.0),
        accentWarn: rgba(255.0, 196.0, 42.0),
        accentDanger: rgba(255.0, 32.0, 56.0),
        accentRegen: rgba(34.0, 234.0, 158.0)
    )

    static func render(
        canvas: DashCanvas,
        powerFX: CanvasPowerFXState,
        reactiveFX: ReactiveThemeState,
        snapshot s: CanvasTelemetrySnapshot
    ) {
        let ctx = beginReactiveThemeFrame(
            themeKey: "kinetik",
            canvas: canvas,
            state: reactiveFX,
            powerFX: powerFX,
            s: s
        )
        let pal = palette
        let stage = resolveResponsiveStage(ctx: ctx, policy: .swapUpperLeftWidget)
        let m = ctx.metrics

        _ = drawThemeBackdrop(canvas: canvas, ctx: ctx, fallbackOuterColor: pal.bgPrimary)

        canvas.save()
        canvas.clipOutKeepouts()

        let work = stage.workRect
        let footerH = mHy(m, 50.0)
        let footerTop = work.maxY - footerH

        // 1. Upper-Left / Mirrored Navigation <-> Cruise Wing
        drawNavViewportWidget(
            canvas: canvas,
            slot: stage.navSlot,
            slideOffsetX: stage.navSlideOffsetX,
            ctx: ctx,
            pal: pal,
            frameStyle: .sportBezel
        )
        if stage.upperAltSlot.isVisible {
            drawCruiseWingWidget(canvas: canvas, slot: stage.upperAltSlot, ctx: ctx, pal: pal)
        }

        // 2. Central Kinetic Power-Arc Ring + Slanted Speed Hero
        let hero = stage.upperHeroSlot.rect
        let cx = hero.midX
        let cy = hero.midY + mHy(m, 8.0)
        let ringR = dMax(52.0, dMin(hero.width * 0.44, hero.height * 0.47))

        canvas.drawRadialGlow(
            cx: cx, cy: cy, radius: ringR * 1.15,
            innerColor: withAlpha(pal.accentPrimary, 0.22 + 0.16 * ctx.fx.redlineGlow),
            outerColor: withAlpha(pal.accentPrimary, 0.0)
        )

        // Outer kinetic track & live adaptive power/regen arc
        drawPowerArc(
            canvas: canvas,
            cx: cx, cy: cy, radius: ringR,
            lineWidth: dMax(6.0, ringR * 0.12),
            startDeg: 140.0, regenSweep: 42.0, outputSweep: 218.0,
            segments: 24,
            reading: ctx.power,
            dark: true
        )

        // Inner speed arc
        let speedSweep = 260.0 * ctx.fx.speedFrac
        canvas.drawArc(
            cx: cx, cy: cy, radius: ringR * 0.80,
            startDeg: 140.0, endDeg: 400.0,
            color: rgba(255.0, 255.0, 255.0, 0.08),
            lineWidth: mLine(m, 3.0), cap: .round
        )
        if speedSweep > 1.0 {
            canvas.drawArc(
                cx: cx, cy: cy, radius: ringR * 0.80,
                startDeg: 140.0, endDeg: 140.0 + speedSweep,
                color: pal.textPrimary,
                lineWidth: mLine(m, 3.4), cap: .round
            )
        }

        let speedStr = dashboardSpeedText(s)
        canvas.drawGradientText(
            text: speedStr, x: cx, y: cy - mHy(m, 6.0),
            size: mSp(m, strLen(speedStr) >= 3 ? 84.0 : 98.0),
            colors: [rgba(255.0, 255.0, 255.0), mixColor(rgba(232.0, 236.0, 246.0), pal.accentPrimary, ctx.fx.redlineGlow)],
            glowColor: withAlpha(pal.accentPrimary, 0.45),
            skew: 0.14, align: .center, kern: -1.5, horizontal: false
        )
        canvas.drawText(
            text: "KM/H", x: cx, y: cy + ringR * 0.56,
            size: mSp(m, 14.0), weight: .heavy, color: pal.accentPrimary, align: .center, kern: 1.5
        )
        drawMotoGearBadge(canvas: canvas, cx: cx, cy: cy - ringR * 0.60, size: mSp(m, 18.0), ctx: ctx, pal: pal)

        // 3. Mid Band: Segmented Shift Bar + Power/G Readout
        let mid = stage.midLoadSlot.rect
        let segRect = DashRect(x: mid.minX, y: mid.midY - mHy(m, 10.0), width: mid.width * 0.54, height: mHy(m, 20.0))
        ThemeClusterHelpers.drawSegmentedBar(
            canvas: canvas, rect: segRect, segments: 24,
            fillFrac: ctx.fx.speedFrac, peakFrac: ctx.fx.loadHoldFrac,
            lowColor: rgba(220.0, 230.0, 245.0), midColor: pal.accentWarn, highColor: pal.accentPrimary,
            trackColor: pal.trackFill, skewPx: mPx(m, 6.0)
        )
        let loadSlot = SlotPlacement(
            rect: DashRect(x: segRect.maxX + mWx(m, 14.0), y: mid.y, width: dMax(80.0, mid.maxX - segRect.maxX - mWx(m, 14.0)), height: mid.height),
            alpha: 1.0, scale: 0.78
        )
        drawSharedLoadReadoutWidget(canvas: canvas, slot: loadSlot, ctx: ctx, pal: pal, skew: 0.12, showSubtitle: true)

        // 4. Lower Frameless Telemetry Deck
        let footerRect = DashRect(x: work.minX + mWx(m, 14.0), y: footerTop, width: work.width - mWx(m, 28.0), height: footerH)
        ThemeClusterHelpers.drawStandardFooterDeck(canvas: canvas, rect: footerRect, ctx: ctx, pal: pal, m: m, accent: pal.accentPrimary)

        canvas.restore()
    }
}
