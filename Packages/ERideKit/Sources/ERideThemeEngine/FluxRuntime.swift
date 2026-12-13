import ERideDomain
import ERideRendering
import Foundation

/// Live instantiated `FluxProgram` holding its pre-evaluated top-level module globals,
/// pre-materialized constant pool, and reusable VM scratch buffers (zero steady-state
/// stack allocation and zero per-frame sprite key string formatting).
public final class FluxModuleInstance: @unchecked Sendable {
    public let program: FluxProgram
    public let globals: [FluxValue]
    internal let constValues: [FluxValue]
    internal let structFieldLookup: [[String: Int]]
    internal let vmBuffers: FluxVMScratchBuffers
    private var cachedSpriteInstallId: String = ""
    private var cachedScopedSpriteNames: [String: String] = [:]
    private let execLock = NSLock()

    internal init(
        program: FluxProgram,
        globals: [FluxValue],
        constValues: [FluxValue],
        structFieldLookup: [[String: Int]],
        vmBuffers: FluxVMScratchBuffers
    ) {
        self.program = program
        self.globals = globals
        self.constValues = constValues
        self.structFieldLookup = structFieldLookup
        self.vmBuffers = vmBuffers
    }

    internal func withExecutionLock<T>(_ body: () throws -> T) rethrows -> T {
        execLock.lock()
        defer { execLock.unlock() }
        return try body()
    }

    /// Returns a pre-computed `rawSpriteName -> "__hot__/<installId>/<rawSpriteName>"` table
    /// built lazily once per `installId` (must be called under `withExecutionLock`).
    internal func scopedSpriteNamesLocked(for installId: String) -> [String: String] {
        guard !installId.isEmpty else { return [:] }
        if cachedSpriteInstallId == installId {
            return cachedScopedSpriteNames
        }
        let literals = program.bytecode.literalSpriteNames
        var map: [String: String] = [:]
        map.reserveCapacity(literals.count)
        let prefix = "__hot__/\(installId)/"
        for name in literals {
            if name == DashSpriteCache.navMapBackdropKey {
                map[name] = name
            } else {
                map[name] = prefix + name
            }
        }
        cachedSpriteInstallId = installId
        cachedScopedSpriteNames = map
        return map
    }
}

/// Thin `DashCanvas` proxy enforcing per-frame draw call limits, balanced `save()`/`restore()` depth,
/// dialect `screen` aliasing, and isolated `__hot__/<installId>/<spriteName>` sprite key scoping.
public final class ScopedHotDashCanvas: DashCanvas {
    private let base: DashCanvas
    private let installId: String
    private let preResolvedSpriteNames: [String: String]
    private let maxDrawCalls: Int
    private var aliasedScreen: CanvasScreenProfile?
    public private(set) var drawCallCount: Int = 0
    public private(set) var saveDepth: Int = 0
    public private(set) var hitDrawLimit: Bool = false

    public init(
        base: DashCanvas,
        installId: String,
        overrideScreen: CanvasScreenProfile? = nil,
        maxDrawCalls: Int = FluxRuntime.maxDrawCallsPerFrame,
        preResolvedSpriteNames: [String: String] = [:]
    ) {
        self.base = base
        self.installId = installId
        self.aliasedScreen = overrideScreen
        self.maxDrawCalls = maxDrawCalls
        self.preResolvedSpriteNames = preResolvedSpriteNames
    }

    public var screen: CanvasScreenProfile {
        get { aliasedScreen ?? base.screen }
        set {
            if aliasedScreen != nil {
                aliasedScreen = newValue
            } else {
                base.screen = newValue
            }
        }
    }

    public var hasCustomWallpaper: Bool { base.hasCustomWallpaper }

    private func recordDrawCall() -> Bool {
        drawCallCount += 1
        if drawCallCount > maxDrawCalls {
            hitDrawLimit = true
            return false
        }
        return true
    }

    public func unwindRemainingSaves() {
        while saveDepth > 0 {
            base.restore()
            saveDepth -= 1
        }
    }

    public func save() {
        saveDepth += 1
        base.save()
    }

    public func restore() {
        guard saveDepth > 0 else { return }
        saveDepth -= 1
        base.restore()
    }

    public func translate(dx: Double, dy: Double) { base.translate(dx: dx, dy: dy) }
    public func scale(sx: Double, sy: Double) { base.scale(sx: sx, sy: sy) }
    public func clipRect(rect: DashRect) { base.clipRect(rect: rect) }
    public func clipPath(path: DashPath, evenOdd: Bool) { base.clipPath(path: path, evenOdd: evenOdd) }
    public func clipStrokedPath(path: DashPath, lineWidth: Double, cap: DashLineCap, join: DashLineJoin) {
        base.clipStrokedPath(path: path, lineWidth: lineWidth, cap: cap, join: join)
    }
    public func clipOutKeepouts() { base.clipOutKeepouts() }
    public func setShadow(blur: Double, color: DashColor) { base.setShadow(blur: blur, color: color) }
    public func clearShadow() { base.clearShadow() }
    public func setFontDesign(design: DashFontDesign) { base.setFontDesign(design: design) }

    public func fillRect(rect: DashRect, color: DashColor) {
        guard recordDrawCall() else { return }
        base.fillRect(rect: rect, color: color)
    }
    public func fillPath(path: DashPath, color: DashColor) {
        guard recordDrawCall() else { return }
        base.fillPath(path: path, color: color)
    }
    public func strokePath(path: DashPath, color: DashColor, lineWidth: Double, cap: DashLineCap, join: DashLineJoin, dash: [Double]?) {
        guard recordDrawCall() else { return }
        base.strokePath(path: path, color: color, lineWidth: lineWidth, cap: cap, join: join, dash: dash)
    }
    public func fillCircle(cx: Double, cy: Double, radius: Double, color: DashColor) {
        guard recordDrawCall() else { return }
        base.fillCircle(cx: cx, cy: cy, radius: radius, color: color)
    }
    public func drawLine(x1: Double, y1: Double, x2: Double, y2: Double, color: DashColor, width: Double, cap: DashLineCap) {
        guard recordDrawCall() else { return }
        base.drawLine(x1: x1, y1: y1, x2: x2, y2: y2, color: color, width: width, cap: cap)
    }
    public func drawArc(cx: Double, cy: Double, radius: Double, startDeg: Double, endDeg: Double, color: DashColor, lineWidth: Double, cap: DashLineCap) {
        guard recordDrawCall() else { return }
        base.drawArc(cx: cx, cy: cy, radius: radius, startDeg: startDeg, endDeg: endDeg, color: color, lineWidth: lineWidth, cap: cap)
    }
    public func drawPill(rect: DashRect, fill: DashColor, stroke: DashColor, radius: Double) {
        guard recordDrawCall() else { return }
        base.drawPill(rect: rect, fill: fill, stroke: stroke, radius: radius)
    }
    public func drawSolidCard(rect: DashRect, fill: DashColor, stroke: DashColor, radius: Double) {
        guard recordDrawCall() else { return }
        base.drawSolidCard(rect: rect, fill: fill, stroke: stroke, radius: radius)
    }
    public func drawGlassCard(rect: DashRect) {
        guard recordDrawCall() else { return }
        base.drawGlassCard(rect: rect)
    }
    public func fillLinearGradient(rect: DashRect, x1: Double, y1: Double, x2: Double, y2: Double, colors: [DashColor], locations: [Double]?) {
        guard recordDrawCall() else { return }
        base.fillLinearGradient(rect: rect, x1: x1, y1: y1, x2: x2, y2: y2, colors: colors, locations: locations)
    }
    public func drawRadialGlow(cx: Double, cy: Double, radius: Double, innerColor: DashColor, outerColor: DashColor) {
        guard recordDrawCall() else { return }
        base.drawRadialGlow(cx: cx, cy: cy, radius: radius, innerColor: innerColor, outerColor: outerColor)
    }
    public func drawRadialGradient(cx: Double, cy: Double, radius: Double, colors: [DashColor], locations: [Double]) {
        guard recordDrawCall() else { return }
        base.drawRadialGradient(cx: cx, cy: cy, radius: radius, colors: colors, locations: locations)
    }
    public func drawText(
        text: String, x: Double, y: Double, size: Double, weight: DashFontWeight, color: DashColor,
        align: DashTextAlign, monoDigits: Bool, glowColor: DashColor?, skew: Double, kern: Double,
        strokeColor: DashColor?, strokeWidthPercent: Double
    ) {
        guard recordDrawCall() else { return }
        base.drawText(
            text: text, x: x, y: y, size: size, weight: weight, color: color, align: align,
            monoDigits: monoDigits, glowColor: glowColor, skew: skew, kern: kern,
            strokeColor: strokeColor, strokeWidthPercent: strokeWidthPercent
        )
    }
    public func drawGradientText(
        text: String, x: Double, y: Double, size: Double, colors: [DashColor], glowColor: DashColor,
        skew: Double, align: DashTextAlign, kern: Double, horizontal: Bool
    ) {
        guard recordDrawCall() else { return }
        base.drawGradientText(
            text: text, x: x, y: y, size: size, colors: colors, glowColor: glowColor,
            skew: skew, align: align, kern: kern, horizontal: horizontal
        )
    }
    public func drawImage(
        name: String, cx: Double, cy: Double, width: Double, height: Double,
        anchorX: Double, anchorY: Double, rotationDeg: Double,
        scaleX: Double, scaleY: Double, alpha: Double, additive: Bool
    ) {
        guard recordDrawCall() else { return }
        let scopedName: String
        if let cached = preResolvedSpriteNames[name] {
            scopedName = cached
        } else if name == DashSpriteCache.navMapBackdropKey || installId.isEmpty {
            scopedName = name
        } else {
            scopedName = "__hot__/\(installId)/\(name)"
        }
        base.drawImage(
            name: scopedName, cx: cx, cy: cy, width: width, height: height,
            anchorX: anchorX, anchorY: anchorY, rotationDeg: rotationDeg,
            scaleX: scaleX, scaleY: scaleY, alpha: alpha, additive: additive
        )
    }
    public func drawCustomWallpaper(rect: DashRect) {
        guard recordDrawCall() else { return }
        base.drawCustomWallpaper(rect: rect)
    }
    public func tryDrawCachedPowerBar(
        rect: DashRect,
        segments: Int,
        reading: CanvasPowerReading,
        dark: Bool,
        regenShare: Double,
        skew: Double
    ) -> Bool {
        if drawCallCount >= maxDrawCalls {
            hitDrawLimit = true
            return true
        }
        let handled = base.tryDrawCachedPowerBar(
            rect: rect, segments: segments, reading: reading,
            dark: dark, regenShare: regenShare, skew: skew
        )
        if handled {
            _ = recordDrawCall()
        }
        return handled
    }
    public func tryDrawCachedChromeBezel(
        cx: Double,
        cy: Double,
        radius: Double,
        outerWidth: Double,
        withTopBloom: Bool,
        alpha: Double
    ) -> Bool {
        if drawCallCount >= maxDrawCalls {
            hitDrawLimit = true
            return true
        }
        let handled = base.tryDrawCachedChromeBezel(
            cx: cx, cy: cy, radius: radius,
            outerWidth: outerWidth, withTopBloom: withTopBloom, alpha: alpha
        )
        if handled {
            _ = recordDrawCall()
        }
        return handled
    }
}

/// Sandboxed FluxVM bytecode runtime with instruction fuel, monotonic deadline, call-depth cap,
/// array cap, canvas save-depth unwinding, and fail-safe riding HUD rendering.
public enum FluxRuntime {
    public static let moduleInitInstructionLimit: Int = 120_000_000
    public static let moduleInitTimeoutSeconds: Double = 15.0
    public static let frameInstructionLimit: Int = 600_000
    public static let frameTimeoutSeconds: Double = 0.25
    public static let maxCallDepth: Int = 32
    public static let maxDrawCallsPerFrame: Int = 8_192
    public static let maxArrayElements: Int = 131_072

    public static func instantiate(
        program: FluxProgram,
        instructionLimit: Int = moduleInitInstructionLimit,
        timeoutSeconds: Double = moduleInitTimeoutSeconds
    ) throws -> FluxModuleInstance {
        let constValues = program.bytecode.constants.map { $0.toFluxValue() }
        let lookup = program.structs.map { st -> [String: Int] in
            var m: [String: Int] = [:]
            m.reserveCapacity(st.fieldNames.count)
            for (i, n) in st.fieldNames.enumerated() { m[n] = i }
            return m
        }
        let buffers = FluxVMScratchBuffers()
        let initialGlobals = [FluxValue](repeating: .null, count: program.globalCount)
        let vm = FluxBytecodeVM(
            program: program,
            constValues: constValues,
            globals: initialGlobals,
            structFieldLookup: lookup,
            buffers: buffers,
            instructionLimit: instructionLimit,
            timeoutSeconds: timeoutSeconds,
            phase: "主题初始化"
        )
        _ = try vm.run(funcId: -1, args: [])
        return FluxModuleInstance(
            program: program,
            globals: vm.globals,
            constValues: constValues,
            structFieldLookup: lookup,
            vmBuffers: buffers
        )
    }

    /// Executes the theme's main entry point inside the sandbox.
    /// On runtime fault, unwinds canvas save state, renders a clean fail-safe digital speed HUD,
    /// and returns the caught `FluxVMError` (never throws/crashes the video casting thread).
    @discardableResult
    public static func renderTheme(
        instance: FluxModuleInstance,
        installId: String,
        canvas: DashCanvas,
        powerFX: CanvasPowerFXState,
        reactiveFX: ReactiveThemeState,
        snapshot: CanvasTelemetrySnapshot,
        overrideScreen: CanvasScreenProfile? = nil,
        instructionLimit: Int = frameInstructionLimit
    ) -> FluxVMError? {
        let err: FluxVMError? = instance.withExecutionLock {
            let scopedNames = instance.scopedSpriteNamesLocked(for: installId)
            let scoped = ScopedHotDashCanvas(
                base: canvas,
                installId: installId,
                overrideScreen: overrideScreen,
                preResolvedSpriteNames: scopedNames
            )
            defer { scoped.unwindRemainingSaves() }

            let vm = FluxBytecodeVM(
                program: instance.program,
                constValues: instance.constValues,
                globals: instance.globals,
                structFieldLookup: instance.structFieldLookup,
                buffers: instance.vmBuffers,
                instructionLimit: instructionLimit,
                timeoutSeconds: frameTimeoutSeconds,
                phase: "主题绘制"
            )
            do {
                _ = try vm.run(
                    funcId: instance.program.entryFunctionId,
                    args: [
                        .hostObj(.canvas(scoped)),
                        .hostObj(.powerFXState(powerFX)),
                        .hostObj(.reactiveState(reactiveFX)),
                        .boxedTelemetry(snapshot)
                    ]
                )
                if scoped.hitDrawLimit {
                    throw FluxVMError.drawCallLimitExceeded(limit: maxDrawCallsPerFrame)
                }
                return nil
            } catch let vmErr as FluxVMError {
                return vmErr
            } catch {
                return FluxVMError.runtimeError(line: 0, message: error.localizedDescription)
            }
        }

        if let err {
            drawFailSafeSpeedHUD(canvas: canvas, snapshot: snapshot, errorSummary: err.localizedDescription)
            return err
        }
        return nil
    }

    /// Executes the theme's optional `staticEntry` to pre-render a static backdrop layer once per
    /// layout/wallpaper/appearance signature. Supports 1 `(canvas)`, 2 `(canvas, s)`, or
    /// 4 `(canvas, powerFX, reactiveFX, s)` parameter signatures.
    @discardableResult
    public static func renderStaticTheme(
        instance: FluxModuleInstance,
        installId: String,
        canvas: DashCanvas,
        powerFX: CanvasPowerFXState,
        reactiveFX: ReactiveThemeState,
        snapshot: CanvasTelemetrySnapshot,
        overrideScreen: CanvasScreenProfile? = nil,
        instructionLimit: Int = frameInstructionLimit
    ) -> FluxVMError? {
        guard let staticId = instance.program.staticEntryFunctionId,
              staticId >= 0,
              staticId < instance.program.bytecode.functions.count else {
            return nil
        }
        let paramCount = instance.program.bytecode.functions[staticId].paramCount
        return instance.withExecutionLock {
            let scopedNames = instance.scopedSpriteNamesLocked(for: installId)
            let scoped = ScopedHotDashCanvas(
                base: canvas,
                installId: installId,
                overrideScreen: overrideScreen,
                preResolvedSpriteNames: scopedNames
            )
            defer { scoped.unwindRemainingSaves() }

            let args: [FluxValue]
            switch paramCount {
            case 1:
                args = [.hostObj(.canvas(scoped))]
            case 2:
                args = [.hostObj(.canvas(scoped)), .boxedTelemetry(snapshot)]
            default:
                args = [
                    .hostObj(.canvas(scoped)),
                    .hostObj(.powerFXState(powerFX)),
                    .hostObj(.reactiveState(reactiveFX)),
                    .boxedTelemetry(snapshot)
                ]
            }

            let vm = FluxBytecodeVM(
                program: instance.program,
                constValues: instance.constValues,
                globals: instance.globals,
                structFieldLookup: instance.structFieldLookup,
                buffers: instance.vmBuffers,
                instructionLimit: instructionLimit,
                timeoutSeconds: frameTimeoutSeconds,
                phase: "静态底图绘制"
            )
            do {
                _ = try vm.run(funcId: staticId, args: args)
                if scoped.hitDrawLimit {
                    throw FluxVMError.drawCallLimitExceeded(limit: maxDrawCallsPerFrame)
                }
                return nil
            } catch let vmErr as FluxVMError {
                return vmErr
            } catch {
                return FluxVMError.runtimeError(line: 0, message: error.localizedDescription)
            }
        }
    }

    /// Executes the theme's optional custom boost/overdrive overlay entry inside the sandbox.
    @discardableResult
    public static func renderBoost(
        instance: FluxModuleInstance,
        installId: String,
        canvas: DashCanvas,
        ctx: BoostEffectContext,
        overrideScreen: CanvasScreenProfile? = nil,
        instructionLimit: Int = frameInstructionLimit
    ) -> FluxVMError? {
        guard let boostId = instance.program.boostFunctionId else { return nil }
        return instance.withExecutionLock {
            let scopedNames = instance.scopedSpriteNamesLocked(for: installId)
            let scoped = ScopedHotDashCanvas(
                base: canvas,
                installId: installId,
                overrideScreen: overrideScreen,
                preResolvedSpriteNames: scopedNames
            )
            defer { scoped.unwindRemainingSaves() }

            let vm = FluxBytecodeVM(
                program: instance.program,
                constValues: instance.constValues,
                globals: instance.globals,
                structFieldLookup: instance.structFieldLookup,
                buffers: instance.vmBuffers,
                instructionLimit: instructionLimit,
                timeoutSeconds: frameTimeoutSeconds,
                phase: "增压特效绘制"
            )
            do {
                _ = try vm.run(
                    funcId: boostId,
                    args: [
                        .hostObj(.canvas(scoped)),
                        .boxedBoostEffectContext(ctx)
                    ]
                )
                if scoped.hitDrawLimit {
                    throw FluxVMError.drawCallLimitExceeded(limit: maxDrawCallsPerFrame)
                }
                return nil
            } catch let vmErr as FluxVMError {
                return vmErr
            } catch {
                return FluxVMError.runtimeError(line: 0, message: error.localizedDescription)
            }
        }
    }

    /// Minimal, high-legibility fail-safe riding HUD rendered when a third-party hot theme faults mid-frame.
    public static func drawFailSafeSpeedHUD(canvas: DashCanvas, snapshot: CanvasTelemetrySnapshot, errorSummary: String) {
        let sp = canvas.screen
        let m = computeScaleMetrics(screen: sp)
        canvas.fillRect(rect: DashRect(x: 0, y: 0, width: sp.width, height: sp.height), color: rgba(0, 0, 0))
        canvas.save()
        canvas.clipOutKeepouts()
        let speedText = dashboardSpeedText(snapshot)
        let cx = sp.width * 0.44
        let cy = sp.topInset + (sp.height - sp.topInset) * 0.48
        canvas.drawText(
            text: speedText,
            x: cx,
            y: cy - mHy(m, 14.0),
            size: mSp(m, 118.0),
            weight: .heavy,
            color: rgba(245, 248, 255),
            align: .center,
            monoDigits: true
        )
        canvas.drawText(
            text: "km/h",
            x: cx,
            y: cy + mHy(m, 48.0),
            size: mSp(m, 16.0),
            weight: .bold,
            color: rgba(56, 189, 248),
            align: .center
        )
        canvas.drawText(
            text: truncateLabel("热加载安全降级: \(errorSummary)", 34),
            x: sp.leftInset + mWx(m, 14.0),
            y: sp.height - sp.bottomInset - mHy(m, 22.0),
            size: mSp(m, 12.0),
            weight: .semibold,
            color: rgba(251, 191, 36),
            align: .left
        )
        canvas.restore()
    }
}
