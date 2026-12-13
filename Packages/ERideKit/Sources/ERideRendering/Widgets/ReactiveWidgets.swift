import ERideDomain
import Foundation

// MARK: - Frameless Pluggable Widgets & Dual-Mode Slot Resolvers

public enum MetricKind: String, Equatable, Hashable, Sendable {
    case tripDistance
    case maxSpeed
    case avgSpeed
    case vehicleBattery
    case batteryVoltage
    case vehicleRange
    case peakPower
    case clock
    case sourceStatus
    case compassHeading
    case phoneBattery
}

public struct ResolvedMetricSlot: Equatable, Sendable {
    public let kind: MetricKind
    public let label: String
    public let value: String
    public let unit: String
    public let color: DashColor
    public let isPlaceholder: Bool
}

public func formatSingleMetric(
    kind: MetricKind,
    ctx: DashThemeContext,
    pal: DashThemePalette
) -> ResolvedMetricSlot {
    let s = ctx.s
    let bat = ctx.battery
    switch kind {
    case .tripDistance:
        return ResolvedMetricSlot(kind: kind, label: "里程", value: fmt1(dMax(0.0, s.displayedTripDistanceKm)), unit: "km", color: pal.textPrimary, isPlaceholder: false)
    case .maxSpeed:
        return ResolvedMetricSlot(kind: kind, label: "极速", value: fmt1(dMax(0.0, s.maxSpeedKmh)), unit: "km/h", color: pal.accentWarn, isPlaceholder: false)
    case .avgSpeed:
        return ResolvedMetricSlot(kind: kind, label: "均速", value: fmt1(dMax(0.0, s.avgSpeedKmh)), unit: "km/h", color: pal.accentSecondary, isPlaceholder: false)
    case .vehicleBattery:
        if let pct = bat.percent {
            let col = pct <= 15 ? pal.accentDanger : (pct <= 28 ? pal.accentWarn : pal.accentRegen)
            return ResolvedMetricSlot(kind: kind, label: bat.tag, value: "\(pct)", unit: "%", color: col, isPlaceholder: false)
        } else if let vt = bat.voltageText {
            return ResolvedMetricSlot(kind: kind, label: "电压", value: vt, unit: "", color: pal.accentPrimary, isPlaceholder: false)
        } else {
            return ResolvedMetricSlot(kind: kind, label: "电量", value: "--", unit: "", color: pal.textMuted, isPlaceholder: true)
        }
    case .batteryVoltage:
        if let v = bat.voltageVolts {
            return ResolvedMetricSlot(kind: kind, label: "电压", value: fmt1(v), unit: "V", color: pal.accentPrimary, isPlaceholder: false)
        }
        return ResolvedMetricSlot(kind: kind, label: "电压", value: "--", unit: "", color: pal.textMuted, isPlaceholder: true)
    case .vehicleRange:
        if let rng = s.vehicleRangeKm {
            return ResolvedMetricSlot(kind: kind, label: "续航", value: fmt1(dMax(0.0, rng)), unit: "km", color: pal.textPrimary, isPlaceholder: false)
        }
        return ResolvedMetricSlot(kind: kind, label: "续航", value: "--", unit: "", color: pal.textMuted, isPlaceholder: true)
    case .peakPower:
        let pk = dMax(s.peakPowerWatts, dMax(0.0, s.vehiclePowerWatts ?? 0.0))
        if pk >= 15.0 {
            return ResolvedMetricSlot(kind: kind, label: "峰值功率", value: "\(roundInt(pk))", unit: "W", color: pal.accentWarn, isPlaceholder: false)
        }
        return ResolvedMetricSlot(kind: kind, label: "峰值功率", value: "--", unit: "", color: pal.textMuted, isPlaceholder: true)
    case .clock:
        return ResolvedMetricSlot(kind: kind, label: "时间", value: snapshotClockText(s), unit: "", color: pal.textPrimary, isPlaceholder: false)
    case .sourceStatus:
        let info = sourceIndicator(s: s, darkStyle: pal.isDark)
        return ResolvedMetricSlot(kind: kind, label: "信号", value: info.label, unit: "", color: info.color, isPlaceholder: false)
    case .phoneBattery:
        if s.batteryLevel >= 0.0 {
            let ph = iClamp(roundInt(s.batteryLevel * 100.0), 0, 100)
            let col = ph <= 20 ? pal.accentWarn : pal.accentRegen
            return ResolvedMetricSlot(kind: kind, label: "手机电量", value: "\(ph)", unit: "%", color: col, isPlaceholder: false)
        }
        return ResolvedMetricSlot(kind: kind, label: "手机电量", value: "--", unit: "", color: pal.textMuted, isPlaceholder: true)
    case .compassHeading:
        let deg = iMax(0, roundInt(s.headingDegrees)) % 360
        return ResolvedMetricSlot(kind: kind, label: "航向", value: "\(s.compassLabel) \(deg)°", unit: "", color: pal.textSecondary, isPlaceholder: false)
    }
}

public func resolveMetricSlot(
    blePrimary: MetricKind,
    gpsFallback: MetricKind,
    ctx: DashThemeContext,
    pal: DashThemePalette
) -> ResolvedMetricSlot {
    let primaryItem = formatSingleMetric(kind: blePrimary, ctx: ctx, pal: pal)
    if !primaryItem.isPlaceholder || ctx.signals.hasBLEMode {
        return primaryItem
    }
    return formatSingleMetric(kind: gpsFallback, ctx: ctx, pal: pal)
}

/// Shared Motor Power (`W`, full integer watts) <-> Longitudinal G-Force (`±0.00 G`) crossfade widget.
public func drawSharedLoadReadoutWidget(
    canvas: DashCanvas,
    slot: SlotPlacement,
    ctx: DashThemeContext,
    pal: DashThemePalette,
    skew: Double,
    showSubtitle: Bool
) {
    guard slot.isVisible else { return }
    let r = slot.rect
    let a = dClamp(slot.alpha, 0.0, 1.0)
    let m = ctx.metrics
    let pm = dClamp(ctx.fx.powerMix, 0.0, 1.0) * a
    let gm = dClamp(1.0 - ctx.fx.powerMix, 0.0, 1.0) * a

    let isRegen = ctx.fx.loadRegenFrac > 0.02 && ctx.fx.loadRegenFrac >= ctx.fx.loadOutFrac
    let fill = isRegen ? ctx.fx.loadRegenFrac : ctx.fx.loadOutFrac
    let redHot = isRegen ? 0.0 : dClamp((fill - 0.72) / 0.28, 0.0, 1.0)

    if pm > 0.02 {
        let w = ctx.s.vehiclePowerWatts ?? ctx.fx.lastValidPowerWatts
        let rw = roundInt(w)
        let valText = "\(rw)"
        let valColor = w < -40.0
            ? lightenColor(pal.accentRegen, 0.22)
            : mixColor(mixColor(pal.textPrimary, pal.accentWarn, dClamp((fill - 0.48) / 0.30, 0.0, 1.0)), pal.accentDanger, redHot)
        let glowCol = w < -40.0 ? pal.accentRegen : mixColor(pal.accentPrimary, pal.accentDanger, redHot)

        let isWide = (rw >= 1000) || (rw <= -100)
        let fontSz = mSp(m, isWide ? 48.0 : 54.0) * slot.scale
        let unitSz = mSp(m, 19.0) * slot.scale
        let anchorX = r.midX + (isWide ? mPx(m, 38.0) : mPx(m, 26.0))
        let valY = showSubtitle ? (r.y + r.height * 0.42) : r.midY

        canvas.drawText(
            text: valText, x: anchorX, y: valY, size: fontSz, weight: .heavy,
            color: withAlpha(valColor, pm), align: .right, monoDigits: true,
            glowColor: withAlpha(glowCol, 0.38 * pm), skew: skew, kern: -1.0
        )
        canvas.drawText(
            text: "W", x: anchorX + mPx(m, 7.0), y: valY + fontSz * 0.16, size: unitSz, weight: .bold,
            color: withAlpha(pal.textSecondary, pm), align: .left, skew: skew * 0.7
        )

        if showSubtitle {
            let peakW = roundInt(dMax(ctx.s.peakPowerWatts, dMax(0.0, w)))
            let subText = w < -40.0 ? "动能回收" : (peakW >= 50 ? "实时功率 · 峰值 \(peakW)W" : "实时功率")
            canvas.drawText(
                text: subText, x: r.midX, y: r.maxY - mPx(m, 8.0),
                size: mSp(m, 13.0), weight: .bold,
                color: withAlpha(pal.textMuted, pm), align: .center, monoDigits: true
            )
        }
    }

    if gm > 0.02 {
        let g = ctx.s.longitudinalG
        let gText = dAbs(g) < 0.03 ? "0.00" : fmtSigned2(g)
        let gColor = g < -0.04
            ? lightenColor(pal.accentDanger, 0.20)
            : mixColor(pal.textPrimary, pal.accentWarn, dClamp((fill - 0.5) / 0.5, 0.0, 1.0))
        let gGlow = g < -0.04 ? pal.accentDanger : pal.accentPrimary
        let fontSz = mSp(m, 46.0) * slot.scale
        let unitSz = mSp(m, 19.0) * slot.scale
        let anchorX = r.midX + mPx(m, 34.0)
        let valY = showSubtitle ? (r.y + r.height * 0.42) : r.midY

        canvas.drawText(
            text: gText, x: anchorX, y: valY, size: fontSz, weight: .heavy,
            color: withAlpha(gColor, gm), align: .right, monoDigits: true,
            glowColor: withAlpha(gGlow, 0.36 * gm), skew: skew, kern: -0.8
        )
        canvas.drawText(
            text: "G", x: anchorX + mPx(m, 7.0), y: valY + fontSz * 0.16, size: unitSz, weight: .bold,
            color: withAlpha(pal.textSecondary, gm), align: .left, skew: skew * 0.7
        )

        if showSubtitle {
            let gSub = g < -0.04
                ? "减速制动 · 峰值 \(fmt2(ctx.fx.gPeak))G"
                : (ctx.fx.gPeak >= 0.05 ? "纵向加速 · 峰值 \(fmt2(ctx.fx.gPeak))G" : "纵向加速度")
            canvas.drawText(
                text: gSub, x: r.midX, y: r.maxY - mPx(m, 8.0),
                size: mSp(m, 13.0), weight: .bold,
                color: withAlpha(pal.textMuted, gm), align: .center, monoDigits: true
            )
        }
    }
}

/// Borderless cruise wing for `stage.upperAltSlot` when navigation is hidden (speed sparkline + clock/status).
public func drawCruiseWingWidget(
    canvas: DashCanvas,
    slot: SlotPlacement,
    ctx: DashThemeContext,
    pal: DashThemePalette
) {
    guard slot.isVisible else { return }
    let box = slot.rect
    let a = dClamp(slot.alpha, 0.0, 1.0)
    let m = ctx.metrics
    let accent = pal.accentPrimary

    let clockStr = snapshotClockText(ctx.s)
    canvas.drawText(
        text: clockStr, x: box.x, y: box.y + mHy(m, 14.0),
        size: mSp(m, 22.0), weight: .heavy,
        color: withAlpha(pal.textPrimary, a), align: .left, monoDigits: true
    )

    let info = sourceIndicator(s: ctx.s, darkStyle: pal.isDark)
    canvas.fillCircle(cx: box.x + mPx(m, 4.0), cy: box.y + mHy(m, 36.0), radius: mPx(m, 3.5), color: withAlpha(info.color, a))
    canvas.drawText(
        text: info.label, x: box.x + mPx(m, 13.0), y: box.y + mHy(m, 36.0),
        size: mSp(m, 12.0), weight: .bold,
        color: withAlpha(pal.textSecondary, a), align: .left, monoDigits: true
    )

    let chartTop = box.y + mHy(m, 54.0)
    let chartBot = box.maxY - mHy(m, 18.0)
    let chartH = dMax(16.0, chartBot - chartTop)
    let hist = ctx.s.speedHistory
    let count = hist.count
    if count >= 2 {
        let maxS = dMax(20.0, dMax(ctx.s.maxScaleKmh * 0.75, listMaxDouble(hist, 40.0)))
        let spark = DashPath()
        let fillPath = DashPath()
        var lastX = box.x
        var lastY = chartBot
        for idx in 0..<count {
            let u = toDouble(idx) / toDouble(count - 1)
            let x = box.x + box.width * u
            let vFrac = dClamp(hist[idx] / maxS, 0.0, 1.0)
            let y = chartBot - chartH * vFrac
            if idx == 0 {
                spark.moveTo(x, y)
                fillPath.moveTo(x, chartBot)
                fillPath.lineTo(x, y)
            } else {
                spark.lineTo(x, y)
                fillPath.lineTo(x, y)
            }
            lastX = x
            lastY = y
        }
        fillPath.lineTo(lastX, chartBot)
        fillPath.close()

        canvas.save()
        canvas.clipPath(path: fillPath, evenOdd: false)
        canvas.fillLinearGradient(
            rect: DashRect(x: box.x, y: chartTop, width: box.width, height: chartH + 2.0),
            x1: box.midX, y1: chartTop, x2: box.midX, y2: chartBot,
            colors: [withAlpha(accent, 0.28 * a), withAlpha(accent, 0.0)],
            locations: [0.0, 1.0]
        )
        canvas.restore()

        canvas.strokePath(path: spark, color: withAlpha(accent, 0.90 * a), lineWidth: mLine(m, 2.2), cap: .round, join: .round, dash: nil)
        canvas.fillCircle(cx: lastX, cy: lastY, radius: mPx(m, 3.0), color: rgba(255.0, 255.0, 255.0, a))
    }

    canvas.drawText(
        text: "速度趋势", x: box.x, y: box.maxY - mPx(m, 4.0),
        size: mSp(m, 12.0), weight: .bold,
        color: withAlpha(pal.textMuted, 0.85 * a), align: .left
    )
}

public func hasPriorityTirePressure(_ ctx: DashThemeContext) -> Bool {
    ctx.fx.tireMix > 0.02
}

private func tireAlertLevel(pressureBar: Double?, tempC: Double?) -> Int {
    let p = pressureBar ?? 2.4
    let t = tempC ?? 25.0
    if (pressureBar != nil && (p < 1.55 || p > 3.35)) || (tempC != nil && t >= 62.0) { return 2 }
    if (pressureBar != nil && (p < 1.85 || p > 3.10)) || (tempC != nil && t >= 52.0) { return 1 }
    return 0
}

private func drawCompactWheelTireInline(
    canvas: DashCanvas,
    rect: DashRect,
    wheelTag: String,
    pressureBar: Double?,
    tempC: Double?,
    m: DashScaleMetrics,
    pal: DashThemePalette,
    alpha: Double,
    spreadFullRow: Bool
) {
    let alertLv = tireAlertLevel(pressureBar: pressureBar, tempC: tempC)
    let dotCol: DashColor = alertLv == 2 ? pal.accentDanger : (alertLv == 1 ? pal.accentWarn : pal.accentPrimary)
    let numCol: DashColor = alertLv == 2 ? pal.accentDanger : (alertLv == 1 ? pal.accentWarn : pal.textPrimary)

    let pStr = pressureBar != nil ? fmt1(pressureBar ?? 0.0) : "--"
    let tStr = tempC != nil ? "\(roundInt(tempC ?? 0.0))°C" : "--°C"
    let cy = rect.midY
    let dotR = mPx(m, 3.0)
    let x0 = rect.x

    canvas.fillCircle(
        cx: x0 + dotR + mWx(m, 1.0), cy: cy, radius: dotR,
        color: withAlpha(dotCol, (alertLv > 0 ? 1.0 : 0.88) * alpha)
    )
    let tagX = x0 + dotR * 2.0 + mWx(m, 4.5)
    let isTight = !spreadFullRow && rect.width < mSp(m, 17.5) * 4.95
    let tagSp = isTight ? mSp(m, 12.2) : mSp(m, 13.5)
    let pSp = isTight ? mSp(m, 16.0) : mSp(m, 17.5)
    let tSp = isTight ? mSp(m, 12.0) : mSp(m, 13.5)

    canvas.drawText(
        text: wheelTag, x: tagX, y: cy, size: tagSp, weight: .heavy,
        color: withAlpha(alertLv > 0 ? dotCol : pal.textMuted, alpha), align: .left, monoDigits: true
    )
    let pX = tagX + tagSp * 0.96
    canvas.drawText(
        text: pStr, x: pX, y: cy, size: pSp, weight: .heavy,
        color: withAlpha(numCol, alpha), align: .left, monoDigits: true
    )

    if spreadFullRow {
        canvas.drawText(
            text: tStr, x: rect.maxX, y: cy, size: tSp, weight: .bold,
            color: withAlpha(alertLv > 0 && (tempC ?? 25.0) >= 52.0 ? dotCol : pal.textSecondary, 0.92 * alpha),
            align: .right, monoDigits: true
        )
    } else {
        let tX = pX + pSp * 2.02
        canvas.drawText(
            text: tStr, x: tX, y: cy + mHy(m, 0.5), size: tSp, weight: .bold,
            color: withAlpha(alertLv > 0 && (tempC ?? 25.0) >= 52.0 ? dotCol : pal.textSecondary, 0.92 * alpha),
            align: .left, monoDigits: true
        )
    }
}

/// Strictly frameless high-priority TPMS widget omitting redundant `bar` unit (`● F 2.4 25°C  ● R 2.6 30°C`).
/// Automatically collapses to 0 px when the vehicle has no TPMS samples.
public func drawTirePressureWidget(
    canvas: DashCanvas,
    rect: DashRect,
    ctx: DashThemeContext,
    pal: DashThemePalette,
    showFrame: Bool = false
) {
    let alpha = dClamp(ctx.fx.tireMix, 0.0, 1.0)
    guard alpha > 0.02 && rect.width > 42.0 && rect.height > 10.0 else { return }
    let m = ctx.metrics
    let tp = ctx.effectiveTires

    canvas.save()
    canvas.clipRect(rect: rect)

    let minWheelW = mPx(m, 6.0) + mWx(m, 4.5) + mSp(m, 12.2) * 0.96 + mSp(m, 16.0) * 2.02 + mSp(m, 12.0) * 2.55
    let twoWheelMinW = minWheelW * 2.0 + mWx(m, 8.0)
    let canFitSingleRow = rect.width >= twoWheelMinW || rect.height < mSp(m, 16.0) * 1.85
    if canFitSingleRow {
        let gap = rect.width >= twoWheelMinW + mWx(m, 12.0) ? mWx(m, 10.0) : mWx(m, 6.0)
        let halfW = dMax(24.0, (rect.width - gap) * 0.5)
        let frontRect = DashRect(x: rect.x, y: rect.y, width: halfW, height: rect.height)
        let rearRect = DashRect(x: rect.x + halfW + gap, y: rect.y, width: halfW, height: rect.height)
        drawCompactWheelTireInline(canvas: canvas, rect: frontRect, wheelTag: "F", pressureBar: tp.frontPressureBar, tempC: tp.frontTemperatureC, m: m, pal: pal, alpha: alpha, spreadFullRow: false)
        drawCompactWheelTireInline(canvas: canvas, rect: rearRect, wheelTag: "R", pressureBar: tp.rearPressureBar, tempC: tp.rearTemperatureC, m: m, pal: pal, alpha: alpha, spreadFullRow: false)
    } else {
        let rowH = dMin(mHy(m, 20.5), rect.height * 0.48)
        let rowGap = dClamp(rect.height * 0.08, mHy(m, 2.0), mHy(m, 6.0))
        let r1Y = rect.midY - rowH - rowGap * 0.5
        let r2Y = rect.midY + rowGap * 0.5
        let frontRect = DashRect(x: rect.x, y: r1Y, width: rect.width, height: rowH)
        let rearRect = DashRect(x: rect.x, y: r2Y, width: rect.width, height: rowH)
        drawCompactWheelTireInline(canvas: canvas, rect: frontRect, wheelTag: "F", pressureBar: tp.frontPressureBar, tempC: tp.frontTemperatureC, m: m, pal: pal, alpha: alpha, spreadFullRow: true)
        drawCompactWheelTireInline(canvas: canvas, rect: rearRect, wheelTag: "R", pressureBar: tp.rearPressureBar, tempC: tp.rearTemperatureC, m: m, pal: pal, alpha: alpha, spreadFullRow: true)
    }

    canvas.restore()
}
