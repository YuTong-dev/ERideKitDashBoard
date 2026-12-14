import ERideDomain
import Foundation

// MARK: - Reusable Frameless Automotive Cluster Primitives (Zero Web Cards)

enum ThemeClusterHelpers {
    /// Machined metallic chrome bezel with multi-segment directional sheen and top crown highlight.
    static func drawMachinedChromeBezel(
        canvas: DashCanvas,
        cx: Double,
        cy: Double,
        radius: Double,
        outerWidth: Double,
        withTopBloom: Bool = true,
        alpha: Double = 1.0
    ) {
        if canvas.tryDrawCachedChromeBezel(
            cx: cx,
            cy: cy,
            radius: radius,
            outerWidth: outerWidth,
            withTopBloom: withTopBloom,
            alpha: alpha
        ) {
            return
        }
        drawMachinedChromeBezelVector(
            canvas: canvas,
            cx: cx,
            cy: cy,
            radius: radius,
            outerWidth: outerWidth,
            withTopBloom: withTopBloom,
            alpha: alpha
        )
    }

    static func drawMachinedChromeBezelVector(
        canvas: DashCanvas,
        cx: Double,
        cy: Double,
        radius: Double,
        outerWidth: Double,
        withTopBloom: Bool,
        alpha: Double
    ) {
        let lw = dMax(1.4, outerWidth)
        canvas.drawArc(
            cx: cx, cy: cy, radius: radius + lw * 0.62,
            startDeg: 0.0, endDeg: 360.0,
            color: rgba(24.0, 28.0, 36.0, 0.85 * alpha),
            lineWidth: dMax(1.4, lw * 0.68), cap: .butt
        )

        let segs = 40
        let step = 360.0 / toDouble(segs)
        for i in 0..<segs {
            let a0 = toDouble(i) * step
            let a1 = a0 + step + 0.5
            let midRad = (a0 + step * 0.5) * DASH_PI / 180.0
            let topF = dMax(0.0, -dSin(midRad))
            let botF = dMax(0.0, dSin(midRad))
            let sheen = dClamp(0.16 + 0.84 * (topF * topF * 0.55 + topF * 0.45) + 0.34 * botF * botF, 0.0, 1.0)
            let col = mixColor(rgba(44.0, 50.0, 62.0, 0.96 * alpha), rgba(238.0, 244.0, 255.0, 0.99 * alpha), sheen)
            canvas.drawArc(cx: cx, cy: cy, radius: radius, startDeg: a0, endDeg: a1, color: col, lineWidth: lw, cap: .butt)
        }

        let crownSegs = 16
        let cStep = 110.0 / toDouble(crownSegs)
        for i in 0..<crownSegs {
            let a0 = 215.0 + toDouble(i) * cStep
            let a1 = a0 + cStep + 0.5
            let u = (toDouble(i) + 0.5) / toDouble(crownSegs)
            let bell = dSin(u * DASH_PI)
            canvas.drawArc(
                cx: cx, cy: cy, radius: radius + 0.4,
                startDeg: a0, endDeg: a1,
                color: rgba(255.0, 255.0, 255.0, 0.88 * bell * bell * alpha),
                lineWidth: dMax(1.4, lw * 0.44), cap: .butt
            )
        }

        canvas.drawArc(
            cx: cx, cy: cy, radius: radius - lw * 0.58,
            startDeg: 0.0, endDeg: 360.0,
            color: rgba(6.0, 8.0, 12.0, 0.96 * alpha),
            lineWidth: dMax(1.4, lw * 0.42), cap: .butt
        )

        if withTopBloom {
            canvas.drawRadialGradient(
                cx: cx, cy: cy - radius, radius: lw * 4.2,
                colors: [
                    rgba(245.0, 250.0, 255.0, 0.40 * alpha),
                    rgba(205.0, 220.0, 245.0, 0.12 * alpha),
                    rgba(205.0, 220.0, 245.0, 0.0)
                ],
                locations: [0.0, 0.45, 1.0]
            )
        }
    }

    /// Precision tapered glowing mechanical instrument needle with counter-tail & metallic boss.
    static func drawTaperedNeedle(
        canvas: DashCanvas,
        cx: Double,
        cy: Double,
        angleDeg: Double,
        tipRadius: Double,
        tailRadius: Double,
        halfBaseWidth: Double,
        color: DashColor,
        glowColor: DashColor,
        alpha: Double = 1.0
    ) {
        let rad = angleDeg * DASH_PI / 180.0
        let cosA = dCos(rad)
        let sinA = dSin(rad)
        let perpX = -sinA
        let perpY = cosA

        let tipX = cx + cosA * tipRadius
        let tipY = cy + sinA * tipRadius
        let tailX = cx - cosA * tailRadius
        let tailY = cy - sinA * tailRadius
        let w = dMax(1.6, halfBaseWidth)

        let p = DashPath()
        p.moveTo(tipX, tipY)
        p.lineTo(cx + perpX * w, cy + perpY * w)
        p.lineTo(tailX + perpX * (w * 0.55), tailY + perpY * (w * 0.55))
        p.lineTo(tailX - perpX * (w * 0.55), tailY - perpY * (w * 0.55))
        p.lineTo(cx - perpX * w, cy - perpY * w)
        p.close()

        canvas.save()
        canvas.setShadow(blur: 10.0, color: withAlpha(glowColor, 0.72 * alpha))
        canvas.fillPath(path: p, color: withAlpha(color, alpha))
        canvas.restore()

        // Core specular centerline
        canvas.drawLine(
            x1: cx + cosA * (tipRadius * 0.18),
            y1: cy + sinA * (tipRadius * 0.18),
            x2: tipX,
            y2: tipY,
            color: rgba(255.0, 255.0, 255.0, 0.65 * alpha),
            width: 1.4,
            cap: .round
        )

        // Metallic center hub cap
        let hubR = dMax(5.0, w * 2.2)
        canvas.fillCircle(cx: cx, cy: cy, radius: hubR, color: rgba(30.0, 34.0, 44.0, alpha))
        canvas.drawArc(
            cx: cx, cy: cy, radius: hubR,
            startDeg: 0.0, endDeg: 360.0,
            color: rgba(210.0, 222.0, 240.0, 0.75 * alpha),
            lineWidth: 1.5, cap: .butt
        )
        canvas.fillCircle(cx: cx, cy: cy, radius: hubR * 0.42, color: withAlpha(color, alpha))
    }

    /// Hairline metallic horizontal divider that melts smoothly at both ends (zero box borders).
    static func drawHairlineDivider(
        canvas: DashCanvas,
        x1: Double,
        x2: Double,
        y: Double,
        m: DashScaleMetrics,
        color: DashColor,
        alpha: Double = 0.36
    ) {
        guard x2 > x1 + 8.0 else { return }
        canvas.fillLinearGradient(
            rect: DashRect(x: x1, y: y - 0.8, width: x2 - x1, height: mLine(m, 1.5)),
            x1: x1, y1: y, x2: x2, y2: y,
            colors: [withAlpha(color, 0.02), withAlpha(color, alpha), withAlpha(color, 0.02)],
            locations: [0.0, 0.5, 1.0]
        )
    }

    /// Draws an annular wedge band (used for redline zones, power arcs, and dial face sectors).
    static func buildAnnularWedgePath(
        cx: Double,
        cy: Double,
        innerR: Double,
        outerR: Double,
        startDeg: Double,
        endDeg: Double,
        steps: Int = 24
    ) -> DashPath {
        let safeSteps = iMax(2, steps)
        let step = (endDeg - startDeg) / toDouble(safeSteps)
        let p = DashPath()
        for i in 0...safeSteps {
            let ang = (startDeg + toDouble(i) * step) * DASH_PI / 180.0
            let px = cx + dCos(ang) * outerR
            let py = cy + dSin(ang) * outerR
            if i == 0 { p.moveTo(px, py) } else { p.lineTo(px, py) }
        }
        var bi = safeSteps
        while bi >= 0 {
            let ang = (startDeg + toDouble(bi) * step) * DASH_PI / 180.0
            p.lineTo(cx + dCos(ang) * innerR, cy + dSin(ang) * innerR)
            bi -= 1
        }
        p.close()
        return p
    }

    /// Draws a crisp frameless telemetry metric (uppercase label + large tabular number + unit).
    static func drawFramelessMetric(
        canvas: DashCanvas,
        x: Double,
        y: Double,
        slot: ResolvedMetricSlot,
        m: DashScaleMetrics,
        pal: DashThemePalette,
        align: DashTextAlign = .left,
        valueSizePt: Double = 24.0,
        alpha: Double = 1.0
    ) {
        let lblY = y - mHy(m, 13.0)
        let valY = y + mHy(m, 7.0)
        canvas.drawText(
            text: slot.label, x: x, y: lblY,
            size: mSp(m, 11.5), weight: .bold,
            color: withAlpha(pal.textMuted, 0.90 * alpha),
            align: align
        )
        let combined = slot.unit.isEmpty ? slot.value : "\(slot.value) \(slot.unit)"
        canvas.drawText(
            text: combined, x: x, y: valY,
            size: mSp(m, valueSizePt), weight: .heavy,
            color: withAlpha(slot.color, alpha),
            align: align, monoDigits: true
        )
    }

    /// Draws a horizontal segmented progress/RPM bar with optional glow and peak marker.
    static func drawSegmentedBar(
        canvas: DashCanvas,
        rect: DashRect,
        segments: Int,
        fillFrac: Double,
        peakFrac: Double = 0.0,
        lowColor: DashColor,
        midColor: DashColor,
        highColor: DashColor,
        trackColor: DashColor,
        skewPx: Double = 0.0,
        alpha: Double = 1.0
    ) {
        let count = iMax(4, segments)
        let gap = dMax(2.0, rect.width * 0.008)
        let segW = dMax(2.0, (rect.width - gap * toDouble(count - 1)) / toDouble(count))
        let clampedFill = dClamp(fillFrac, 0.0, 1.0)
        let clampedPeak = dClamp(peakFrac, 0.0, 1.0)
        let peakIdx = clampedPeak > 0.03 ? iClamp(floorInt(clampedPeak * toDouble(count)), 0, count - 1) : -1

        for i in 0..<count {
            let u = (toDouble(i) + 0.5) / toDouble(count)
            let sx = rect.x + toDouble(i) * (segW + gap)
            let lit = u <= clampedFill
            let isPeak = (i == peakIdx) && !lit
            let segColor: DashColor
            if lit || isPeak {
                let c = u < 0.55
                    ? mixColor(lowColor, midColor, u / 0.55)
                    : mixColor(midColor, highColor, (u - 0.55) / 0.45)
                segColor = withAlpha(c, (isPeak ? 0.72 : 0.96) * alpha)
            } else {
                segColor = withAlpha(trackColor, alpha)
            }

            if dAbs(skewPx) > 0.1 {
                let p = DashPath()
                p.moveTo(sx + skewPx, rect.y)
                p.lineTo(sx + segW + skewPx, rect.y)
                p.lineTo(sx + segW, rect.maxY)
                p.lineTo(sx, rect.maxY)
                p.close()
                canvas.fillPath(path: p, color: segColor)
            } else {
                canvas.fillRect(rect: DashRect(x: sx, y: rect.y, width: segW, height: rect.height), color: segColor)
            }
        }
    }

    /// Frameless bottom telemetry strip (left metrics, centered priority TPMS or avg/max speed, right battery/voltage).
    static func drawStandardFooterDeck(
        canvas: DashCanvas,
        rect: DashRect,
        ctx: DashThemeContext,
        pal: DashThemePalette,
        m: DashScaleMetrics,
        accent: DashColor
    ) {
        drawHairlineDivider(canvas: canvas, x1: rect.minX, x2: rect.maxX, y: rect.minY, m: m, color: accent, alpha: 0.32)

        let leftSlot = formatSingleMetric(kind: .tripDistance, ctx: ctx, pal: pal)
        let rightSlot = resolveMetricSlot(blePrimary: .vehicleBattery, gpsFallback: .avgSpeed, ctx: ctx, pal: pal)
        let midFallback = resolveMetricSlot(blePrimary: .vehicleRange, gpsFallback: .maxSpeed, ctx: ctx, pal: pal)

        let rowY = rect.midY + mHy(m, 2.0)
        drawFramelessMetric(canvas: canvas, x: rect.minX + mWx(m, 6.0), y: rowY, slot: leftSlot, m: m, pal: pal, align: .left, valueSizePt: 20.0)

        if hasPriorityTirePressure(ctx) {
            let tpW = dMin(mWx(m, 224.0), rect.width * 0.40)
            let tpH = dMin(rect.height - mHy(m, 6.0), mHy(m, 26.0))
            let tpRect = DashRect(x: rect.midX - tpW * 0.5, y: rowY - tpH * 0.5, width: tpW, height: tpH)
            drawTirePressureWidget(canvas: canvas, rect: tpRect, ctx: ctx, pal: pal)
        } else {
            drawFramelessMetric(canvas: canvas, x: rect.midX, y: rowY, slot: midFallback, m: m, pal: pal, align: .center, valueSizePt: 20.0)
        }

        drawFramelessMetric(canvas: canvas, x: rect.maxX - mWx(m, 6.0), y: rowY, slot: rightSlot, m: m, pal: pal, align: .right, valueSizePt: 20.0)
    }

    /// Top frameless status header (signal indicator dot + source label + clock).
    static func drawFramelessStatusHeader(
        canvas: DashCanvas,
        xLeft: Double,
        xRight: Double,
        y: Double,
        ctx: DashThemeContext,
        pal: DashThemePalette,
        m: DashScaleMetrics
    ) {
        let info = sourceIndicator(s: ctx.s, darkStyle: pal.isDark)
        canvas.fillCircle(cx: xLeft + mPx(m, 4.0), cy: y, radius: mPx(m, 3.6), color: info.color)
        canvas.drawText(
            text: info.label, x: xLeft + mPx(m, 14.0), y: y,
            size: mSp(m, 12.5), weight: .bold, color: pal.textSecondary, align: .left, monoDigits: true
        )
        canvas.drawText(
            text: snapshotClockText(ctx.s), x: xRight, y: y,
            size: mSp(m, 14.0), weight: .heavy, color: pal.textPrimary, align: .right, monoDigits: true
        )
    }
}
