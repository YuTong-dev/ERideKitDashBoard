import ERideRendering
import Foundation

// MARK: - Flat Linear Bytecode Representation (Codable `.fluxbc` v3)

/// Immutable constant pool value serialized inside `FluxBytecodeModule`.
public enum FluxConst: Codable, Equatable, Sendable {
    case null
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)
    case hostEnum(typeName: String, caseName: String)
    case userEnum(enumTypeId: Int, caseIndex: Int)
    case rect(x: Double, y: Double, width: Double, height: Double)

    public func toFluxValue() -> FluxValue {
        switch self {
        case .null:
            return .null
        case .bool(let b):
            return .bool(b)
        case .int(let i):
            return .int(i)
        case .double(let d):
            return .double(d)
        case .string(let s):
            return .string(s)
        case .hostEnum(let tn, let cn):
            return .hostEnum(tn, cn)
        case .userEnum(let tid, let cIdx):
            return .userEnum(tid, cIdx)
        case .rect(let x, let y, let w, let h):
            return .rect(DashRect(x: x, y: y, width: w, height: h))
        }
    }
}

/// Flat stack-machine instruction set executed iteratively by `FluxBytecodeVM` (O(1) host stack depth).
public enum FluxOp: Codable, Equatable, Sendable {
    // Constants, locals, globals & stack manipulation
    case loadConst(Int)
    case loadNull
    case loadLocal(Int)
    case storeLocal(Int)
    case storeLocalCopy(Int)
    case loadGlobal(Int)
    case storeGlobalCopy(Int)
    case compoundAssignLocal(slot: Int, op: FluxAssignOp)
    case compoundAssignGlobal(slot: Int, op: FluxAssignOp)
    case pop

    // Unary, arithmetic, comparison & bitwise ops
    case unaryNeg
    case unaryNot
    case add
    case sub
    case mul
    case div
    case mod
    case eq
    case notEq
    case lt
    case ltEq
    case gt
    case gtEq
    case bitAnd
    case bitOr
    case bitXor
    case shl
    case shr
    case assertBool

    // Flat control flow (absolute target indices inside `FluxBytecodeFunction.code`)
    case jump(Int)
    case jumpIfNotTrue(Int)
    case jumpIfTrue(Int)
    case jumpIfFalseKeepBool(Int)
    case jumpIfTrueKeepBool(Int)
    case jumpIfNotNilKeep(Int)
    case jumpIfNilOrBindLocal(slot: Int, target: Int)
    case forRangeInit(iterSlot: Int, upperSlot: Int, inclusive: Bool, exitTarget: Int)
    case forRangeStep(iterSlot: Int, upperSlot: Int, bodyTarget: Int)
    case forEachInit(seqSlot: Int, idxSlot: Int, exitTarget: Int)
    case forEachLoad(seqSlot: Int, idxSlot: Int, varSlot: Int)
    case forEachStep(seqSlot: Int, idxSlot: Int, bodyTarget: Int)

    // Aggregates, strings & member access
    case makeArray(count: Int)
    case stringInterp(count: Int)
    case getIndex
    case setIndex(op: FluxAssignOp)
    case makeStruct(typeId: Int, argCount: Int)
    case getField(nameId: Int, fieldIndex: Int?, optional: Bool)
    case setField(nameId: Int, fieldIndex: Int?, op: FluxAssignOp)
    case arrayAppendLocal(slot: Int)
    case arrayAppendGlobal(slot: Int)
    case arrayAppendExpr
    case contains
    case rectInsetBy

    // Calls & return
    case callUser(funcId: Int, argCount: Int)
    case callHostFunc(funcId: FluxHostFunc, argCount: Int)
    case callCanvas(method: FluxCanvasMethod, argCount: Int)
    case callPath(method: FluxPathMethod, argCount: Int)
    case ret
}

/// Compiled flat bytecode for a single user function, computed property getter, or global initializer.
public struct FluxBytecodeFunction: Codable, Equatable, Sendable {
    public let name: String
    public let paramCount: Int
    public let localCount: Int
    public let code: [FluxOp]
    public let lines: [Int]

    public init(name: String, paramCount: Int, localCount: Int, code: [FluxOp], lines: [Int]) {
        self.name = name
        self.paramCount = paramCount
        self.localCount = localCount
        self.code = code
        self.lines = lines
    }
}

/// Self-contained flat bytecode module stored inside `FluxProgram`.
public struct FluxBytecodeModule: Codable, Equatable, Sendable {
    public let constants: [FluxConst]
    public let names: [String]
    public let literalSpriteNames: [String]
    public let initGlobals: FluxBytecodeFunction
    public let functions: [FluxBytecodeFunction]
    public let usesDynamicClockOrMutableState: Bool

    public init(
        constants: [FluxConst],
        names: [String],
        literalSpriteNames: [String],
        initGlobals: FluxBytecodeFunction,
        functions: [FluxBytecodeFunction],
        usesDynamicClockOrMutableState: Bool = false
    ) {
        self.constants = constants
        self.names = names
        self.literalSpriteNames = literalSpriteNames
        self.initGlobals = initGlobals
        self.functions = functions
        self.usesDynamicClockOrMutableState = usesDynamicClockOrMutableState
    }
}

// MARK: - Bytecode Lowering Compiler (AST Resolved IR -> Flat Linear Bytecode)

public enum FluxBytecodeCompiler {
    public static func compile(
        globals: [FluxCompiledGlobal],
        functions: [FluxCompiledFunc]
    ) -> FluxBytecodeModule {
        let state = ModuleEmitState()
        let initFn = state.compileGlobalsInit(globals)
        var bcFuncs: [FluxBytecodeFunction] = []
        bcFuncs.reserveCapacity(functions.count)
        for fn in functions {
            bcFuncs.append(state.compileFunction(fn))
        }
        if !state.usesDynamicClockOrMutableState &&
           analyzeAliasedMutableState(functions: functions) {
            state.usesDynamicClockOrMutableState = true
        }
        return FluxBytecodeModule(
            constants: state.constants,
            names: state.names,
            literalSpriteNames: state.literalSpriteNames,
            initGlobals: initFn,
            functions: bcFuncs,
            usesDynamicClockOrMutableState: state.usesDynamicClockOrMutableState
        )
    }

    /// Writable host-state fields on `ReactiveThemeState`, `CanvasPowerFXState`, and
    /// `BoostOverlayFXState` (`FluxHostBindings.setHostProperty`). Mutating any of these
    /// persists state across frames and therefore disables whole-frame pixel-buffer reuse.
    private static let mutableHostFieldNames: Set<String> = [
        "navMix", "powerMix", "bleMix", "batteryMix", "tireMix", "gearMix", "nitroMix", "boostMix",
        "wallpaperRideMix", "wallpaperRideTarget",
        "gearShiftDirection", "gearShiftElapsedSec", "gearShiftProgress", "gearShiftPulse",
        "speedFrac", "loadOutFrac", "loadRegenFrac", "loadHoldFrac", "scaleKW", "redlineGlow",
        "batFrac", "deltaSpeedFrac", "headingSmooth", "gPeak", "gPeakStamp",
        "ambientPhase", "warpPhase", "starPhase", "railPulsePhase", "lastHeading", "rollOffset", "warpSurge",
        "lastValidPowerWatts",
        "powerDialWattsSmooth", "powerDialGSmooth", "powerDialNeedleFrac", "powerDialShiftReset",
        "powerDialGearHoldSec", "powerDialRegenActive", "virtualPowerGear",
        "rheoActiveTier", "rheoPeakHoldSec", "rheoW1", "rheoW2", "rheoW3", "rheoSliderPos",
        "strobeMix", "edgeSteadyMix", "shuttleMix", "takeoverMix", "entryElapsed", "effectTime",
        "ignitionFlash", "shuttlePhase", "strobePhase", "smoothedIntensity",
        "holdWatts", "holdStamp", "lastPeakWatts", "lastPeakRegenWatts"
    ]

    /// Iterative (O(1) Swift stack depth) taint and parameter-mutation analysis across all non-init
    /// functions so local aliases (`let r = globalBox; r.x += 1`), helper-function mutations
    /// (`step(globalBox)`), and direct host-state writes (`reactiveFX.rollOffset = ...`) disable
    /// whole-frame reuse without false-positiving pure telemetry themes.
    private static func analyzeAliasedMutableState(functions: [FluxCompiledFunc]) -> Bool {
        let fnCount = functions.count
        guard fnCount > 0 else { return false }

        var funcReturnsGlobal = [Bool](repeating: false, count: fnCount)
        var funcReturnsParams = [Set<Int>](repeating: [], count: fnCount)
        var mutatedParams = [Set<Int>](repeating: [], count: fnCount)
        var paramFlowEdges: [(caller: Int, callerParam: Int, callee: Int, calleeParam: Int)] = []
        var globalPassedToCallee: [(callee: Int, calleeParam: Int)] = []

        func exprOrigins(
            _ root: FluxResolvedExpr,
            globalTainted: Set<Int>,
            paramOrigins: [Int: Set<Int>]
        ) -> (isGlobal: Bool, params: Set<Int>) {
            var isGlobal = false
            var params: Set<Int> = []
            var work: [FluxResolvedExpr] = [root]
            while let cur = work.popLast() {
                switch cur {
                case .loadGlobal:
                    isGlobal = true
                case .loadLocal(let slot):
                    if globalTainted.contains(slot) {
                        isGlobal = true
                    }
                    if let ps = paramOrigins[slot] {
                        params.formUnion(ps)
                    }
                case .getField(let recv, _, _, _, _):
                    work.append(recv)
                case .getIndex(let recv, _, _):
                    work.append(recv)
                case .arrayLit(let items):
                    for it in items { work.append(it) }
                case .constructStruct(_, let fieldArgs, _):
                    for a in fieldArgs { work.append(a) }
                case .ternary(_, let t, let e):
                    work.append(t)
                    work.append(e)
                case .binary(.nilCoalesce, let lhs, let rhs, _):
                    work.append(lhs)
                    work.append(rhs)
                case .callUserFunc(let calleeId, let args, _):
                    if calleeId >= 0 && calleeId < fnCount {
                        if funcReturnsGlobal[calleeId] {
                            isGlobal = true
                        }
                        for retParamIdx in funcReturnsParams[calleeId] where retParamIdx >= 0 && retParamIdx < args.count {
                            work.append(args[retParamIdx])
                        }
                    }
                default:
                    break
                }
            }
            return (isGlobal, params)
        }

        // Fixed-point over function return taint (converges in 1 pass when no function returns a global box or alias param).
        let maxOuterPasses = min(fnCount + 1, 8)
        for _ in 0..<maxOuterPasses {
            let prevReturnsGlobal = funcReturnsGlobal
            let prevReturnsParams = funcReturnsParams
            paramFlowEdges.removeAll(keepingCapacity: true)
            globalPassedToCallee.removeAll(keepingCapacity: true)

            for fIdx in 0..<fnCount {
                let fn = functions[fIdx]
                var globalTainted: Set<Int> = []
                var paramOrigins: [Int: Set<Int>] = [:]
                for p in 0..<fn.paramCount {
                    paramOrigins[p] = [p]
                }

                // Local fixed-point for loop-carried re-aliasing inside this function.
                let maxLocalPasses = min(max(2, fn.localCount + 1), 8)
                for _ in 0..<maxLocalPasses {
                    let prevGlobalCount = globalTainted.count
                    let prevParamOriginTotal = paramOrigins.values.reduce(0) { $0 + $1.count }

                    var stmtStack: [FluxResolvedStmt] = Array(fn.body.reversed())
                    var exprStack: [FluxResolvedExpr] = []

                    while let stmt = stmtStack.popLast() {
                        switch stmt {
                        case .initLocal(let slot, let expr):
                            let o = exprOrigins(expr, globalTainted: globalTainted, paramOrigins: paramOrigins)
                            if o.isGlobal { globalTainted.insert(slot) }
                            if !o.params.isEmpty { paramOrigins[slot, default: []].formUnion(o.params) }
                            exprStack.append(expr)

                        case .assignLocal(let slot, _, let expr, _):
                            let o = exprOrigins(expr, globalTainted: globalTainted, paramOrigins: paramOrigins)
                            if o.isGlobal { globalTainted.insert(slot) }
                            if !o.params.isEmpty { paramOrigins[slot, default: []].formUnion(o.params) }
                            exprStack.append(expr)

                        case .assignGlobal:
                            return true

                        case .assignField(let recv, let memberName, _, _, let expr, _):
                            if mutableHostFieldNames.contains(memberName) {
                                return true
                            }
                            let o = exprOrigins(recv, globalTainted: globalTainted, paramOrigins: paramOrigins)
                            if o.isGlobal { return true }
                            mutatedParams[fIdx].formUnion(o.params)
                            exprStack.append(recv)
                            exprStack.append(expr)

                        case .assignIndex(let recv, let idx, _, let expr, _):
                            let o = exprOrigins(recv, globalTainted: globalTainted, paramOrigins: paramOrigins)
                            if o.isGlobal { return true }
                            mutatedParams[fIdx].formUnion(o.params)
                            exprStack.append(recv)
                            exprStack.append(idx)
                            exprStack.append(expr)

                        case .exprStmt(let expr):
                            exprStack.append(expr)

                        case .ifStmt(let conds, let thenBody, let elseBody):
                            for c in conds {
                                if let slot = c.localSlot {
                                    let o = exprOrigins(c.expr, globalTainted: globalTainted, paramOrigins: paramOrigins)
                                    if o.isGlobal { globalTainted.insert(slot) }
                                    if !o.params.isEmpty { paramOrigins[slot, default: []].formUnion(o.params) }
                                }
                                exprStack.append(c.expr)
                            }
                            if let elseBody {
                                for s in elseBody.reversed() { stmtStack.append(s) }
                            }
                            for s in thenBody.reversed() { stmtStack.append(s) }

                        case .guardStmt(let conds, let elseBody):
                            for c in conds {
                                if let slot = c.localSlot {
                                    let o = exprOrigins(c.expr, globalTainted: globalTainted, paramOrigins: paramOrigins)
                                    if o.isGlobal { globalTainted.insert(slot) }
                                    if !o.params.isEmpty { paramOrigins[slot, default: []].formUnion(o.params) }
                                }
                                exprStack.append(c.expr)
                            }
                            for s in elseBody.reversed() { stmtStack.append(s) }

                        case .switchStmt(let subject, let cases):
                            exprStack.append(subject)
                            for c in cases.reversed() {
                                for pat in c.patterns { exprStack.append(pat) }
                                for s in c.body.reversed() { stmtStack.append(s) }
                            }

                        case .forRange(_, let start, let end, _, let body, _):
                            exprStack.append(start)
                            exprStack.append(end)
                            for s in body.reversed() { stmtStack.append(s) }

                        case .forEach(let varSlot, let iter, let body, _):
                            let o = exprOrigins(iter, globalTainted: globalTainted, paramOrigins: paramOrigins)
                            if o.isGlobal { globalTainted.insert(varSlot) }
                            if !o.params.isEmpty { paramOrigins[varSlot, default: []].formUnion(o.params) }
                            exprStack.append(iter)
                            for s in body.reversed() { stmtStack.append(s) }

                        case .whileStmt(let cond, let body):
                            exprStack.append(cond)
                            for s in body.reversed() { stmtStack.append(s) }

                        case .breakStmt, .continueStmt:
                            break

                        case .returnStmt(let expr):
                            if let expr {
                                let o = exprOrigins(expr, globalTainted: globalTainted, paramOrigins: paramOrigins)
                                if o.isGlobal { funcReturnsGlobal[fIdx] = true }
                                if !o.params.isEmpty { funcReturnsParams[fIdx].formUnion(o.params) }
                                exprStack.append(expr)
                            }
                        }

                        while let curExpr = exprStack.popLast() {
                            switch curExpr {
                            case .nilLit, .boolLit, .intLit, .doubleLit, .stringLit,
                                 .hostEnum, .userEnum, .hostConst, .dialectRect,
                                 .loadLocal, .loadGlobal:
                                break
                            case .stringInterp(let parts):
                                for p in parts { exprStack.append(p) }
                            case .arrayLit(let items):
                                for it in items { exprStack.append(it) }
                            case .unary(_, let inner, _):
                                exprStack.append(inner)
                            case .binary(_, let lhs, let rhs, _):
                                exprStack.append(lhs)
                                exprStack.append(rhs)
                            case .ternary(let cond, let t, let e):
                                exprStack.append(cond)
                                exprStack.append(t)
                                exprStack.append(e)
                            case .callUserFunc(let calleeId, let args, _):
                                for (argIdx, arg) in args.enumerated() {
                                    let o = exprOrigins(arg, globalTainted: globalTainted, paramOrigins: paramOrigins)
                                    if o.isGlobal {
                                        globalPassedToCallee.append((calleeId, argIdx))
                                    }
                                    for cp in o.params {
                                        paramFlowEdges.append((fIdx, cp, calleeId, argIdx))
                                    }
                                    exprStack.append(arg)
                                }
                            case .constructStruct(_, let fieldArgs, _):
                                for a in fieldArgs { exprStack.append(a) }
                            case .callHostFunc(_, let args, _):
                                for a in args { exprStack.append(a) }
                            case .callCanvasMethod(let recv, _, let args, _):
                                exprStack.append(recv)
                                for a in args { exprStack.append(a) }
                            case .callPathMethod(let recv, _, let args, _):
                                exprStack.append(recv)
                                for a in args { exprStack.append(a) }
                            case .callRectInsetBy(let recv, let dx, let dy, _):
                                exprStack.append(recv)
                                exprStack.append(dx)
                                exprStack.append(dy)
                            case .callArrayAppend(let slot, let isGlobal, let value, _):
                                if isGlobal || globalTainted.contains(slot) {
                                    return true
                                }
                                if let ps = paramOrigins[slot] {
                                    mutatedParams[fIdx].formUnion(ps)
                                }
                                exprStack.append(value)
                            case .callArrayAppendExpr(let recv, let value, _):
                                let o = exprOrigins(recv, globalTainted: globalTainted, paramOrigins: paramOrigins)
                                if o.isGlobal { return true }
                                mutatedParams[fIdx].formUnion(o.params)
                                exprStack.append(recv)
                                exprStack.append(value)
                            case .callContains(let recv, let value, _):
                                exprStack.append(recv)
                                exprStack.append(value)
                            case .getField(let recv, _, _, _, _):
                                exprStack.append(recv)
                            case .getIndex(let recv, let idx, _):
                                exprStack.append(recv)
                                exprStack.append(idx)
                            }
                        }
                    }

                    let newParamOriginTotal = paramOrigins.values.reduce(0) { $0 + $1.count }
                    if globalTainted.count == prevGlobalCount && newParamOriginTotal == prevParamOriginTotal {
                        break
                    }
                }
            }

            if funcReturnsGlobal == prevReturnsGlobal && funcReturnsParams == prevReturnsParams {
                break
            }
        }

        // Propagate parameter mutations backwards across user-function call graph.
        var changed = true
        while changed {
            changed = false
            for edge in paramFlowEdges {
                guard edge.callee >= 0 && edge.callee < fnCount else { continue }
                if mutatedParams[edge.callee].contains(edge.calleeParam) {
                    if mutatedParams[edge.caller].insert(edge.callerParam).inserted {
                        changed = true
                    }
                }
            }
        }

        for item in globalPassedToCallee {
            guard item.callee >= 0 && item.callee < fnCount else { continue }
            if mutatedParams[item.callee].contains(item.calleeParam) {
                return true
            }
        }
        return false
    }

    private enum ConstKey: Hashable {
        case null
        case bool(Bool)
        case int(Int)
        case double(UInt64)
        case string(String)
        case hostEnum(String, String)
        case userEnum(Int, Int)
        case rect(UInt64, UInt64, UInt64, UInt64)
    }

    private final class ModuleEmitState {
        var constants: [FluxConst] = []
        private var constIndex: [ConstKey: Int] = [:]

        var names: [String] = []
        private var nameIndex: [String: Int] = [:]

        var literalSpriteNames: [String] = []
        private var literalSpriteSet: Set<String> = []

        var usesDynamicClockOrMutableState: Bool = false

        func internConst(_ c: FluxConst) -> Int {
            let key: ConstKey
            switch c {
            case .null: key = .null
            case .bool(let b): key = .bool(b)
            case .int(let i): key = .int(i)
            case .double(let d): key = .double(d.bitPattern)
            case .string(let s): key = .string(s)
            case .hostEnum(let tn, let cn): key = .hostEnum(tn, cn)
            case .userEnum(let tid, let cIdx): key = .userEnum(tid, cIdx)
            case .rect(let x, let y, let w, let h):
                key = .rect(x.bitPattern, y.bitPattern, w.bitPattern, h.bitPattern)
            }
            if let existing = constIndex[key] {
                return existing
            }
            let id = constants.count
            constants.append(c)
            constIndex[key] = id
            return id
        }

        func internName(_ name: String) -> Int {
            if let existing = nameIndex[name] {
                return existing
            }
            let id = names.count
            names.append(name)
            nameIndex[name] = id
            return id
        }

        func recordLiteralSprite(_ name: String) {
            if literalSpriteSet.insert(name).inserted {
                literalSpriteNames.append(name)
            }
        }

        func compileGlobalsInit(_ globals: [FluxCompiledGlobal]) -> FluxBytecodeFunction {
            let emitter = FuncEmitter(
                module: self,
                name: "$initGlobals",
                paramCount: 0,
                initialLocalCount: 0,
                isGlobalsInit: true
            )
            for g in globals {
                if let initExpr = g.initExpr {
                    emitter.emitExpr(initExpr, defaultLine: 0)
                    emitter.emit(.storeGlobalCopy(g.slot), line: 0)
                }
            }
            emitter.emit(.loadNull, line: 0)
            emitter.emit(.ret, line: 0)
            return emitter.build()
        }

        func compileFunction(_ fn: FluxCompiledFunc) -> FluxBytecodeFunction {
            let emitter = FuncEmitter(
                module: self,
                name: fn.name,
                paramCount: fn.paramCount,
                initialLocalCount: fn.localCount,
                isGlobalsInit: false
            )
            emitter.emitBlock(fn.body)
            emitter.emit(.loadNull, line: 0)
            emitter.emit(.ret, line: 0)
            return emitter.build()
        }
    }

    private final class FuncEmitter {
        let module: ModuleEmitState
        let name: String
        let paramCount: Int
        let isGlobalsInit: Bool
        var localCount: Int
        var code: [FluxOp] = []
        var lines: [Int] = []

        private var breakPatches: [[Int]] = []
        private var continuePatches: [[Int]] = []

        init(
            module: ModuleEmitState,
            name: String,
            paramCount: Int,
            initialLocalCount: Int,
            isGlobalsInit: Bool
        ) {
            self.module = module
            self.name = name
            self.paramCount = paramCount
            self.isGlobalsInit = isGlobalsInit
            self.localCount = max(paramCount, initialLocalCount)
        }

        func allocTempLocal() -> Int {
            let slot = localCount
            localCount += 1
            return slot
        }

        private func referencesGlobalRoot(_ expr: FluxResolvedExpr) -> Bool {
            var work: [FluxResolvedExpr] = [expr]
            while let cur = work.popLast() {
                switch cur {
                case .loadGlobal:
                    return true
                case .getField(let receiver, _, _, _, _):
                    work.append(receiver)
                case .getIndex(let receiver, _, _):
                    work.append(receiver)
                case .ternary(_, let thenExpr, let elseExpr):
                    work.append(thenExpr)
                    work.append(elseExpr)
                case .binary(.nilCoalesce, let lhs, let rhs, _):
                    work.append(lhs)
                    work.append(rhs)
                default:
                    break
                }
            }
            return false
        }

        @discardableResult
        func emit(_ op: FluxOp, line: Int) -> Int {
            if !isGlobalsInit && !module.usesDynamicClockOrMutableState {
                switch op {
                case .callHostFunc(.snapshotClockSec, _),
                     .storeGlobalCopy,
                     .compoundAssignGlobal,
                     .arrayAppendGlobal:
                    module.usesDynamicClockOrMutableState = true
                case .getField(let nameId, _, _):
                    if nameId >= 0 && nameId < module.names.count {
                        switch module.names[nameId] {
                        case "renderUptime", "timestamp", "now", "dt", "lastStamp",
                             "ambientPhase", "warpPhase", "starPhase", "railPulsePhase",
                             "effectTime", "shuttlePhase", "strobePhase":
                            module.usesDynamicClockOrMutableState = true
                        default:
                            break
                        }
                    }
                default:
                    break
                }
            }
            let idx = code.count
            code.append(op)
            lines.append(line)
            return idx
        }

        func patchJump(at index: Int, target: Int) {
            switch code[index] {
            case .jump:
                code[index] = .jump(target)
            case .jumpIfNotTrue:
                code[index] = .jumpIfNotTrue(target)
            case .jumpIfTrue:
                code[index] = .jumpIfTrue(target)
            case .jumpIfFalseKeepBool:
                code[index] = .jumpIfFalseKeepBool(target)
            case .jumpIfTrueKeepBool:
                code[index] = .jumpIfTrueKeepBool(target)
            case .jumpIfNotNilKeep:
                code[index] = .jumpIfNotNilKeep(target)
            case .jumpIfNilOrBindLocal(let slot, _):
                code[index] = .jumpIfNilOrBindLocal(slot: slot, target: target)
            case .forRangeInit(let iterSlot, let upperSlot, let inclusive, _):
                code[index] = .forRangeInit(iterSlot: iterSlot, upperSlot: upperSlot, inclusive: inclusive, exitTarget: target)
            case .forEachInit(let seqSlot, let idxSlot, _):
                code[index] = .forEachInit(seqSlot: seqSlot, idxSlot: idxSlot, exitTarget: target)
            default:
                break
            }
        }

        func build() -> FluxBytecodeFunction {
            FluxBytecodeFunction(
                name: name,
                paramCount: paramCount,
                localCount: localCount,
                code: code,
                lines: lines
            )
        }

        func emitBlock(_ stmts: [FluxResolvedStmt]) {
            for stmt in stmts {
                emitStmt(stmt)
            }
        }

        func emitStmt(_ stmt: FluxResolvedStmt) {
            switch stmt {
            case .initLocal(let slot, let expr):
                emitExpr(expr, defaultLine: 0)
                emit(.storeLocalCopy(slot), line: 0)

            case .assignLocal(let slot, let op, let expr, let line):
                emitExpr(expr, defaultLine: line)
                if op == .assign {
                    emit(.storeLocalCopy(slot), line: line)
                } else {
                    emit(.compoundAssignLocal(slot: slot, op: op), line: line)
                }

            case .assignGlobal(let slot, let op, let expr, let line):
                emitExpr(expr, defaultLine: line)
                if op == .assign {
                    emit(.storeGlobalCopy(slot), line: line)
                } else {
                    emit(.compoundAssignGlobal(slot: slot, op: op), line: line)
                }

            case .assignField(let recv, let memberName, let fieldIndex, let op, let expr, let line):
                if !isGlobalsInit && referencesGlobalRoot(recv) {
                    module.usesDynamicClockOrMutableState = true
                }
                emitExpr(recv, defaultLine: line)
                emitExpr(expr, defaultLine: line)
                let nameId = module.internName(memberName)
                emit(.setField(nameId: nameId, fieldIndex: fieldIndex, op: op), line: line)

            case .assignIndex(let recv, let idx, let op, let expr, let line):
                if !isGlobalsInit && referencesGlobalRoot(recv) {
                    module.usesDynamicClockOrMutableState = true
                }
                emitExpr(recv, defaultLine: line)
                emitExpr(idx, defaultLine: line)
                emitExpr(expr, defaultLine: line)
                emit(.setIndex(op: op), line: line)

            case .exprStmt(let expr):
                emitExpr(expr, defaultLine: 0)
                emit(.pop, line: 0)

            case .ifStmt(let conds, let thenBody, let elseBody):
                emitIfChain(firstConditions: conds, firstThen: thenBody, firstElse: elseBody)

            case .guardStmt(let conds, let elseBody):
                var failPatches: [Int] = []
                for c in conds {
                    emitExpr(c.expr, defaultLine: 0)
                    if let slot = c.localSlot {
                        failPatches.append(emit(.jumpIfNilOrBindLocal(slot: slot, target: -1), line: 0))
                    } else {
                        failPatches.append(emit(.jumpIfNotTrue(-1), line: 0))
                    }
                }
                let okJump = emit(.jump(-1), line: 0)
                let elseStart = code.count
                for idx in failPatches { patchJump(at: idx, target: elseStart) }
                emitBlock(elseBody)
                patchJump(at: okJump, target: code.count)

            case .switchStmt(let subject, let cases):
                let subjSlot = allocTempLocal()
                emitExpr(subject, defaultLine: 0)
                emit(.storeLocal(subjSlot), line: 0)

                breakPatches.append([])
                var endPatches: [Int] = []
                var defaultCases: [FluxResolvedSwitchCase] = []

                for c in cases {
                    if c.patterns.isEmpty {
                        defaultCases.append(c)
                        continue
                    }
                    var bodyPatches: [Int] = []
                    for pat in c.patterns {
                        emit(.loadLocal(subjSlot), line: 0)
                        emitExpr(pat, defaultLine: 0)
                        emit(.eq, line: 0)
                        bodyPatches.append(emit(.jumpIfTrue(-1), line: 0))
                    }
                    let nextCasePatch = emit(.jump(-1), line: 0)
                    let bodyStart = code.count
                    for pIdx in bodyPatches { patchJump(at: pIdx, target: bodyStart) }
                    emitBlock(c.body)
                    endPatches.append(emit(.jump(-1), line: 0))
                    patchJump(at: nextCasePatch, target: code.count)
                }

                if let defaultCase = defaultCases.first {
                    emitBlock(defaultCase.body)
                }

                let switchEnd = code.count
                for idx in endPatches { patchJump(at: idx, target: switchEnd) }
                if let breaks = breakPatches.popLast() {
                    for idx in breaks { patchJump(at: idx, target: switchEnd) }
                }
                emit(.loadNull, line: 0)
                emit(.storeLocal(subjSlot), line: 0)

            case .forRange(let varSlot, let startExpr, let endExpr, let inclusive, let body, let line):
                let iterSlot = allocTempLocal()
                let upperSlot = allocTempLocal()
                emitExpr(startExpr, defaultLine: line)
                emitExpr(endExpr, defaultLine: line)
                let exitPatch = emit(.forRangeInit(iterSlot: iterSlot, upperSlot: upperSlot, inclusive: inclusive, exitTarget: -1), line: line)

                let bodyStart = code.count
                emit(.loadLocal(iterSlot), line: line)
                emit(.storeLocal(varSlot), line: line)

                breakPatches.append([])
                continuePatches.append([])
                emitBlock(body)

                let stepPos = code.count
                if let conts = continuePatches.popLast() {
                    for idx in conts { patchJump(at: idx, target: stepPos) }
                }
                emit(.forRangeStep(iterSlot: iterSlot, upperSlot: upperSlot, bodyTarget: bodyStart), line: line)

                let loopEnd = code.count
                patchJump(at: exitPatch, target: loopEnd)
                if let breaks = breakPatches.popLast() {
                    for idx in breaks { patchJump(at: idx, target: loopEnd) }
                }

            case .forEach(let varSlot, let iterExpr, let body, let line):
                let seqSlot = allocTempLocal()
                let idxSlot = allocTempLocal()
                emitExpr(iterExpr, defaultLine: line)
                let exitPatch = emit(.forEachInit(seqSlot: seqSlot, idxSlot: idxSlot, exitTarget: -1), line: line)

                let bodyStart = code.count
                emit(.forEachLoad(seqSlot: seqSlot, idxSlot: idxSlot, varSlot: varSlot), line: line)

                breakPatches.append([])
                continuePatches.append([])
                emitBlock(body)

                let stepPos = code.count
                if let conts = continuePatches.popLast() {
                    for idx in conts { patchJump(at: idx, target: stepPos) }
                }
                emit(.forEachStep(seqSlot: seqSlot, idxSlot: idxSlot, bodyTarget: bodyStart), line: line)

                let loopEnd = code.count
                patchJump(at: exitPatch, target: loopEnd)
                if let breaks = breakPatches.popLast() {
                    for idx in breaks { patchJump(at: idx, target: loopEnd) }
                }
                emit(.loadNull, line: line)
                emit(.storeLocal(seqSlot), line: line)

            case .whileStmt(let cond, let body):
                let loopStart = code.count
                breakPatches.append([])
                continuePatches.append([])

                emitExpr(cond, defaultLine: 0)
                let exitPatch = emit(.jumpIfNotTrue(-1), line: 0)
                emitBlock(body)

                if let conts = continuePatches.popLast() {
                    for idx in conts { patchJump(at: idx, target: loopStart) }
                }
                emit(.jump(loopStart), line: 0)

                let loopEnd = code.count
                patchJump(at: exitPatch, target: loopEnd)
                if let breaks = breakPatches.popLast() {
                    for idx in breaks { patchJump(at: idx, target: loopEnd) }
                }

            case .breakStmt:
                if !breakPatches.isEmpty {
                    let idx = emit(.jump(-1), line: 0)
                    breakPatches[breakPatches.count - 1].append(idx)
                }

            case .continueStmt:
                if !continuePatches.isEmpty {
                    let idx = emit(.jump(-1), line: 0)
                    continuePatches[continuePatches.count - 1].append(idx)
                }

            case .returnStmt(let expr):
                if let expr {
                    emitExpr(expr, defaultLine: 0)
                } else {
                    emit(.loadNull, line: 0)
                }
                emit(.ret, line: 0)
            }
        }

        /// Flattens arbitrarily deep `if / else if / else if ...` chains iteratively (O(1) compiler stack).
        private func emitIfChain(
            firstConditions: [FluxResolvedBinding],
            firstThen: [FluxResolvedStmt],
            firstElse: [FluxResolvedStmt]?
        ) {
            var branches: [(conditions: [FluxResolvedBinding], thenBody: [FluxResolvedStmt])] = [
                (firstConditions, firstThen)
            ]
            var trailingElse = firstElse
            while let eb = trailingElse, eb.count == 1,
                  case .ifStmt(let nextConds, let nextThen, let nextElse) = eb[0] {
                branches.append((nextConds, nextThen))
                trailingElse = nextElse
            }

            var endPatches: [Int] = []
            for (bIdx, branch) in branches.enumerated() {
                var failPatches: [Int] = []
                for c in branch.conditions {
                    emitExpr(c.expr, defaultLine: 0)
                    if let slot = c.localSlot {
                        failPatches.append(emit(.jumpIfNilOrBindLocal(slot: slot, target: -1), line: 0))
                    } else {
                        failPatches.append(emit(.jumpIfNotTrue(-1), line: 0))
                    }
                }
                emitBlock(branch.thenBody)
                let hasMore = (bIdx + 1 < branches.count) || (trailingElse != nil)
                if hasMore {
                    endPatches.append(emit(.jump(-1), line: 0))
                }
                let nextTarget = code.count
                for idx in failPatches { patchJump(at: idx, target: nextTarget) }
            }

            if let trailingElse {
                emitBlock(trailingElse)
            }

            let endTarget = code.count
            for idx in endPatches { patchJump(at: idx, target: endTarget) }
        }

        func emitExpr(_ expr: FluxResolvedExpr, defaultLine: Int) {
            switch expr {
            case .nilLit:
                emit(.loadNull, line: defaultLine)
            case .boolLit(let b):
                emit(.loadConst(module.internConst(.bool(b))), line: defaultLine)
            case .intLit(let i):
                emit(.loadConst(module.internConst(.int(i))), line: defaultLine)
            case .doubleLit(let d):
                emit(.loadConst(module.internConst(.double(d))), line: defaultLine)
            case .stringLit(let s):
                emit(.loadConst(module.internConst(.string(s))), line: defaultLine)
            case .hostEnum(let tn, let cn):
                emit(.loadConst(module.internConst(.hostEnum(typeName: tn, caseName: cn))), line: defaultLine)
            case .userEnum(let tid, let cIdx):
                emit(.loadConst(module.internConst(.userEnum(enumTypeId: tid, caseIndex: cIdx))), line: defaultLine)
            case .hostConst(let hc):
                let val: Double
                switch hc {
                case .dashWidth: val = DASH_WIDTH
                case .dashHeight: val = DASH_HEIGHT
                case .dashPi: val = DASH_PI
                }
                emit(.loadConst(module.internConst(.double(val))), line: defaultLine)
            case .dialectRect(let x, let y, let w, let h):
                emit(.loadConst(module.internConst(.rect(x: x, y: y, width: w, height: h))), line: defaultLine)
            case .loadLocal(let slot):
                emit(.loadLocal(slot), line: defaultLine)
            case .loadGlobal(let slot):
                emit(.loadGlobal(slot), line: defaultLine)

            case .stringInterp(let parts):
                for p in parts {
                    emitExpr(p, defaultLine: defaultLine)
                }
                emit(.stringInterp(count: parts.count), line: defaultLine)

            case .arrayLit(let items):
                for item in items {
                    emitExpr(item, defaultLine: defaultLine)
                }
                emit(.makeArray(count: items.count), line: defaultLine)

            case .unary(let op, let inner, let line):
                emitExpr(inner, defaultLine: line)
                switch op {
                case .neg: emit(.unaryNeg, line: line)
                case .not: emit(.unaryNot, line: line)
                }

            case .binary(let op, let lhs, let rhs, let line):
                switch op {
                case .and:
                    emitExpr(lhs, defaultLine: line)
                    let shortPatch = emit(.jumpIfFalseKeepBool(-1), line: line)
                    emitExpr(rhs, defaultLine: line)
                    emit(.assertBool, line: line)
                    patchJump(at: shortPatch, target: code.count)
                case .or:
                    emitExpr(lhs, defaultLine: line)
                    let shortPatch = emit(.jumpIfTrueKeepBool(-1), line: line)
                    emitExpr(rhs, defaultLine: line)
                    emit(.assertBool, line: line)
                    patchJump(at: shortPatch, target: code.count)
                case .nilCoalesce:
                    emitExpr(lhs, defaultLine: line)
                    let shortPatch = emit(.jumpIfNotNilKeep(-1), line: line)
                    emitExpr(rhs, defaultLine: line)
                    patchJump(at: shortPatch, target: code.count)
                default:
                    emitExpr(lhs, defaultLine: line)
                    emitExpr(rhs, defaultLine: line)
                    emit(binaryOpCode(op), line: line)
                }

            case .ternary(let cond, let thenExpr, let elseExpr):
                emitExpr(cond, defaultLine: defaultLine)
                let elsePatch = emit(.jumpIfNotTrue(-1), line: defaultLine)
                emitExpr(thenExpr, defaultLine: defaultLine)
                let endPatch = emit(.jump(-1), line: defaultLine)
                patchJump(at: elsePatch, target: code.count)
                emitExpr(elseExpr, defaultLine: defaultLine)
                patchJump(at: endPatch, target: code.count)

            case .callUserFunc(let funcId, let args, let line):
                for a in args { emitExpr(a, defaultLine: line) }
                emit(.callUser(funcId: funcId, argCount: args.count), line: line)

            case .constructStruct(let structTypeId, let fieldArgs, let line):
                for a in fieldArgs { emitExpr(a, defaultLine: line) }
                emit(.makeStruct(typeId: structTypeId, argCount: fieldArgs.count), line: line)

            case .callHostFunc(let funcId, let args, let line):
                for a in args { emitExpr(a, defaultLine: line) }
                emit(.callHostFunc(funcId: funcId, argCount: args.count), line: line)

            case .callCanvasMethod(let receiver, let method, let args, let line):
                if method == .drawImage, let firstArg = args.first, case .stringLit(let spriteName) = firstArg {
                    module.recordLiteralSprite(spriteName)
                }
                emitExpr(receiver, defaultLine: line)
                for a in args { emitExpr(a, defaultLine: line) }
                emit(.callCanvas(method: method, argCount: args.count), line: line)

            case .callPathMethod(let receiver, let method, let args, let line):
                emitExpr(receiver, defaultLine: line)
                for a in args { emitExpr(a, defaultLine: line) }
                emit(.callPath(method: method, argCount: args.count), line: line)

            case .callRectInsetBy(let receiver, let dx, let dy, let line):
                emitExpr(receiver, defaultLine: line)
                emitExpr(dx, defaultLine: line)
                emitExpr(dy, defaultLine: line)
                emit(.rectInsetBy, line: line)

            case .callArrayAppend(let slot, let isGlobal, let value, let line):
                emitExpr(value, defaultLine: line)
                if isGlobal {
                    emit(.arrayAppendGlobal(slot: slot), line: line)
                } else {
                    emit(.arrayAppendLocal(slot: slot), line: line)
                }

            case .callArrayAppendExpr(let receiver, let value, let line):
                if !isGlobalsInit && referencesGlobalRoot(receiver) {
                    module.usesDynamicClockOrMutableState = true
                }
                emitExpr(receiver, defaultLine: line)
                emitExpr(value, defaultLine: line)
                emit(.arrayAppendExpr, line: line)

            case .callContains(let receiver, let value, let line):
                emitExpr(receiver, defaultLine: line)
                emitExpr(value, defaultLine: line)
                emit(.contains, line: line)

            case .getField(let receiver, let memberName, let fieldIndex, let optional, let line):
                emitExpr(receiver, defaultLine: line)
                let nameId = module.internName(memberName)
                emit(.getField(nameId: nameId, fieldIndex: fieldIndex, optional: optional), line: line)

            case .getIndex(let receiver, let index, let line):
                emitExpr(receiver, defaultLine: line)
                emitExpr(index, defaultLine: line)
                emit(.getIndex, line: line)
            }
        }

        private func binaryOpCode(_ op: FluxBinOp) -> FluxOp {
            switch op {
            case .add: return .add
            case .sub: return .sub
            case .mul: return .mul
            case .div: return .div
            case .mod: return .mod
            case .eq: return .eq
            case .notEq: return .notEq
            case .lt: return .lt
            case .ltEq: return .ltEq
            case .gt: return .gt
            case .gtEq: return .gtEq
            case .bitAnd: return .bitAnd
            case .bitOr: return .bitOr
            case .bitXor: return .bitXor
            case .shl: return .shl
            case .shr: return .shr
            case .and, .or, .nilCoalesce: return .pop
            }
        }
    }
}
