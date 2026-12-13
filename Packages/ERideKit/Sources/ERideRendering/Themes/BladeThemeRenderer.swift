import ERideDomain
import Foundation

/// Theme 4: Blade Sport 锋线竞速 — aggressive obsidian & racing-orange chamfered speed blades,
/// swept angular tachometer ribbon, high-skew numerals, embedded Mercator nav, and priority TPMS.
enum BladeThemeRenderer {
    private static let palette = DashThemePalette(
        isDark: true,
        bgPrimary: rgba(4.0, 4.0, 6.0),
        surfaceFill: rgba(16.0, 14.0, 14.0, 0.90),
        surfaceStroke: rgba(255.0, 118.0, 24.0, 0.50),
        trackFill: rgba(255.0, 255.0, 255.0, 0.10),
        textPrimary: rgba(255.0, 250.0, 244.0),
        textSecondary: rgba(236.0, 212.0, 192.0),
        textMuted: rgba(160.0, 140.0, 126.0),
        accentPrimary: rgba(255.0, 112.0, 18.0),
        accentSecondary: rgba(255.0, 188.0, 38.0),
        accentWarn: rgba(255.0, 194.0, 42.0),
        accentDanger: rgba(255.0, 46.0, 56.0),
        accentRegen: rgba(34.0, 232.0, 152.0)
    )

    static func render(
        canvas: DashCanvas,
        powerFX: CanvasPowerFXState,
        reactiveFX: ReactiveThemeState,
        snapshot s: CanvasTelemetrySnapshot
    ) {
        let ctx = beginReactiveThemeFrame(
            themeKey: "blade",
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

        // 1. Navigation Viewport <-> Cruise Wing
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

        // 2. Angular Chamfered Blade Hero Speed
        let hero = stage.upperHeroSlot.rect
        let cx = hero.midX
        let cy = hero.midY + mHy(m, 6.0)
        let bladeAccent = mixColor(pal.accentPrimary, pal.accentDanger, ctx.fx.redlineGlow)

        // Swept orange racing chevrons flanking speed
        let chevronSpan = dMin(hero.width * 0.45, mWx(m, 148.0))
        for i in 0..<3 {
            let offset = toDouble(i) * mWx(m, 11.0)
            let alpha = (0.85 - toDouble(i) * 0.24) * (0.45 + 0.55 * ctx.fx.speedFrac)
            let leftP = DashPath()
            leftP.moveTo(cx - chevronSpan + offset + mWx(m, 14.0), cy - mHy(m, 50.0))
            leftP.lineTo(cx - chevronSpan + offset, cy)
            leftP.lineTo(cx - chevronSpan + offset + mWx(m, 14.0), cy + mHy(m, 50.0))
            canvas.strokePath(path: leftP, color: withAlpha(bladeAccent, alpha), lineWidth: mLine(m, 3.0), cap: .round, join: .miter, dash: nil)

            let rightP = DashPath()
            rightP.moveTo(cx + chevronSpan - offset - mWx(m, 14.0), cy - mHy(m, 50.0))
            rightP.lineTo(cx + chevronSpan - offset, cy)
            rightP.lineTo(cx + chevronSpan - offset - mWx(m, 14.0), cy + mHy(m, 50.0))
            canvas.strokePath(path: rightP, color: withAlpha(bladeAccent, alpha), lineWidth: mLine(m, 3.0), cap: .round, join: .miter, dash: nil)
        }

        ThemeClusterHelpers.drawFramelessStatusHeader(
            canvas: canvas,
            xLeft: hero.minX + mWx(m, 12.0),
            xRight: hero.maxX - mWx(m, 12.0),
            y: hero.minY + mHy(m, 12.0),
            ctx: ctx, pal: pal, m: m
        )

        canvas.save()
        canvas.setFontDesign(design: .mecha)
        let speedStr = dashboardSpeedText(s)
        canvas.drawGradientText(
            text: speedStr, x: cx, y: cy,
            size: mSp(m, strLen(speedStr) >= 3 ? 108.0 : 128.0) * stage.upperHeroSlot.scale,
            colors: [rgba(255.0, 255.0, 255.0), pal.accentSecondary, bladeAccent],
            glowColor: withAlpha(bladeAccent, 0.55),
            skew: 0.16, align: .center, kern: -1.6, horizontal: false
        )
        canvas.restore()

        canvas.drawText(
            text: "BLADE · KM/H", x: cx, y: hero.maxY - mHy(m, 16.0),
            size: mSp(m, 13.0), weight: .heavy, color: pal.accentPrimary, align: .center, kern: 2.0
        )
        drawMotoGearBadge(canvas: canvas, cx: hero.maxX - mWx(m, 24.0), cy: cy - mHy(m, 36.0), size: mSp(m, 22.0), ctx: ctx, pal: pal)

        // 3. Mid Band: Slanted Blade Energy Ribbon + Unified Load Readout
        let mid = stage.midLoadSlot.rect
        let barRect = DashRect(x: mid.minX, y: mid.midY - mHy(m, 11.0), width: mid.width * 0.56, height: mHy(m, 22.0))
        ThemeClusterHelpers.drawSegmentedBar(
            canvas: canvas, rect: barRect, segments: 26,
            fillFrac: ctx.fx.loadOutFrac > 0.01 ? ctx.fx.loadOutFrac : ctx.fx.speedFrac,
            peakFrac: ctx.fx.loadHoldFrac,
            lowColor: pal.accentSecondary, midColor: pal.accentPrimary, highColor: pal.accentDanger,
            trackColor: pal.trackFill, skewPx: mPx(m, 9.0)
        )
        let loadSlot = SlotPlacement(
            rect: DashRect(x: barRect.maxX + mWx(m, 14.0), y: mid.y, width: dMax(80.0, mid.maxX - barRect.maxX - mWx(m, 14.0)), height: mid.height),
            alpha: 1.0, scale: 0.78
        )
        drawSharedLoadReadoutWidget(canvas: canvas, slot: loadSlot, ctx: ctx, pal: pal, skew: 0.14, showSubtitle: true)

        // 4. Lower Frameless Telemetry Deck
        let footerRect = DashRect(x: work.minX + mWx(m, 14.0), y: footerTop, width: work.width - mWx(m, 28.0), height: footerH)
        ThemeClusterHelpers.drawStandardFooterDeck(canvas: canvas, rect: footerRect, ctx: ctx, pal: pal, m: m, accent: pal.accentPrimary)

        canvas.restore()
    }
}
