import CoreGraphics
import ERideDomain
import Foundation

/// Computes aspect-fit uniform scaling, centering offsets, H.264-safe minimum stroke widths,
/// and optical human-factor reactive scaling across arbitrary `DashScreenProfile` / `CanvasScreenProfile`.
public struct DashScaleMetrics: Equatable, Sendable {
    public static let referenceWidth: CGFloat = 848
    public static let referenceHeight: CGFloat = 480
    /// Minimum physical pixel stroke width to survive 4:2:0 H.264 chroma subsampling without dropout.
    public static let minOutputStrokeWidth: CGFloat = 1.4

    // Legacy 848x480 AspectFit metrics (preserved for E2E & backward compatibility)
    public let targetWidth: CGFloat
    public let targetHeight: CGFloat
    public let uniformScale: CGFloat
    public let offsetX: CGFloat
    public let offsetY: CGFloat
    public let minReferenceStrokeWidth: CGFloat

    // Optical & human-factor reactive scaling metrics
    public let widthScale: Double
    public let heightScale: Double
    public let geomScale: Double
    public let fontScale: Double
    public let isCompactScreen: Bool
    public let isWideScreen: Bool

    public init(screenProfile: DashScreenProfile) {
        self.init(canvasScreen: CanvasScreenProfile(from: screenProfile))
    }

    public init(canvasScreen screen: CanvasScreenProfile) {
        let tw = CGFloat(max(1.0, screen.width))
        let th = CGFloat(max(1.0, screen.height))
        let sx = tw / Self.referenceWidth
        let sy = th / Self.referenceHeight
        let scale = max(0.1, min(sx, sy))

        self.targetWidth = tw
        self.targetHeight = th
        self.uniformScale = scale
        self.offsetX = (tw - Self.referenceWidth * scale) * 0.5
        self.offsetY = (th - Self.referenceHeight * scale) * 0.5
        self.minReferenceStrokeWidth = Self.minOutputStrokeWidth / scale

        let ws = dMax(0.25, screen.width / 848.0)
        let hs = dMax(0.25, screen.height / 480.0)
        let gs = dMin(ws, hs)
        let compact = screen.height < 340.0 || screen.physicalInches <= 4.5
        let wide = (screen.width / dMax(1.0, screen.height)) > 1.82
        let fs: Double
        if gs >= 1.0 {
            fs = 1.0 + (gs - 1.0) * 0.92
        } else {
            fs = dMax(0.56, gs * 1.12)
        }
        self.widthScale = ws
        self.heightScale = hs
        self.geomScale = gs
        self.fontScale = fs
        self.isCompactScreen = compact
        self.isWideScreen = wide
    }

    /// Clamps a reference-space stroke width so its output pixel width is always >= 1.4 px.
    public func clampedReferenceStroke(_ referenceWidth: CGFloat) -> CGFloat {
        let safe = referenceWidth.isFinite ? max(0, referenceWidth) : minReferenceStrokeWidth
        return max(minReferenceStrokeWidth, safe)
    }

    /// Converts a clamped reference-space stroke width to physical output pixel stroke width.
    public func outputStrokeWidth(forReferenceWidth referenceWidth: CGFloat) -> CGFloat {
        clampedReferenceStroke(referenceWidth) * uniformScale
    }

    /// Maps a point in 848x480 reference space to target pixel coordinates.
    public func mapPoint(_ point: CGPoint) -> CGPoint {
        CGPoint(
            x: offsetX + point.x * uniformScale,
            y: offsetY + point.y * uniformScale
        )
    }

    /// Maps a rectangle in 848x480 reference space to target pixel coordinates.
    public func mapRect(_ rect: CGRect) -> CGRect {
        CGRect(
            x: offsetX + rect.origin.x * uniformScale,
            y: offsetY + rect.origin.y * uniformScale,
            width: rect.size.width * uniformScale,
            height: rect.size.height * uniformScale
        )
    }
}

public func computeScaleMetrics(screen: CanvasScreenProfile) -> DashScaleMetrics {
    DashScaleMetrics(canvasScreen: screen)
}

/// Scales a reference 848x480 geometric dimension proportionally without aspect distortion.
public func mPx(_ m: DashScaleMetrics, _ v: Double) -> Double {
    v * m.geomScale
}

/// Scales a horizontal span proportionally to screen width.
public func mWx(_ m: DashScaleMetrics, _ v: Double) -> Double {
    v * m.widthScale
}

/// Scales a vertical span proportionally to screen height.
public func mHy(_ m: DashScaleMetrics, _ v: Double) -> Double {
    v * m.heightScale
}

/// Scales font size with small-screen human-factor legibility floor.
public func mSp(_ m: DashScaleMetrics, _ pt: Double) -> Double {
    let floorPt = m.isCompactScreen ? 8.5 : 11.0
    return dMax(floorPt, pt * m.fontScale)
}

/// Scales stroke width while enforcing >= 1.4 px floor so H.264/JPEG 4:2:0 never crushes lines.
public func mLine(_ m: DashScaleMetrics, _ w: Double) -> Double {
    dMax(1.4, w * m.geomScale)
}

// MARK: - Keepout-Aware & Component-Aware Responsive Slot Solver

public enum UpperLayoutPolicy: String, Equatable, Hashable, Sendable {
    case expandHeroWhenNoNav
    case swapUpperLeftWidget
}

public struct SlotPlacement: Equatable, Sendable {
    public let rect: DashRect
    public let alpha: Double
    public let scale: Double

    public var isVisible: Bool {
        alpha > 0.01 && rect.width > 2.0 && rect.height > 2.0
    }

    public init(rect: DashRect, alpha: Double, scale: Double) {
        self.rect = rect
        self.alpha = alpha
        self.scale = scale
    }
}

public struct ResponsiveStage: Equatable, Sendable {
    public let workRect: DashRect
    public let upperFreeRect: DashRect
    public let navMixEase: Double
    public let navDockedLeft: Bool
    public let navSlideOffsetX: Double
    public let navSlot: SlotPlacement
    public let upperAltSlot: SlotPlacement
    public let upperHeroSlot: SlotPlacement
    public let midLoadSlot: SlotPlacement
    public let lowerLeftSlot: SlotPlacement
    public let lowerRightSlot: SlotPlacement
}

public func slotX(_ slot: SlotPlacement, _ u: Double) -> Double {
    slot.rect.x + slot.rect.width * u
}

public func slotY(_ slot: SlotPlacement, _ v: Double) -> Double {
    slot.rect.y + slot.rect.height * v
}

/// Solves safe slot geometry dynamically from `ctx.screen` (arbitrary WxH, insets, and floating keepouts
/// including Left <-> Right automatic mirroring) and `ctx.fx.navMix`.
public func resolveResponsiveStage(
    ctx: DashThemeContext,
    policy: UpperLayoutPolicy
) -> ResponsiveStage {
    let sp = ctx.screen
    let m = ctx.metrics
    let navRaw = dClamp(ctx.fx.navMix, 0.0, 1.0)
    let ease = smoothstep(navRaw)

    let workX0 = sp.leftInset
    let workX1 = dMax(workX0 + 120.0, sp.width - sp.rightInset)
    let workY0 = sp.topInset
    let workY1 = dMax(workY0 + 100.0, sp.height - sp.bottomInset)
    let workW = workX1 - workX0
    let workH = workY1 - workY0
    let workRect = DashRect(x: workX0, y: workY0, width: workW, height: workH)

    // 1. Vertical Banding (aligns with top floating keepout bottom edge when present)
    var upperBotY = workY0 + workH * 0.509
    if sp.floatingAnchor == .topRight || sp.floatingAnchor == .topLeft {
        if let fk = sp.floatingKeepout {
            upperBotY = dClamp(fk.maxY, workY0 + workH * 0.42, workY0 + workH * 0.62)
        }
    }
    let navH = dMax(64.0, upperBotY - workY0)
    let midTopY = upperBotY + mHy(m, 6.0)
    let midBotY = workY0 + workH * 0.772
    let lowTopY = midBotY + mHy(m, 4.0)
    let lowBotY = workY1 - mHy(m, 6.0)

    // 2. Upper Horizontal Keepout Topology & Automatic Symmetry Mirroring
    let padX = mWx(m, 18.0)
    let edgePad = mWx(m, 4.0)
    let gapX = mWx(m, 12.0)

    var upFreeX0 = workX0
    var upFreeX1 = workX1
    var navDockedLeft = true
    var navW = dClamp(workW * 0.269, mWx(m, 196.0), mWx(m, 268.0))

    if sp.floatingAnchor == .topRight {
        if let fk = sp.floatingKeepout {
            upFreeX1 = dMin(workX1, fk.minX)
            navW = dClamp(fk.width, workW * 0.23, (upFreeX1 - upFreeX0) * 0.42)
        }
        navDockedLeft = true
    } else if sp.floatingAnchor == .topLeft {
        if let fk = sp.floatingKeepout {
            upFreeX0 = dMax(workX0, fk.maxX)
            navW = dClamp(fk.width, workW * 0.23, (upFreeX1 - upFreeX0) * 0.42)
        }
        navDockedLeft = false
    } else {
        navW = dClamp(workW * 0.268, mWx(m, 200.0), mWx(m, 276.0))
        navDockedLeft = true
    }

    let upperFreeRect = DashRect(
        x: upFreeX0,
        y: workY0,
        width: dMax(80.0, upFreeX1 - upFreeX0),
        height: navH
    )

    let navDockX = navDockedLeft ? (upFreeX0 + edgePad) : (upFreeX1 - edgePad - navW)
    let navDockRect = DashRect(x: navDockX, y: workY0, width: navW, height: navH)
    let slideSign = navDockedLeft ? -1.0 : 1.0
    let navSlideOffsetX = slideSign * mWx(m, 16.0) * (1.0 - ease)

    let navSlot = SlotPlacement(
        rect: navDockRect,
        alpha: ease,
        scale: 0.96 + 0.04 * ease
    )

    let heroNavX0 = navDockedLeft ? (navDockRect.maxX + gapX) : (upFreeX0 + mWx(m, 10.0))
    let heroNavX1 = navDockedLeft ? (upFreeX1 - mWx(m, 10.0)) : (navDockRect.minX - gapX)
    let heroNavRect = DashRect(
        x: heroNavX0,
        y: workY0,
        width: dMax(80.0, heroNavX1 - heroNavX0),
        height: navH
    )

    let heroExpandedX0 = upFreeX0 + padX
    let heroExpandedX1 = upFreeX1 - padX
    let heroExpandedRect = DashRect(
        x: heroExpandedX0,
        y: workY0,
        width: dMax(80.0, heroExpandedX1 - heroExpandedX0),
        height: navH
    )

    let upperAltSlot: SlotPlacement
    let upperHeroSlot: SlotPlacement

    if policy == .swapUpperLeftWidget {
        let altW = dMax(80.0, navW - mWx(m, 14.0))
        let altX = navDockedLeft ? (upFreeX0 + padX) : (upFreeX1 - padX - altW)
        let altRect = DashRect(
            x: altX,
            y: workY0 + mHy(m, 8.0),
            width: altW,
            height: dMax(48.0, navH - mHy(m, 14.0))
        )
        let altAlpha = dClamp(1.0 - navRaw * 1.25, 0.0, 1.0)
        upperAltSlot = SlotPlacement(
            rect: altRect,
            alpha: altAlpha,
            scale: 0.96 + 0.04 * altAlpha
        )
        let heroCruiseSwapX0 = navDockedLeft ? (altRect.maxX + gapX) : (upFreeX0 + mWx(m, 12.0))
        let heroCruiseSwapX1 = navDockedLeft ? (upFreeX1 - mWx(m, 12.0)) : (altRect.minX - gapX)
        let heroCruiseSwapRect = DashRect(
            x: heroCruiseSwapX0,
            y: workY0,
            width: dMax(80.0, heroCruiseSwapX1 - heroCruiseSwapX0),
            height: navH
        )
        upperHeroSlot = SlotPlacement(
            rect: lerpRect(heroCruiseSwapRect, heroNavRect, ease),
            alpha: 1.0,
            scale: dLerp(1.04, 1.0, ease)
        )
    } else {
        upperAltSlot = SlotPlacement(
            rect: DashRect(x: navDockRect.x, y: navDockRect.y, width: 0.0, height: 0.0),
            alpha: 0.0,
            scale: 1.0
        )
        upperHeroSlot = SlotPlacement(
            rect: lerpRect(heroExpandedRect, heroNavRect, ease),
            alpha: 1.0,
            scale: dLerp(1.08, 1.0, ease)
        )
    }

    // 3. Mid Load Band & Lower Telemetry Deck (with Bottom-Left / Bottom-Right keepout avoidance)
    var midX0 = workX0 + padX
    var midX1 = workX1 - padX
    var lowX0 = workX0 + padX
    var lowX1 = workX1 - padX

    if sp.floatingAnchor == .bottomRight {
        if let fk = sp.floatingKeepout {
            lowX1 = dMin(lowX1, fk.minX - gapX)
            if fk.minY < midBotY {
                midX1 = dMin(midX1, fk.minX - gapX)
            }
        }
    } else if sp.floatingAnchor == .bottomLeft {
        if let fk = sp.floatingKeepout {
            lowX0 = dMax(lowX0, fk.maxX + gapX)
            if fk.minY < midBotY {
                midX0 = dMax(midX0, fk.maxX + gapX)
            }
        }
    }

    let midLoadSlot = SlotPlacement(
        rect: DashRect(
            x: midX0,
            y: midTopY,
            width: dMax(80.0, midX1 - midX0),
            height: dMax(32.0, midBotY - midTopY)
        ),
        alpha: 1.0,
        scale: 1.0
    )

    let lowSpanW = dMax(120.0, lowX1 - lowX0)
    let lowCenterGap = mWx(m, 36.0)
    let wingW = dMax(50.0, (lowSpanW - lowCenterGap) * 0.5)
    let lowH = dMax(28.0, lowBotY - lowTopY)

    let lowerLeftSlot = SlotPlacement(
        rect: DashRect(x: lowX0, y: lowTopY, width: wingW, height: lowH),
        alpha: 1.0,
        scale: 1.0
    )
    let lowerRightSlot = SlotPlacement(
        rect: DashRect(x: lowX1 - wingW, y: lowTopY, width: wingW, height: lowH),
        alpha: 1.0,
        scale: 1.0
    )

    return ResponsiveStage(
        workRect: workRect,
        upperFreeRect: upperFreeRect,
        navMixEase: ease,
        navDockedLeft: navDockedLeft,
        navSlideOffsetX: navSlideOffsetX,
        navSlot: navSlot,
        upperAltSlot: upperAltSlot,
        upperHeroSlot: upperHeroSlot,
        midLoadSlot: midLoadSlot,
        lowerLeftSlot: lowerLeftSlot,
        lowerRightSlot: lowerRightSlot
    )
}

/// Legacy frame rendering context retained for E2E compatibility & progressive theme migration.
public struct DashRenderContext: Sendable {
    public let width: CGFloat = DashScaleMetrics.referenceWidth
    public let height: CGFloat = DashScaleMetrics.referenceHeight
    public let screenProfile: DashScreenProfile
    public let scaleMetrics: DashScaleMetrics
    public let signals: RenderSignals
    public let fx: RenderPowerFX

    /// Reference 848x480 top bar and top-right keepout bounds (asserted by legacy E2E tests).
    public static let topBarKeepout = CGRect(x: 0, y: 0, width: 848, height: 46)
    public static let rightCardKeepout = CGRect(x: 616, y: 46, width: 232, height: 214)

    public init(
        screenProfile: DashScreenProfile = .standard848x480,
        signals: RenderSignals,
        fx: RenderPowerFX
    ) {
        self.screenProfile = screenProfile
        self.scaleMetrics = DashScaleMetrics(screenProfile: screenProfile)
        self.signals = signals
        self.fx = fx
    }

    public var snapshot: UnifiedRideSnapshot { signals.snapshot }
    public var maxSpeedScale: Int { max(40, min(999, signals.maxSpeedScale)) }
    public var maxPowerWatts: Double { max(500.0, signals.maxPowerWatts) }
    public var keepoutDebug: Bool { signals.keepoutDebug }
    public var appearanceMode: AppAppearanceMode { signals.appearanceMode }

    public var speedFraction: CGFloat {
        let safeSpeed = fx.displayedSpeed.isFinite ? fx.displayedSpeed : 0
        return CGFloat(max(0, min(1, safeSpeed / Double(maxSpeedScale))))
    }

    public var currentTimeString: String {
        let comp = Calendar.current.dateComponents([.hour, .minute], from: snapshot.timestamp)
        return String(format: "%02d:%02d", comp.hour ?? 0, comp.minute ?? 0)
    }

    /// Returns a reference-space stroke width guaranteed to be >= 1.4 px in output pixel space.
    public func strokeWidth(_ desired: CGFloat) -> CGFloat {
        scaleMetrics.clampedReferenceStroke(desired)
    }
}
