import ERideDomain
import Foundation

/// Theme 7: Moto Pro 竞速机车 — superbike stepped climbing tachometer band, lean-angle bank gauge,
/// prominent riding gear badge, G-force staircase, embedded Mercator nav, and priority TPMS.
enum MotoProThemeRenderer {
    private static let palette = DashThemePalette(
        isDark: true,
        bgPrimary: rgba(3.0, 5.0, 10.0),
        surfaceFill: rgba(10.0, 14.0, 22.0, 0.90),
        surfaceStroke: rgba(0.0, 212.0, 255.0, 0.42),
        trackFill: rgba(255.0, 255.0, 255.0, 0.10),
        textPrimary: rgba(248.0, 252.0, 255.0),
        textSecondary: rgba(190.0, 212.0, 236.0),
        textMuted: rgba(128.0, 146.0, 172.0),
        accentPrimary: rgba(0.0, 218.0, 255.0),
        accentSecondary: rgba(255.0, 174.0, 28.0),
        accentWarn: rgba(255.0, 184.0, 36.0),
        accentDanger: rgba(255.0, 48.0, 68.0),
        accentRegen: rgba(38.0, 236.0, 152.0)
    )

    static func render(
        canvas: DashCanvas,
        powerFX: CanvasPowerFXState,
        reactiveFX: ReactiveThemeState,
        snapshot s: CanvasTelemetrySnapshot
    ) {
        let ctx = beginReactiveThemeFrame(
            themeKey: "motopro",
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

        // 1. Navigation Viewport <-> Lean & Cruise Telemetry Wing
        drawNavViewportWidget(
            canvas: canvas,
            slot: stage.navSlot,
            slideOffsetX: stage.navSlideOffsetX,
            ctx: ctx,
            pal: pal,
            frameStyle: .sportBezel
        )
        if stage.upperAltSlot.isVisible {
            drawLeanAngleGauge(canvas: canvas, slot: stage.upperAltSlot, ctx: ctx, pal: pal, m: m)
        }

        // 2. Superbike Climbing Stepped Tachometer + Giant Speed + Gear
        let hero = stage.upperHeroSlot.rect
        let barCount = 22
        let tachH = mHy(m, 54.0)
        let tachX0 = hero.minX + mWx(m, 8.0)
        let tachW = dMax(80.0, hero.width - mWx(m, 16.0))
        let tachBaseY = hero.minY + tachH + mHy(m, 8.0)
        let gap = mWx(m, 3.0)
        let segW = dMax(3.0, (tachW - gap * toDouble(barCount - 1)) / toDouble(barCount))
        let tachFill = dMax(ctx.fx.speedFrac, ctx.fx.loadOutFrac * 0.92)

        for i in 0..<barCount {
            let u = (toDouble(i) + 0.5) / toDouble(barCount)
            let climb = 0.28 + 0.72 * pow(u, 0.72)
            let h = tachH * climb
            let sx = tachX0 + toDouble(i) * (segW + gap)
            let lit = u <= tachFill
            let col: DashColor
            if lit {
                col = u >= 0.80 ? pal.accentDanger : (u >= 0.58 ? pal.accentWarn : pal.accentPrimary)
            } else {
                col = pal.trackFill
            }
            canvas.fillRect(rect: DashRect(x: sx, y: tachBaseY - h, width: segW, height: h), color: col)
        }

        let speedStr = dashboardSpeedText(s)
        let speedY = tachBaseY + (hero.maxY - tachBaseY) * 0.50
        canvas.drawGradientText(
            text: speedStr, x: hero.midX - mWx(m, 14.0), y: speedY,
            size: mSp(m, strLen(speedStr) >= 3 ? 98.0 : 114.0),
            colors: [rgba(255.0, 255.0, 255.0), mixColor(pal.accentPrimary, pal.accentDanger, ctx.fx.redlineGlow)],
            glowColor: withAlpha(pal.accentPrimary, 0.42),
            skew: 0.10, align: .center, kern: -1.5, horizontal: false
        )
        canvas.drawText(
            text: "KM/H", x: hero.midX - mWx(m, 14.0), y: hero.maxY - mHy(m, 12.0),
            size: mSp(m, 13.0), weight: .heavy, color: pal.textMuted, align: .center, kern: 1.5
        )
        drawMotoGearBadge(canvas: canvas, cx: hero.maxX - mWx(m, 26.0), cy: speedY, size: mSp(m, 30.0), ctx: ctx, pal: pal)

        // 3. Mid Band: G-Force Staircase + Unified Power/G Load Readout
        let mid = stage.midLoadSlot.rect
        let gBoxW = mid.width * 0.52
        drawGForceMiniBar(canvas: canvas, centerX: mid.minX + gBoxW * 0.5, y: mid.midY, width: dMax(80.0, gBoxW - mWx(m, 64.0)), g: s.longitudinalG, dark: true)
        let loadSlot = SlotPlacement(
            rect: DashRect(x: mid.minX + gBoxW + mWx(m, 10.0), y: mid.y, width: dMax(80.0, mid.width - gBoxW - mWx(m, 10.0)), height: mid.height),
            alpha: 1.0, scale: 0.78
        )
        drawSharedLoadReadoutWidget(canvas: canvas, slot: loadSlot, ctx: ctx, pal: pal, skew: 0.08, showSubtitle: true)

        // 4. Lower Frameless Telemetry Deck
        let footerRect = DashRect(x: work.minX + mWx(m, 14.0), y: footerTop, width: work.width - mWx(m, 28.0), height: footerH)
        ThemeClusterHelpers.drawStandardFooterDeck(canvas: canvas, rect: footerRect, ctx: ctx, pal: pal, m: m, accent: pal.accentPrimary)

        canvas.restore()
    }

    private static func drawLeanAngleGauge(
        canvas: DashCanvas,
        slot: SlotPlacement,
        ctx: DashThemeContext,
        pal: DashThemePalette,
        m: DashScaleMetrics
    ) {
        let r = slot.rect
        let a = dClamp(slot.alpha, 0.0, 1.0)
        let cx = r.midX
        let cy = r.midY + mHy(m, 8.0)
        let rad = dMax(34.0, dMin(r.width * 0.42, r.height * 0.46))

        canvas.drawArc(cx: cx, cy: cy, radius: rad, startDeg: 210.0, endDeg: 330.0, color: withAlpha(pal.trackFill, a), lineWidth: mLine(m, 5.0), cap: .round)

        let lean = dClamp(ctx.s.leanAngleDeg, -60.0, 60.0)
        let topDeg = 270.0
        let leanDeg = topDeg + lean
        let col = dAbs(lean) >= 35.0 ? pal.accentDanger : (dAbs(lean) >= 22.0 ? pal.accentWarn : pal.accentPrimary)
        if dAbs(lean) > 1.0 {
            canvas.drawArc(cx: cx, cy: cy, radius: rad, startDeg: dMin(topDeg, leanDeg), endDeg: dMax(topDeg, leanDeg), color: withAlpha(col, a), lineWidth: mLine(m, 6.0), cap: .round)
        }

        canvas.drawText(
            text: "\(roundInt(dAbs(lean)))°", x: cx, y: cy - mHy(m, 6.0),
            size: mSp(m, 30.0), weight: .heavy, color: withAlpha(pal.textPrimary, a), align: .center, monoDigits: true
        )
        canvas.drawText(
            text: "倾角 L\(roundInt(ctx.s.maxLeftLeanDeg))° · R\(roundInt(ctx.s.maxRightLeanDeg))°",
            x: cx, y: cy + mHy(m, 26.0),
            size: mSp(m, 11.5), weight: .bold, color: withAlpha(pal.textMuted, a), align: .center, monoDigits: true
        )
        ThemeClusterHelpers.drawFramelessStatusHeader(canvas: canvas, xLeft: r.minX, xRight: r.maxX, y: r.minY + mHy(m, 8.0), ctx: ctx, pal: pal, m: m)
    }
}
