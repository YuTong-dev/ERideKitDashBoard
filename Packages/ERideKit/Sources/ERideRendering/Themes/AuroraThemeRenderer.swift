import ERideDomain
import Foundation

/// Theme 5: Aurora Mech 极光机甲 — continuous dynamic aurora harmonic wings (full-bleed ambient plasma),
/// mecha speed typography, emerald-cyan-violet chord sweep, custom wallpaper support, embedded nav & TPMS.
enum AuroraThemeRenderer {
    private static let palette = DashThemePalette(
        isDark: true,
        bgPrimary: rgba(3.0, 7.0, 14.0),
        surfaceFill: rgba(8.0, 18.0, 30.0, 0.86),
        surfaceStroke: rgba(46.0, 240.0, 198.0, 0.42),
        trackFill: rgba(255.0, 255.0, 255.0, 0.10),
        textPrimary: rgba(244.0, 254.0, 255.0),
        textSecondary: rgba(174.0, 238.0, 232.0),
        textMuted: rgba(114.0, 158.0, 174.0),
        accentPrimary: rgba(38.0, 240.0, 192.0),
        accentSecondary: rgba(132.0, 118.0, 255.0),
        accentWarn: rgba(255.0, 194.0, 56.0),
        accentDanger: rgba(255.0, 64.0, 96.0),
        accentRegen: rgba(38.0, 240.0, 172.0)
    )

    static func render(
        canvas: DashCanvas,
        powerFX: CanvasPowerFXState,
        reactiveFX: ReactiveThemeState,
        snapshot s: CanvasTelemetrySnapshot
    ) {
        let ctx = beginReactiveThemeFrame(
            themeKey: "aurora",
            canvas: canvas,
            state: reactiveFX,
            powerFX: powerFX,
            s: s
        )
        let pal = palette
        let stage = resolveResponsiveStage(ctx: ctx, policy: .swapUpperLeftWidget)
        let m = ctx.metrics
        let sp = ctx.screen

        // 1. Continuous Dynamic Full-Bleed Aurora Plasma Backdrop (before keepout clip)
        let hasWp = drawThemeBackdrop(canvas: canvas, ctx: ctx, fallbackOuterColor: pal.bgPrimary)
        if !hasWp {
            let phase = ctx.fx.ambientPhase * 2.0 * DASH_PI
            let surge = 0.20 + 0.18 * ctx.fx.warpSurge
            canvas.drawRadialGradient(
                cx: sp.width * (0.34 + 0.08 * dSin(phase)),
                cy: sp.height * (0.38 + 0.06 * dCos(phase * 0.8)),
                radius: sp.width * 0.48,
                colors: [withAlpha(pal.accentPrimary, surge), rgba(0.0, 0.0, 0.0, 0.0)],
                locations: [0.0, 1.0]
            )
            canvas.drawRadialGradient(
                cx: sp.width * (0.68 + 0.07 * dCos(phase * 1.1)),
                cy: sp.height * (0.58 + 0.05 * dSin(phase)),
                radius: sp.width * 0.44,
                colors: [withAlpha(pal.accentSecondary, surge * 0.92), rgba(0.0, 0.0, 0.0, 0.0)],
                locations: [0.0, 1.0]
            )
        }

        // All foreground widgets, chords & text strictly clipped out of keepouts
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

        // 3. Harmonic Aurora Energy Wings + Mecha Hero Speed
        let hero = stage.upperHeroSlot.rect
        let cx = hero.midX
        let cy = hero.midY + mHy(m, 6.0)
        let wingSpan = dMin(hero.width * 0.47, mWx(m, 168.0))
        let phase = ctx.fx.ambientPhase * 2.0 * DASH_PI

        for layer in 0..<4 {
            let lf = toDouble(layer) / 3.0
            let amp = (14.0 + 18.0 * ctx.fx.loadOutFrac) * (1.0 - 0.16 * lf)
            let waveY = cy + (lf - 1.5) * mHy(m, 14.0)
            let chord = DashPath()
            let steps = 20
            for i in 0...steps {
                let u = toDouble(i) / toDouble(steps)
                let x = (cx - wingSpan) + wingSpan * 2.0 * u
                let bell = dSin(u * DASH_PI)
                let y = waveY + dSin(u * 4.0 * DASH_PI + phase + lf * 1.2) * mHy(m, amp) * bell
                if i == 0 { chord.moveTo(x, y) } else { chord.lineTo(x, y) }
            }
            let col = mixColor(pal.accentPrimary, pal.accentSecondary, lf)
            canvas.strokePath(path: chord, color: withAlpha(col, 0.36 + 0.30 * ctx.fx.speedFrac), lineWidth: mLine(m, 2.2 - lf * 0.25), cap: .round, join: .round, dash: nil)
        }

        canvas.save()
        canvas.setFontDesign(design: .mecha)
        let speedStr = dashboardSpeedText(s)
        canvas.drawGradientText(
            text: speedStr, x: cx, y: cy - mHy(m, 4.0),
            size: mSp(m, strLen(speedStr) >= 3 ? 104.0 : 122.0) * stage.upperHeroSlot.scale,
            colors: [rgba(255.0, 255.0, 255.0), pal.accentPrimary, pal.accentSecondary],
            glowColor: withAlpha(pal.accentPrimary, 0.54),
            skew: 0.08, align: .center, kern: -1.4, horizontal: false
        )
        canvas.restore()

        canvas.drawText(
            text: "AURORA · KM/H", x: cx, y: hero.maxY - mHy(m, 14.0),
            size: mSp(m, 12.5), weight: .heavy, color: pal.textSecondary, align: .center, kern: 2.0
        )
        drawMotoGearBadge(canvas: canvas, cx: hero.maxX - mWx(m, 22.0), cy: hero.minY + mHy(m, 28.0), size: mSp(m, 22.0), ctx: ctx, pal: pal)

        // 4. Mid Band: Aurora Gradient Power Bar + Unified Power/G Readout
        let mid = stage.midLoadSlot.rect
        let barRect = DashRect(x: mid.minX, y: mid.midY - mHy(m, 8.0), width: mid.width * 0.56, height: mHy(m, 16.0))
        drawPowerBar(canvas: canvas, rect: barRect, segments: 20, reading: ctx.power, dark: true, regenShare: 0.14, skew: 3.0)
        let loadSlot = SlotPlacement(
            rect: DashRect(x: barRect.maxX + mWx(m, 12.0), y: mid.y, width: dMax(80.0, mid.maxX - barRect.maxX - mWx(m, 12.0)), height: mid.height),
            alpha: 1.0, scale: 0.78
        )
        drawSharedLoadReadoutWidget(canvas: canvas, slot: loadSlot, ctx: ctx, pal: pal, skew: 0.06, showSubtitle: true)

        // 5. Lower Frameless Telemetry Deck
        let footerRect = DashRect(x: work.minX + mWx(m, 14.0), y: footerTop, width: work.width - mWx(m, 28.0), height: footerH)
        ThemeClusterHelpers.drawStandardFooterDeck(canvas: canvas, rect: footerRect, ctx: ctx, pal: pal, m: m, accent: pal.accentPrimary)

        canvas.restore()
    }
}
