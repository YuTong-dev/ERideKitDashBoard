import ERideDomain
import Foundation

/// Theme 11: Pure Speed 纯净大字 — ultra-clean centered oversized tabular speed with horizon power ribbon,
/// minimal distraction, custom wallpaper support, embedded Mercator navigation, and priority TPMS.
enum PureSpeedThemeRenderer {
    private static let palette = DashThemePalette(
        isDark: true,
        bgPrimary: rgba(2.0, 4.0, 8.0),
        surfaceFill: rgba(12.0, 16.0, 24.0, 0.85),
        surfaceStroke: rgba(120.0, 195.0, 255.0, 0.35),
        trackFill: rgba(255.0, 255.0, 255.0, 0.12),
        textPrimary: rgba(250.0, 252.0, 255.0),
        textSecondary: rgba(182.0, 202.0, 228.0),
        textMuted: rgba(126.0, 144.0, 170.0),
        accentPrimary: rgba(56.0, 192.0, 255.0),
        accentSecondary: rgba(110.0, 228.0, 255.0),
        accentWarn: rgba(255.0, 186.0, 42.0),
        accentDanger: rgba(255.0, 58.0, 74.0),
        accentRegen: rgba(34.0, 232.0, 152.0)
    )

    static func render(
        canvas: DashCanvas,
        powerFX: CanvasPowerFXState,
        reactiveFX: ReactiveThemeState,
        snapshot s: CanvasTelemetrySnapshot
    ) {
        let ctx = beginReactiveThemeFrame(
            themeKey: "purespeed",
            canvas: canvas,
            state: reactiveFX,
            powerFX: powerFX,
            s: s
        )
        let pal = palette
        let stage = resolveResponsiveStage(ctx: ctx, policy: .expandHeroWhenNoNav)
        let m = ctx.metrics

        _ = drawThemeBackdrop(canvas: canvas, ctx: ctx, fallbackOuterColor: pal.bgPrimary)

        canvas.save()
        canvas.clipOutKeepouts()

        let work = stage.workRect
        let footerH = mHy(m, 50.0)
        let footerTop = work.maxY - footerH

        // 1. Expandable Navigation Slot (when inactive, hero speed expands cleanly across upper deck)
        drawNavViewportWidget(
            canvas: canvas,
            slot: stage.navSlot,
            slideOffsetX: stage.navSlideOffsetX,
            ctx: ctx,
            pal: pal,
            frameStyle: .seamlessVignette
        )

        // 2. Oversized Centered Speed Numeral + Subtle Aura
        let hero = stage.upperHeroSlot.rect
        let cx = hero.midX
        let cy = hero.midY + mHy(m, 4.0)
        let redHot = dClamp(ctx.fx.redlineGlow, 0.0, 1.0)
        let accent = mixColor(pal.accentPrimary, pal.accentDanger, redHot)

        canvas.drawRadialGlow(
            cx: cx, cy: cy, radius: dMin(hero.width * 0.45, mPx(m, 165.0)),
            innerColor: withAlpha(accent, 0.16), outerColor: withAlpha(accent, 0.0)
        )

        ThemeClusterHelpers.drawFramelessStatusHeader(
            canvas: canvas,
            xLeft: hero.minX + mWx(m, 8.0),
            xRight: hero.maxX - mWx(m, 8.0),
            y: hero.minY + mHy(m, 14.0),
            ctx: ctx, pal: pal, m: m
        )

        let speedStr = dashboardSpeedText(s)
        let spSize = mSp(m, strLen(speedStr) >= 3 ? 132.0 : 162.0) * stage.upperHeroSlot.scale
        canvas.drawGradientText(
            text: speedStr, x: cx, y: cy + mHy(m, 2.0), size: spSize,
            colors: [rgba(255.0, 255.0, 255.0), mixColor(rgba(218.0, 236.0, 255.0), pal.accentDanger, redHot)],
            glowColor: withAlpha(accent, 0.42),
            skew: 0.05, align: .center, kern: -2.0, horizontal: false
        )
        canvas.drawText(
            text: "KM/H", x: cx, y: hero.maxY - mHy(m, 18.0),
            size: mSp(m, 17.0), weight: .heavy, color: accent, align: .center, kern: 2.2
        )
        drawMotoGearBadge(canvas: canvas, cx: hero.maxX - mWx(m, 26.0), cy: cy - mHy(m, 40.0), size: mSp(m, 26.0), ctx: ctx, pal: pal)

        // 3. Full-width Slim Horizon Power / Regen Ribbon + Load Readout
        let mid = stage.midLoadSlot.rect
        let barRect = DashRect(x: mid.minX, y: mid.midY - mHy(m, 8.0), width: mid.width * 0.62, height: mHy(m, 15.0))
        drawPowerBar(canvas: canvas, rect: barRect, segments: 22, reading: ctx.power, dark: true, regenShare: 0.14, skew: 2.5)
        let loadRect = DashRect(x: barRect.maxX + mWx(m, 12.0), y: mid.y, width: dMax(80.0, mid.maxX - barRect.maxX - mWx(m, 12.0)), height: mid.height)
        drawSharedLoadReadoutWidget(canvas: canvas, slot: SlotPlacement(rect: loadRect, alpha: 1.0, scale: 0.76), ctx: ctx, pal: pal, skew: 0.04, showSubtitle: true)

        // 4. Minimalist Footer Telemetry Strip
        let footerRect = DashRect(x: work.minX + mWx(m, 14.0), y: footerTop, width: work.width - mWx(m, 28.0), height: footerH)
        ThemeClusterHelpers.drawStandardFooterDeck(canvas: canvas, rect: footerRect, ctx: ctx, pal: pal, m: m, accent: pal.accentPrimary)

        canvas.restore()
    }
}
