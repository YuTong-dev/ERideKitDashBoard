import ERideDomain
import Foundation

// MARK: - Frameless Pluggable Navigation Viewport Widget (Mercator-Locked)

public enum NavFrameStyle: String, Equatable, Hashable, Sendable {
    case seamlessVignette
    case sportBezel
}

public func drawNavViewportWidget(
    canvas: DashCanvas,
    slot: SlotPlacement,
    slideOffsetX: Double,
    ctx: DashThemeContext,
    pal: DashThemePalette,
    frameStyle: NavFrameStyle
) {
    guard slot.isVisible else { return }

    let box = slot.rect
    let a = dClamp(slot.alpha, 0.0, 1.0)
    let m = ctx.metrics
    let nav = ctx.effectiveNav
    let vpScale = dMin(box.width / 228.0, box.height / 220.0)

    let isActive = nav.status == .navigating
        || nav.status == .rerouting
        || nav.status == .arrived
        || nav.status == .planning

    let accent: DashColor
    if nav.status == .rerouting {
        accent = pal.accentWarn
    } else if nav.status == .arrived {
        accent = pal.accentRegen
    } else {
        accent = pal.accentPrimary
    }

    let cornerR = mPx(m, frameStyle == .sportBezel ? 10.0 : 12.0)
    let clipPath = DashPath()
    clipPath.addRoundedRect(box, cornerR)

    canvas.save()
    canvas.clipPath(path: clipPath, evenOdd: false)
    if dAbs(slideOffsetX) > 0.05 {
        canvas.translate(dx: slideOffsetX, dy: 0.0)
    }

    let forceCompactSimple = box.height < 138.0
    if nav.simpleMode || forceCompactSimple {
        drawSimpleNavContent(canvas: canvas, box: box, vpScale: vpScale, alpha: a, nav: nav, isActive: isActive, accent: accent, pal: pal)
    } else {
        drawMapNavContent(canvas: canvas, box: box, vpScale: vpScale, alpha: a, nav: nav, s: ctx.s, isActive: isActive, accent: accent, pal: pal)
    }
    canvas.restore()

    // Frameless top hairline tick (no 4-sided web card border)
    let edgeAccent = withAlpha(accent, (frameStyle == .sportBezel ? 0.72 : 0.52) * a)
    let tickY = box.y + dMax(2.6, 3.0 * vpScale)
    let pad = 12.0 * vpScale
    let span = (frameStyle == .sportBezel ? 36.0 : 26.0) * vpScale
    let lw = dMax(1.6, 2.0 * vpScale)
    canvas.drawLine(x1: box.x + pad, y1: tickY, x2: box.x + pad + span, y2: tickY, color: edgeAccent, width: lw, cap: .round)
    if frameStyle == .seamlessVignette {
        canvas.drawLine(x1: box.maxX - pad - span, y1: tickY, x2: box.maxX - pad, y2: tickY, color: edgeAccent, width: lw, cap: .round)
    }
}

private func drawMapNavContent(
    canvas: DashCanvas,
    box: DashRect,
    vpScale: Double,
    alpha: Double,
    nav: NavigationHUDState,
    s: CanvasTelemetrySnapshot,
    isActive: Bool,
    accent: DashColor,
    pal: DashThemePalette
) {
    let bgCol = pal.isDark ? withAlpha(pal.bgPrimary, alpha) : rgba(14.0, 22.0, 36.0, alpha)
    canvas.fillRect(rect: box, color: bgCol)

    let riderX = box.midX
    let riderY = box.y + box.height * 0.718
    let heading = nav.isNorthUp ? 0.0 : ((nav.hasMapBackdrop || isActive) ? nav.mapHeadingDeg : s.headingDegrees)
    let riderHeading = (nav.hasMapBackdrop || isActive) ? nav.riderHeadingDeg : s.headingDegrees
    let arrowRotDeg = nav.isNorthUp ? riderHeading : 0.0

    drawNavHorizonGrid(canvas: canvas, riderX: riderX, riderY: riderY, vpScale: vpScale, headingDeg: heading, accent: accent, alpha: alpha)

    if nav.hasMapBackdrop {
        let tilePx = dMax(256.0, nav.mapBackdropTilePx)
        let drawSize = tilePx * dMax(0.25, nav.mapBackdropScale) * vpScale
        let anchorX = 0.5 + (nav.mapBackdropOffsetX / tilePx)
        let anchorY = 0.5 + (nav.mapBackdropOffsetY / tilePx)
        canvas.drawImage(
            name: DashSpriteCache.navMapBackdropKey,
            cx: riderX, cy: riderY,
            width: drawSize, height: drawSize,
            anchorX: anchorX, anchorY: anchorY,
            rotationDeg: -heading,
            alpha: 0.92 * alpha
        )
        canvas.fillRect(rect: box, color: rgba(2.0, 5.0, 11.0, 0.24 * alpha))
    }

    if isActive {
        drawNavRouteRibbon(canvas: canvas, nav: nav, riderX: riderX, riderY: riderY, vpScale: vpScale, alpha: alpha, accent: accent, pal: pal)
    }

    drawNavRiderDelta(canvas: canvas, x: riderX, y: riderY, vpScale: vpScale, alpha: alpha, accent: accent, headingDeg: arrowRotDeg)

    // 4-edge seamless vignette scrims melting map edges into main cockpit backdrop
    let scrimBase = pal.isDark ? pal.bgPrimary : rgba(14.0, 22.0, 36.0)
    let topScrimH = 88.0 * vpScale
    let botScrimH = 34.0 * vpScale
    let sideScrimW = 16.0 * vpScale

    canvas.fillLinearGradient(
        rect: DashRect(x: box.x, y: box.y, width: box.width, height: topScrimH),
        x1: box.midX, y1: box.y, x2: box.midX, y2: box.y + topScrimH,
        colors: [withAlpha(scrimBase, 0.97 * alpha), withAlpha(scrimBase, 0.84 * alpha), withAlpha(scrimBase, 0.0)],
        locations: [0.0, 0.72, 1.0]
    )
    canvas.fillLinearGradient(
        rect: DashRect(x: box.x, y: box.maxY - botScrimH, width: box.width, height: botScrimH),
        x1: box.midX, y1: box.maxY - botScrimH, x2: box.midX, y2: box.maxY,
        colors: [withAlpha(scrimBase, 0.0), withAlpha(scrimBase, 0.84 * alpha), withAlpha(scrimBase, 0.98 * alpha)],
        locations: [0.0, 0.58, 1.0]
    )
    if pal.isDark {
        canvas.fillLinearGradient(
            rect: DashRect(x: box.x, y: box.y, width: sideScrimW, height: box.height),
            x1: box.x, y1: box.midY, x2: box.x + sideScrimW, y2: box.midY,
            colors: [withAlpha(scrimBase, 0.82 * alpha), withAlpha(scrimBase, 0.0)],
            locations: [0.0, 1.0]
        )
        canvas.fillLinearGradient(
            rect: DashRect(x: box.maxX - sideScrimW, y: box.y, width: sideScrimW, height: box.height),
            x1: box.maxX - sideScrimW, y1: box.midY, x2: box.maxX, y2: box.midY,
            colors: [withAlpha(scrimBase, 0.0), withAlpha(scrimBase, 0.82 * alpha)],
            locations: [0.0, 1.0]
        )
    }

    drawNavHeaderOverlay(canvas: canvas, box: box, vpScale: vpScale, alpha: alpha, nav: nav, isActive: isActive, accent: accent)
    drawNavFooterOverlay(canvas: canvas, box: box, vpScale: vpScale, alpha: alpha, nav: nav, isActive: isActive, accent: accent)
}

private func drawNavHeaderOverlay(
    canvas: DashCanvas,
    box: DashRect,
    vpScale: Double,
    alpha: Double,
    nav: NavigationHUDState,
    isActive: Bool,
    accent: DashColor
) {
    let textScale = dMax(0.72, vpScale)
    let glyphScale = 1.25 * vpScale
    drawNavTurnGlyph(
        canvas: canvas,
        cx: box.x + 26.0 * vpScale,
        cy: box.y + 30.0 * vpScale,
        scale: glyphScale,
        maneuver: isActive ? nav.maneuver : .straight,
        color: withAlpha(accent, alpha)
    )

    let distText: String
    if nav.status == .planning { distText = "规划中" }
    else if nav.status == .arrived { distText = "已到达" }
    else if nav.status == .rerouting { distText = "重算中" }
    else { distText = navFormatLargeTurnDist(nav.distanceToManeuverMeters) }

    canvas.drawText(
        text: distText,
        x: box.x + 52.0 * vpScale,
        y: box.y + 22.0 * vpScale,
        size: 25.0 * textScale,
        weight: .heavy,
        color: rgba(248.0, 251.0, 255.0, alpha),
        align: .left,
        monoDigits: true
    )

    let road = nav.nextRoadName.isEmpty ? nav.destinationName : nav.nextRoadName
    let actionRoad = "\(navManeuverActionLabel(nav.maneuver)) \(road)"
    canvas.drawText(
        text: truncateLabel(actionRoad, 11),
        x: box.x + 52.0 * vpScale,
        y: box.y + 48.0 * vpScale,
        size: 13.0 * textScale,
        weight: .bold,
        color: rgba(196.0, 210.0, 228.0, alpha),
        align: .left
    )
}

private func drawNavFooterOverlay(
    canvas: DashCanvas,
    box: DashRect,
    vpScale: Double,
    alpha: Double,
    nav: NavigationHUDState,
    isActive: Bool,
    accent: DashColor
) {
    guard isActive else { return }
    let textScale = dMax(0.72, vpScale)
    let y = box.maxY - 14.0 * vpScale
    canvas.drawText(
        text: "余 \(navFormatRemainingDist(nav.remainingDistanceMeters))",
        x: box.x + 10.0 * vpScale, y: y,
        size: 13.5 * textScale, weight: .bold,
        color: rgba(244.0, 248.0, 255.0, alpha), align: .left, monoDigits: true
    )
    canvas.drawText(
        text: navFormatRemainingTime(nav.remainingDurationSeconds),
        x: box.maxX - 10.0 * vpScale, y: y,
        size: 13.5 * textScale, weight: .bold,
        color: withAlpha(lightenColor(accent, 0.25), alpha), align: .right, monoDigits: true
    )
}

private func drawSimpleNavContent(
    canvas: DashCanvas,
    box: DashRect,
    vpScale: Double,
    alpha: Double,
    nav: NavigationHUDState,
    isActive: Bool,
    accent: DashColor,
    pal: DashThemePalette
) {
    let bgCol = pal.isDark ? withAlpha(pal.bgPrimary, alpha) : rgba(14.0, 22.0, 36.0, alpha)
    canvas.fillRect(rect: box, color: bgCol)
    canvas.drawRadialGlow(
        cx: box.midX, cy: box.y + 64.0 * vpScale, radius: 78.0 * vpScale,
        innerColor: withAlpha(accent, (isActive ? 0.16 : 0.10) * alpha),
        outerColor: withAlpha(accent, 0.0)
    )

    let maneuver: NavigationManeuverKind = isActive ? nav.maneuver : .straight
    drawNavTurnGlyph(
        canvas: canvas,
        cx: box.midX, cy: box.y + 62.0 * vpScale,
        scale: (isActive ? 3.10 : 2.55) * vpScale,
        maneuver: maneuver,
        color: withAlpha(accent, (isActive ? 1.0 : 0.85) * alpha)
    )

    let textScale = dMax(0.66, vpScale)
    let primaryText: String
    let primarySize: Double
    let primaryColor: DashColor
    let bottomText: String
    let bottomSize: Double
    let bottomColor: DashColor

    if nav.status == .planning {
        primaryText = "规划中"
        primarySize = 34.0 * textScale
        primaryColor = rgba(248.0, 251.0, 255.0, alpha)
        bottomText = truncateLabel(nav.destinationName.isEmpty ? "正在计算路线" : nav.destinationName, 8)
        bottomSize = 18.0 * textScale
        bottomColor = rgba(202.0, 214.0, 230.0, alpha)
    } else if nav.status == .arrived {
        primaryText = "已到达"
        primarySize = 36.0 * textScale
        primaryColor = withAlpha(lightenColor(pal.accentRegen, 0.35), alpha)
        bottomText = "导航结束"
        bottomSize = 20.0 * textScale
        bottomColor = withAlpha(pal.accentRegen, alpha)
    } else if nav.status == .rerouting {
        primaryText = "重算中"
        primarySize = 34.0 * textScale
        primaryColor = withAlpha(pal.accentWarn, alpha)
        bottomText = nav.remainingDistanceMeters > 1.0 ? "余 \(navFormatRemainingDist(nav.remainingDistanceMeters))" : "正在重新规划"
        bottomSize = 22.0 * textScale
        bottomColor = rgba(202.0, 214.0, 230.0, alpha)
    } else {
        let turnM = dClamp(nav.distanceToManeuverMeters, 0.0, 100_000_000.0)
        let remM = dClamp(nav.remainingDistanceMeters, 0.0, 100_000_000.0)
        primaryText = navFormatLargeTurnDist(turnM)
        primarySize = (turnM >= 10_000.0 ? 40.0 : 44.0) * textScale
        primaryColor = rgba(248.0, 251.0, 255.0, alpha)
        if remM < 1000.0 && dAbs(remM - turnM) < 25.0 {
            bottomText = "即将到达终点"
            bottomSize = 20.0 * textScale
            bottomColor = withAlpha(lightenColor(pal.accentRegen, 0.30), alpha)
        } else {
            bottomText = "余 \(navFormatRemainingDist(remM))"
            bottomSize = 24.0 * textScale
            bottomColor = withAlpha(lightenColor(accent, 0.32), alpha)
        }
    }

    canvas.drawText(
        text: primaryText, x: box.midX, y: box.y + 138.0 * vpScale, size: primarySize,
        weight: .heavy, color: primaryColor, align: .center, monoDigits: true,
        glowColor: withAlpha(accent, 0.30 * alpha), kern: -0.4
    )
    canvas.drawLine(
        x1: box.midX - 44.0 * vpScale, y1: box.y + 170.0 * vpScale,
        x2: box.midX + 44.0 * vpScale, y2: box.y + 170.0 * vpScale,
        color: withAlpha(accent, 0.28 * alpha), width: dMax(1.4, 1.6 * vpScale), cap: .round
    )
    canvas.drawText(
        text: bottomText, x: box.midX, y: box.y + 196.0 * vpScale, size: bottomSize,
        weight: .heavy, color: bottomColor, align: .center, monoDigits: true
    )
}

private func drawNavHorizonGrid(
    canvas: DashCanvas,
    riderX: Double,
    riderY: Double,
    vpScale: Double,
    headingDeg: Double,
    accent: DashColor,
    alpha: Double
) {
    let rad = -headingDeg * DASH_PI / 180.0
    let cosA = dCos(rad)
    let sinA = dSin(rad)
    let axisCol = withAlpha(accent, 0.14 * alpha)
    let span = 95.0 * vpScale
    let lw = dMax(1.4, 1.6 * vpScale)
    canvas.drawLine(x1: riderX - span * cosA, y1: riderY - span * sinA, x2: riderX + span * cosA, y2: riderY + span * sinA, color: axisCol, width: lw, cap: .butt)
    canvas.drawLine(x1: riderX + span * sinA, y1: riderY - span * cosA, x2: riderX - span * sinA, y2: riderY + span * cosA, color: axisCol, width: lw, cap: .butt)
    canvas.drawArc(cx: riderX, cy: riderY, radius: 44.0 * vpScale, startDeg: 196.0, endDeg: 344.0, color: withAlpha(accent, 0.24 * alpha), lineWidth: lw, cap: .round)
    canvas.drawArc(cx: riderX, cy: riderY, radius: 84.0 * vpScale, startDeg: 210.0, endDeg: 330.0, color: withAlpha(accent, 0.14 * alpha), lineWidth: lw, cap: .round)
}

private func drawNavRouteRibbon(
    canvas: DashCanvas,
    nav: NavigationHUDState,
    riderX: Double,
    riderY: Double,
    vpScale: Double,
    alpha: Double,
    accent: DashColor,
    pal: DashThemePalette
) {
    if nav.passedPoints.count >= 2 {
        let passed = DashPath()
        for (idx, pt) in nav.passedPoints.enumerated() {
            let px = riderX + pt.x * vpScale
            let py = riderY + pt.y * vpScale
            if idx == 0 { passed.moveTo(px, py) } else { passed.lineTo(px, py) }
        }
        let d = dMax(3.0, 5.0 * vpScale)
        canvas.strokePath(path: passed, color: rgba(146.0, 166.0, 192.0, 0.55 * alpha), lineWidth: dMax(2.0, 3.0 * vpScale), cap: .round, join: .round, dash: [d, d])
    }

    if nav.upcomingPoints.count >= 2 {
        let path = DashPath()
        for (idx, pt) in nav.upcomingPoints.enumerated() {
            let px = riderX + pt.x * vpScale
            let py = riderY + pt.y * vpScale
            if idx == 0 { path.moveTo(px, py) } else { path.lineTo(px, py) }
        }
        canvas.strokePath(path: path, color: withAlpha(accent, 0.26 * alpha), lineWidth: dMax(6.0, 12.0 * vpScale), cap: .round, join: .round, dash: nil)
        canvas.strokePath(path: path, color: withAlpha(accent, 0.94 * alpha), lineWidth: dMax(3.0, 5.2 * vpScale), cap: .round, join: .round, dash: nil)
        canvas.strokePath(path: path, color: rgba(255.0, 255.0, 255.0, 0.90 * alpha), lineWidth: dMax(1.4, 2.0 * vpScale), cap: .round, join: .round, dash: nil)
    } else if nav.projectedRoutePoints.count >= 2 {
        let path = DashPath()
        for (idx, pt) in nav.projectedRoutePoints.enumerated() {
            let px = riderX + pt.x * 78.0 * vpScale
            let py = riderY - pt.y * 88.0 * vpScale
            if idx == 0 { path.moveTo(px, py) } else { path.lineTo(px, py) }
        }
        canvas.strokePath(path: path, color: withAlpha(accent, 0.90 * alpha), lineWidth: dMax(3.0, 4.8 * vpScale), cap: .round, join: .round, dash: nil)
        canvas.strokePath(path: path, color: rgba(255.0, 255.0, 255.0, 0.90 * alpha), lineWidth: dMax(1.4, 1.8 * vpScale), cap: .round, join: .round, dash: nil)
    }

    if nav.hasNextTurnPoint {
        let tx = riderX + nav.nextTurnX * vpScale
        let ty = riderY + nav.nextTurnY * vpScale
        canvas.fillCircle(cx: tx, cy: ty, radius: dMax(3.5, 6.0 * vpScale), color: withAlpha(pal.accentWarn, 0.34 * alpha))
        canvas.fillCircle(cx: tx, cy: ty, radius: dMax(2.0, 3.0 * vpScale), color: rgba(255.0, 255.0, 255.0, alpha))
    }
    if nav.hasDestPoint {
        let dx = riderX + nav.destX * vpScale
        let dy = riderY + nav.destY * vpScale
        canvas.fillCircle(cx: dx, cy: dy, radius: dMax(4.0, 6.5 * vpScale), color: withAlpha(pal.accentRegen, 0.35 * alpha))
        canvas.fillCircle(cx: dx, cy: dy, radius: dMax(2.2, 3.4 * vpScale), color: withAlpha(pal.accentRegen, alpha))
    }
}

private func drawNavRiderDelta(
    canvas: DashCanvas,
    x: Double,
    y: Double,
    vpScale: Double,
    alpha: Double,
    accent: DashColor,
    headingDeg: Double
) {
    let rad = headingDeg * DASH_PI / 180.0
    let c = dCos(rad)
    let s = dSin(rad)
    func rot(_ lx: Double, _ ly: Double) -> (Double, Double) {
        (x + (lx * c - ly * s) * vpScale, y + (lx * s + ly * c) * vpScale)
    }
    let p0 = rot(0.0, -11.5)
    let p1 = rot(-8.0, 8.0)
    let p2 = rot(0.0, 3.8)
    let p3 = rot(8.0, 8.0)
    let delta = DashPath()
    delta.moveTo(p0.0, p0.1)
    delta.lineTo(p1.0, p1.1)
    delta.lineTo(p2.0, p2.1)
    delta.lineTo(p3.0, p3.1)
    delta.close()
    canvas.save()
    canvas.setShadow(blur: 8.0 * vpScale, color: withAlpha(accent, 0.85 * alpha))
    canvas.fillPath(path: delta, color: rgba(255.0, 255.0, 255.0, alpha))
    canvas.restore()
}

public func drawNavTurnGlyph(
    canvas: DashCanvas,
    cx: Double,
    cy: Double,
    scale: Double,
    maneuver: NavigationManeuverKind,
    color: DashColor
) {
    let u = dMax(0.70, scale)
    let lw = 2.6 * u + 0.6
    let hasHalo = u >= 2.1
    let haloCol = withAlpha(color, color.a * 0.22)
    let haloLw = lw * 2.1

    func strokeBoth(_ p: DashPath, _ head: DashPath, headScale: Double = 1.0) {
        if hasHalo {
            canvas.strokePath(path: p, color: haloCol, lineWidth: haloLw, cap: .round, join: .round, dash: nil)
            canvas.strokePath(path: head, color: haloCol, lineWidth: haloLw, cap: .round, join: .round, dash: nil)
        }
        canvas.strokePath(path: p, color: color, lineWidth: lw, cap: .round, join: .round, dash: nil)
        canvas.strokePath(path: head, color: color, lineWidth: lw * headScale, cap: .round, join: .round, dash: nil)
    }

    let p = DashPath()
    let head = DashPath()
    switch maneuver {
    case .turnLeft:
        p.moveTo(cx + 5.0 * u, cy + 12.0 * u); p.lineTo(cx + 5.0 * u, cy - 2.0 * u); p.lineTo(cx - 8.0 * u, cy - 2.0 * u)
        head.moveTo(cx - 2.0 * u, cy - 9.0 * u); head.lineTo(cx - 10.0 * u, cy - 2.0 * u); head.lineTo(cx - 2.0 * u, cy + 5.0 * u)
        strokeBoth(p, head)
    case .turnRight:
        p.moveTo(cx - 5.0 * u, cy + 12.0 * u); p.lineTo(cx - 5.0 * u, cy - 2.0 * u); p.lineTo(cx + 8.0 * u, cy - 2.0 * u)
        head.moveTo(cx + 2.0 * u, cy - 9.0 * u); head.lineTo(cx + 10.0 * u, cy - 2.0 * u); head.lineTo(cx + 2.0 * u, cy + 5.0 * u)
        strokeBoth(p, head)
    case .slightLeft:
        canvas.drawLine(x1: cx + 3.0 * u, y1: cy + 12.0 * u, x2: cx + 3.0 * u, y2: cy - 9.0 * u, color: withAlpha(color, color.a * 0.28), width: lw * 0.72, cap: .round)
        p.moveTo(cx + 3.0 * u, cy + 12.0 * u); p.lineTo(cx + 3.0 * u, cy + 1.0 * u); p.lineTo(cx - 7.0 * u, cy - 9.0 * u)
        head.moveTo(cx - 8.5 * u, cy - 2.0 * u); head.lineTo(cx - 8.5 * u, cy - 10.5 * u); head.lineTo(cx, cy - 10.5 * u)
        strokeBoth(p, head, headScale: 0.94)
    case .slightRight:
        canvas.drawLine(x1: cx - 3.0 * u, y1: cy + 12.0 * u, x2: cx - 3.0 * u, y2: cy - 9.0 * u, color: withAlpha(color, color.a * 0.28), width: lw * 0.72, cap: .round)
        p.moveTo(cx - 3.0 * u, cy + 12.0 * u); p.lineTo(cx - 3.0 * u, cy + 1.0 * u); p.lineTo(cx + 7.0 * u, cy - 9.0 * u)
        head.moveTo(cx + 8.5 * u, cy - 2.0 * u); head.lineTo(cx + 8.5 * u, cy - 10.5 * u); head.lineTo(cx, cy - 10.5 * u)
        strokeBoth(p, head, headScale: 0.94)
    case .sharpLeft:
        p.moveTo(cx + 6.0 * u, cy + 12.0 * u); p.lineTo(cx + 6.0 * u, cy - 7.0 * u); p.lineTo(cx - 7.0 * u, cy + 6.0 * u)
        head.moveTo(cx - 8.5 * u, cy - 1.0 * u); head.lineTo(cx - 8.5 * u, cy + 7.5 * u); head.lineTo(cx, cy + 7.5 * u)
        strokeBoth(p, head, headScale: 0.94)
    case .sharpRight:
        p.moveTo(cx - 6.0 * u, cy + 12.0 * u); p.lineTo(cx - 6.0 * u, cy - 7.0 * u); p.lineTo(cx + 7.0 * u, cy + 6.0 * u)
        head.moveTo(cx + 8.5 * u, cy - 1.0 * u); head.lineTo(cx + 8.5 * u, cy + 7.5 * u); head.lineTo(cx, cy + 7.5 * u)
        strokeBoth(p, head, headScale: 0.94)
    case .uTurn:
        p.moveTo(cx + 6.0 * u, cy + 12.0 * u); p.lineTo(cx + 6.0 * u, cy - 5.0 * u); p.lineTo(cx - 6.0 * u, cy - 5.0 * u); p.lineTo(cx - 6.0 * u, cy + 7.0 * u)
        head.moveTo(cx - 11.0 * u, cy + 2.0 * u); head.lineTo(cx - 6.0 * u, cy + 9.0 * u); head.lineTo(cx - 1.0 * u, cy + 2.0 * u)
        strokeBoth(p, head)
    case .roundabout:
        head.moveTo(cx + 3.0 * u, cy - 9.5 * u); head.lineTo(cx + 10.0 * u, cy - 9.5 * u); head.lineTo(cx + 10.0 * u, cy - 2.5 * u)
        if hasHalo {
            canvas.drawArc(cx: cx, cy: cy + 1.0 * u, radius: 6.0 * u, startDeg: 0.0, endDeg: 360.0, color: haloCol, lineWidth: haloLw * 0.85, cap: .round)
        }
        canvas.drawLine(x1: cx, y1: cy + 13.0 * u, x2: cx, y2: cy + 6.0 * u, color: color, width: lw * 0.90, cap: .round)
        canvas.drawArc(cx: cx, cy: cy + 1.0 * u, radius: 6.0 * u, startDeg: 0.0, endDeg: 360.0, color: color, lineWidth: lw * 0.86, cap: .round)
        canvas.drawLine(x1: cx + 4.0 * u, y1: cy - 3.5 * u, x2: cx + 9.0 * u, y2: cy - 9.0 * u, color: color, width: lw * 0.90, cap: .round)
        canvas.strokePath(path: head, color: color, lineWidth: lw * 0.86, cap: .round, join: .round, dash: nil)
    case .destination:
        if hasHalo {
            canvas.drawArc(cx: cx, cy: cy, radius: 10.0 * u, startDeg: 0.0, endDeg: 360.0, color: haloCol, lineWidth: haloLw * 0.85, cap: .round)
        }
        canvas.drawArc(cx: cx, cy: cy, radius: 10.0 * u, startDeg: 0.0, endDeg: 360.0, color: color, lineWidth: lw * 0.88, cap: .round)
        canvas.fillCircle(cx: cx, cy: cy, radius: 4.0 * u, color: color)
    case .straight, .unknown:
        p.moveTo(cx, cy + 12.0 * u); p.lineTo(cx, cy - 10.0 * u)
        head.moveTo(cx - 7.0 * u, cy - 3.0 * u); head.lineTo(cx, cy - 11.0 * u); head.lineTo(cx + 7.0 * u, cy - 3.0 * u)
        strokeBoth(p, head)
    }
}

public func navManeuverActionLabel(_ m: NavigationManeuverKind) -> String {
    switch m {
    case .turnLeft:    return "左转"
    case .turnRight:   return "右转"
    case .slightLeft:  return "左前方"
    case .slightRight: return "右前方"
    case .sharpLeft:   return "左后转"
    case .sharpRight:  return "右后转"
    case .uTurn:       return "掉头"
    case .roundabout:  return "环岛"
    case .destination: return "到达"
    case .straight, .unknown: return "直行"
    }
}

public func navFormatLargeTurnDist(_ meters: Double) -> String {
    let m = dClamp(meters, 0.0, 100_000_000.0)
    if m < 1000.0 {
        let rounded = iMax(0, roundInt(m / 5.0) * 5)
        return "\(rounded)米"
    }
    if m < 10_000.0 { return "\(fmt1(m / 1000.0))km" }
    return "\(roundInt(m / 1000.0))km"
}

public func navFormatRemainingDist(_ meters: Double) -> String {
    let m = dClamp(meters, 0.0, 100_000_000.0)
    if m < 1000.0 { return "\(iMax(0, roundInt(m)))m" }
    return "\(fmt1(m / 1000.0))km"
}

public func navFormatRemainingTime(_ seconds: Double) -> String {
    let clamped = dClamp(seconds, 0.0, 864_000.0)
    if clamped <= 0.0 { return "--分" }
    let mins = iMax(1, roundInt(clamped / 60.0))
    if mins < 60 { return "约\(mins)分" }
    let h = mins / 60
    let rem = mins % 60
    return rem == 0 ? "约\(h)时" : "约\(h)时\(rem)分"
}
