import ERideDomain
import Foundation

/// Theme 9: Track Telemetry 赛道遥测 — pit-wall motorsport cluster with 36-segment shift light bar,
/// high-precision tenth-km/h digital speed (`48.2`), controller/motor thermal strip, embedded nav & TPMS.
enum TrackThemeRenderer {
    private static let palette = DashThemePalette(
        isDark: true,
        bgPrimary: rgba(4.0, 6.0, 8.0),
        surfaceFill: rgba(12.0, 16.0, 20.0, 0.92),
        surfaceStroke: rgba(164.0, 255.0, 36.0, 0.45),
        trackFill: rgba(255.0, 255.0, 255.0, 0.10),
        textPrimary: rgba(248.0, 252.0, 250.0),
        textSecondary: rgba(196.0, 214.0, 204.0),
        textMuted: rgba(132.0, 148.0, 140.0),
        accentPrimary: rgba(164.0, 255.0, 36.0),
        accentSecondary: rgba(0.0, 224.0, 255.0),
        accentWarn: rgba(255.0, 198.0, 24.0),
        accentDanger: rgba(255.0, 44.0, 66.0),
        accentRegen: rgba(34.0, 232.0, 152.0)
    )

    static func render(
        canvas: DashCanvas,
        powerFX: CanvasPowerFXState,
        reactiveFX: ReactiveThemeState,
        snapshot s: CanvasTelemetrySnapshot
    ) {
        let ctx = beginReactiveThemeFrame(
            themeKey: "track",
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

        // 1. Navigation Viewport <-> Thermal & Bus Telemetry Wing
        drawNavViewportWidget(
            canvas: canvas,
            slot: stage.navSlot,
            slideOffsetX: stage.navSlideOffsetX,
            ctx: ctx,
            pal: pal,
            frameStyle: .sportBezel
        )
        if stage.upperAltSlot.isVisible {
            drawTrackThermalWing(canvas: canvas, slot: stage.upperAltSlot, ctx: ctx, pal: pal, m: m)
        }

        // 2. Hero: 36-Segment Shift-Light Bar + Tenth-km/h Precision Speed
        let hero = stage.upperHeroSlot.rect
        let shiftRect = DashRect(x: hero.minX + mWx(m, 8.0), y: hero.minY + mHy(m, 10.0), width: dMax(80.0, hero.width - mWx(m, 16.0)), height: mHy(m, 16.0))
        ThemeClusterHelpers.drawSegmentedBar(
            canvas: canvas, rect: shiftRect, segments: 32,
            fillFrac: dMax(ctx.fx.speedFrac, ctx.fx.loadOutFrac * 0.90),
            peakFrac: ctx.fx.loadHoldFrac,
            lowColor: pal.accentPrimary, midColor: pal.accentWarn, highColor: pal.accentDanger,
            trackColor: pal.trackFill
        )

        let whole = iMax(0, floorInt(dMax(0.0, s.speedKmh)))
        let tenth = iMax(0, roundInt((dMax(0.0, s.speedKmh) - toDouble(whole)) * 10.0)) % 10
        let wholeStr = "\(whole)"
        let cy = hero.midY + mHy(m, 14.0)
        let speedCol = mixColor(pal.textPrimary, pal.accentDanger, ctx.fx.redlineGlow)

        canvas.drawText(
            text: wholeStr, x: hero.midX + mWx(m, 18.0), y: cy,
            size: mSp(m, strLen(wholeStr) >= 3 ? 96.0 : 114.0), weight: .heavy,
            color: speedCol, align: .right, monoDigits: true,
            glowColor: withAlpha(pal.accentPrimary, 0.28), skew: 0.06
        )
        canvas.drawText(
            text: ".\(tenth)", x: hero.midX + mWx(m, 22.0), y: cy + mHy(m, 18.0),
            size: mSp(m, 44.0), weight: .heavy,
            color: pal.accentPrimary, align: .left, monoDigits: true, skew: 0.06
        )
        canvas.drawText(
            text: "TRACK · KM/H", x: hero.midX, y: hero.maxY - mHy(m, 12.0),
            size: mSp(m, 12.5), weight: .heavy, color: pal.textMuted, align: .center, kern: 1.8
        )
        drawMotoGearBadge(canvas: canvas, cx: hero.maxX - mWx(m, 22.0), cy: shiftRect.maxY + mHy(m, 28.0), size: mSp(m, 24.0), ctx: ctx, pal: pal)

        // 3. Mid Band: Dual Power Bar + Unified Power/G Readout
        let mid = stage.midLoadSlot.rect
        let barRect = DashRect(x: mid.minX, y: mid.midY - mHy(m, 8.0), width: mid.width * 0.56, height: mHy(m, 16.0))
        drawPowerBar(canvas: canvas, rect: barRect, segments: 20, reading: ctx.power, dark: true, regenShare: 0.14, skew: 3.0)
        let loadSlot = SlotPlacement(
            rect: DashRect(x: barRect.maxX + mWx(m, 12.0), y: mid.y, width: dMax(80.0, mid.maxX - barRect.maxX - mWx(m, 12.0)), height: mid.height),
            alpha: 1.0, scale: 0.78
        )
        drawSharedLoadReadoutWidget(canvas: canvas, slot: loadSlot, ctx: ctx, pal: pal, skew: 0.06, showSubtitle: true)

        // 4. Lower Frameless Telemetry Deck
        let footerRect = DashRect(x: work.minX + mWx(m, 14.0), y: footerTop, width: work.width - mWx(m, 28.0), height: footerH)
        ThemeClusterHelpers.drawStandardFooterDeck(canvas: canvas, rect: footerRect, ctx: ctx, pal: pal, m: m, accent: pal.accentPrimary)

        canvas.restore()
    }

    private static func drawTrackThermalWing(
        canvas: DashCanvas,
        slot: SlotPlacement,
        ctx: DashThemeContext,
        pal: DashThemePalette,
        m: DashScaleMetrics
    ) {
        let r = slot.rect
        let a = dClamp(slot.alpha, 0.0, 1.0)
        ThemeClusterHelpers.drawFramelessStatusHeader(canvas: canvas, xLeft: r.minX, xRight: r.maxX, y: r.minY + mHy(m, 10.0), ctx: ctx, pal: pal, m: m)

        let rows: [(String, String, DashColor)] = [
            ("峰值极速", "\(fmt1(ctx.s.maxSpeedKmh)) km/h", pal.accentWarn),
            ("控温 / 电机", "\(ctx.s.controllerTempC.map { "\(roundInt($0))°" } ?? "--") / \(ctx.s.motorTempC.map { "\(roundInt($0))°" } ?? "--")", pal.accentSecondary),
            ("母线 / 电流", "\(ctx.s.busVoltageVolts.map { "\(fmt1($0))V" } ?? "--") · \(ctx.s.lineCurrentAmps.map { "\(fmt1($0))A" } ?? "--")", pal.accentPrimary)
        ]
        let startY = r.minY + mHy(m, 42.0)
        let rowStep = dMax(mHy(m, 34.0), (r.height - mHy(m, 46.0)) / 3.0)
        for (idx, item) in rows.enumerated() {
            let y = startY + toDouble(idx) * rowStep
            canvas.drawText(text: item.0, x: r.minX, y: y - mHy(m, 9.0), size: mSp(m, 11.0), weight: .bold, color: withAlpha(pal.textMuted, a), align: .left)
            canvas.drawText(text: item.1, x: r.minX, y: y + mHy(m, 8.0), size: mSp(m, 16.5), weight: .heavy, color: withAlpha(item.2, a), align: .left, monoDigits: true)
        }
    }
}
