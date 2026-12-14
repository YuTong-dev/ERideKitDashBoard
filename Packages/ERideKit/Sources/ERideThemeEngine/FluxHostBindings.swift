import ERideDomain
import ERideRendering
import Foundation

// MARK: - Runtime Value Types

public final class FluxArrayBox {
    public var elements: [FluxValue]
    public init(_ elements: [FluxValue] = []) {
        self.elements = elements
    }
}

public final class FluxInstanceBox {
    public let typeId: Int
    public let isClass: Bool
    public var fields: [FluxValue]

    public init(typeId: Int, isClass: Bool, fields: [FluxValue]) {
        self.typeId = typeId
        self.isClass = isClass
        self.fields = fields
    }

    public func copyIfStruct() -> FluxInstanceBox {
        if isClass { return self }
        return FluxInstanceBox(typeId: typeId, isClass: false, fields: fields)
    }
}

/// Compact heap box for large read-only host value structs so `FluxHostObject`
/// remains <= 24 bytes (preventing Debug `-Onone` stack blowups and copy churn).
public final class FluxRefBox<T> {
    public let value: T
    public init(_ value: T) { self.value = value }
}

public enum FluxHostObject {
    case canvas(DashCanvas)
    case path(DashPath)
    case screenProfile(FluxRefBox<CanvasScreenProfile>)
    case scaleMetrics(FluxRefBox<DashScaleMetrics>)
    case reactiveSignals(FluxRefBox<DashReactiveSignals>)
    case reactiveState(ReactiveThemeState)
    case themePalette(FluxRefBox<DashThemePalette>)
    case themeContext(FluxRefBox<DashThemeContext>)
    case slotPlacement(FluxRefBox<SlotPlacement>)
    case responsiveStage(FluxRefBox<ResponsiveStage>)
    case powerFXState(CanvasPowerFXState)
    case powerReading(FluxRefBox<CanvasPowerReading>)
    case powerValueText(FluxRefBox<PowerValueText>)
    case colorStop(FluxRefBox<ColorStop>)
    case resolvedMetricSlot(FluxRefBox<ResolvedMetricSlot>)
    case sourceIndicator(FluxRefBox<SourceIndicatorInfo>)
    case batteryPresentation(FluxRefBox<BatteryPresentation>)
    case telemetry(FluxRefBox<CanvasTelemetrySnapshot>)
    case navigationHUD(FluxRefBox<NavigationHUDState>)
    case navigationMapPoint(FluxRefBox<ProjectedRoutePoint>)
    case tirePressure(FluxRefBox<TirePressureReading>)
    case vehicleGear(FluxRefBox<VehicleGearReading>)
    case boostReading(FluxRefBox<BoostReading>)
    case weatherReading(FluxRefBox<CanvasWeatherSnapshot>)
    case wallpaperPresentation(FluxRefBox<WallpaperPresentation>)
    case boostOverlayFX(BoostOverlayFXState)
    case boostColorScheme(FluxRefBox<BoostColorScheme>)
    case boostEffectContext(FluxRefBox<BoostEffectContext>)
}

public final class FluxHostBox {
    public let object: FluxHostObject
    public init(_ object: FluxHostObject) { self.object = object }
}

public enum FluxValue {
    case null
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)
    case hostEnum(String, String)
    case userEnum(Int, Int)
    /// High-frequency geometry & color primitives stored inline (zero heap allocation).
    case color(DashColor)
    case point(DashPoint)
    case rect(DashRect)
    case array(FluxArrayBox)
    case instance(FluxInstanceBox)
    case host(FluxHostBox)

    @inline(__always)
    public static func hostObj(_ obj: FluxHostObject) -> FluxValue {
        .host(FluxHostBox(obj))
    }

    @inline(__always)
    public static func boxedScreenProfile(_ v: CanvasScreenProfile) -> FluxValue {
        .hostObj(.screenProfile(FluxRefBox(v)))
    }

    @inline(__always)
    public static func boxedScaleMetrics(_ v: DashScaleMetrics) -> FluxValue {
        .hostObj(.scaleMetrics(FluxRefBox(v)))
    }

    @inline(__always)
    public static func boxedReactiveSignals(_ v: DashReactiveSignals) -> FluxValue {
        .hostObj(.reactiveSignals(FluxRefBox(v)))
    }

    @inline(__always)
    public static func boxedThemePalette(_ v: DashThemePalette) -> FluxValue {
        .hostObj(.themePalette(FluxRefBox(v)))
    }

    @inline(__always)
    public static func boxedThemeContext(_ v: DashThemeContext) -> FluxValue {
        .hostObj(.themeContext(FluxRefBox(v)))
    }

    @inline(__always)
    public static func boxedSlotPlacement(_ v: SlotPlacement) -> FluxValue {
        .hostObj(.slotPlacement(FluxRefBox(v)))
    }

    @inline(__always)
    public static func boxedResponsiveStage(_ v: ResponsiveStage) -> FluxValue {
        .hostObj(.responsiveStage(FluxRefBox(v)))
    }

    @inline(__always)
    public static func boxedPowerReading(_ v: CanvasPowerReading) -> FluxValue {
        .hostObj(.powerReading(FluxRefBox(v)))
    }

    @inline(__always)
    public static func boxedPowerValueText(_ v: PowerValueText) -> FluxValue {
        .hostObj(.powerValueText(FluxRefBox(v)))
    }

    @inline(__always)
    public static func boxedColorStop(_ v: ColorStop) -> FluxValue {
        .hostObj(.colorStop(FluxRefBox(v)))
    }

    @inline(__always)
    public static func boxedResolvedMetricSlot(_ v: ResolvedMetricSlot) -> FluxValue {
        .hostObj(.resolvedMetricSlot(FluxRefBox(v)))
    }

    @inline(__always)
    public static func boxedSourceIndicator(_ v: SourceIndicatorInfo) -> FluxValue {
        .hostObj(.sourceIndicator(FluxRefBox(v)))
    }

    @inline(__always)
    public static func boxedBatteryPresentation(_ v: BatteryPresentation) -> FluxValue {
        .hostObj(.batteryPresentation(FluxRefBox(v)))
    }

    @inline(__always)
    public static func boxedTelemetry(_ v: CanvasTelemetrySnapshot) -> FluxValue {
        .hostObj(.telemetry(FluxRefBox(v)))
    }

    @inline(__always)
    public static func boxedNavigationHUD(_ v: NavigationHUDState) -> FluxValue {
        .hostObj(.navigationHUD(FluxRefBox(v)))
    }

    @inline(__always)
    public static func boxedNavigationMapPoint(_ v: ProjectedRoutePoint) -> FluxValue {
        .hostObj(.navigationMapPoint(FluxRefBox(v)))
    }

    @inline(__always)
    public static func boxedTirePressure(_ v: TirePressureReading) -> FluxValue {
        .hostObj(.tirePressure(FluxRefBox(v)))
    }

    @inline(__always)
    public static func boxedVehicleGear(_ v: VehicleGearReading) -> FluxValue {
        .hostObj(.vehicleGear(FluxRefBox(v)))
    }

    @inline(__always)
    public static func boxedBoostReading(_ v: BoostReading) -> FluxValue {
        .hostObj(.boostReading(FluxRefBox(v)))
    }

    @inline(__always)
    public static func boxedWeatherReading(_ v: CanvasWeatherSnapshot) -> FluxValue {
        .hostObj(.weatherReading(FluxRefBox(v)))
    }

    @inline(__always)
    public static func boxedWallpaperPresentation(_ v: WallpaperPresentation) -> FluxValue {
        .hostObj(.wallpaperPresentation(FluxRefBox(v)))
    }

    @inline(__always)
    public static func boxedBoostColorScheme(_ v: BoostColorScheme) -> FluxValue {
        .hostObj(.boostColorScheme(FluxRefBox(v)))
    }

    @inline(__always)
    public static func boxedBoostEffectContext(_ v: BoostEffectContext) -> FluxValue {
        .hostObj(.boostEffectContext(FluxRefBox(v)))
    }

    public var isNull: Bool {
        if case .null = self { return true }
        return false
    }

    public func asBool(line: Int) throws -> Bool {
        if case .bool(let b) = self { return b }
        throw FluxVMError.runtimeError(line: line, message: "期望 Bool 类型值")
    }

    public func asInt(line: Int) throws -> Int {
        switch self {
        case .int(let i): return i
        case .double(let d): return d.isFinite ? Int(max(-999_999_999.0, min(999_999_999.0, d))) : 0
        default: throw FluxVMError.runtimeError(line: line, message: "期望 Int 类型值")
        }
    }

    public func asDouble(line: Int) throws -> Double {
        switch self {
        case .double(let d): return d
        case .int(let i): return Double(i)
        default: throw FluxVMError.runtimeError(line: line, message: "期望 Double 类型值")
        }
    }

    public func asOptionalDouble(line: Int) throws -> Double? {
        if case .null = self { return nil }
        return try asDouble(line: line)
    }

    public func asString(line: Int) throws -> String {
        if case .string(let s) = self { return s }
        throw FluxVMError.runtimeError(line: line, message: "期望 String 类型值")
    }

    public func stringify() -> String {
        switch self {
        case .null: return "nil"
        case .bool(let b): return b ? "true" : "false"
        case .int(let i): return "\(i)"
        case .double(let d): return "\(d)"
        case .string(let s): return s
        case .hostEnum(_, let c): return c
        case .userEnum(_, let c): return "\(c)"
        case .color: return "<color>"
        case .point: return "<point>"
        case .rect: return "<rect>"
        case .array(let box): return "[\(box.elements.count)]"
        case .instance(let box): return "struct#\(box.typeId)"
        case .host: return "<host>"
        }
    }

    @inline(__always)
    public func copyForValueSemantics() -> FluxValue {
        if case .instance(let box) = self, !box.isClass {
            return .instance(box.copyIfStruct())
        }
        return self
    }

    public static func isEqual(_ lhs: FluxValue, _ rhs: FluxValue) -> Bool {
        switch (lhs, rhs) {
        case (.null, .null): return true
        case (.bool(let a), .bool(let b)): return a == b
        case (.int(let a), .int(let b)): return a == b
        case (.double(let a), .double(let b)): return a == b
        case (.int(let a), .double(let b)): return Double(a) == b
        case (.double(let a), .int(let b)): return a == Double(b)
        case (.string(let a), .string(let b)): return a == b
        case (.hostEnum(let ta, let ca), .hostEnum(let tb, let cb)): return ta == tb && ca == cb
        case (.userEnum(let ta, let ca), .userEnum(let tb, let cb)): return ta == tb && ca == cb
        case (.color(let ca), .color(let cb)): return ca == cb
        case (.point(let pa), .point(let pb)): return pa == pb
        case (.rect(let ra), .rect(let rb)): return ra == rb
        default: return false
        }
    }
}

// MARK: - Compile-Time Host Parameter Schema (Vendor-Neutral)

public struct FluxHostParamSpec: Sendable {
    public let label: String?
    public let defaultExpr: FluxResolvedExpr?
    public let expectedEnumType: String?

    public init(_ label: String?, defaultExpr: FluxResolvedExpr? = nil, enumType: String? = nil) {
        self.label = label
        self.defaultExpr = defaultExpr
        self.expectedEnumType = enumType
    }
}

public enum FluxHostSchema {
    public static let hostEnumCases: [String: Set<String>] = [
        "DashFontWeight": ["medium", "semibold", "bold", "heavy"],
        "DashFontDesign": ["standard", "mecha", "serifOS"],
        "DashTextAlign": ["left", "center", "right"],
        "DashLineCap": ["butt", "round", "square"],
        "DashLineJoin": ["miter", "round", "bevel"],
        "PowerLevel": ["unavailable", "idle", "regen", "eco", "sport", "boost", "max"],
        "TelemetrySource": ["demo", "gpsIMU", "vehicleBLE", "externalController"],
        "VehicleGearSource": ["none", "vehicleHead", "externalController", "demo"],
        "BatterySourceKind": ["none", "demo", "vehicleBLE", "smartBMS", "passiveBLE", "voltageEstimated"],
        "NavigationStatus": ["idle", "planning", "navigating", "rerouting", "arrived", "error"],
        "NavigationTravelMode": ["electrobike", "motorcycle", "bicycling", "ebike", "bike"],
        "NavigationManeuver": [
            "straight", "left", "right", "turnLeft", "turnRight",
            "slightLeft", "slightRight", "sharpLeft", "sharpRight",
            "uTurn", "roundabout", "arrive", "destination", "unknown"
        ],
        "KeepoutAnchor": ["none", "topRight", "topLeft", "bottomRight", "bottomLeft"],
        "UpperLayoutPolicy": ["expandHeroWhenNoNav", "swapUpperLeftWidget"],
        "NavFrameStyle": ["seamlessVignette", "sportBezel"],
        "MetricKind": [
            "tripDistance", "maxSpeed", "avgSpeed", "vehicleBattery", "batteryVoltage",
            "vehicleRange", "peakPower", "clock", "sourceStatus", "compassHeading", "phoneBattery"
        ]
    ]

    public static let hostConstants: [String: FluxHostConstant] = [
        "DASH_WIDTH": .dashWidth,
        "DASH_HEIGHT": .dashHeight,
        "DASH_PI": .dashPi
    ]

    public static let hostFunctions: [String: (FluxHostFunc, [FluxHostParamSpec])] = [
        // DashCanvas helpers
        "rgba": (.rgba, [.init(nil), .init(nil), .init(nil), .init(nil, defaultExpr: .doubleLit(1.0))]),
        "withAlpha": (.withAlpha, [.init(nil), .init(nil)]),
        "mixColor": (.mixColor, [.init(nil), .init(nil), .init(nil)]),
        "lightenColor": (.lightenColor, [.init(nil), .init(nil)]),
        "dMin": (.dMin, [.init(nil), .init(nil)]),
        "dMax": (.dMax, [.init(nil), .init(nil)]),
        "dClamp": (.dClamp, [.init(nil), .init(nil), .init(nil)]),
        "dLerp": (.dLerp, [.init(nil), .init(nil), .init(nil)]),
        "smoothstep": (.smoothstep, [.init(nil)]),
        "lerpPoint": (.lerpPoint, [.init(nil), .init(nil), .init(nil)]),
        "lerpRect": (.lerpRect, [.init(nil), .init(nil), .init(nil)]),
        "strLen": (.strLen, [.init(nil)]),
        "iMin": (.iMin, [.init(nil), .init(nil)]),
        "iMax": (.iMax, [.init(nil), .init(nil)]),
        "iClamp": (.iClamp, [.init(nil), .init(nil), .init(nil)]),
        "dAbs": (.dAbs, [.init(nil)]),
        "dSin": (.dSin, [.init(nil)]),
        "dCos": (.dCos, [.init(nil)]),
        "dExp": (.dExp, [.init(nil)]),
        "dRem": (.dRem, [.init(nil), .init(nil)]),
        "roundInt": (.roundInt, [.init(nil)]),
        "ceilInt": (.ceilInt, [.init(nil)]),
        "ceilDouble": (.ceilDouble, [.init(nil)]),
        "floorInt": (.floorInt, [.init(nil)]),
        "toDouble": (.toDouble, [.init(nil)]),
        "toInt": (.toInt, [.init(nil)]),
        "fmt0": (.fmt0, [.init(nil)]),
        "fmt1": (.fmt1, [.init(nil)]),
        "fmt2": (.fmt2, [.init(nil)]),
        "fmtSigned2": (.fmtSigned2, [.init(nil)]),
        "fmtInt2": (.fmtInt2, [.init(nil)]),
        "fmtDeg3": (.fmtDeg3, [.init(nil)]),
        "formatPowerCompact": (.formatPowerCompact, [.init(nil)]),
        "snapshotClockSec": (.snapshotClockSec, [.init(nil)]),
        "snapshotClockText": (.snapshotClockText, [.init(nil)]),
        "listMaxDouble": (.listMaxDouble, [.init(nil), .init(nil)]),
        "truncateLabel": (.truncateLabel, [.init(nil), .init(nil)]),
        "hashUnit": (.hashUnit, [.init(nil), .init(nil)]),
        "computeWallpaperDrawRect": (.computeWallpaperDrawRect, [
            .init("imageWidth"), .init("imageHeight"), .init("target"),
            .init("zoom"), .init("offsetX"), .init("offsetY")
        ]),
        // Host constructors
        "DashColor": (.makeDashColor, [.init("r"), .init("g"), .init("b"), .init("a", defaultExpr: .doubleLit(1.0))]),
        "DashPoint": (.makeDashPoint, [.init("x"), .init("y")]),
        "DashRect": (.makeDashRect, [.init("x"), .init("y"), .init("width"), .init("height")]),
        "DashPath": (.makeDashPath, []),
        "DashScreenProfile": (.makeDashScreenProfile, []),
        "DashThemePalette": (.makeDashThemePalette, [
            .init("isDark"), .init("bgPrimary"), .init("surfaceFill"), .init("surfaceStroke"),
            .init("trackFill"), .init("textPrimary"), .init("textSecondary"), .init("textMuted"),
            .init("accentPrimary"), .init("accentSecondary"), .init("accentWarn"), .init("accentDanger"),
            .init("accentRegen")
        ]),
        "SlotPlacement": (.makeSlotPlacement, [.init("rect"), .init("alpha"), .init("scale")]),
        "ColorStop": (.makeColorStop, [.init("pos"), .init("r"), .init("g"), .init("b")]),
        "PowerFXState": (.makePowerFXState, []),
        "ReactiveThemeState": (.makeReactiveThemeState, []),
        "NavigationHUDState": (.makeNavigationHUDState, []),
        "NavigationMapPoint": (.makeNavigationMapPoint, [.init("x"), .init("y")]),
        "TirePressureReading": (.makeTirePressureReading, []),
        "VehicleGearReading": (.makeVehicleGearReading, []),
        // Power FX
        "adaptivePowerOutputScale": (.adaptivePowerOutputScale, [.init(nil)]),
        "adaptivePowerRegenScale": (.adaptivePowerRegenScale, [.init(nil)]),
        "computePowerReading": (.computePowerReading, [.init("state"), .init("s")]),
        "splitPowerValue": (.splitPowerValue, [.init(nil)]),
        "powerRegenColor": (.powerRegenColor, [
            .init("dark", defaultExpr: .boolLit(true)),
            .init("alpha", defaultExpr: .doubleLit(1.0))
        ]),
        "powerHeatColor": (.powerHeatColor, [
            .init(nil),
            .init("dark", defaultExpr: .boolLit(true)),
            .init("alpha", defaultExpr: .doubleLit(1.0))
        ]),
        "powerAccent": (.powerAccent, [.init(nil), .init("dark", defaultExpr: .boolLit(true))]),
        "drawPowerArc": (.drawPowerArc, [
            .init("canvas"), .init("cx"), .init("cy"), .init("radius"), .init("lineWidth"),
            .init("startDeg"), .init("regenSweep"), .init("outputSweep"),
            .init("segments"), .init("reading"), .init("dark", defaultExpr: .boolLit(true))
        ]),
        "drawPowerBar": (.drawPowerBar, [
            .init("canvas"), .init("rect"), .init("segments"), .init("reading"),
            .init("dark", defaultExpr: .boolLit(true)),
            .init("regenShare", defaultExpr: .doubleLit(0.13)),
            .init("skew", defaultExpr: .doubleLit(3.0))
        ]),
        // ReactiveThemeCore & ReactiveLayout
        "computeScaleMetrics": (.computeScaleMetrics, [.init("screen")]),
        "dashboardSpeedText": (.dashboardSpeedText, [.init(nil)]),
        "mPx": (.mPx, [.init(nil), .init(nil)]),
        "mWx": (.mWx, [.init(nil), .init(nil)]),
        "mHy": (.mHy, [.init(nil), .init(nil)]),
        "mSp": (.mSp, [.init(nil), .init(nil)]),
        "mLine": (.mLine, [.init(nil), .init(nil)]),
        "isNavigationSessionActive": (.isNavigationSessionActive, [.init(nil)]),
        "evaluateReactiveSignals": (.evaluateReactiveSignals, [.init("s"), .init("bat")]),
        "reactiveExpEase": (.reactiveExpEase, [.init(nil), .init(nil), .init(nil), .init(nil)]),
        "beginReactiveThemeFrame": (.beginReactiveThemeFrame, [
            .init("themeKey"), .init("canvas"), .init("state"), .init("powerFX"), .init("s")
        ]),
        "slotX": (.slotX, [.init(nil), .init(nil)]),
        "slotY": (.slotY, [.init(nil), .init(nil)]),
        "resolveResponsiveStage": (.resolveResponsiveStage, [
            .init("ctx"), .init("policy", enumType: "UpperLayoutPolicy")
        ]),
        // ReactiveWidgets, SharedThemeComponents & NavViewportWidget
        "formatSingleMetric": (.formatSingleMetric, [
            .init("kind", enumType: "MetricKind"), .init("ctx"), .init("pal")
        ]),
        "resolveMetricSlot": (.resolveMetricSlot, [
            .init("blePrimary", enumType: "MetricKind"),
            .init("gpsFallback", enumType: "MetricKind"),
            .init("ctx"), .init("pal")
        ]),
        "drawSharedLoadReadoutWidget": (.drawSharedLoadReadoutWidget, [
            .init("canvas"), .init("slot"), .init("ctx"), .init("pal"),
            .init("skew", defaultExpr: .doubleLit(0.0)),
            .init("showSubtitle", defaultExpr: .boolLit(true))
        ]),
        "drawCruiseWingWidget": (.drawCruiseWingWidget, [
            .init("canvas"), .init("slot"), .init("ctx"), .init("pal")
        ]),
        "hasPriorityTirePressure": (.hasPriorityTirePressure, [.init(nil)]),
        "drawTirePressureWidget": (.drawTirePressureWidget, [
            .init("canvas"), .init("rect"), .init("ctx"), .init("pal"),
            .init("showFrame", defaultExpr: .boolLit(false))
        ]),
        "resolveBatteryPresentation": (.resolveBatteryPresentation, [.init("s")]),
        "sourceIndicator": (.sourceIndicator, [.init("s"), .init("darkStyle")]),
        "drawSubTopStatusPill": (.drawSubTopStatusPill, [
            .init("canvas"), .init("rect"), .init("s"), .init("darkStyle")
        ]),
        "drawGForceMiniBar": (.drawGForceMiniBar, [
            .init("canvas"), .init("centerX"), .init("y"), .init("width"), .init("g"), .init("dark")
        ]),
        "speedZoneColor": (.speedZoneColor, [.init(nil)]),
        "drawKeepoutDebugOverlay": (.drawKeepoutDebugOverlay, [.init("canvas")]),
        "drawThemeBackdrop": (.drawThemeBackdrop, [
            .init("canvas"), .init("ctx"), .init("fallbackOuterColor")
        ]),
        "drawNavViewportWidget": (.drawNavViewportWidget, [
            .init("canvas"), .init("slot"), .init("slideOffsetX"), .init("ctx"), .init("pal"),
            .init("frameStyle", defaultExpr: .hostEnum(typeName: "NavFrameStyle", caseName: "seamlessVignette"), enumType: "NavFrameStyle")
        ]),
        "drawNavTurnGlyph": (.drawNavTurnGlyph, [
            .init("canvas"), .init("cx"), .init("cy"), .init("scale"),
            .init("maneuver", enumType: "NavigationManeuver"), .init("color")
        ]),
        "navManeuverActionLabel": (.navManeuverActionLabel, [.init(nil, enumType: "NavigationManeuver")]),
        "navFormatLargeTurnDist": (.navFormatLargeTurnDist, [.init(nil)]),
        "navFormatRemainingDist": (.navFormatRemainingDist, [.init(nil)]),
        "navFormatRemainingTime": (.navFormatRemainingTime, [.init(nil)]),
        // Boost / Overdrive overlay hooks (supporting both FluxSwift v1 `nitro*` and native `boost*` names)
        "makeNitroEffectContext": (.makeNitroEffectContext, [
            .init("canvas"), .init("nitroFX"), .init("powerFX"), .init("reactiveFX"), .init("s"), .init("isLightTheme")
        ]),
        "makeBoostEffectContext": (.makeNitroEffectContext, [
            .init("canvas"), .init("boostFX"), .init("powerFX"), .init("reactiveFX"), .init("s"), .init("isLightTheme")
        ]),
        "isNitroOverlayFXVisible": (.isNitroOverlayFXVisible, [.init(nil)]),
        "isBoostOverlayFXVisible": (.isNitroOverlayFXVisible, [.init(nil)]),
        "defaultNitroEffectIsFullyOpaque": (.defaultNitroEffectIsFullyOpaque, [.init(nil)]),
        "defaultBoostEffectIsFullyOpaque": (.defaultNitroEffectIsFullyOpaque, [.init(nil)]),
        "nitroPrismColor": (.nitroPrismColor, [.init("hueTurn"), .init("sat"), .init("bri")]),
        "boostPrismColor": (.nitroPrismColor, [.init("hueTurn"), .init("sat"), .init("bri")]),
        "resolveNitroColorScheme": (.resolveNitroColorScheme, [.init("colorId")]),
        "resolveBoostColorScheme": (.resolveNitroColorScheme, [.init("colorId")]),
        "nitroStrobePulseWave": (.nitroStrobePulseWave, [.init("phase")]),
        "boostStrobePulseWave": (.nitroStrobePulseWave, [.init("phase")]),
        "hasNitroTankWidget": (.hasNitroTankWidget, [.init("s")]),
        "hasBoostTankWidget": (.hasNitroTankWidget, [.init("s")]),
        "drawNitroGaugeWidget": (.drawNitroGaugeWidget, [
            .init("canvas"), .init("rect"), .init("m"), .init("pal"), .init("s"),
            .init("showLabel", defaultExpr: .boolLit(true))
        ]),
        "drawDefaultNitroEdgeStrobes": (.drawDefaultNitroEdgeStrobes, [.init("canvas"), .init("ctx")]),
        "drawDefaultBoostEdgeStrobes": (.drawDefaultNitroEdgeStrobes, [.init("canvas"), .init("ctx")]),
        "drawDefaultNitroEffect": (.drawDefaultNitroEffect, [.init("canvas"), .init("ctx")]),
        "drawDefaultBoostEffect": (.drawDefaultNitroEffect, [.init("canvas"), .init("ctx")]),
        // Weather & Gear
        "weatherAlertBannerAlpha": (.weatherAlertBannerAlpha, [.init("s")]),
        "drawWeatherAlertBanner": (.drawWeatherAlertBanner, [.init("canvas"), .init("s")]),
        "drawMotoGearBadge": (.drawMotoGearBadge, [
            .init("canvas"), .init("badgeX"), .init("badgeY"), .init("badgeW"), .init("badgeH"), .init("compact"), .init("ctx")
        ])
    ]

    public static let canvasMethods: [String: (FluxCanvasMethod, [FluxHostParamSpec])] = [
        "save": (.save, []),
        "restore": (.restore, []),
        "translate": (.translate, [.init("dx"), .init("dy")]),
        "scale": (.scale, [.init("sx"), .init("sy")]),
        "clipRect": (.clipRect, [.init("rect")]),
        "clipPath": (.clipPath, [.init("path"), .init("evenOdd", defaultExpr: .boolLit(false))]),
        "clipStrokedPath": (.clipStrokedPath, [
            .init("path"), .init("lineWidth"),
            .init("cap", defaultExpr: .hostEnum(typeName: "DashLineCap", caseName: "butt"), enumType: "DashLineCap"),
            .init("join", defaultExpr: .hostEnum(typeName: "DashLineJoin", caseName: "miter"), enumType: "DashLineJoin")
        ]),
        "clipOutKeepouts": (.clipOutKeepouts, []),
        "setShadow": (.setShadow, [.init("blur"), .init("color")]),
        "clearShadow": (.clearShadow, []),
        "setFontDesign": (.setFontDesign, [.init("design", enumType: "DashFontDesign")]),
        "fillRect": (.fillRect, [.init("rect"), .init("color")]),
        "fillPath": (.fillPath, [.init("path"), .init("color")]),
        "strokePath": (.strokePath, [
            .init("path"), .init("color"), .init("lineWidth"),
            .init("cap", defaultExpr: .hostEnum(typeName: "DashLineCap", caseName: "butt"), enumType: "DashLineCap"),
            .init("join", defaultExpr: .hostEnum(typeName: "DashLineJoin", caseName: "miter"), enumType: "DashLineJoin"),
            .init("dash", defaultExpr: .nilLit)
        ]),
        "fillCircle": (.fillCircle, [.init("cx"), .init("cy"), .init("radius"), .init("color")]),
        "drawLine": (.drawLine, [
            .init("x1"), .init("y1"), .init("x2"), .init("y2"), .init("color"), .init("width"),
            .init("cap", defaultExpr: .hostEnum(typeName: "DashLineCap", caseName: "round"), enumType: "DashLineCap")
        ]),
        "drawArc": (.drawArc, [
            .init("cx"), .init("cy"), .init("radius"), .init("startDeg"), .init("endDeg"),
            .init("color"), .init("lineWidth"),
            .init("cap", defaultExpr: .hostEnum(typeName: "DashLineCap", caseName: "round"), enumType: "DashLineCap")
        ]),
        "drawPill": (.drawPill, [.init("rect"), .init("fill"), .init("stroke"), .init("radius")]),
        "drawSolidCard": (.drawSolidCard, [
            .init("rect"), .init("fill"), .init("stroke"), .init("radius", defaultExpr: .doubleLit(14.0))
        ]),
        "drawGlassCard": (.drawGlassCard, [.init("rect")]),
        "fillLinearGradient": (.fillLinearGradient, [
            .init("rect"), .init("x1"), .init("y1"), .init("x2"), .init("y2"),
            .init("colors"), .init("locations", defaultExpr: .nilLit)
        ]),
        "drawRadialGlow": (.drawRadialGlow, [.init("cx"), .init("cy"), .init("radius"), .init("innerColor"), .init("outerColor")]),
        "drawRadialGradient": (.drawRadialGradient, [.init("cx"), .init("cy"), .init("radius"), .init("colors"), .init("locations")]),
        "drawText": (.drawText, [
            .init("text"), .init("x"), .init("y"), .init("size"),
            .init("weight", enumType: "DashFontWeight"),
            .init("color"),
            .init("align", enumType: "DashTextAlign"),
            .init("monoDigits", defaultExpr: .boolLit(false)),
            .init("glowColor", defaultExpr: .nilLit),
            .init("skew", defaultExpr: .doubleLit(0.0)),
            .init("kern", defaultExpr: .doubleLit(0.0)),
            .init("strokeColor", defaultExpr: .nilLit),
            .init("strokeWidthPercent", defaultExpr: .doubleLit(0.0))
        ]),
        "drawGradientText": (.drawGradientText, [
            .init("text"), .init("x"), .init("y"), .init("size"),
            .init("colors"), .init("glowColor"),
            .init("skew", defaultExpr: .doubleLit(0.0)),
            .init("align", defaultExpr: .hostEnum(typeName: "DashTextAlign", caseName: "center"), enumType: "DashTextAlign"),
            .init("kern", defaultExpr: .doubleLit(0.0)),
            .init("horizontal", defaultExpr: .boolLit(false))
        ]),
        "drawImage": (.drawImage, [
            .init("name"), .init("cx"), .init("cy"), .init("width"), .init("height"),
            .init("anchorX", defaultExpr: .doubleLit(0.5)),
            .init("anchorY", defaultExpr: .doubleLit(0.5)),
            .init("rotationDeg", defaultExpr: .doubleLit(0.0)),
            .init("scaleX", defaultExpr: .doubleLit(1.0)),
            .init("scaleY", defaultExpr: .doubleLit(1.0)),
            .init("alpha", defaultExpr: .doubleLit(1.0)),
            .init("additive", defaultExpr: .boolLit(false))
        ]),
        "drawCustomWallpaper": (.drawCustomWallpaper, [.init("rect")])
    ]

    public static let pathMethods: [String: (FluxPathMethod, [FluxHostParamSpec])] = [
        "moveTo": (.moveTo, [.init(nil), .init(nil)]),
        "lineTo": (.lineTo, [.init(nil), .init(nil)]),
        "quadTo": (.quadTo, [.init(nil), .init(nil), .init(nil), .init(nil)]),
        "addRect": (.addRect, [.init(nil)]),
        "addRoundedRect": (.addRoundedRect, [.init(nil), .init(nil)]),
        "addPath": (.addPath, [.init(nil)]),
        "close": (.close, [])
    ]
}

// MARK: - Runtime Host Dispatcher (Domain-Split for < 2 KB Debug Stack Frames)

public enum FluxHostBindings {
    public static func evalConstant(_ c: FluxHostConstant) -> FluxValue {
        switch c {
        case .dashWidth: return .double(DASH_WIDTH)
        case .dashHeight: return .double(DASH_HEIGHT)
        case .dashPi: return .double(DASH_PI)
        }
    }

    public static func evalHostFunc(_ fn: FluxHostFunc, args: [FluxValue], line: Int) throws -> FluxValue {
        try evalHostFunc(fn, stack: args, base: 0, line: line)
    }

    internal static func evalHostFunc(_ fn: FluxHostFunc, stack: [FluxValue], base: Int, line: Int) throws -> FluxValue {
        switch fn {
        case .rgba, .withAlpha, .mixColor, .lightenColor,
             .dMin, .dMax, .dClamp, .dLerp, .smoothstep, .lerpPoint, .lerpRect,
             .strLen, .iMin, .iMax, .iClamp,
             .dAbs, .dSin, .dCos, .dExp, .dRem,
             .roundInt, .ceilInt, .ceilDouble, .floorInt, .toDouble, .toInt,
             .listMaxDouble, .truncateLabel, .hashUnit:
            return try evalColorAndMathFunc(fn, stack: stack, base: base, line: line)

        case .fmt0, .fmt1, .fmt2, .fmtSigned2, .fmtInt2, .fmtDeg3,
             .formatPowerCompact, .snapshotClockSec, .snapshotClockText,
             .computeWallpaperDrawRect, .telemetryFormatPower:
            return try evalFormatAndClockFunc(fn, stack: stack, base: base, line: line)

        case .makeDashColor, .makeDashPoint, .makeDashRect, .makeDashPath, .makeDashScreenProfile,
             .makeDashThemePalette, .makeSlotPlacement, .makeColorStop, .makePowerFXState, .makeReactiveThemeState,
             .makeNavigationHUDState, .makeNavigationMapPoint, .makeTirePressureReading, .makeVehicleGearReading:
            return try evalHostConstructorFunc(fn, stack: stack, base: base, line: line)

        case .adaptivePowerOutputScale, .adaptivePowerRegenScale, .computePowerReading, .splitPowerValue,
             .powerRegenColor, .powerHeatColor, .powerAccent, .drawPowerArc, .drawPowerBar:
            return try evalPowerFXFunc(fn, stack: stack, base: base, line: line)

        case .computeScaleMetrics, .dashboardSpeedText, .mPx, .mWx, .mHy, .mSp, .mLine,
             .isNavigationSessionActive, .evaluateReactiveSignals, .reactiveExpEase, .beginReactiveThemeFrame,
             .slotX, .slotY, .resolveResponsiveStage:
            return try evalReactiveLayoutFunc(fn, stack: stack, base: base, line: line)

        case .formatSingleMetric, .resolveMetricSlot, .drawSharedLoadReadoutWidget, .drawCruiseWingWidget,
             .hasPriorityTirePressure, .drawTirePressureWidget,
             .resolveBatteryPresentation, .sourceIndicator, .drawSubTopStatusPill, .drawGForceMiniBar,
             .speedZoneColor, .drawKeepoutDebugOverlay, .drawThemeBackdrop,
             .drawNavViewportWidget, .drawNavTurnGlyph, .navManeuverActionLabel,
             .navFormatLargeTurnDist, .navFormatRemainingDist, .navFormatRemainingTime,
             .weatherAlertBannerAlpha, .drawWeatherAlertBanner, .drawMotoGearBadge:
            return try evalWidgetsAndNavFunc(fn, stack: stack, base: base, line: line)

        case .makeNitroEffectContext, .isNitroOverlayFXVisible, .defaultNitroEffectIsFullyOpaque,
             .nitroPrismColor, .resolveNitroColorScheme, .nitroStrobePulseWave,
             .hasNitroTankWidget, .drawNitroGaugeWidget, .drawDefaultNitroEdgeStrobes, .drawDefaultNitroEffect:
            return try evalBoostFXFunc(fn, stack: stack, base: base, line: line)
        }
    }

    @inline(never)
    private static func evalColorAndMathFunc(_ fn: FluxHostFunc, stack: [FluxValue], base: Int, line: Int) throws -> FluxValue {
        switch fn {
        case .rgba:
            return .color(rgba(
                try stack[base].asDouble(line: line),
                try stack[base + 1].asDouble(line: line),
                try stack[base + 2].asDouble(line: line),
                try stack[base + 3].asDouble(line: line)
            ))
        case .withAlpha:
            return .color(withAlpha(try asColor(stack[base], line), try stack[base + 1].asDouble(line: line)))
        case .mixColor:
            return .color(mixColor(
                try asColor(stack[base], line),
                try asColor(stack[base + 1], line),
                try stack[base + 2].asDouble(line: line)
            ))
        case .lightenColor:
            return .color(lightenColor(try asColor(stack[base], line), try stack[base + 1].asDouble(line: line)))
        case .dMin:
            return .double(dMin(try stack[base].asDouble(line: line), try stack[base + 1].asDouble(line: line)))
        case .dMax:
            return .double(dMax(try stack[base].asDouble(line: line), try stack[base + 1].asDouble(line: line)))
        case .dClamp:
            return .double(dClamp(
                try stack[base].asDouble(line: line),
                try stack[base + 1].asDouble(line: line),
                try stack[base + 2].asDouble(line: line)
            ))
        case .dLerp:
            return .double(dLerp(
                try stack[base].asDouble(line: line),
                try stack[base + 1].asDouble(line: line),
                try stack[base + 2].asDouble(line: line)
            ))
        case .smoothstep:
            return .double(smoothstep(try stack[base].asDouble(line: line)))
        case .lerpPoint:
            return .point(lerpPoint(
                try asPoint(stack[base], line),
                try asPoint(stack[base + 1], line),
                try stack[base + 2].asDouble(line: line)
            ))
        case .lerpRect:
            return .rect(lerpRect(
                try asRect(stack[base], line),
                try asRect(stack[base + 1], line),
                try stack[base + 2].asDouble(line: line)
            ))
        case .strLen:
            return .int(strLen(try stack[base].asString(line: line)))
        case .iMin:
            return .int(iMin(try stack[base].asInt(line: line), try stack[base + 1].asInt(line: line)))
        case .iMax:
            return .int(iMax(try stack[base].asInt(line: line), try stack[base + 1].asInt(line: line)))
        case .iClamp:
            return .int(iClamp(
                try stack[base].asInt(line: line),
                try stack[base + 1].asInt(line: line),
                try stack[base + 2].asInt(line: line)
            ))
        case .dAbs:
            return .double(dAbs(try stack[base].asDouble(line: line)))
        case .dSin:
            return .double(dSin(try stack[base].asDouble(line: line)))
        case .dCos:
            return .double(dCos(try stack[base].asDouble(line: line)))
        case .dExp:
            return .double(dExp(try stack[base].asDouble(line: line)))
        case .dRem:
            let denom = try stack[base + 1].asDouble(line: line)
            if denom == 0.0 { return .double(0.0) }
            return .double(dRem(try stack[base].asDouble(line: line), denom))
        case .roundInt:
            return .int(roundInt(try stack[base].asDouble(line: line)))
        case .ceilInt:
            return .int(ceilInt(try stack[base].asDouble(line: line)))
        case .ceilDouble:
            return .double(ceilDouble(try stack[base].asDouble(line: line)))
        case .floorInt:
            return .int(floorInt(try stack[base].asDouble(line: line)))
        case .toDouble:
            return .double(try stack[base].asDouble(line: line))
        case .toInt:
            return .int(try stack[base].asInt(line: line))
        case .listMaxDouble:
            let vals = try asDoubleArray(stack[base], line)
            return .double(listMaxDouble(vals, try stack[base + 1].asDouble(line: line)))
        case .truncateLabel:
            return .string(truncateLabel(try stack[base].asString(line: line), try stack[base + 1].asInt(line: line)))
        case .hashUnit:
            return .double(hashUnit(try stack[base].asInt(line: line), try stack[base + 1].asInt(line: line)))
        default:
            throw FluxVMError.runtimeError(line: line, message: "不支持的数学/颜色宿主函数：\(fn.rawValue)")
        }
    }

    @inline(never)
    private static func evalFormatAndClockFunc(_ fn: FluxHostFunc, stack: [FluxValue], base: Int, line: Int) throws -> FluxValue {
        switch fn {
        case .fmt0:
            return .string(fmt0(try stack[base].asDouble(line: line)))
        case .fmt1:
            return .string(fmt1(try stack[base].asDouble(line: line)))
        case .fmt2:
            return .string(fmt2(try stack[base].asDouble(line: line)))
        case .fmtSigned2:
            return .string(fmtSigned2(try stack[base].asDouble(line: line)))
        case .fmtInt2:
            return .string(fmtInt2(try stack[base].asInt(line: line)))
        case .fmtDeg3:
            return .string(fmtDeg3(try stack[base].asDouble(line: line)))
        case .formatPowerCompact:
            return .string(formatPowerCompact(try stack[base].asOptionalDouble(line: line)))
        case .snapshotClockSec:
            return .double(snapshotClockSec(try asTelemetry(stack[base], line)))
        case .snapshotClockText:
            return .string(snapshotClockText(try asTelemetry(stack[base], line)))
        case .computeWallpaperDrawRect:
            return .rect(computeWallpaperDrawRect(
                imageWidth: try stack[base].asDouble(line: line),
                imageHeight: try stack[base + 1].asDouble(line: line),
                target: try asRect(stack[base + 2], line),
                zoom: try stack[base + 3].asDouble(line: line),
                offsetX: try stack[base + 4].asDouble(line: line),
                offsetY: try stack[base + 5].asDouble(line: line)
            ))
        case .telemetryFormatPower:
            return .string(CanvasTelemetrySnapshot.formatPower(
                try stack[base].asOptionalDouble(line: line),
                compact: try stack[base + 1].asBool(line: line)
            ))
        default:
            throw FluxVMError.runtimeError(line: line, message: "不支持的格式化/时钟宿主函数：\(fn.rawValue)")
        }
    }

    @inline(never)
    private static func evalHostConstructorFunc(_ fn: FluxHostFunc, stack: [FluxValue], base: Int, line: Int) throws -> FluxValue {
        switch fn {
        case .makeDashColor:
            return .color(DashColor(
                r: try stack[base].asDouble(line: line),
                g: try stack[base + 1].asDouble(line: line),
                b: try stack[base + 2].asDouble(line: line),
                a: try stack[base + 3].asDouble(line: line)
            ))
        case .makeDashPoint:
            return .point(DashPoint(
                x: try stack[base].asDouble(line: line),
                y: try stack[base + 1].asDouble(line: line)
            ))
        case .makeDashRect:
            return .rect(DashRect(
                x: try stack[base].asDouble(line: line),
                y: try stack[base + 1].asDouble(line: line),
                width: try stack[base + 2].asDouble(line: line),
                height: try stack[base + 3].asDouble(line: line)
            ))
        case .makeDashPath:
            return .hostObj(.path(DashPath()))
        case .makeDashScreenProfile:
            return .boxedScreenProfile(.standard5Inch)
        case .makeDashThemePalette:
            return .boxedThemePalette(DashThemePalette(
                isDark: try stack[base].asBool(line: line),
                bgPrimary: try asColor(stack[base + 1], line),
                surfaceFill: try asColor(stack[base + 2], line),
                surfaceStroke: try asColor(stack[base + 3], line),
                trackFill: try asColor(stack[base + 4], line),
                textPrimary: try asColor(stack[base + 5], line),
                textSecondary: try asColor(stack[base + 6], line),
                textMuted: try asColor(stack[base + 7], line),
                accentPrimary: try asColor(stack[base + 8], line),
                accentSecondary: try asColor(stack[base + 9], line),
                accentWarn: try asColor(stack[base + 10], line),
                accentDanger: try asColor(stack[base + 11], line),
                accentRegen: try asColor(stack[base + 12], line)
            ))
        case .makeSlotPlacement:
            return .boxedSlotPlacement(SlotPlacement(
                rect: try asRect(stack[base], line),
                alpha: try stack[base + 1].asDouble(line: line),
                scale: try stack[base + 2].asDouble(line: line)
            ))
        case .makeColorStop:
            return .boxedColorStop(ColorStop(
                pos: try stack[base].asDouble(line: line),
                r: try stack[base + 1].asDouble(line: line),
                g: try stack[base + 2].asDouble(line: line),
                b: try stack[base + 3].asDouble(line: line)
            ))
        case .makePowerFXState:
            return .hostObj(.powerFXState(CanvasPowerFXState()))
        case .makeReactiveThemeState:
            return .hostObj(.reactiveState(ReactiveThemeState()))
        case .makeNavigationHUDState:
            return .boxedNavigationHUD(NavigationHUDState())
        case .makeNavigationMapPoint:
            return .boxedNavigationMapPoint(ProjectedRoutePoint(
                x: try stack[base].asDouble(line: line),
                y: try stack[base + 1].asDouble(line: line)
            ))
        case .makeTirePressureReading:
            return .boxedTirePressure(TirePressureReading())
        case .makeVehicleGearReading:
            return .boxedVehicleGear(VehicleGearReading())
        default:
            throw FluxVMError.runtimeError(line: line, message: "不支持的宿主构造器：\(fn.rawValue)")
        }
    }

    @inline(never)
    private static func evalPowerFXFunc(_ fn: FluxHostFunc, stack: [FluxValue], base: Int, line: Int) throws -> FluxValue {
        switch fn {
        case .adaptivePowerOutputScale:
            return .double(adaptivePowerOutputScale(try stack[base].asDouble(line: line)))
        case .adaptivePowerRegenScale:
            return .double(adaptivePowerRegenScale(try stack[base].asDouble(line: line)))
        case .computePowerReading:
            return .boxedPowerReading(computePowerReading(
                state: try asPowerFX(stack[base], line),
                s: try asTelemetry(stack[base + 1], line)
            ))
        case .splitPowerValue:
            return .boxedPowerValueText(splitPowerValue(try stack[base].asOptionalDouble(line: line)))
        case .powerRegenColor:
            return .color(powerRegenColor(
                dark: try stack[base].asBool(line: line),
                alpha: try stack[base + 1].asDouble(line: line)
            ))
        case .powerHeatColor:
            return .color(powerHeatColor(
                try stack[base].asDouble(line: line),
                dark: try stack[base + 1].asBool(line: line),
                alpha: try stack[base + 2].asDouble(line: line)
            ))
        case .powerAccent:
            return .color(powerAccent(
                try asPowerReading(stack[base], line),
                dark: try stack[base + 1].asBool(line: line)
            ))
        case .drawPowerArc:
            drawPowerArc(
                canvas: try asCanvas(stack[base], line),
                cx: try stack[base + 1].asDouble(line: line),
                cy: try stack[base + 2].asDouble(line: line),
                radius: try stack[base + 3].asDouble(line: line),
                lineWidth: try stack[base + 4].asDouble(line: line),
                startDeg: try stack[base + 5].asDouble(line: line),
                regenSweep: try stack[base + 6].asDouble(line: line),
                outputSweep: try stack[base + 7].asDouble(line: line),
                segments: try stack[base + 8].asInt(line: line),
                reading: try asPowerReading(stack[base + 9], line),
                dark: try stack[base + 10].asBool(line: line)
            )
            return .null
        case .drawPowerBar:
            drawPowerBar(
                canvas: try asCanvas(stack[base], line),
                rect: try asRect(stack[base + 1], line),
                segments: try stack[base + 2].asInt(line: line),
                reading: try asPowerReading(stack[base + 3], line),
                dark: try stack[base + 4].asBool(line: line),
                regenShare: try stack[base + 5].asDouble(line: line),
                skew: try stack[base + 6].asDouble(line: line)
            )
            return .null
        default:
            throw FluxVMError.runtimeError(line: line, message: "不支持的功率特效宿主函数：\(fn.rawValue)")
        }
    }

    @inline(never)
    private static func evalReactiveLayoutFunc(_ fn: FluxHostFunc, stack: [FluxValue], base: Int, line: Int) throws -> FluxValue {
        switch fn {
        case .computeScaleMetrics:
            return .boxedScaleMetrics(computeScaleMetrics(screen: try asScreen(stack[base], line)))
        case .dashboardSpeedText:
            return .string(dashboardSpeedText(try asTelemetry(stack[base], line)))
        case .mPx:
            return .double(mPx(try asMetrics(stack[base], line), try stack[base + 1].asDouble(line: line)))
        case .mWx:
            return .double(mWx(try asMetrics(stack[base], line), try stack[base + 1].asDouble(line: line)))
        case .mHy:
            return .double(mHy(try asMetrics(stack[base], line), try stack[base + 1].asDouble(line: line)))
        case .mSp:
            return .double(mSp(try asMetrics(stack[base], line), try stack[base + 1].asDouble(line: line)))
        case .mLine:
            return .double(mLine(try asMetrics(stack[base], line), try stack[base + 1].asDouble(line: line)))
        case .isNavigationSessionActive:
            let nav: NavigationHUDState? = stack[base].isNull ? nil : try asNavHUD(stack[base], line)
            return .bool(isNavigationSessionActive(nav))
        case .evaluateReactiveSignals:
            return .boxedReactiveSignals(evaluateReactiveSignals(
                s: try asTelemetry(stack[base], line),
                bat: try asBattery(stack[base + 1], line)
            ))
        case .reactiveExpEase:
            return .double(reactiveExpEase(
                try stack[base].asDouble(line: line),
                try stack[base + 1].asDouble(line: line),
                try stack[base + 2].asDouble(line: line),
                try stack[base + 3].asDouble(line: line)
            ))
        case .beginReactiveThemeFrame:
            return .boxedThemeContext(beginReactiveThemeFrame(
                themeKey: try stack[base].asString(line: line),
                canvas: try asCanvas(stack[base + 1], line),
                state: try asReactiveState(stack[base + 2], line),
                powerFX: try asPowerFX(stack[base + 3], line),
                s: try asTelemetry(stack[base + 4], line)
            ))
        case .slotX:
            return .double(slotX(try asSlot(stack[base], line), try stack[base + 1].asDouble(line: line)))
        case .slotY:
            return .double(slotY(try asSlot(stack[base], line), try stack[base + 1].asDouble(line: line)))
        case .resolveResponsiveStage:
            return .boxedResponsiveStage(resolveResponsiveStage(
                ctx: try asThemeContext(stack[base], line),
                policy: try asUpperPolicy(stack[base + 1], line)
            ))
        default:
            throw FluxVMError.runtimeError(line: line, message: "不支持的响应式布局宿主函数：\(fn.rawValue)")
        }
    }

    @inline(never)
    private static func evalWidgetsAndNavFunc(_ fn: FluxHostFunc, stack: [FluxValue], base: Int, line: Int) throws -> FluxValue {
        switch fn {
        case .formatSingleMetric:
            return .boxedResolvedMetricSlot(formatSingleMetric(
                kind: try asMetricKind(stack[base], line),
                ctx: try asThemeContext(stack[base + 1], line),
                pal: try asPalette(stack[base + 2], line)
            ))
        case .resolveMetricSlot:
            return .boxedResolvedMetricSlot(resolveMetricSlot(
                blePrimary: try asMetricKind(stack[base], line),
                gpsFallback: try asMetricKind(stack[base + 1], line),
                ctx: try asThemeContext(stack[base + 2], line),
                pal: try asPalette(stack[base + 3], line)
            ))
        case .drawSharedLoadReadoutWidget:
            drawSharedLoadReadoutWidget(
                canvas: try asCanvas(stack[base], line),
                slot: try asSlot(stack[base + 1], line),
                ctx: try asThemeContext(stack[base + 2], line),
                pal: try asPalette(stack[base + 3], line),
                skew: try stack[base + 4].asDouble(line: line),
                showSubtitle: try stack[base + 5].asBool(line: line)
            )
            return .null
        case .drawCruiseWingWidget:
            drawCruiseWingWidget(
                canvas: try asCanvas(stack[base], line),
                slot: try asSlot(stack[base + 1], line),
                ctx: try asThemeContext(stack[base + 2], line),
                pal: try asPalette(stack[base + 3], line)
            )
            return .null
        case .hasPriorityTirePressure:
            return .bool(hasPriorityTirePressure(try asThemeContext(stack[base], line)))
        case .drawTirePressureWidget:
            drawTirePressureWidget(
                canvas: try asCanvas(stack[base], line),
                rect: try asRect(stack[base + 1], line),
                ctx: try asThemeContext(stack[base + 2], line),
                pal: try asPalette(stack[base + 3], line),
                showFrame: try stack[base + 4].asBool(line: line)
            )
            return .null
        case .resolveBatteryPresentation:
            return .boxedBatteryPresentation(resolveBatteryPresentation(s: try asTelemetry(stack[base], line)))
        case .sourceIndicator:
            return .boxedSourceIndicator(sourceIndicator(
                s: try asTelemetry(stack[base], line),
                darkStyle: try stack[base + 1].asBool(line: line)
            ))
        case .drawSubTopStatusPill:
            drawSubTopStatusPill(
                canvas: try asCanvas(stack[base], line),
                rect: try asRect(stack[base + 1], line),
                s: try asTelemetry(stack[base + 2], line),
                darkStyle: try stack[base + 3].asBool(line: line)
            )
            return .null
        case .drawGForceMiniBar:
            drawGForceMiniBar(
                canvas: try asCanvas(stack[base], line),
                centerX: try stack[base + 1].asDouble(line: line),
                y: try stack[base + 2].asDouble(line: line),
                width: try stack[base + 3].asDouble(line: line),
                g: try stack[base + 4].asDouble(line: line),
                dark: try stack[base + 5].asBool(line: line)
            )
            return .null
        case .speedZoneColor:
            return .color(speedZoneColor(try stack[base].asDouble(line: line)))
        case .drawKeepoutDebugOverlay:
            drawKeepoutDebugOverlay(canvas: try asCanvas(stack[base], line))
            return .null
        case .drawThemeBackdrop:
            return .bool(drawThemeBackdrop(
                canvas: try asCanvas(stack[base], line),
                ctx: try asThemeContext(stack[base + 1], line),
                fallbackOuterColor: try asColor(stack[base + 2], line)
            ))
        case .drawNavViewportWidget:
            drawNavViewportWidget(
                canvas: try asCanvas(stack[base], line),
                slot: try asSlot(stack[base + 1], line),
                slideOffsetX: try stack[base + 2].asDouble(line: line),
                ctx: try asThemeContext(stack[base + 3], line),
                pal: try asPalette(stack[base + 4], line),
                frameStyle: try asNavFrameStyle(stack[base + 5], line)
            )
            return .null
        case .drawNavTurnGlyph:
            drawNavTurnGlyph(
                canvas: try asCanvas(stack[base], line),
                cx: try stack[base + 1].asDouble(line: line),
                cy: try stack[base + 2].asDouble(line: line),
                scale: try stack[base + 3].asDouble(line: line),
                maneuver: try asManeuver(stack[base + 4], line),
                color: try asColor(stack[base + 5], line)
            )
            return .null
        case .navManeuverActionLabel:
            return .string(navManeuverActionLabel(try asManeuver(stack[base], line)))
        case .navFormatLargeTurnDist:
            return .string(navFormatLargeTurnDist(try stack[base].asDouble(line: line)))
        case .navFormatRemainingDist:
            return .string(navFormatRemainingDist(try stack[base].asDouble(line: line)))
        case .navFormatRemainingTime:
            return .string(navFormatRemainingTime(try stack[base].asDouble(line: line)))
        case .weatherAlertBannerAlpha:
            return .double(weatherAlertBannerAlpha(s: try asTelemetry(stack[base], line)))
        case .drawWeatherAlertBanner:
            drawWeatherAlertBanner(canvas: try asCanvas(stack[base], line), s: try asTelemetry(stack[base + 1], line))
            return .null
        case .drawMotoGearBadge:
            let canvas = try asCanvas(stack[base], line)
            let bx = try stack[base + 1].asDouble(line: line)
            let by = try stack[base + 2].asDouble(line: line)
            let bw = try stack[base + 3].asDouble(line: line)
            let bh = try stack[base + 4].asDouble(line: line)
            let compact = try stack[base + 5].asBool(line: line)
            let ctx = try asThemeContext(stack[base + 6], line)
            let pal = DashThemePalette(
                isDark: true,
                bgPrimary: rgba(0, 0, 0),
                surfaceFill: rgba(16, 22, 34, 0.8),
                surfaceStroke: rgba(80, 120, 180, 0.3),
                trackFill: rgba(255, 255, 255, 0.10),
                textPrimary: rgba(244, 248, 255),
                textSecondary: rgba(164, 186, 214),
                textMuted: rgba(118, 136, 160),
                accentPrimary: rgba(0, 224, 255),
                accentSecondary: rgba(120, 190, 255),
                accentWarn: rgba(255, 190, 42),
                accentDanger: rgba(255, 68, 86),
                accentRegen: rgba(56, 232, 146)
            )
            drawMotoGearBadge(
                canvas: canvas,
                cx: bx + bw * 0.5,
                cy: by + bh * 0.5,
                size: dMax(11.0, dMin(bw, bh) * (compact ? 0.54 : 0.62)),
                ctx: ctx,
                pal: pal
            )
            return .null
        default:
            throw FluxVMError.runtimeError(line: line, message: "不支持的组件/导航宿主函数：\(fn.rawValue)")
        }
    }

    @inline(never)
    private static func evalBoostFXFunc(_ fn: FluxHostFunc, stack: [FluxValue], base: Int, line: Int) throws -> FluxValue {
        switch fn {
        case .makeNitroEffectContext:
            return .boxedBoostEffectContext(makeBoostEffectContext(
                canvas: try asCanvas(stack[base], line),
                boostFX: try asBoostFX(stack[base + 1], line),
                powerFX: try asPowerFX(stack[base + 2], line),
                reactiveFX: try asReactiveState(stack[base + 3], line),
                s: try asTelemetry(stack[base + 4], line),
                isLightTheme: try stack[base + 5].asBool(line: line)
            ))
        case .isNitroOverlayFXVisible:
            return .bool(isBoostOverlayFXVisible(try asBoostFX(stack[base], line)))
        case .defaultNitroEffectIsFullyOpaque:
            return .bool(defaultBoostEffectIsFullyOpaque(try asBoostFX(stack[base], line)))
        case .nitroPrismColor:
            return .color(boostPrismColor(
                hueTurn: try stack[base].asDouble(line: line),
                sat: try stack[base + 1].asDouble(line: line),
                bri: try stack[base + 2].asDouble(line: line)
            ))
        case .resolveNitroColorScheme:
            return .boxedBoostColorScheme(resolveBoostColorScheme(colorId: try stack[base].asString(line: line)))
        case .nitroStrobePulseWave:
            return .double(boostStrobePulseWave(phase: try stack[base].asDouble(line: line)))
        case .hasNitroTankWidget:
            return .bool(hasBoostTankWidget(s: try asTelemetry(stack[base], line)))
        case .drawNitroGaugeWidget:
            drawCompatBoostGaugeWidget(
                canvas: try asCanvas(stack[base], line),
                rect: try asRect(stack[base + 1], line),
                m: try asMetrics(stack[base + 2], line),
                pal: try asPalette(stack[base + 3], line),
                s: try asTelemetry(stack[base + 4], line),
                showLabel: try stack[base + 5].asBool(line: line)
            )
            return .null
        case .drawDefaultNitroEdgeStrobes:
            drawDefaultBoostEdgeStrobes(canvas: try asCanvas(stack[base], line), ctx: try asBoostCtx(stack[base + 1], line))
            return .null
        case .drawDefaultNitroEffect:
            drawDefaultBoostEffect(canvas: try asCanvas(stack[base], line), ctx: try asBoostCtx(stack[base + 1], line))
            return .null
        default:
            throw FluxVMError.runtimeError(line: line, message: "不支持的增压特效宿主函数：\(fn.rawValue)")
        }
    }

    private static func drawCompatBoostGaugeWidget(
        canvas: DashCanvas,
        rect: DashRect,
        m: DashScaleMetrics,
        pal: DashThemePalette,
        s: CanvasTelemetrySnapshot,
        showLabel: Bool
    ) {
        guard hasBoostTankWidget(s: s), rect.width > 36.0, rect.height > 8.0 else { return }
        let scheme = resolveBoostColorScheme(colorId: s.boost.colorId)
        let frac = dClamp(s.boost.levelPercent / 100.0, 0.0, 1.0)
        let active = s.boost.isActive
        let startCol = pal.isDark ? scheme.gaugeStartDark : scheme.gaugeStartLight
        let endCol = pal.isDark ? scheme.gaugeEndDark : scheme.gaugeEndLight
        let fillCol = active ? endCol : (s.boost.isOpen ? startCol : (pal.isDark ? scheme.gaugeAccumDark : scheme.gaugeAccumLight))

        let labelW = showLabel ? dMin(rect.width * 0.32, mWx(m, 34.0)) : 0.0
        if showLabel {
            canvas.drawText(
                text: "NOS",
                x: rect.minX, y: rect.midY,
                size: mSp(m, 11.5), weight: .heavy,
                color: active ? endCol : pal.textSecondary,
                align: .left, monoDigits: true
            )
        }
        let barX = rect.minX + labelW
        let barW = dMax(16.0, rect.width - labelW)
        let barH = dClamp(rect.height * 0.42, 4.0, 10.0)
        let barRect = DashRect(x: barX, y: rect.midY - barH * 0.5, width: barW, height: barH)
        canvas.fillRect(rect: barRect, color: pal.trackFill)
        if frac > 0.01 {
            let fillW = barW * frac
            canvas.fillLinearGradient(
                rect: DashRect(x: barRect.x, y: barRect.y, width: fillW, height: barH),
                x1: barRect.x, y1: barRect.midY, x2: barRect.x + fillW, y2: barRect.midY,
                colors: [fillCol, endCol]
            )
        }
    }

    // MARK: - Canvas & Path Method Dispatch (Domain-Split)

    public static func evalCanvasMethod(
        canvas: DashCanvas,
        method: FluxCanvasMethod,
        args: [FluxValue],
        line: Int
    ) throws -> FluxValue {
        try evalCanvasMethod(canvas: canvas, method: method, stack: args, base: 0, line: line)
    }

    internal static func evalCanvasMethod(
        canvas: DashCanvas,
        method: FluxCanvasMethod,
        stack: [FluxValue],
        base: Int,
        line: Int
    ) throws -> FluxValue {
        switch method {
        case .save, .restore, .translate, .scale,
             .clipRect, .clipPath, .clipStrokedPath, .clipOutKeepouts,
             .setShadow, .clearShadow, .setFontDesign:
            try evalCanvasStateMethod(canvas: canvas, method: method, stack: stack, base: base, line: line)
        case .fillRect, .fillPath, .strokePath, .fillCircle,
             .drawLine, .drawArc, .drawPill, .drawSolidCard, .drawGlassCard,
             .fillLinearGradient, .drawRadialGlow, .drawRadialGradient:
            try evalCanvasShapeMethod(canvas: canvas, method: method, stack: stack, base: base, line: line)
        case .drawText, .drawGradientText, .drawImage, .drawCustomWallpaper:
            try evalCanvasTextAndImageMethod(canvas: canvas, method: method, stack: stack, base: base, line: line)
        }
        return .null
    }

    @inline(never)
    private static func evalCanvasStateMethod(
        canvas: DashCanvas,
        method: FluxCanvasMethod,
        stack: [FluxValue],
        base: Int,
        line: Int
    ) throws {
        switch method {
        case .save: canvas.save()
        case .restore: canvas.restore()
        case .translate:
            canvas.translate(dx: try stack[base].asDouble(line: line), dy: try stack[base + 1].asDouble(line: line))
        case .scale:
            canvas.scale(sx: try stack[base].asDouble(line: line), sy: try stack[base + 1].asDouble(line: line))
        case .clipRect:
            canvas.clipRect(rect: try asRect(stack[base], line))
        case .clipPath:
            canvas.clipPath(path: try asPath(stack[base], line), evenOdd: try stack[base + 1].asBool(line: line))
        case .clipStrokedPath:
            canvas.clipStrokedPath(
                path: try asPath(stack[base], line),
                lineWidth: try stack[base + 1].asDouble(line: line),
                cap: try asLineCap(stack[base + 2], line),
                join: try asLineJoin(stack[base + 3], line)
            )
        case .clipOutKeepouts: canvas.clipOutKeepouts()
        case .setShadow:
            canvas.setShadow(blur: try stack[base].asDouble(line: line), color: try asColor(stack[base + 1], line))
        case .clearShadow: canvas.clearShadow()
        case .setFontDesign:
            canvas.setFontDesign(design: try asFontDesign(stack[base], line))
        default: break
        }
    }

    @inline(never)
    private static func evalCanvasShapeMethod(
        canvas: DashCanvas,
        method: FluxCanvasMethod,
        stack: [FluxValue],
        base: Int,
        line: Int
    ) throws {
        switch method {
        case .fillRect:
            canvas.fillRect(rect: try asRect(stack[base], line), color: try asColor(stack[base + 1], line))
        case .fillPath:
            canvas.fillPath(path: try asPath(stack[base], line), color: try asColor(stack[base + 1], line))
        case .strokePath:
            let dash: [Double]? = stack[base + 5].isNull ? nil : try asDoubleArray(stack[base + 5], line)
            canvas.strokePath(
                path: try asPath(stack[base], line),
                color: try asColor(stack[base + 1], line),
                lineWidth: try stack[base + 2].asDouble(line: line),
                cap: try asLineCap(stack[base + 3], line),
                join: try asLineJoin(stack[base + 4], line),
                dash: dash
            )
        case .fillCircle:
            canvas.fillCircle(
                cx: try stack[base].asDouble(line: line),
                cy: try stack[base + 1].asDouble(line: line),
                radius: try stack[base + 2].asDouble(line: line),
                color: try asColor(stack[base + 3], line)
            )
        case .drawLine:
            canvas.drawLine(
                x1: try stack[base].asDouble(line: line),
                y1: try stack[base + 1].asDouble(line: line),
                x2: try stack[base + 2].asDouble(line: line),
                y2: try stack[base + 3].asDouble(line: line),
                color: try asColor(stack[base + 4], line),
                width: try stack[base + 5].asDouble(line: line),
                cap: try asLineCap(stack[base + 6], line)
            )
        case .drawArc:
            canvas.drawArc(
                cx: try stack[base].asDouble(line: line),
                cy: try stack[base + 1].asDouble(line: line),
                radius: try stack[base + 2].asDouble(line: line),
                startDeg: try stack[base + 3].asDouble(line: line),
                endDeg: try stack[base + 4].asDouble(line: line),
                color: try asColor(stack[base + 5], line),
                lineWidth: try stack[base + 6].asDouble(line: line),
                cap: try asLineCap(stack[base + 7], line)
            )
        case .drawPill:
            canvas.drawPill(
                rect: try asRect(stack[base], line),
                fill: try asColor(stack[base + 1], line),
                stroke: try asColor(stack[base + 2], line),
                radius: try stack[base + 3].asDouble(line: line)
            )
        case .drawSolidCard:
            canvas.drawSolidCard(
                rect: try asRect(stack[base], line),
                fill: try asColor(stack[base + 1], line),
                stroke: try asColor(stack[base + 2], line),
                radius: try stack[base + 3].asDouble(line: line)
            )
        case .drawGlassCard:
            canvas.drawGlassCard(rect: try asRect(stack[base], line))
        case .fillLinearGradient:
            let locs: [Double]? = stack[base + 6].isNull ? nil : try asDoubleArray(stack[base + 6], line)
            canvas.fillLinearGradient(
                rect: try asRect(stack[base], line),
                x1: try stack[base + 1].asDouble(line: line),
                y1: try stack[base + 2].asDouble(line: line),
                x2: try stack[base + 3].asDouble(line: line),
                y2: try stack[base + 4].asDouble(line: line),
                colors: try asColorArray(stack[base + 5], line),
                locations: locs
            )
        case .drawRadialGlow:
            canvas.drawRadialGlow(
                cx: try stack[base].asDouble(line: line),
                cy: try stack[base + 1].asDouble(line: line),
                radius: try stack[base + 2].asDouble(line: line),
                innerColor: try asColor(stack[base + 3], line),
                outerColor: try asColor(stack[base + 4], line)
            )
        case .drawRadialGradient:
            canvas.drawRadialGradient(
                cx: try stack[base].asDouble(line: line),
                cy: try stack[base + 1].asDouble(line: line),
                radius: try stack[base + 2].asDouble(line: line),
                colors: try asColorArray(stack[base + 3], line),
                locations: try asDoubleArray(stack[base + 4], line)
            )
        default: break
        }
    }

    @inline(never)
    private static func evalCanvasTextAndImageMethod(
        canvas: DashCanvas,
        method: FluxCanvasMethod,
        stack: [FluxValue],
        base: Int,
        line: Int
    ) throws {
        switch method {
        case .drawText:
            let glow: DashColor? = stack[base + 8].isNull ? nil : try asColor(stack[base + 8], line)
            let stroke: DashColor? = stack[base + 11].isNull ? nil : try asColor(stack[base + 11], line)
            canvas.drawText(
                text: try stack[base].asString(line: line),
                x: try stack[base + 1].asDouble(line: line),
                y: try stack[base + 2].asDouble(line: line),
                size: try stack[base + 3].asDouble(line: line),
                weight: try asFontWeight(stack[base + 4], line),
                color: try asColor(stack[base + 5], line),
                align: try asTextAlign(stack[base + 6], line),
                monoDigits: try stack[base + 7].asBool(line: line),
                glowColor: glow,
                skew: try stack[base + 9].asDouble(line: line),
                kern: try stack[base + 10].asDouble(line: line),
                strokeColor: stroke,
                strokeWidthPercent: try stack[base + 12].asDouble(line: line)
            )
        case .drawGradientText:
            canvas.drawGradientText(
                text: try stack[base].asString(line: line),
                x: try stack[base + 1].asDouble(line: line),
                y: try stack[base + 2].asDouble(line: line),
                size: try stack[base + 3].asDouble(line: line),
                colors: try asColorArray(stack[base + 4], line),
                glowColor: try asColor(stack[base + 5], line),
                skew: try stack[base + 6].asDouble(line: line),
                align: try asTextAlign(stack[base + 7], line),
                kern: try stack[base + 8].asDouble(line: line),
                horizontal: try stack[base + 9].asBool(line: line)
            )
        case .drawImage:
            canvas.drawImage(
                name: try stack[base].asString(line: line),
                cx: try stack[base + 1].asDouble(line: line),
                cy: try stack[base + 2].asDouble(line: line),
                width: try stack[base + 3].asDouble(line: line),
                height: try stack[base + 4].asDouble(line: line),
                anchorX: try stack[base + 5].asDouble(line: line),
                anchorY: try stack[base + 6].asDouble(line: line),
                rotationDeg: try stack[base + 7].asDouble(line: line),
                scaleX: try stack[base + 8].asDouble(line: line),
                scaleY: try stack[base + 9].asDouble(line: line),
                alpha: try stack[base + 10].asDouble(line: line),
                additive: try stack[base + 11].asBool(line: line)
            )
        case .drawCustomWallpaper:
            canvas.drawCustomWallpaper(rect: try asRect(stack[base], line))
        default: break
        }
    }

    public static func evalPathMethod(path: DashPath, method: FluxPathMethod, args: [FluxValue], line: Int) throws -> FluxValue {
        try evalPathMethod(path: path, method: method, stack: args, base: 0, line: line)
    }

    internal static func evalPathMethod(path: DashPath, method: FluxPathMethod, stack: [FluxValue], base: Int, line: Int) throws -> FluxValue {
        switch method {
        case .moveTo:
            path.moveTo(try stack[base].asDouble(line: line), try stack[base + 1].asDouble(line: line))
        case .lineTo:
            path.lineTo(try stack[base].asDouble(line: line), try stack[base + 1].asDouble(line: line))
        case .quadTo:
            path.quadTo(
                try stack[base].asDouble(line: line), try stack[base + 1].asDouble(line: line),
                try stack[base + 2].asDouble(line: line), try stack[base + 3].asDouble(line: line)
            )
        case .addRect:
            path.addRect(try asRect(stack[base], line))
        case .addRoundedRect:
            path.addRoundedRect(try asRect(stack[base], line), try stack[base + 1].asDouble(line: line))
        case .addPath:
            path.addPath(try asPath(stack[base], line))
        case .close:
            path.close()
        }
        return .null
    }

    // MARK: - Inline Geometry/Color Property Accessors

    @inline(__always)
    public static func getColorProperty(_ c: DashColor, name: String, line: Int) throws -> FluxValue {
        switch name {
        case "r": return .double(c.r)
        case "g": return .double(c.g)
        case "b": return .double(c.b)
        case "a": return .double(c.a)
        default: throw FluxVMError.runtimeError(line: line, message: "DashColor 不包含属性 `.\(name)`")
        }
    }

    @inline(__always)
    public static func getPointProperty(_ p: DashPoint, name: String, line: Int) throws -> FluxValue {
        switch name {
        case "x": return .double(p.x)
        case "y": return .double(p.y)
        default: throw FluxVMError.runtimeError(line: line, message: "DashPoint 不包含属性 `.\(name)`")
        }
    }

    @inline(__always)
    public static func getRectProperty(_ r: DashRect, name: String, line: Int) throws -> FluxValue {
        switch name {
        case "x": return .double(r.x)
        case "y": return .double(r.y)
        case "width": return .double(r.width)
        case "height": return .double(r.height)
        case "minX": return .double(r.minX)
        case "minY": return .double(r.minY)
        case "maxX": return .double(r.maxX)
        case "maxY": return .double(r.maxY)
        case "midX": return .double(r.midX)
        case "midY": return .double(r.midY)
        default: throw FluxVMError.runtimeError(line: line, message: "DashRect 不包含属性 `.\(name)`")
        }
    }

    // MARK: - Host Property Dispatch (Domain-Split)

    public static func getHostProperty(_ obj: FluxHostObject, name: String, line: Int) throws -> FluxValue {
        switch obj {
        case .canvas(let c):
            switch name {
            case "screen": return .boxedScreenProfile(c.screen)
            case "hasCustomWallpaper": return .bool(c.hasCustomWallpaper)
            default: break
            }
        case .screenProfile(let box):
            if let v = getScreenProfileProperty(box.value, name: name) { return v }
        case .scaleMetrics(let box):
            if let v = getScaleMetricsProperty(box.value, name: name) { return v }
        case .reactiveSignals(let box):
            if let v = getReactiveSignalsProperty(box.value, name: name) { return v }
        case .reactiveState(let fx):
            if let v = getReactiveStateProperty(fx, name: name) { return v }
        case .themePalette(let box):
            if let v = getThemePaletteProperty(box.value, name: name) { return v }
        case .themeContext(let box):
            if let v = getThemeContextProperty(box.value, name: name) { return v }
        case .slotPlacement(let box):
            if let v = getSlotPlacementProperty(box.value, name: name) { return v }
        case .responsiveStage(let box):
            if let v = getResponsiveStageProperty(box.value, name: name) { return v }
        case .powerFXState(let p):
            if let v = getPowerFXStateProperty(p, name: name) { return v }
        case .powerReading(let box):
            if let v = getPowerReadingProperty(box.value, name: name) { return v }
        case .powerValueText(let box):
            switch name {
            case "value": return .string(box.value.value)
            case "unit": return .string(box.value.unit)
            default: break
            }
        case .colorStop(let box):
            let c = box.value
            switch name {
            case "pos": return .double(c.pos)
            case "r": return .double(c.r)
            case "g": return .double(c.g)
            case "b": return .double(c.b)
            default: break
            }
        case .resolvedMetricSlot(let box):
            let m = box.value
            switch name {
            case "kind": return .hostEnum("MetricKind", m.kind.rawValue)
            case "label": return .string(m.label)
            case "value": return .string(m.value)
            case "unit": return .string(m.unit)
            case "color": return .color(m.color)
            case "isPlaceholder": return .bool(m.isPlaceholder)
            default: break
            }
        case .sourceIndicator(let box):
            let s = box.value
            switch name {
            case "color": return .color(s.color)
            case "label": return .string(s.label)
            default: break
            }
        case .batteryPresentation(let box):
            if let v = getBatteryPresentationProperty(box.value, name: name) { return v }
        case .telemetry(let box):
            if let v = getTelemetryProperty(box.value, name: name) { return v }
        case .navigationHUD(let box):
            if let v = getNavigationHUDProperty(box.value, name: name) { return v }
        case .navigationMapPoint(let box):
            let p = box.value
            switch name {
            case "x": return .double(p.x)
            case "y": return .double(p.y)
            default: break
            }
        case .tirePressure(let box):
            let tp = box.value
            switch name {
            case "frontPressureBar": return tp.frontPressureBar.map { .double($0) } ?? .null
            case "frontTemperatureC": return tp.frontTemperatureC.map { .double($0) } ?? .null
            case "rearPressureBar": return tp.rearPressureBar.map { .double($0) } ?? .null
            case "rearTemperatureC": return tp.rearTemperatureC.map { .double($0) } ?? .null
            case "isSamplePreview": return .bool(tp == .samplePreview)
            case "hasSamples": return .bool(tp.hasSamples)
            default: break
            }
        case .vehicleGear(let box):
            let g = box.value
            switch name {
            case "rawValue": return g.rawValue.map { .int($0) } ?? .null
            case "label": return .string(g.label)
            case "source": return .hostEnum("VehicleGearSource", gearSourceCaseName(g.source))
            case "isSamplePreview": return .bool(g.isSamplePreview)
            case "hasData": return .bool(g.hasData)
            default: break
            }
        case .boostReading(let box):
            let n = box.value
            switch name {
            case "isEnabled": return .bool(n.isEnabled)
            case "hasTank": return .bool(n.hasTank)
            case "isOpen": return .bool(n.isOpen)
            case "isActive": return .bool(n.isActive)
            case "levelPercent": return .double(n.levelPercent)
            case "intensity": return .double(n.intensity)
            case "isFactorySource", "isHardwareSource": return .bool(n.isHardwareSource)
            case "colorId": return .string(n.colorId)
            case "strobeDelaySec": return .double(n.strobeDelaySec)
            default: break
            }
        case .weatherReading(let box):
            let w = box.value
            switch name {
            case "conditionText": return .string(w.conditionText)
            case "temperatureC": return w.temperatureC.map { .double($0) } ?? .null
            case "rainAlert": return .int(w.rainAlert)
            case "alertText": return .string(w.alertText)
            case "alertSinceSec": return .double(w.alertSinceSec)
            case "hasData": return .bool(w.hasData)
            default: break
            }
        case .wallpaperPresentation(let box):
            let wp = box.value
            switch name {
            case "hasWallpaper": return .bool(wp.hasWallpaper)
            case "dimStrength": return .double(wp.dimStrength)
            case "dynamicRidingVeil": return .bool(wp.dynamicRidingVeil)
            case "imageLuminance": return .double(wp.imageLuminance)
            case "revision": return .int(0)
            default: break
            }
        case .boostOverlayFX(let fx):
            if let v = getBoostOverlayFXProperty(fx, name: name) { return v }
        case .boostColorScheme(let box):
            if let v = getBoostColorSchemeProperty(box.value, name: name) { return v }
        case .boostEffectContext(let box):
            if let v = getBoostEffectContextProperty(box.value, name: name) { return v }
        case .path:
            break
        }
        throw FluxVMError.runtimeError(line: line, message: "宿主对象不包含属性 `.\(name)`")
    }

    @inline(never)
    private static func getScreenProfileProperty(_ sp: CanvasScreenProfile, name: String) -> FluxValue? {
        switch name {
        case "id": return .string(sp.id)
        case "displayName": return .string(sp.displayName)
        case "width": return .double(sp.width)
        case "height": return .double(sp.height)
        case "physicalInches": return .double(sp.physicalInches)
        case "topInset": return .double(sp.topInset)
        case "bottomInset": return .double(sp.bottomInset)
        case "leftInset": return .double(sp.leftInset)
        case "rightInset": return .double(sp.rightInset)
        case "floatingAnchor": return .hostEnum("KeepoutAnchor", sp.floatingAnchor.rawValue)
        case "floatingKeepout": return sp.floatingKeepout.map { .rect($0) } ?? .null
        case "extraKeepouts": return .array(FluxArrayBox(sp.extraKeepouts.map { .rect($0) }))
        default: return nil
        }
    }

    @inline(never)
    private static func getScaleMetricsProperty(_ m: DashScaleMetrics, name: String) -> FluxValue? {
        switch name {
        case "widthScale": return .double(m.widthScale)
        case "heightScale": return .double(m.heightScale)
        case "geomScale": return .double(m.geomScale)
        case "fontScale": return .double(m.fontScale)
        case "isCompactScreen": return .bool(m.isCompactScreen)
        case "isWideScreen": return .bool(m.isWideScreen)
        default: return nil
        }
    }

    @inline(never)
    private static func getReactiveSignalsProperty(_ sig: DashReactiveSignals, name: String) -> FluxValue? {
        switch name {
        case "isNavActive": return .bool(sig.isNavActive)
        case "isSimpleNav": return .bool(sig.isSimpleNav)
        case "hasMapBackdrop": return .bool(sig.hasMapBackdrop)
        case "hasPower": return .bool(sig.hasPower)
        case "hasBLEMode": return .bool(sig.hasBLEMode)
        case "hasVehicleBattery": return .bool(sig.hasVehicleBattery)
        case "hasRange": return .bool(sig.hasRange)
        case "hasVoltage": return .bool(sig.hasVoltage)
        case "hasTirePressure": return .bool(sig.hasTirePressure)
        case "hasVehicleGear": return .bool(sig.hasVehicleGear)
        case "isNitroActive", "isBoostActive": return .bool(sig.isBoostActive)
        default: return nil
        }
    }

    @inline(never)
    private static func getReactiveStateProperty(_ fx: ReactiveThemeState, name: String) -> FluxValue? {
        switch name {
        case "activeThemeKey": return .string(fx.activeThemeKey)
        case "activeScreenId": return .string(fx.activeScreenId)
        case "lastStamp": return .double(fx.lastStamp)
        case "dt": return .double(fx.dt)
        case "didSnap": return .bool(fx.didSnap)
        case "navMix": return .double(fx.navMix)
        case "powerMix": return .double(fx.powerMix)
        case "bleMix": return .double(fx.bleMix)
        case "batteryMix": return .double(fx.batteryMix)
        case "tireMix": return .double(fx.tireMix)
        case "gearMix": return .double(fx.gearMix)
        case "nitroMix", "boostMix": return .double(fx.boostMix)
        case "wallpaperRideMix": return .double(fx.wallpaperRideMix)
        case "wallpaperRideTarget": return .double(fx.wallpaperRideTarget)
        case "activeGearLabel": return .string(fx.activeGearLabel)
        case "activeGearRaw": return .int(fx.activeGearRaw)
        case "previousGearLabel": return .string(fx.previousGearLabel)
        case "gearShiftDirection": return .int(fx.gearShiftDirection)
        case "gearShiftElapsedSec": return .double(fx.gearShiftElapsedSec)
        case "gearShiftProgress": return .double(fx.gearShiftProgress)
        case "gearShiftPulse": return .double(fx.gearShiftPulse)
        case "speedFrac": return .double(fx.speedFrac)
        case "loadOutFrac": return .double(fx.loadOutFrac)
        case "loadRegenFrac": return .double(fx.loadRegenFrac)
        case "loadHoldFrac": return .double(fx.loadHoldFrac)
        case "scaleKW": return .double(fx.scaleKW)
        case "redlineGlow": return .double(fx.redlineGlow)
        case "batFrac": return .double(fx.batFrac)
        case "deltaSpeedFrac": return .double(fx.deltaSpeedFrac)
        case "headingSmooth": return .double(fx.headingSmooth)
        case "gPeak": return .double(fx.gPeak)
        case "gPeakStamp": return .double(fx.gPeakStamp)
        case "ambientPhase": return .double(fx.ambientPhase)
        case "warpPhase": return .double(fx.warpPhase)
        case "starPhase": return .double(fx.starPhase)
        case "railPulsePhase": return .double(fx.railPulsePhase)
        case "lastHeading": return .double(fx.lastHeading)
        case "rollOffset": return .double(fx.rollOffset)
        case "warpSurge": return .double(fx.warpSurge)
        case "lastValidPowerWatts": return .double(fx.lastValidPowerWatts)
        case "lastActiveNav": return .boxedNavigationHUD(fx.lastActiveNav)
        case "lastValidTires": return .boxedTirePressure(fx.lastValidTires)
        case "lastValidGear": return .boxedVehicleGear(fx.lastValidGear)
        case "powerDialWattsSmooth": return .double(fx.powerDialWattsSmooth)
        case "powerDialGSmooth": return .double(fx.powerDialGSmooth)
        case "powerDialNeedleFrac": return .double(fx.powerDialNeedleFrac)
        case "powerDialShiftReset": return .bool(fx.powerDialShiftReset)
        case "powerDialGearHoldSec": return .double(fx.powerDialGearHoldSec)
        case "powerDialRegenActive": return .bool(fx.powerDialRegenActive)
        case "virtualPowerGear": return .int(fx.virtualPowerGear)
        case "rheoActiveTier": return .int(fx.rheoActiveTier)
        case "rheoPeakHoldSec": return .double(fx.rheoPeakHoldSec)
        case "rheoW1": return .double(fx.rheoW1)
        case "rheoW2": return .double(fx.rheoW2)
        case "rheoW3": return .double(fx.rheoW3)
        case "rheoSliderPos": return .double(fx.rheoSliderPos)
        default: return nil
        }
    }

    @inline(never)
    private static func getThemePaletteProperty(_ p: DashThemePalette, name: String) -> FluxValue? {
        switch name {
        case "isDark": return .bool(p.isDark)
        case "bgPrimary": return .color(p.bgPrimary)
        case "surfaceFill": return .color(p.surfaceFill)
        case "surfaceStroke": return .color(p.surfaceStroke)
        case "trackFill": return .color(p.trackFill)
        case "textPrimary": return .color(p.textPrimary)
        case "textSecondary": return .color(p.textSecondary)
        case "textMuted": return .color(p.textMuted)
        case "accentPrimary": return .color(p.accentPrimary)
        case "accentSecondary": return .color(p.accentSecondary)
        case "accentWarn": return .color(p.accentWarn)
        case "accentDanger": return .color(p.accentDanger)
        case "accentRegen": return .color(p.accentRegen)
        default: return nil
        }
    }

    @inline(never)
    private static func getThemeContextProperty(_ ctx: DashThemeContext, name: String) -> FluxValue? {
        switch name {
        case "screen": return .boxedScreenProfile(ctx.screen)
        case "metrics": return .boxedScaleMetrics(ctx.metrics)
        case "s": return .boxedTelemetry(ctx.s)
        case "signals": return .boxedReactiveSignals(ctx.signals)
        case "power": return .boxedPowerReading(ctx.power)
        case "battery": return .boxedBatteryPresentation(ctx.battery)
        case "effectiveNav": return .boxedNavigationHUD(ctx.effectiveNav)
        case "effectiveTires": return .boxedTirePressure(ctx.effectiveTires)
        case "effectiveGear": return .boxedVehicleGear(ctx.effectiveGear)
        case "fx": return .hostObj(.reactiveState(ctx.fx))
        case "now": return .double(ctx.now)
        default: return nil
        }
    }

    @inline(never)
    private static func getSlotPlacementProperty(_ sp: SlotPlacement, name: String) -> FluxValue? {
        switch name {
        case "rect": return .rect(sp.rect)
        case "alpha": return .double(sp.alpha)
        case "scale": return .double(sp.scale)
        case "isVisible": return .bool(sp.isVisible)
        default: return nil
        }
    }

    @inline(never)
    private static func getResponsiveStageProperty(_ st: ResponsiveStage, name: String) -> FluxValue? {
        switch name {
        case "workRect": return .rect(st.workRect)
        case "upperFreeRect": return .rect(st.upperFreeRect)
        case "navMixEase": return .double(st.navMixEase)
        case "navDockedLeft": return .bool(st.navDockedLeft)
        case "navSlideOffsetX": return .double(st.navSlideOffsetX)
        case "navSlot": return .boxedSlotPlacement(st.navSlot)
        case "upperAltSlot": return .boxedSlotPlacement(st.upperAltSlot)
        case "upperHeroSlot": return .boxedSlotPlacement(st.upperHeroSlot)
        case "midLoadSlot": return .boxedSlotPlacement(st.midLoadSlot)
        case "lowerLeftSlot": return .boxedSlotPlacement(st.lowerLeftSlot)
        case "lowerRightSlot": return .boxedSlotPlacement(st.lowerRightSlot)
        default: return nil
        }
    }

    @inline(never)
    private static func getPowerFXStateProperty(_ p: CanvasPowerFXState, name: String) -> FluxValue? {
        switch name {
        case "holdWatts": return .double(p.holdWatts)
        case "holdStamp": return .double(p.holdStamp)
        case "lastStamp": return .double(p.lastStamp)
        case "lastWatts": return p.lastWatts.map { .double($0) } ?? .null
        case "lastPeakWatts": return .double(p.lastPeakWatts)
        case "lastPeakRegenWatts": return .double(p.lastPeakRegenWatts)
        case "cached": return p.cached.map { .boxedPowerReading($0) } ?? .null
        default: return nil
        }
    }

    @inline(never)
    private static func getPowerReadingProperty(_ r: CanvasPowerReading, name: String) -> FluxValue? {
        switch name {
        case "watts": return r.watts.map { .double($0) } ?? .null
        case "outputScale": return .double(r.outputScale)
        case "regenScale": return .double(r.regenScale)
        case "outputFrac": return .double(r.outputFrac)
        case "regenFrac": return .double(r.regenFrac)
        case "holdFrac": return .double(r.holdFrac)
        case "level": return .hostEnum("PowerLevel", r.level.rawValue)
        case "flash": return .double(r.flash)
        case "isRegen": return .bool(r.isRegen)
        case "isOutput": return .bool(r.isOutput)
        default: return nil
        }
    }

    @inline(never)
    private static func getBatteryPresentationProperty(_ b: BatteryPresentation, name: String) -> FluxValue? {
        switch name {
        case "hasData": return .bool(b.hasData)
        case "percent": return b.percent.map { .int($0) } ?? .null
        case "voltageVolts": return b.voltageVolts.map { .double($0) } ?? .null
        case "isEstimated": return .bool(b.isEstimated)
        case "tag": return .string(b.tag)
        case "percentText": return .string(b.percentText)
        case "voltageText": return b.voltageText.map { .string($0) } ?? .null
        case "compactLabel": return .string(b.compactLabel)
        default: return nil
        }
    }

    @inline(never)
    private static func getTelemetryProperty(_ s: CanvasTelemetrySnapshot, name: String) -> FluxValue? {
        switch name {
        case "speedKmh": return .double(s.speedKmh)
        case "hasSpeedData": return .bool(s.hasSpeedData)
        case "maxSpeedKmh": return .double(s.maxSpeedKmh)
        case "avgSpeedKmh": return .double(s.avgSpeedKmh)
        case "tripDistanceKm": return .double(s.tripDistanceKm)
        case "tripDurationSec": return .double(s.tripDurationSec)
        case "altitudeMeters": return .double(s.altitudeMeters)
        case "headingDegrees": return .double(s.headingDegrees)
        case "gpsAccuracyMeters": return .double(s.gpsAccuracyMeters)
        case "hasGPSFix": return .bool(s.hasGPSFix)
        case "longitudinalG": return .double(s.longitudinalG)
        case "telemetrySource": return .hostEnum("TelemetrySource", telemetrySourceCaseName(s.telemetrySource))
        case "vehiclePowerWatts": return s.vehiclePowerWatts.map { .double($0) } ?? .null
        case "peakPowerWatts": return .double(s.peakPowerWatts)
        case "peakRegenWatts": return .double(s.peakRegenWatts)
        case "vehicleBatteryPercent": return s.vehicleBatteryPercent.map { .int($0) } ?? .null
        case "vehicleBatteryVoltage": return s.vehicleBatteryVoltage.map { .double($0) } ?? .null
        case "batterySourceKind": return .hostEnum("BatterySourceKind", batterySourceCaseName(s.batterySourceKind))
        case "batteryNominalVoltage": return s.batteryNominalVoltage.map { .int($0) } ?? .null
        case "batteryIsEstimated": return .bool(s.batteryIsEstimated)
        case "vehicleRangeKm": return s.vehicleRangeKm.map { .double($0) } ?? .null
        case "vehicleMainPowerOn": return s.vehicleMainPowerOn.map { .bool($0) } ?? .null
        case "bleConnected": return .bool(s.bleConnected)
        case "batteryLevel": return .double(s.batteryLevel)
        case "isCharging": return .bool(s.isCharging)
        case "speedHistory": return .array(FluxArrayBox(s.speedHistory.map { .double($0) }))
        case "renderUptime": return .double(s.renderUptime)
        case "isSimulated": return .bool(s.isSimulated)
        case "dashboardConnected": return .bool(s.dashboardConnected)
        case "maxScaleKmh": return .double(s.maxScaleKmh)
        case "leanAngleDeg": return .double(s.leanAngleDeg)
        case "maxLeftLeanDeg": return .double(s.maxLeftLeanDeg)
        case "maxRightLeanDeg": return .double(s.maxRightLeanDeg)
        case "navigation": return s.navigation.map { .boxedNavigationHUD($0) } ?? .null
        case "tirePressure": return .boxedTirePressure(s.tirePressure)
        case "vehicleTripDistanceKm": return s.vehicleTripDistanceKm.map { .double($0) } ?? .null
        case "vehicleRunningTimeSec": return s.vehicleRunningTimeSec.map { .double($0) } ?? .null
        case "weather": return .boxedWeatherReading(s.weather)
        case "nitro", "boost": return .boxedBoostReading(s.boost)
        case "vehicleGear": return .boxedVehicleGear(s.vehicleGear)
        case "wallpaper": return .boxedWallpaperPresentation(s.wallpaper)
        case "displayedTripDistanceKm": return .double(s.displayedTripDistanceKm)
        case "usesVehicleTripDistance": return .bool(s.vehicleTripDistanceKm != nil)
        case "displayedTripDurationSec": return .double(s.displayedTripDurationSec)
        case "usesVehicleRunningTime": return .bool(s.vehicleRunningTimeSec != nil)
        case "rideDurationLabel": return .string(s.vehicleRunningTimeSec != nil ? "运行时间" : "骑行时间")
        case "compassLabel": return .string(s.compassLabel)
        case "formattedDuration": return .string(s.formattedDuration)
        default: return nil
        }
    }

    @inline(never)
    private static func getNavigationHUDProperty(_ n: NavigationHUDState, name: String) -> FluxValue? {
        switch name {
        case "status": return .hostEnum("NavigationStatus", n.status.rawValue)
        case "travelMode": return .hostEnum("NavigationTravelMode", travelModeCaseName(n.travelMode))
        case "destinationName": return .string(n.destinationName)
        case "maneuver": return .hostEnum("NavigationManeuver", maneuverCaseName(n.maneuver))
        case "nextTurnDistanceMeters", "distanceToManeuverMeters": return .double(n.distanceToManeuverMeters)
        case "nextRoadName": return .string(n.nextRoadName)
        case "instructionText", "instruction": return .string(n.instruction)
        case "remainingDistanceMeters": return .double(n.remainingDistanceMeters)
        case "remainingDurationSeconds": return .double(n.remainingDurationSeconds)
        case "routeProgress": return .double(n.routeProgress)
        case "offRouteMeters": return .double(n.offRouteMeters)
        case "hasMapBackdrop": return .bool(n.hasMapBackdrop)
        case "mapBackdropOffsetX": return .double(n.mapBackdropOffsetX)
        case "mapBackdropOffsetY": return .double(n.mapBackdropOffsetY)
        case "mapBackdropScale": return .double(n.mapBackdropScale)
        case "mapBackdropTilePx": return .double(n.mapBackdropTilePx)
        case "mapBackdropToken": return .int(n.mapBackdropToken)
        case "mapHeadingDeg": return .double(n.mapHeadingDeg)
        case "riderHeadingDeg": return .double(n.riderHeadingDeg)
        case "isNorthUp": return .bool(n.isNorthUp)
        case "mapScaleMetersPerPx": return .double(n.mapScaleMetersPerPx)
        case "upcomingPoints": return .array(FluxArrayBox(n.upcomingPoints.map { .boxedNavigationMapPoint($0) }))
        case "passedPoints": return .array(FluxArrayBox(n.passedPoints.map { .boxedNavigationMapPoint($0) }))
        case "hasNextTurnPoint": return .bool(n.hasNextTurnPoint)
        case "nextTurnX": return .double(n.nextTurnX)
        case "nextTurnY": return .double(n.nextTurnY)
        case "hasDestPoint": return .bool(n.hasDestPoint)
        case "destX": return .double(n.destX)
        case "destY": return .double(n.destY)
        case "isDemoRoute": return .bool(n.isDemoRoute)
        case "simpleMode": return .bool(n.simpleMode)
        default: return nil
        }
    }

    @inline(never)
    private static func getBoostOverlayFXProperty(_ fx: BoostOverlayFXState, name: String) -> FluxValue? {
        switch name {
        case "lastStamp": return .double(fx.lastStamp)
        case "dt": return .double(fx.dt)
        case "didSnap": return .bool(fx.didSnap)
        case "activeMix": return .double(fx.activeMix)
        case "strobeMix": return .double(fx.strobeMix)
        case "edgeSteadyMix": return .double(fx.edgeSteadyMix)
        case "shuttleMix": return .double(fx.shuttleMix)
        case "takeoverMix": return .double(fx.takeoverMix)
        case "entryElapsed": return .double(fx.entryElapsed)
        case "effectTime": return .double(fx.effectTime)
        case "ignitionFlash": return .double(fx.ignitionFlash)
        case "shuttlePhase": return .double(fx.shuttlePhase)
        case "strobePhase": return .double(fx.strobePhase)
        case "smoothedIntensity": return .double(fx.smoothedIntensity)
        case "wasActive": return .bool(fx.wasActive)
        case "lastThemeKey": return .string(fx.lastThemeKey)
        default: return nil
        }
    }

    @inline(never)
    private static func getBoostColorSchemeProperty(_ sc: BoostColorScheme, name: String) -> FluxValue? {
        switch name {
        case "isPrism": return .bool(sc.isPrism)
        case "voidR": return .double(sc.voidR)
        case "voidG": return .double(sc.voidG)
        case "voidB": return .double(sc.voidB)
        case "nebulaInner": return .color(sc.nebulaInner)
        case "strobeDeepDark": return .color(sc.strobeDeepDark)
        case "strobeDeepLight": return .color(sc.strobeDeepLight)
        case "strobeBloomDark": return .color(sc.strobeBloomDark)
        case "strobeBloomLight": return .color(sc.strobeBloomLight)
        case "strobeAuraDark": return .color(sc.strobeAuraDark)
        case "strobeAuraLight": return .color(sc.strobeAuraLight)
        case "strobeCoreDark": return .color(sc.strobeCoreDark)
        case "strobeCoreLight": return .color(sc.strobeCoreLight)
        case "streakDeepDark": return .color(sc.streakDeepDark)
        case "streakDeepLight": return .color(sc.streakDeepLight)
        case "streakSecDark": return .color(sc.streakSecDark)
        case "streakSecLight": return .color(sc.streakSecLight)
        case "streakPriDark": return .color(sc.streakPriDark)
        case "streakPriLight": return .color(sc.streakPriLight)
        case "streakCoreDark": return .color(sc.streakCoreDark)
        case "streakCoreLight": return .color(sc.streakCoreLight)
        case "speedGlow": return .color(sc.speedGlow)
        case "powerText": return .color(sc.powerText)
        case "powerGlow": return .color(sc.powerGlow)
        case "regenText": return .color(sc.regenText)
        case "regenGlow": return .color(sc.regenGlow)
        case "gaugeStartDark": return .color(sc.gaugeStartDark)
        case "gaugeStartLight": return .color(sc.gaugeStartLight)
        case "gaugeEndDark": return .color(sc.gaugeEndDark)
        case "gaugeEndLight": return .color(sc.gaugeEndLight)
        case "gaugeAccumDark": return .color(sc.gaugeAccumDark)
        case "gaugeAccumLight": return .color(sc.gaugeAccumLight)
        default: return nil
        }
    }

    @inline(never)
    private static func getBoostEffectContextProperty(_ nc: BoostEffectContext, name: String) -> FluxValue? {
        switch name {
        case "screen": return .boxedScreenProfile(nc.screen)
        case "metrics": return .boxedScaleMetrics(nc.metrics)
        case "fx": return .hostObj(.boostOverlayFX(nc.fx))
        case "powerFX": return .hostObj(.powerFXState(nc.powerFX))
        case "reactiveFX": return .hostObj(.reactiveState(nc.reactiveFX))
        case "s": return .boxedTelemetry(nc.s)
        case "isLightTheme": return .bool(nc.isLightTheme)
        case "scheme": return .boxedBoostColorScheme(nc.scheme)
        case "now": return .double(nc.now)
        default: return nil
        }
    }

    // MARK: - Host Property Mutation (Domain-Split)

    public static func setHostProperty(_ obj: FluxHostObject, name: String, value: FluxValue, line: Int) throws {
        switch obj {
        case .reactiveState(let fx):
            if try setReactiveStateProperty(fx, name: name, value: value, line: line) { return }
        case .boostOverlayFX(let fx):
            if try setBoostOverlayProperty(fx, name: name, value: value, line: line) { return }
        case .powerFXState(let p):
            if try setPowerFXProperty(p, name: name, value: value, line: line) { return }
        default:
            break
        }
        throw FluxVMError.runtimeError(line: line, message: "不支持修改宿主属性 `.\(name)`")
    }

    @inline(never)
    private static func setReactiveStateProperty(_ fx: ReactiveThemeState, name: String, value: FluxValue, line: Int) throws -> Bool {
        switch name {
        case "navMix": fx.navMix = try value.asDouble(line: line)
        case "powerMix": fx.powerMix = try value.asDouble(line: line)
        case "bleMix": fx.bleMix = try value.asDouble(line: line)
        case "batteryMix": fx.batteryMix = try value.asDouble(line: line)
        case "tireMix": fx.tireMix = try value.asDouble(line: line)
        case "gearMix": fx.gearMix = try value.asDouble(line: line)
        case "nitroMix", "boostMix": fx.boostMix = try value.asDouble(line: line)
        case "wallpaperRideMix": fx.wallpaperRideMix = try value.asDouble(line: line)
        case "wallpaperRideTarget": fx.wallpaperRideTarget = try value.asDouble(line: line)
        case "gearShiftDirection": fx.gearShiftDirection = try value.asInt(line: line)
        case "gearShiftElapsedSec": fx.gearShiftElapsedSec = try value.asDouble(line: line)
        case "gearShiftProgress": fx.gearShiftProgress = try value.asDouble(line: line)
        case "gearShiftPulse": fx.gearShiftPulse = try value.asDouble(line: line)
        case "speedFrac": fx.speedFrac = try value.asDouble(line: line)
        case "loadOutFrac": fx.loadOutFrac = try value.asDouble(line: line)
        case "loadRegenFrac": fx.loadRegenFrac = try value.asDouble(line: line)
        case "loadHoldFrac": fx.loadHoldFrac = try value.asDouble(line: line)
        case "scaleKW": fx.scaleKW = try value.asDouble(line: line)
        case "redlineGlow": fx.redlineGlow = try value.asDouble(line: line)
        case "batFrac": fx.batFrac = try value.asDouble(line: line)
        case "deltaSpeedFrac": fx.deltaSpeedFrac = try value.asDouble(line: line)
        case "headingSmooth": fx.headingSmooth = try value.asDouble(line: line)
        case "gPeak": fx.gPeak = try value.asDouble(line: line)
        case "gPeakStamp": fx.gPeakStamp = try value.asDouble(line: line)
        case "ambientPhase": fx.ambientPhase = try value.asDouble(line: line)
        case "warpPhase": fx.warpPhase = try value.asDouble(line: line)
        case "starPhase": fx.starPhase = try value.asDouble(line: line)
        case "railPulsePhase": fx.railPulsePhase = try value.asDouble(line: line)
        case "lastHeading": fx.lastHeading = try value.asDouble(line: line)
        case "rollOffset": fx.rollOffset = try value.asDouble(line: line)
        case "warpSurge": fx.warpSurge = try value.asDouble(line: line)
        case "lastValidPowerWatts": fx.lastValidPowerWatts = try value.asDouble(line: line)
        case "powerDialWattsSmooth": fx.powerDialWattsSmooth = try value.asDouble(line: line)
        case "powerDialGSmooth": fx.powerDialGSmooth = try value.asDouble(line: line)
        case "powerDialNeedleFrac": fx.powerDialNeedleFrac = try value.asDouble(line: line)
        case "powerDialShiftReset": fx.powerDialShiftReset = try value.asBool(line: line)
        case "powerDialGearHoldSec": fx.powerDialGearHoldSec = try value.asDouble(line: line)
        case "powerDialRegenActive": fx.powerDialRegenActive = try value.asBool(line: line)
        case "virtualPowerGear": fx.virtualPowerGear = try value.asInt(line: line)
        case "rheoActiveTier": fx.rheoActiveTier = try value.asInt(line: line)
        case "rheoPeakHoldSec": fx.rheoPeakHoldSec = try value.asDouble(line: line)
        case "rheoW1": fx.rheoW1 = try value.asDouble(line: line)
        case "rheoW2": fx.rheoW2 = try value.asDouble(line: line)
        case "rheoW3": fx.rheoW3 = try value.asDouble(line: line)
        case "rheoSliderPos": fx.rheoSliderPos = try value.asDouble(line: line)
        default: return false
        }
        return true
    }

    @inline(never)
    private static func setBoostOverlayProperty(_ fx: BoostOverlayFXState, name: String, value: FluxValue, line: Int) throws -> Bool {
        switch name {
        case "strobeMix": fx.strobeMix = try value.asDouble(line: line)
        case "edgeSteadyMix": fx.edgeSteadyMix = try value.asDouble(line: line)
        case "shuttleMix": fx.shuttleMix = try value.asDouble(line: line)
        case "takeoverMix": fx.takeoverMix = try value.asDouble(line: line)
        case "entryElapsed": fx.entryElapsed = try value.asDouble(line: line)
        case "effectTime": fx.effectTime = try value.asDouble(line: line)
        case "ignitionFlash": fx.ignitionFlash = try value.asDouble(line: line)
        case "shuttlePhase": fx.shuttlePhase = try value.asDouble(line: line)
        case "strobePhase": fx.strobePhase = try value.asDouble(line: line)
        case "smoothedIntensity": fx.smoothedIntensity = try value.asDouble(line: line)
        default: return false
        }
        return true
    }

    @inline(never)
    private static func setPowerFXProperty(_ p: CanvasPowerFXState, name: String, value: FluxValue, line: Int) throws -> Bool {
        switch name {
        case "holdWatts": p.holdWatts = try value.asDouble(line: line)
        case "holdStamp": p.holdStamp = try value.asDouble(line: line)
        case "lastPeakWatts": p.lastPeakWatts = try value.asDouble(line: line)
        case "lastPeakRegenWatts": p.lastPeakRegenWatts = try value.asDouble(line: line)
        default: return false
        }
        return true
    }

    // MARK: - Typed Unwrappers

    private static func asCanvas(_ v: FluxValue, _ line: Int) throws -> DashCanvas {
        if case .host(let hb) = v, case .canvas(let c) = hb.object { return c }
        throw FluxVMError.runtimeError(line: line, message: "期望 DashCanvas 参数")
    }
    private static func asPath(_ v: FluxValue, _ line: Int) throws -> DashPath {
        if case .host(let hb) = v, case .path(let p) = hb.object { return p }
        throw FluxVMError.runtimeError(line: line, message: "期望 DashPath 参数")
    }
    private static func asColor(_ v: FluxValue, _ line: Int) throws -> DashColor {
        if case .color(let c) = v { return c }
        throw FluxVMError.runtimeError(line: line, message: "期望 DashColor 参数")
    }
    private static func asPoint(_ v: FluxValue, _ line: Int) throws -> DashPoint {
        if case .point(let p) = v { return p }
        throw FluxVMError.runtimeError(line: line, message: "期望 DashPoint 参数")
    }
    private static func asRect(_ v: FluxValue, _ line: Int) throws -> DashRect {
        if case .rect(let r) = v { return r }
        throw FluxVMError.runtimeError(line: line, message: "期望 DashRect 参数")
    }
    private static func asScreen(_ v: FluxValue, _ line: Int) throws -> CanvasScreenProfile {
        if case .host(let hb) = v, case .screenProfile(let box) = hb.object { return box.value }
        throw FluxVMError.runtimeError(line: line, message: "期望 DashScreenProfile 参数")
    }
    private static func asMetrics(_ v: FluxValue, _ line: Int) throws -> DashScaleMetrics {
        if case .host(let hb) = v, case .scaleMetrics(let box) = hb.object { return box.value }
        throw FluxVMError.runtimeError(line: line, message: "期望 DashScaleMetrics 参数")
    }
    private static func asReactiveState(_ v: FluxValue, _ line: Int) throws -> ReactiveThemeState {
        if case .host(let hb) = v, case .reactiveState(let s) = hb.object { return s }
        throw FluxVMError.runtimeError(line: line, message: "期望 ReactiveThemeState 参数")
    }
    private static func asPowerFX(_ v: FluxValue, _ line: Int) throws -> CanvasPowerFXState {
        if case .host(let hb) = v, case .powerFXState(let p) = hb.object { return p }
        throw FluxVMError.runtimeError(line: line, message: "期望 PowerFXState 参数")
    }
    private static func asPowerReading(_ v: FluxValue, _ line: Int) throws -> CanvasPowerReading {
        if case .host(let hb) = v, case .powerReading(let box) = hb.object { return box.value }
        throw FluxVMError.runtimeError(line: line, message: "期望 PowerReading 参数")
    }
    private static func asPalette(_ v: FluxValue, _ line: Int) throws -> DashThemePalette {
        if case .host(let hb) = v, case .themePalette(let box) = hb.object { return box.value }
        throw FluxVMError.runtimeError(line: line, message: "期望 DashThemePalette 参数")
    }
    private static func asThemeContext(_ v: FluxValue, _ line: Int) throws -> DashThemeContext {
        if case .host(let hb) = v, case .themeContext(let box) = hb.object { return box.value }
        throw FluxVMError.runtimeError(line: line, message: "期望 DashThemeContext 参数")
    }
    private static func asSlot(_ v: FluxValue, _ line: Int) throws -> SlotPlacement {
        if case .host(let hb) = v, case .slotPlacement(let box) = hb.object { return box.value }
        throw FluxVMError.runtimeError(line: line, message: "期望 SlotPlacement 参数")
    }
    private static func asBattery(_ v: FluxValue, _ line: Int) throws -> BatteryPresentation {
        if case .host(let hb) = v, case .batteryPresentation(let box) = hb.object { return box.value }
        throw FluxVMError.runtimeError(line: line, message: "期望 BatteryPresentation 参数")
    }
    private static func asTelemetry(_ v: FluxValue, _ line: Int) throws -> CanvasTelemetrySnapshot {
        if case .host(let hb) = v, case .telemetry(let box) = hb.object { return box.value }
        throw FluxVMError.runtimeError(line: line, message: "期望 TelemetrySnapshot 参数")
    }
    private static func asNavHUD(_ v: FluxValue, _ line: Int) throws -> NavigationHUDState {
        if case .host(let hb) = v, case .navigationHUD(let box) = hb.object { return box.value }
        throw FluxVMError.runtimeError(line: line, message: "期望 NavigationHUDState 参数")
    }
    private static func asBoostFX(_ v: FluxValue, _ line: Int) throws -> BoostOverlayFXState {
        if case .host(let hb) = v, case .boostOverlayFX(let fx) = hb.object { return fx }
        throw FluxVMError.runtimeError(line: line, message: "期望 BoostOverlayFXState 参数")
    }
    private static func asBoostCtx(_ v: FluxValue, _ line: Int) throws -> BoostEffectContext {
        if case .host(let hb) = v, case .boostEffectContext(let box) = hb.object { return box.value }
        throw FluxVMError.runtimeError(line: line, message: "期望 BoostEffectContext 参数")
    }
    private static func asDoubleArray(_ v: FluxValue, _ line: Int) throws -> [Double] {
        guard case .array(let box) = v else { throw FluxVMError.runtimeError(line: line, message: "期望 [Double] 数组") }
        return try box.elements.map { try $0.asDouble(line: line) }
    }
    private static func asColorArray(_ v: FluxValue, _ line: Int) throws -> [DashColor] {
        guard case .array(let box) = v else { throw FluxVMError.runtimeError(line: line, message: "期望 [DashColor] 数组") }
        return try box.elements.map { try asColor($0, line) }
    }

    private static func asFontWeight(_ v: FluxValue, _ line: Int) throws -> DashFontWeight {
        if case .hostEnum(_, let c) = v, let e = DashFontWeight(rawValue: c) { return e }
        throw FluxVMError.runtimeError(line: line, message: "期望 DashFontWeight 枚举")
    }
    private static func asFontDesign(_ v: FluxValue, _ line: Int) throws -> DashFontDesign {
        if case .hostEnum(_, let c) = v, let e = DashFontDesign(rawValue: c) { return e }
        throw FluxVMError.runtimeError(line: line, message: "期望 DashFontDesign 枚举")
    }
    private static func asTextAlign(_ v: FluxValue, _ line: Int) throws -> DashTextAlign {
        if case .hostEnum(_, let c) = v, let e = DashTextAlign(rawValue: c) { return e }
        throw FluxVMError.runtimeError(line: line, message: "期望 DashTextAlign 枚举")
    }
    private static func asLineCap(_ v: FluxValue, _ line: Int) throws -> DashLineCap {
        if case .hostEnum(_, let c) = v, let e = DashLineCap(rawValue: c) { return e }
        throw FluxVMError.runtimeError(line: line, message: "期望 DashLineCap 枚举")
    }
    private static func asLineJoin(_ v: FluxValue, _ line: Int) throws -> DashLineJoin {
        if case .hostEnum(_, let c) = v, let e = DashLineJoin(rawValue: c) { return e }
        throw FluxVMError.runtimeError(line: line, message: "期望 DashLineJoin 枚举")
    }
    private static func asUpperPolicy(_ v: FluxValue, _ line: Int) throws -> UpperLayoutPolicy {
        if case .hostEnum(_, let c) = v, let e = UpperLayoutPolicy(rawValue: c) { return e }
        throw FluxVMError.runtimeError(line: line, message: "期望 UpperLayoutPolicy 枚举")
    }
    private static func asNavFrameStyle(_ v: FluxValue, _ line: Int) throws -> NavFrameStyle {
        if case .hostEnum(_, let c) = v, let e = NavFrameStyle(rawValue: c) { return e }
        throw FluxVMError.runtimeError(line: line, message: "期望 NavFrameStyle 枚举")
    }
    private static func asMetricKind(_ v: FluxValue, _ line: Int) throws -> MetricKind {
        if case .hostEnum(_, let c) = v, let e = MetricKind(rawValue: c) { return e }
        throw FluxVMError.runtimeError(line: line, message: "期望 MetricKind 枚举")
    }
    private static func asManeuver(_ v: FluxValue, _ line: Int) throws -> NavigationManeuverKind {
        if case .hostEnum(_, let c) = v {
            switch c {
            case "straight": return .straight
            case "left", "turnLeft": return .turnLeft
            case "right", "turnRight": return .turnRight
            case "slightLeft": return .slightLeft
            case "slightRight": return .slightRight
            case "sharpLeft": return .sharpLeft
            case "sharpRight": return .sharpRight
            case "uTurn": return .uTurn
            case "roundabout": return .roundabout
            case "arrive", "destination": return .destination
            case "unknown": return .unknown
            default: break
            }
        }
        throw FluxVMError.runtimeError(line: line, message: "期望 NavigationManeuver 枚举")
    }

    private static func telemetrySourceCaseName(_ s: CanvasTelemetrySource) -> String {
        switch s {
        case .demo: return "demo"
        case .gpsIMU: return "gpsIMU"
        case .vehicleBLE: return "vehicleBLE"
        case .externalController: return "externalController"
        }
    }
    private static func batterySourceCaseName(_ s: CanvasBatterySourceKind) -> String {
        switch s {
        case .none: return "none"
        case .demo: return "demo"
        case .vehicleBLE: return "vehicleBLE"
        case .smartBMS: return "smartBMS"
        case .passiveBLE: return "passiveBLE"
        case .voltageEstimated: return "voltageEstimated"
        }
    }
    private static func gearSourceCaseName(_ s: VehicleGearSource) -> String {
        switch s {
        case .none: return "none"
        case .vehicleHead: return "vehicleHead"
        case .externalController: return "externalController"
        case .demo: return "demo"
        }
    }
    private static func travelModeCaseName(_ m: NavigationTravelMode) -> String {
        switch m {
        case .ebike: return "electrobike"
        case .bike: return "bicycling"
        case .motorcycle: return "motorcycle"
        }
    }
    private static func maneuverCaseName(_ m: NavigationManeuverKind) -> String {
        switch m {
        case .straight: return "straight"
        case .turnLeft: return "left"
        case .turnRight: return "right"
        case .slightLeft: return "slightLeft"
        case .slightRight: return "slightRight"
        case .sharpLeft: return "sharpLeft"
        case .sharpRight: return "sharpRight"
        case .uTurn: return "uTurn"
        case .roundabout: return "roundabout"
        case .destination: return "arrive"
        case .unknown: return "unknown"
        }
    }
}
