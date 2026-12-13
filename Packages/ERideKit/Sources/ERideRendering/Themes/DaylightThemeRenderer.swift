import ERideDomain
import Foundation

/// Theme 10: Daylight Clean 极简高亮 — sun-readable light mode with pure off-white backdrop,
/// oversized dark tabular speed, high-contrast royal blue progress capsule, dark nav viewport, and inline TPMS.
enum DaylightThemeRenderer {
    private static let palette = DashThemePalette(
        isDark: false,
        bgPrimary: rgba(242.0, 245.0, 250.0),
        surfaceFill: rgba(255.0, 255.0, 255.0),
        surfaceStroke: rgba(212.0, 220.0, 234.0),
        trackFill: rgba(218.0, 226.0, 238.0),
        textPrimary: rgba(12.0, 18.0, 30.0),
        textSecondary: rgba(58.0, 72.0, 94.0),
        textMuted: rgba(108.0, 122.0, 144.0),
        accentPrimary: rgba(0.0, 102.0, 255.0),
        accentSecondary: rgba(14.0, 152.0, 92.0),
        accentWarn: rgba(228.0, 108.0, 12.0),
        accentDanger: rgba(220.0, 38.0, 48.0),
        accentRegen: rgba(12.0, 150.0, 90.0)
    )

    private static let navCardPalette = DashThemePalette(
        isDark: true,
        bgPrimary: rgba(16.0, 22.0, 34.0),
        surfaceFill: rgba(18.0, 26.0, 40.0),
        surfaceStroke: rgba(0.0, 102.0, 255.0, 0.55),
        trackFill: rgba(255.0, 255.0, 255.0, 0.14),
        textPrimary: rgba(250.0, 252.0, 255.0),
        textSecondary: rgba(190.0, 208.0, 232.0),
        textMuted: rgba(140.0, 160.0, 188.0),
        accentPrimary: rgba(38.0, 142.0, 255.0),
        accentSecondary: rgba(0.0, 208.0, 255.0),
        accentWarn: rgba(255.0, 174.0, 42.0),
        accentDanger: rgba(255.0, 68.0, 78.0),
        accentRegen: rgba(24.0, 220.0, 148.0)
    )

    static func render(
        canvas: DashCanvas,
        powerFX: CanvasPowerFXState,
        reactiveFX: ReactiveThemeState,
        snapshot s: CanvasTelemetrySnapshot
    ) {
        let pal = palette
        let ctx = beginReactiveThemeFrame(
            themeKey: "daylight",
            canvas: canvas,
            state: reactiveFX,
            powerFX: powerFX,
            s: s
        )
        let stage = resolveResponsiveStage(ctx: ctx, policy: .swapUpperLeftWidget)
        let m = ctx.metrics
        let sp = ctx.screen

        // Unpolluted flat high-contrast daylight backdrop across full screen
        canvas.fillRect(rect: DashRect(x: 0.0, y: 0.0, width: sp.width, height: sp.height), color: pal.bgPrimary)

        canvas.save()
        canvas.clipOutKeepouts()

        let wr = stage.workRect
        let bottomH = mHy(m, 58.0)
        let bottomTopY = wr.maxY - bottomH - mHy(m, 6.0)
        let upperBotY = bottomTopY - mHy(m, 10.0)
        let topPadY = wr.minY + mHy(m, 8.0)
        let ruleCol = rgba(15.0, 28.0, 52.0, 0.12)

        // 1. Left / Mirrored Wing: Dark High-Contrast Nav Viewport <-> Frameless Metric Stack
        drawNavViewportWidget(
            canvas: canvas,
            slot: stage.navSlot,
            slideOffsetX: stage.navSlideOffsetX,
            ctx: ctx,
            pal: navCardPalette,
            frameStyle: .sportBezel
        )

        if stage.upperAltSlot.isVisible {
            let altA = stage.upperAltSlot.alpha
            let wx = stage.upperAltSlot.rect.x + mWx(m, 6.0)
            let ww = dMax(80.0, stage.upperAltSlot.rect.width - mWx(m, 10.0))
            let spanH = dMax(96.0, upperBotY - topPadY)
            let halfH = (spanH - mHy(m, 10.0)) * 0.5

            drawDayAccentMetric(
                canvas: canvas,
                rect: DashRect(x: wx, y: topPadY, width: ww, height: halfH),
                title: s.vehicleTripDistanceKm != nil ? "原车里程" : "本次里程",
                value: fmt1(s.displayedTripDistanceKm),
                unit: "km",
                accent: pal.accentPrimary,
                pal: pal, m: m, alpha: altA
            )
            let secondSlot = resolveMetricSlot(blePrimary: .vehicleRange, gpsFallback: .compassHeading, ctx: ctx, pal: pal)
            drawDayAccentMetric(
                canvas: canvas,
                rect: DashRect(x: wx, y: topPadY + halfH + mHy(m, 10.0), width: ww, height: halfH),
                title: secondSlot.label,
                value: secondSlot.value,
                unit: secondSlot.unit.isEmpty ? "实时航向" : secondSlot.unit,
                accent: pal.accentSecondary,
                pal: pal, m: m, alpha: altA
            )
        }

        // 2. Center High-Contrast Frameless Speed Hero
        let heroR = stage.upperHeroSlot.rect
        let centerRect = DashRect(
            x: heroR.minX + mWx(m, 4.0),
            y: topPadY,
            width: dMax(120.0, heroR.width - mWx(m, 8.0)),
            height: dMax(110.0, upperBotY - topPadY)
        )

        let hdrSpan = dMin(centerRect.width - mWx(m, 20.0), mWx(m, 232.0))
        ThemeClusterHelpers.drawFramelessStatusHeader(
            canvas: canvas,
            xLeft: centerRect.midX - hdrSpan * 0.5,
            xRight: centerRect.midX + hdrSpan * 0.5,
            y: centerRect.minY + mHy(m, 18.0),
            ctx: ctx, pal: pal, m: m
        )

        let speedStr = dashboardSpeedText(s)
        let speedAccent = s.speedKmh >= s.maxScaleKmh * 0.75 ? pal.accentDanger : pal.accentPrimary
        let heroSpSz = mSp(m, strLen(speedStr) >= 3 ? 120.0 : 148.0)
        canvas.drawText(
            text: speedStr,
            x: centerRect.midX, y: centerRect.minY + centerRect.height * 0.45,
            size: heroSpSz, weight: .heavy, color: pal.textPrimary, align: .center, monoDigits: true
        )
        canvas.drawText(
            text: "KM/H",
            x: centerRect.midX, y: centerRect.minY + centerRect.height * 0.72,
            size: mSp(m, 19.0), weight: .heavy, color: speedAccent, align: .center
        )
        drawMotoGearBadge(canvas: canvas, cx: centerRect.maxX - mWx(m, 22.0), cy: centerRect.minY + mHy(m, 46.0), size: mSp(m, 22.0), ctx: ctx, pal: pal)

        // Speed capsule bar with clear tick scale
        let progRect = DashRect(
            x: centerRect.minX + mWx(m, 20.0),
            y: centerRect.maxY - mHy(m, 42.0),
            width: dMax(60.0, centerRect.width - mWx(m, 40.0)),
            height: mHy(m, 13.0)
        )
        canvas.drawPill(rect: progRect, fill: pal.trackFill, stroke: rgba(0.0, 0.0, 0.0, 0.0), radius: progRect.height * 0.5)
        if ctx.fx.speedFrac > 0.01 {
            let litW = dMax(progRect.height, progRect.width * ctx.fx.speedFrac)
            canvas.drawPill(
                rect: DashRect(x: progRect.minX, y: progRect.minY, width: litW, height: progRect.height),
                fill: speedAccent, stroke: rgba(0.0, 0.0, 0.0, 0.0), radius: progRect.height * 0.5
            )
        }
        let maxS = iMax(25, roundInt(s.maxScaleKmh))
        let stepS = maxS == 25 ? 5 : iMax(10, maxS / 4)
        var v = 0
        while v <= maxS {
            let tx = progRect.minX + progRect.width * (toDouble(v) / toDouble(maxS))
            canvas.drawText(
                text: "\(v)", x: tx, y: centerRect.maxY - mHy(m, 14.0),
                size: mSp(m, 11.5), weight: .bold, color: pal.textMuted, align: .center, monoDigits: true
            )
            v += stepS
        }

        // 3. Right Wing Unified Power <-> G Load Readout (below floating keepout)
        let rightX0 = centerRect.maxX + mWx(m, 12.0)
        let rightX1 = stage.lowerRightSlot.rect.maxX - mWx(m, 6.0)
        if rightX1 - rightX0 >= mWx(m, 128.0) {
            let loadTop = dMax(topPadY, stage.midLoadSlot.rect.minY)
            let loadRect = DashRect(x: rightX0, y: loadTop, width: rightX1 - rightX0, height: dMax(72.0, upperBotY - loadTop))
            canvas.drawLine(x1: rightX0 - mWx(m, 6.0), y1: loadTop + mHy(m, 8.0), x2: rightX0 - mWx(m, 6.0), y2: upperBotY - mHy(m, 8.0), color: ruleCol, width: mLine(m, 1.4))
            drawSharedLoadReadoutWidget(canvas: canvas, slot: SlotPlacement(rect: loadRect, alpha: 1.0, scale: 0.78), ctx: ctx, pal: pal, skew: 0.0, showSubtitle: true)
        }

        // 4. Bottom Sun-Readable Strip (Avg Speed | Priority TPMS / Max Speed | Battery & Voltage)
        let botLeft = stage.lowerLeftSlot.rect.minX + mWx(m, 6.0)
        let botRight = stage.lowerRightSlot.rect.maxX - mWx(m, 6.0)
        let botRect = DashRect(x: botLeft, y: bottomTopY, width: dMax(160.0, botRight - botLeft), height: bottomH)
        canvas.drawLine(x1: botRect.minX, y1: botRect.minY + mHy(m, 2.0), x2: botRect.maxX, y2: botRect.minY + mHy(m, 2.0), color: ruleCol, width: mLine(m, 1.6))

        let bat = ctx.battery
        let batSummary: String
        if let vt = bat.voltageText {
            batSummary = bat.percent != nil ? "\(vt) · \(bat.percentText)" : "电压 \(vt)"
        } else {
            batSummary = bat.compactLabel
        }
        let batColor: DashColor
        if let p = bat.percent {
            batColor = p <= 20 ? pal.accentDanger : (p <= 40 ? pal.accentWarn : pal.accentSecondary)
        } else {
            batColor = bat.voltageText != nil ? pal.accentPrimary : pal.textMuted
        }

        canvas.drawText(
            text: "均速 \(fmt1(s.avgSpeedKmh)) km/h",
            x: botRect.minX + mWx(m, 12.0), y: botRect.midY,
            size: mSp(m, 15.5), weight: .bold, color: pal.textPrimary, align: .left, monoDigits: true
        )
        if hasPriorityTirePressure(ctx) {
            let tpW = dMin(mWx(m, 224.0), botRect.width * 0.42)
            let tpH = mHy(m, 24.0)
            drawTirePressureWidget(
                canvas: canvas,
                rect: DashRect(x: botRect.midX - tpW * 0.5, y: botRect.midY - tpH * 0.5, width: tpW, height: tpH),
                ctx: ctx, pal: pal
            )
        } else {
            canvas.drawText(
                text: "极速 \(fmt1(s.maxSpeedKmh)) km/h",
                x: botRect.midX, y: botRect.midY,
                size: mSp(m, 15.5), weight: .bold, color: pal.accentWarn, align: .center, monoDigits: true
            )
        }
        canvas.drawText(
            text: batSummary,
            x: botRect.maxX - mWx(m, 12.0), y: botRect.midY,
            size: mSp(m, 15.5), weight: .heavy, color: batColor, align: .right, monoDigits: true
        )

        canvas.restore()
    }

    private static func drawDayAccentMetric(
        canvas: DashCanvas,
        rect: DashRect,
        title: String,
        value: String,
        unit: String,
        accent: DashColor,
        pal: DashThemePalette,
        m: DashScaleMetrics,
        alpha: Double
    ) {
        canvas.fillRect(
            rect: DashRect(x: rect.minX + mWx(m, 4.0), y: rect.minY + mHy(m, 12.0), width: mWx(m, 4.0), height: mHy(m, 16.0)),
            color: withAlpha(accent, alpha)
        )
        canvas.drawText(
            text: title, x: rect.minX + mWx(m, 14.0), y: rect.minY + mHy(m, 20.0),
            size: mSp(m, 13.5), weight: .bold, color: withAlpha(pal.textSecondary, alpha), align: .left
        )
        canvas.drawText(
            text: value, x: rect.midX, y: rect.minY + rect.height * 0.56,
            size: mSp(m, strLen(value) >= 6 ? 26.0 : 34.0), weight: .heavy,
            color: withAlpha(pal.textPrimary, alpha), align: .center, monoDigits: true
        )
        canvas.drawText(
            text: unit, x: rect.midX, y: rect.maxY - mHy(m, 14.0),
            size: mSp(m, 12.0), weight: .bold, color: withAlpha(pal.textMuted, alpha), align: .center
        )
    }
}
