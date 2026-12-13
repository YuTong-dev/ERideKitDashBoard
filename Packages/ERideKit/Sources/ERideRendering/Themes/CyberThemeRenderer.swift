import ERideDomain
import Foundation

/// Theme 8: Cyber Neon 运动霓虹 — cyan-magenta frameless cyber HUD with live speed sparkline wing,
/// glowing neon dual-tone numerals, custom wallpaper support, embedded Mercator nav, and priority TPMS.
enum CyberThemeRenderer {
    private static let palette = DashThemePalette(
        isDark: true,
        bgPrimary: rgba(4.0, 5.0, 14.0),
        surfaceFill: rgba(12.0, 14.0, 30.0, 0.88),
        surfaceStroke: rgba(0.0, 232.0, 255.0, 0.48),
        trackFill: rgba(255.0, 255.0, 255.0, 0.10),
        textPrimary: rgba(246.0, 252.0, 255.0),
        textSecondary: rgba(176.0, 224.0, 255.0),
        textMuted: rgba(126.0, 146.0, 186.0),
        accentPrimary: rgba(0.0, 232.0, 255.0),
        accentSecondary: rgba(255.0, 58.0, 196.0),
        accentWarn: rgba(255.0, 196.0, 46.0),
        accentDanger: rgba(255.0, 48.0, 88.0),
        accentRegen: rgba(34.0, 238.0, 168.0)
    )

    static func render(
        canvas: DashCanvas,
        powerFX: CanvasPowerFXState,
        reactiveFX: ReactiveThemeState,
        snapshot s: CanvasTelemetrySnapshot
    ) {
        let ctx = beginReactiveThemeFrame(
            themeKey: "cyber",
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

        // 1. Navigation Viewport <-> Live Speed Sparkline Wing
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

        // 2. Cyber Neon Hero Speed + Twin Cyan/Magenta Horizon Beams
        let hero = stage.upperHeroSlot.rect
        let cx = hero.midX
        let cy = hero.midY + mHy(m, 4.0)

        canvas.drawRadialGlow(
            cx: cx - mWx(m, 26.0), cy: cy, radius: mPx(m, 128.0),
            innerColor: withAlpha(pal.accentPrimary, 0.18), outerColor: withAlpha(pal.accentPrimary, 0.0)
        )
        canvas.drawRadialGlow(
            cx: cx + mWx(m, 26.0), cy: cy, radius: mPx(m, 120.0),
            innerColor: withAlpha(pal.accentSecondary, 0.16), outerColor: withAlpha(pal.accentSecondary, 0.0)
        )

        canvas.save()
        canvas.setFontDesign(design: .mecha)
        let speedStr = dashboardSpeedText(s)
        canvas.drawGradientText(
            text: speedStr, x: cx, y: cy - mHy(m, 4.0),
            size: mSp(m, strLen(speedStr) >= 3 ? 108.0 : 128.0) * stage.upperHeroSlot.scale,
            colors: [pal.accentPrimary, rgba(255.0, 255.0, 255.0), pal.accentSecondary],
            glowColor: withAlpha(mixColor(pal.accentPrimary, pal.accentSecondary, ctx.fx.redlineGlow), 0.58),
            skew: 0.12, align: .center, kern: -1.6, horizontal: true
        )
        canvas.restore()

        // Twin neon underline accents
        let railW = dMin(hero.width * 0.72, mWx(m, 220.0))
        let railY = hero.maxY - mHy(m, 26.0)
        canvas.fillLinearGradient(
            rect: DashRect(x: cx - railW * 0.5, y: railY, width: railW, height: mLine(m, 2.4)),
            x1: cx - railW * 0.5, y1: railY, x2: cx + railW * 0.5, y2: railY,
            colors: [withAlpha(pal.accentPrimary, 0.0), pal.accentPrimary, pal.accentSecondary, withAlpha(pal.accentSecondary, 0.0)],
            locations: [0.0, 0.25, 0.75, 1.0]
        )
        canvas.drawText(
            text: "CYBER · KM/H", x: cx, y: hero.maxY - mHy(m, 12.0),
            size: mSp(m, 12.5), weight: .heavy, color: pal.textSecondary, align: .center, kern: 2.0
        )
        drawMotoGearBadge(canvas: canvas, cx: hero.maxX - mWx(m, 22.0), cy: hero.minY + mHy(m, 30.0), size: mSp(m, 22.0), ctx: ctx, pal: pal)

        // 3. Mid Band: Neon Power Bar + Unified Power/G Load Readout
        let mid = stage.midLoadSlot.rect
        let segRect = DashRect(x: mid.minX, y: mid.midY - mHy(m, 9.0), width: mid.width * 0.56, height: mHy(m, 18.0))
        ThemeClusterHelpers.drawSegmentedBar(
            canvas: canvas, rect: segRect, segments: 24,
            fillFrac: ctx.fx.loadOutFrac > 0.01 ? ctx.fx.loadOutFrac : ctx.fx.speedFrac,
            peakFrac: ctx.fx.loadHoldFrac,
            lowColor: pal.accentPrimary, midColor: pal.accentSecondary, highColor: pal.accentDanger,
            trackColor: pal.trackFill, skewPx: mPx(m, 5.0)
        )
        let loadSlot = SlotPlacement(
            rect: DashRect(x: segRect.maxX + mWx(m, 14.0), y: mid.y, width: dMax(80.0, mid.maxX - segRect.maxX - mWx(m, 14.0)), height: mid.height),
            alpha: 1.0, scale: 0.78
        )
        drawSharedLoadReadoutWidget(canvas: canvas, slot: loadSlot, ctx: ctx, pal: pal, skew: 0.10, showSubtitle: true)

        // 4. Lower Frameless Telemetry Deck
        let footerRect = DashRect(x: work.minX + mWx(m, 14.0), y: footerTop, width: work.width - mWx(m, 28.0), height: footerH)
        ThemeClusterHelpers.drawStandardFooterDeck(canvas: canvas, rect: footerRect, ctx: ctx, pal: pal, m: m, accent: pal.accentSecondary)

        canvas.restore()
    }
}
