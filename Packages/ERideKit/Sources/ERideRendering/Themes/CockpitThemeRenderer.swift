import ERideDomain
import Foundation

/// Theme 2 (Default): Virtual Cockpit 超跑座舱 — machined metallic speed dial with sweeping red needle,
/// upper-left crossfading power/G sub-dial <-> sport-bezel Mercator navigation, and frameless lower deck.
enum CockpitThemeRenderer {
    private static let palette = DashThemePalette(
        isDark: true,
        bgPrimary: rgba(0.0, 0.0, 0.0),
        surfaceFill: rgba(10.0, 13.0, 19.0, 0.92),
        surfaceStroke: rgba(196.0, 208.0, 232.0, 0.45),
        trackFill: rgba(255.0, 255.0, 255.0, 0.10),
        textPrimary: rgba(248.0, 251.0, 255.0),
        textSecondary: rgba(212.0, 222.0, 240.0),
        textMuted: rgba(164.0, 176.0, 198.0),
        accentPrimary: rgba(246.0, 28.0, 48.0),
        accentSecondary: rgba(218.0, 228.0, 244.0),
        accentWarn: rgba(255.0, 182.0, 68.0),
        accentDanger: rgba(255.0, 38.0, 58.0),
        accentRegen: rgba(68.0, 240.0, 196.0)
    )

    static func render(
        canvas: DashCanvas,
        powerFX: CanvasPowerFXState,
        reactiveFX: ReactiveThemeState,
        snapshot s: CanvasTelemetrySnapshot
    ) {
        let ctx = beginReactiveThemeFrame(
            themeKey: "cockpit",
            canvas: canvas,
            state: reactiveFX,
            powerFX: powerFX,
            s: s
        )
        let pal = palette
        let stage = resolveResponsiveStage(ctx: ctx, policy: .swapUpperLeftWidget)
        let m = ctx.metrics

        // Full-bleed pitch black base (or custom wallpaper + riding veil)
        _ = drawThemeBackdrop(canvas: canvas, ctx: ctx, fallbackOuterColor: pal.bgPrimary)

        canvas.save()
        canvas.clipOutKeepouts()

        let work = stage.workRect
        let footerH = mHy(m, 52.0)
        let footerTop = work.maxY - footerH
        let hero = stage.upperHeroSlot.rect
        let mainCx = hero.midX
        let mainCy = work.minY + (footerTop - work.minY) * 0.50
        let mainOuterR = dMax(58.0, dMin(hero.width * 0.47, (footerTop - work.minY) * 0.46))

        // Ambient metallic halo behind central speedometer
        canvas.drawRadialGradient(
            cx: mainCx, cy: mainCy, radius: mainOuterR * 1.16,
            colors: [rgba(52.0, 64.0, 84.0, 0.28), rgba(22.0, 28.0, 38.0, 0.14), rgba(0.0, 0.0, 0.0, 0.0)],
            locations: [0.0, 0.72, 1.0]
        )

        // 1. Upper-Left / Mirrored Slot: Sport-Bezel Nav Viewport <-> Machined Power / G Sub-Dial
        drawNavViewportWidget(
            canvas: canvas,
            slot: stage.navSlot,
            slideOffsetX: stage.navSlideOffsetX,
            ctx: ctx,
            pal: pal,
            frameStyle: .sportBezel
        )

        if stage.upperAltSlot.isVisible {
            drawPowerSubDial(canvas: canvas, slot: stage.upperAltSlot, ctx: ctx, pal: pal, m: m)
        }

        // 2. Central Machined Speedometer Dial
        drawMainSpeedDial(canvas: canvas, cx: mainCx, cy: mainCy, outerR: mainOuterR, ctx: ctx, pal: pal, m: m)

        // 3. Lower-Right Wing (below floating keepout on 5" screens): Load + Source/Clock
        let rightZoneX0 = mainCx + mainOuterR + mWx(m, 14.0)
        let rightZoneX1 = work.maxX - mWx(m, 12.0)
        if rightZoneX1 - rightZoneX0 >= mWx(m, 118.0) {
            let wingTop = dMax(work.minY + mHy(m, 12.0), stage.midLoadSlot.rect.minY)
            let wingRect = DashRect(x: rightZoneX0, y: wingTop, width: rightZoneX1 - rightZoneX0, height: dMax(50.0, footerTop - wingTop - mHy(m, 8.0)))
            let info = sourceIndicator(s: s, darkStyle: true)
            canvas.fillCircle(cx: wingRect.minX + mPx(m, 4.0), cy: wingRect.minY + mHy(m, 10.0), radius: mPx(m, 3.5), color: info.color)
            canvas.drawText(
                text: info.label, x: wingRect.minX + mPx(m, 13.0), y: wingRect.minY + mHy(m, 10.0),
                size: mSp(m, 11.5), weight: .bold, color: pal.textSecondary, align: .left, monoDigits: true
            )
            canvas.drawText(
                text: snapshotClockText(s), x: wingRect.maxX, y: wingRect.minY + mHy(m, 10.0),
                size: mSp(m, 13.5), weight: .heavy, color: pal.textPrimary, align: .right, monoDigits: true
            )
            let avgSlot = formatSingleMetric(kind: .avgSpeed, ctx: ctx, pal: pal)
            ThemeClusterHelpers.drawFramelessMetric(
                canvas: canvas, x: wingRect.minX, y: wingRect.minY + mHy(m, 46.0),
                slot: avgSlot, m: m, pal: pal, align: .left, valueSizePt: 20.0
            )
            let maxSlot = formatSingleMetric(kind: .maxSpeed, ctx: ctx, pal: pal)
            ThemeClusterHelpers.drawFramelessMetric(
                canvas: canvas, x: wingRect.maxX, y: wingRect.minY + mHy(m, 46.0),
                slot: maxSlot, m: m, pal: pal, align: .right, valueSizePt: 20.0
            )
            if hasBoostTankWidget(s: s) {
                drawBoostGaugeWidget(
                    canvas: canvas,
                    rect: DashRect(x: wingRect.minX, y: wingRect.maxY - mHy(m, 14.0), width: wingRect.width, height: mHy(m, 12.0)),
                    ctx: ctx,
                    pal: pal
                )
            }
        }

        // 4. Lower Frameless Telemetry Deck (Trip, Priority TPMS / Range, Battery)
        let footerRect = DashRect(x: work.minX + mWx(m, 14.0), y: footerTop, width: work.width - mWx(m, 28.0), height: footerH)
        ThemeClusterHelpers.drawStandardFooterDeck(canvas: canvas, rect: footerRect, ctx: ctx, pal: pal, m: m, accent: pal.accentSecondary)

        canvas.restore()
    }

    private static func drawMainSpeedDial(
        canvas: DashCanvas,
        cx: Double,
        cy: Double,
        outerR: Double,
        ctx: DashThemeContext,
        pal: DashThemePalette,
        m: DashScaleMetrics
    ) {
        let faceR = outerR - mPx(m, 5.5)
        let startDeg = 135.0
        let sweepDeg = 270.0
        let speedFrac = dClamp(ctx.fx.speedFrac, 0.0, 1.0)
        let redGlow = dClamp(ctx.fx.redlineGlow, 0.0, 1.0)

        // Deep brushed dial face
        canvas.drawRadialGradient(
            cx: cx, cy: cy - faceR * 0.14, radius: faceR,
            colors: [rgba(24.0, 30.0, 42.0, 0.96), rgba(8.0, 11.0, 16.0, 0.98), rgba(3.0, 4.0, 8.0, 1.0)],
            locations: [0.0, 0.65, 1.0]
        )

        // Redline sector band (top 22% of sweep)
        let redStart = startDeg + sweepDeg * 0.78
        let redEnd = startDeg + sweepDeg
        let redWedge = ThemeClusterHelpers.buildAnnularWedgePath(
            cx: cx, cy: cy, innerR: faceR * 0.80, outerR: faceR * 0.93,
            startDeg: redStart, endDeg: redEnd, steps: 16
        )
        canvas.fillPath(path: redWedge, color: withAlpha(pal.accentDanger, 0.24 + 0.34 * redGlow))

        // Active crimson speed trail behind needle
        if speedFrac > 0.01 {
            let activeEnd = startDeg + sweepDeg * speedFrac
            canvas.drawArc(
                cx: cx, cy: cy, radius: faceR * 0.865,
                startDeg: startDeg, endDeg: activeEnd,
                color: withAlpha(pal.accentPrimary, 0.30),
                lineWidth: dMax(2.0, faceR * 0.12), cap: .butt
            )
            canvas.drawArc(
                cx: cx, cy: cy, radius: faceR * 0.92,
                startDeg: startDeg, endDeg: activeEnd,
                color: withAlpha(pal.accentPrimary, 0.95),
                lineWidth: mLine(m, 3.0), cap: .round
            )
        }

        // Major + minor precision ticks and scale numerals (cached as transparent lossless bitmap on CG backend)
        let maxScale = iMax(25, roundInt(ctx.s.maxScaleKmh))
        let majorLineW = mLine(m, 2.4)
        let minorLineW = mLine(m, 1.4)
        if let cgCanvas = canvas as? CoreGraphicsDashCanvas {
            let tickKey = "cockpit_ticks_\(Int((faceR * 100.0).rounded()))_\(maxScale)_\(Int((majorLineW * 100.0).rounded()))_\(Int((minorLineW * 100.0).rounded()))"
            cgCanvas.drawCachedTransparentSprite(
                cacheKey: tickKey,
                cx: cx,
                cy: cy,
                halfExtent: faceR + 4.0
            ) { subCanvas, localCx, localCy in
                drawMainDialTicksAndNumerals(
                    canvas: subCanvas,
                    cx: localCx,
                    cy: localCy,
                    faceR: faceR,
                    startDeg: startDeg,
                    sweepDeg: sweepDeg,
                    maxScale: maxScale,
                    majorLineW: majorLineW,
                    minorLineW: minorLineW,
                    pal: pal
                )
            }
        } else {
            drawMainDialTicksAndNumerals(
                canvas: canvas,
                cx: cx,
                cy: cy,
                faceR: faceR,
                startDeg: startDeg,
                sweepDeg: sweepDeg,
                maxScale: maxScale,
                majorLineW: majorLineW,
                minorLineW: minorLineW,
                pal: pal
            )
        }

        // Machined chrome outer bezel
        ThemeClusterHelpers.drawMachinedChromeBezel(
            canvas: canvas, cx: cx, cy: cy, radius: outerR,
            outerWidth: dClamp(outerR * 0.042, 3.2, 6.2)
        )

        // Sweeping luminous red needle
        let needleDeg = startDeg + sweepDeg * speedFrac
        ThemeClusterHelpers.drawTaperedNeedle(
            canvas: canvas, cx: cx, cy: cy, angleDeg: needleDeg,
            tipRadius: faceR * 0.85, tailRadius: faceR * 0.20,
            halfBaseWidth: dClamp(faceR * 0.032, 2.4, 4.4),
            color: pal.accentPrimary, glowColor: pal.accentDanger
        )

        // Digital speed readout & unit in lower dial opening
        let speedStr = dashboardSpeedText(ctx.s, honestMissing: false)
        canvas.drawGradientText(
            text: speedStr,
            x: cx, y: cy + faceR * 0.34,
            size: dClamp(faceR * 0.42, 32.0, 62.0),
            colors: [rgba(255.0, 255.0, 255.0), mixColor(rgba(218.0, 228.0, 245.0), pal.accentPrimary, redGlow)],
            glowColor: withAlpha(pal.accentPrimary, 0.35 + 0.35 * redGlow),
            skew: 0.08, align: .center, kern: -1.2, horizontal: false
        )
        canvas.drawText(
            text: "KM/H",
            x: cx, y: cy + faceR * 0.62,
            size: dClamp(faceR * 0.105, 9.5, 14.0),
            weight: .heavy, color: pal.textMuted, align: .center, kern: 1.2
        )

        // Riding gear badge inside upper dial arch when present
        drawMotoGearBadge(canvas: canvas, cx: cx, cy: cy - faceR * 0.34, size: dClamp(faceR * 0.16, 13.0, 22.0), ctx: ctx, pal: pal)
    }

    private static func drawPowerSubDial(
        canvas: DashCanvas,
        slot: SlotPlacement,
        ctx: DashThemeContext,
        pal: DashThemePalette,
        m: DashScaleMetrics
    ) {
        let r = slot.rect
        let a = dClamp(slot.alpha, 0.0, 1.0)
        let cx = r.midX
        let cy = r.midY
        let outerR = dMax(42.0, dMin(r.width, r.height) * 0.45)
        let faceR = outerR - mPx(m, 4.0)

        canvas.drawRadialGradient(
            cx: cx, cy: cy, radius: faceR,
            colors: [rgba(20.0, 26.0, 38.0, 0.94 * a), rgba(6.0, 8.0, 14.0, 0.98 * a)],
            locations: [0.0, 1.0]
        )

        drawPowerArc(
            canvas: canvas,
            cx: cx, cy: cy, radius: faceR * 0.82,
            lineWidth: dMax(4.0, faceR * 0.14),
            startDeg: 135.0, regenSweep: 45.0, outputSweep: 225.0,
            segments: 20,
            reading: ctx.power,
            dark: true
        )

        ThemeClusterHelpers.drawMachinedChromeBezel(
            canvas: canvas, cx: cx, cy: cy, radius: outerR,
            outerWidth: dClamp(outerR * 0.045, 2.6, 4.8),
            withTopBloom: false, alpha: a
        )

        let loadSlot = SlotPlacement(
            rect: DashRect(x: cx - faceR * 0.72, y: cy - faceR * 0.36, width: faceR * 1.44, height: faceR * 0.78),
            alpha: a,
            scale: dClamp(faceR / 96.0, 0.56, 0.82)
        )
        drawSharedLoadReadoutWidget(canvas: canvas, slot: loadSlot, ctx: ctx, pal: pal, skew: 0.06, showSubtitle: false)

        let subTag = ctx.signals.hasPower ? "POWER · \(ctx.power.level.en)" : "LONGITUDINAL G"
        canvas.drawText(
            text: subTag, x: cx, y: cy + faceR * 0.52,
            size: mSp(m, 10.5), weight: .bold,
            color: withAlpha(pal.textMuted, a), align: .center, kern: 0.8
        )
    }

    private static func drawMainDialTicksAndNumerals(
        canvas: DashCanvas,
        cx: Double,
        cy: Double,
        faceR: Double,
        startDeg: Double,
        sweepDeg: Double,
        maxScale: Int,
        majorLineW: Double,
        minorLineW: Double,
        pal: DashThemePalette
    ) {
        let majorCount = 8
        let totalTicks = majorCount * 4
        for i in 0...totalTicks {
            let u = toDouble(i) / toDouble(totalTicks)
            let deg = startDeg + sweepDeg * u
            let rad = deg * DASH_PI / 180.0
            let isMajor = (i % 4 == 0)
            let isRed = u >= 0.78
            let innerF = isMajor ? 0.77 : 0.84
            let outerF = 0.92
            let col = isRed
                ? withAlpha(pal.accentDanger, isMajor ? 0.96 : 0.65)
                : withAlpha(pal.textPrimary, isMajor ? 0.92 : 0.42)
            canvas.drawLine(
                x1: cx + dCos(rad) * (faceR * innerF), y1: cy + dSin(rad) * (faceR * innerF),
                x2: cx + dCos(rad) * (faceR * outerF), y2: cy + dSin(rad) * (faceR * outerF),
                color: col, width: isMajor ? majorLineW : minorLineW, cap: .round
            )
            if isMajor {
                let val = roundInt(toDouble(maxScale) * u)
                let labelR = faceR * 0.64
                canvas.drawText(
                    text: "\(val)",
                    x: cx + dCos(rad) * labelR,
                    y: cy + dSin(rad) * labelR,
                    size: dClamp(faceR * 0.115, 9.5, 16.0),
                    weight: .bold,
                    color: isRed ? pal.accentDanger : pal.textSecondary,
                    align: .center,
                    monoDigits: true
                )
            }
        }
    }
}
