import ERideDomain
import Foundation

/// Theme 1: Nav HUD 战机导航 — fighter-jet heads-up cockpit with swept telemetry wings,
/// compass heading tape, mecha numerals, seamless Mercator nav viewport, and full-bleed ambient sweep.
enum NavHudThemeRenderer {
    private static let palette = DashThemePalette(
        isDark: true,
        bgPrimary: rgba(3.0, 8.0, 16.0),
        surfaceFill: rgba(8.0, 18.0, 32.0, 0.86),
        surfaceStroke: rgba(0.0, 224.0, 255.0, 0.42),
        trackFill: rgba(0.0, 224.0, 255.0, 0.14),
        textPrimary: rgba(240.0, 250.0, 255.0),
        textSecondary: rgba(154.0, 226.0, 255.0),
        textMuted: rgba(102.0, 152.0, 184.0),
        accentPrimary: rgba(0.0, 228.0, 255.0),
        accentSecondary: rgba(56.0, 162.0, 255.0),
        accentWarn: rgba(255.0, 186.0, 46.0),
        accentDanger: rgba(255.0, 56.0, 78.0),
        accentRegen: rgba(32.0, 236.0, 158.0)
    )

    static func render(
        canvas: DashCanvas,
        powerFX: CanvasPowerFXState,
        reactiveFX: ReactiveThemeState,
        snapshot s: CanvasTelemetrySnapshot
    ) {
        let ctx = beginReactiveThemeFrame(
            themeKey: "navhud",
            canvas: canvas,
            state: reactiveFX,
            powerFX: powerFX,
            s: s
        )
        let pal = palette
        let stage = resolveResponsiveStage(ctx: ctx, policy: .swapUpperLeftWidget)
        let m = ctx.metrics
        let sp = ctx.screen

        // 1. Full-bleed dark aerospace backdrop + subtle radar ambient aura (continuous dynamic theme)
        let hasWp = drawThemeBackdrop(canvas: canvas, ctx: ctx, fallbackOuterColor: pal.bgPrimary)
        if !hasWp {
            let phase = ctx.fx.ambientPhase
            let glowShift = dSin(phase * 2.0 * DASH_PI) * sp.width * 0.04
            canvas.drawRadialGradient(
                cx: sp.width * 0.5 + glowShift, cy: sp.height * 0.44, radius: sp.width * 0.52,
                colors: [rgba(0.0, 148.0, 214.0, 0.16), rgba(0.0, 62.0, 118.0, 0.06), rgba(0.0, 0.0, 0.0, 0.0)],
                locations: [0.0, 0.55, 1.0]
            )
        }

        // All foreground HUD geometry & text strictly clipped out of keepout zones
        canvas.save()
        canvas.clipOutKeepouts()

        let work = stage.workRect
        let footerH = mHy(m, 50.0)
        let footerTop = work.maxY - footerH

        // 2. Pluggable Upper-Left / Mirrored Navigation Viewport <-> Cruise Trend Wing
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

        // 3. Central Fighter-Jet HUD Reticle + Heading Tape + Swept Power Chevrons
        let hero = stage.upperHeroSlot.rect
        let cx = hero.midX
        let cy = hero.midY + mHy(m, 6.0)

        // Compass heading tape along top of hero slot
        drawCompassTape(canvas: canvas, cx: cx, y: hero.minY + mHy(m, 16.0), width: dMin(hero.width * 0.88, mWx(m, 260.0)), headingDeg: ctx.fx.headingSmooth, pal: pal, m: m)

        // Left & right HUD bracket ticks
        let brkHalf = dMin(hero.width * 0.44, mWx(m, 136.0))
        let brkH = dMin(hero.height * 0.58, mHy(m, 108.0))
        let brkCol = withAlpha(pal.accentPrimary, 0.65)
        let lw = mLine(m, 2.0)
        for sign in [-1.0, 1.0] {
            let bx = cx + sign * brkHalf
            let lip = -sign * mPx(m, 14.0)
            let p = DashPath()
            p.moveTo(bx + lip, cy - brkH * 0.5)
            p.lineTo(bx, cy - brkH * 0.5)
            p.lineTo(bx, cy + brkH * 0.5)
            p.lineTo(bx + lip, cy + brkH * 0.5)
            canvas.strokePath(path: p, color: brkCol, lineWidth: lw, cap: .round, join: .round, dash: nil)
        }

        // Mecha speed numerals
        canvas.save()
        canvas.setFontDesign(design: .mecha)
        let speedStr = dashboardSpeedText(s)
        let speedSz = mSp(m, strLen(speedStr) >= 3 ? 98.0 : 114.0) * stage.upperHeroSlot.scale
        let redHot = dClamp(ctx.fx.redlineGlow, 0.0, 1.0)
        let topCol = rgba(255.0, 255.0, 255.0)
        let botCol = mixColor(pal.accentPrimary, pal.accentDanger, redHot)
        canvas.drawGradientText(
            text: speedStr, x: cx, y: cy - mHy(m, 4.0), size: speedSz,
            colors: [topCol, botCol],
            glowColor: withAlpha(botCol, 0.58),
            skew: 0.10, align: .center, kern: -1.5, horizontal: false
        )
        canvas.restore()

        canvas.drawText(
            text: "KM/H · \(s.compassLabel)",
            x: cx, y: cy + mHy(m, 56.0), size: mSp(m, 13.0), weight: .heavy,
            color: pal.textSecondary, align: .center, monoDigits: true, kern: 1.4
        )
        drawMotoGearBadge(canvas: canvas, cx: cx + brkHalf - mWx(m, 22.0), cy: cy - brkH * 0.34, size: mSp(m, 20.0), ctx: ctx, pal: pal)

        // 4. Swept Wing Power / G Load Bar across middle band
        let mid = stage.midLoadSlot.rect
        let barW = dMin(mid.width * 0.56, mWx(m, 420.0))
        let barRect = DashRect(x: mid.minX, y: mid.midY - mHy(m, 9.0), width: barW, height: mHy(m, 18.0))
        drawPowerBar(canvas: canvas, rect: barRect, segments: 20, reading: ctx.power, dark: true, regenShare: 0.14, skew: 3.0)
        let readoutSlot = SlotPlacement(
            rect: DashRect(x: barRect.maxX + mWx(m, 12.0), y: mid.y, width: dMax(80.0, mid.maxX - barRect.maxX - mWx(m, 12.0)), height: mid.height),
            alpha: 1.0,
            scale: 0.78
        )
        drawSharedLoadReadoutWidget(canvas: canvas, slot: readoutSlot, ctx: ctx, pal: pal, skew: 0.08, showSubtitle: true)

        // 5. Lower Frameless Aerospace Telemetry Deck
        let footerRect = DashRect(x: work.minX + mWx(m, 14.0), y: footerTop, width: work.width - mWx(m, 28.0), height: footerH)
        ThemeClusterHelpers.drawStandardFooterDeck(canvas: canvas, rect: footerRect, ctx: ctx, pal: pal, m: m, accent: pal.accentPrimary)

        canvas.restore()
    }

    private static func drawCompassTape(
        canvas: DashCanvas,
        cx: Double,
        y: Double,
        width: Double,
        headingDeg: Double,
        pal: DashThemePalette,
        m: DashScaleMetrics
    ) {
        let halfW = width * 0.5
        let clipR = DashRect(x: cx - halfW, y: y - mHy(m, 12.0), width: width, height: mHy(m, 24.0))
        canvas.save()
        canvas.clipRect(rect: clipR)
        canvas.drawLine(x1: cx - halfW, y1: y + mHy(m, 8.0), x2: cx + halfW, y2: y + mHy(m, 8.0), color: withAlpha(pal.accentPrimary, 0.32), width: mLine(m, 1.4))

        let pxPerDeg = width / 90.0
        let baseStep = floorInt(headingDeg / 15.0) * 15
        let cardinals: [Int: String] = [0: "N", 45: "NE", 90: "E", 135: "SE", 180: "S", 225: "SW", 270: "W", 315: "NW"]
        for offset in stride(from: -60, through: 60, by: 15) {
            let rawDeg = baseStep + offset
            let normDeg = ((rawDeg % 360) + 360) % 360
            var diff = toDouble(rawDeg) - headingDeg
            if diff > 180.0 { diff -= 360.0 }
            if diff < -180.0 { diff += 360.0 }
            let tx = cx + diff * pxPerDeg
            let isCard = cardinals[normDeg] != nil
            canvas.drawLine(
                x1: tx, y1: y + mHy(m, isCard ? 1.0 : 4.0),
                x2: tx, y2: y + mHy(m, 8.0),
                color: withAlpha(pal.accentPrimary, isCard ? 0.85 : 0.45),
                width: mLine(m, 1.5)
            )
            if let lbl = cardinals[normDeg] {
                canvas.drawText(text: lbl, x: tx, y: y - mHy(m, 4.0), size: mSp(m, 10.5), weight: .heavy, color: pal.textSecondary, align: .center)
            }
        }
        canvas.restore()

        // Center heading caret
        let caret = DashPath()
        caret.moveTo(cx, y + mHy(m, 9.0))
        caret.lineTo(cx - mPx(m, 4.5), y + mHy(m, 14.0))
        caret.lineTo(cx + mPx(m, 4.5), y + mHy(m, 14.0))
        caret.close()
        canvas.fillPath(path: caret, color: pal.accentPrimary)
    }
}
