import CryptoKit
import ERideDomain
import Foundation

/// 2-pass compiler from `FluxSwift v1` source into a slot-indexed `FluxProgram`
/// with compile-time dialect folding (keepout rects, canvas methods, enum cases, and functions).
public enum FluxCompiler {
    public static func sha256Hex(_ text: String) -> String {
        sha256Hex(Data(text.utf8))
    }

    public static func sha256Hex(_ data: Data) -> String {
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    public static func mergeAliases(from dialects: [any ThemeMarketDialectPlugin]) -> DialectHostAliasTable {
        var rects: [DialectRectConstant] = []
        var canvasAliases: [String: String] = [:]
        var enumAliases: [String: String] = [:]
        var funcAliases: [String: String] = [:]
        var capAliases: [String: String] = [:]
        var screenAliases: [DialectScreenAlias] = []

        for dialect in dialects {
            let a = dialect.aliases
            rects.append(contentsOf: a.constantRects)
            for (k, v) in a.canvasMethodAliases { canvasAliases[k] = v }
            for (k, v) in a.enumCaseAliases { enumAliases[k] = v }
            for (k, v) in a.functionAliases { funcAliases[k] = v }
            for (k, v) in a.capabilityKeyAliases { capAliases[k] = v }
            screenAliases.append(contentsOf: a.screenAliases)
        }
        return DialectHostAliasTable(
            constantRects: rects,
            canvasMethodAliases: canvasAliases,
            enumCaseAliases: enumAliases,
            functionAliases: funcAliases,
            capabilityKeyAliases: capAliases,
            screenAliases: screenAliases
        )
    }

    public static func compile(
        source: String,
        entryName: String,
        nitroEntryName: String? = nil,
        staticEntryName: String? = nil,
        dialects: [any ThemeMarketDialectPlugin] = []
    ) throws -> FluxProgram {
        try compile(
            source: source,
            entryName: entryName,
            nitroEntryName: nitroEntryName,
            staticEntryName: staticEntryName,
            aliases: mergeAliases(from: dialects)
        )
    }

    public static func compile(
        source: String,
        entryName: String,
        nitroEntryName: String? = nil,
        staticEntryName: String? = nil,
        aliases: DialectHostAliasTable
    ) throws -> FluxProgram {
        let ast = try FluxParser.parse(source: source)
        let binder = ModuleBinder(ast: ast, sourceSha256: sha256Hex(source), aliases: aliases)
        return try binder.compile(
            entryName: entryName,
            nitroEntryName: nitroEntryName,
            staticEntryName: staticEntryName
        )
    }

    private final class Scope {
        var vars: [String: Int] = [:]
        var parent: Scope?
        init(parent: Scope? = nil) { self.parent = parent }

        func lookup(_ name: String) -> Int? {
            if let slot = vars[name] { return slot }
            return parent?.lookup(name)
        }
    }

    private final class FuncScopeBuilder {
        var nextSlot: Int = 0
        var current: Scope = Scope()

        func pushScope() { current = Scope(parent: current) }
        func popScope() { if let p = current.parent { current = p } }

        func declare(_ name: String) -> Int {
            let slot = nextSlot
            nextSlot += 1
            current.vars[name] = slot
            return slot
        }

        func lookup(_ name: String) -> Int? {
            current.lookup(name)
        }
    }

    private final class ModuleBinder {
        let ast: FluxModuleAST
        let sourceSha256: String
        let dialectRects: [String: DialectRectConstant]
        let canvasMethodAliases: [String: String]
        let enumCaseAliases: [String: (typeName: String, caseName: String)]
        let functionAliases: [String: String]

        var structMap: [String: (id: Int, decl: FluxStructDecl, storedFields: [FluxFieldDecl], fieldIndex: [String: Int])] = [:]
        var enumMap: [String: (id: Int, decl: FluxEnumDecl, caseIndex: [String: Int])] = [:]
        var funcMap: [String: (id: Int, decl: FluxFuncDecl)] = [:]
        var globalMap: [String: Int] = [:]

        var compiledStructs: [FluxCompiledStruct] = []
        var compiledEnums: [FluxCompiledEnum] = []
        var compiledFuncs: [FluxCompiledFunc] = []
        var compiledGlobals: [FluxCompiledGlobal] = []

        init(ast: FluxModuleAST, sourceSha256: String, aliases: DialectHostAliasTable) {
            self.ast = ast
            self.sourceSha256 = sourceSha256
            var rMap: [String: DialectRectConstant] = [:]
            for r in aliases.constantRects { rMap[r.name] = r }
            self.dialectRects = rMap
            self.canvasMethodAliases = aliases.canvasMethodAliases
            self.functionAliases = aliases.functionAliases

            var eMap: [String: (typeName: String, caseName: String)] = [:]
            for (key, target) in aliases.enumCaseAliases {
                let parts = target.split(separator: ".", maxSplits: 1).map(String.init)
                if parts.count == 2 {
                    eMap[key] = (parts[0], parts[1])
                }
            }
            self.enumCaseAliases = eMap
        }

        func compile(entryName: String, nitroEntryName: String?, staticEntryName: String?) throws -> FluxProgram {
            // Pass 1: Register all structs, classes, enums, globals, and function signatures.
            for (idx, s) in ast.structs.enumerated() {
                if structMap[s.name] != nil {
                    throw FluxVMError.compileError(line: s.line, message: "重复定义的结构体/类：\(s.name)")
                }
                let stored = s.fields.filter { $0.computedBody == nil }
                var fIdx: [String: Int] = [:]
                for (i, f) in stored.enumerated() {
                    if fIdx[f.name] != nil {
                        throw FluxVMError.compileError(line: s.line, message: "结构体 \(s.name) 重复定义字段：\(f.name)")
                    }
                    fIdx[f.name] = i
                }
                structMap[s.name] = (idx, s, stored, fIdx)
            }

            for (idx, e) in ast.enums.enumerated() {
                if enumMap[e.name] != nil {
                    throw FluxVMError.compileError(line: e.line, message: "重复定义的枚举：\(e.name)")
                }
                var cIdx: [String: Int] = [:]
                for (i, c) in e.cases.enumerated() { cIdx[c] = i }
                enumMap[e.name] = (idx, e, cIdx)
            }

            for (idx, g) in ast.globals.enumerated() {
                if globalMap[g.name] != nil {
                    throw FluxVMError.compileError(line: g.line, message: "重复定义的顶层常量/变量：\(g.name)")
                }
                globalMap[g.name] = idx
            }

            for (idx, f) in ast.functions.enumerated() {
                if funcMap[f.name] != nil {
                    throw FluxVMError.compileError(line: f.line, message: "重复定义的函数：\(f.name)")
                }
                funcMap[f.name] = (idx, f)
            }

            guard let entryInfo = funcMap[entryName] else {
                throw FluxVMError.missingEntryFunction(entryName)
            }
            if entryInfo.decl.params.count != 4 {
                throw FluxVMError.compileError(
                    line: entryInfo.decl.line,
                    message: "入口函数 \(entryName) 必须接受 4 个参数 (canvas, powerFX, reactiveFX, s)"
                )
            }

            var boostId: Int? = nil
            if let nitroName = nitroEntryName?.trimmingCharacters(in: .whitespacesAndNewlines), !nitroName.isEmpty {
                guard let nInfo = funcMap[nitroName] else {
                    throw FluxVMError.missingEntryFunction(nitroName)
                }
                if nInfo.decl.params.count != 2 {
                    throw FluxVMError.compileError(
                        line: nInfo.decl.line,
                        message: "增压特效入口函数 \(nitroName) 必须接受 2 个参数 (canvas, ctx)"
                    )
                }
                boostId = nInfo.id
            }

            var staticEntryId: Int? = nil
            if let staticName = staticEntryName?.trimmingCharacters(in: .whitespacesAndNewlines), !staticName.isEmpty {
                guard let sInfo = funcMap[staticName] else {
                    throw FluxVMError.missingEntryFunction(staticName)
                }
                let pCount = sInfo.decl.params.count
                if pCount != 1 && pCount != 2 && pCount != 4 {
                    throw FluxVMError.compileError(
                        line: sInfo.decl.line,
                        message: "静态层入口函数 \(staticName) 必须接受 1 (canvas)、2 (canvas, s) 或 4 (canvas, powerFX, reactiveFX, s) 个参数"
                    )
                }
                staticEntryId = sInfo.id
            }

            // Pass 2: Compile user function bodies first (allocating slots 0..<ast.functions.count).
            compiledFuncs = []
            compiledFuncs.reserveCapacity(ast.functions.count + 8)
            for f in ast.functions {
                compiledFuncs.append(try compileFunction(f))
            }

            // Compile struct defaults & computed property getters (appended as hidden helper funcs).
            for s in ast.structs {
                guard let info = structMap[s.name] else {
                    throw FluxVMError.compileError(line: s.line, message: "内部错误：找不到结构体 \(s.name)")
                }
                let defaultExprs: [FluxResolvedExpr?] = try info.storedFields.map { field in
                    if let def = field.defaultExpr {
                        return try resolveExpr(def, scope: nil, expectedEnumType: enumTypeFor(field.typeName))
                    }
                    return nil
                }
                var computedFuncs: [String: Int] = [:]
                for field in s.fields {
                    guard let computedBody = field.computedBody else { continue }
                    let fnId = compiledFuncs.count
                    let getter = try compileStructComputedProp(
                        structName: s.name,
                        fieldIndex: info.fieldIndex,
                        field: field,
                        computedBody: computedBody
                    )
                    compiledFuncs.append(getter)
                    computedFuncs[field.name] = fnId
                }
                compiledStructs.append(FluxCompiledStruct(
                    name: s.name,
                    isClass: s.isClass,
                    fieldNames: info.storedFields.map(\.name),
                    defaultExprs: defaultExprs,
                    computedPropFuncs: computedFuncs
                ))
            }

            // Compile user enum computed properties.
            for e in ast.enums {
                var computedFuncs: [String: Int] = [:]
                for prop in e.computedProps {
                    let fnId = compiledFuncs.count
                    let getter = try compileEnumComputedProp(enumName: e.name, prop: prop)
                    compiledFuncs.append(getter)
                    computedFuncs[prop.name] = fnId
                }
                compiledEnums.append(FluxCompiledEnum(name: e.name, cases: e.cases, computedPropFuncs: computedFuncs))
            }

            // Compile global initializers in declaration order.
            for (idx, g) in ast.globals.enumerated() {
                let resolvedInit: FluxResolvedExpr?
                if let expr = g.initExpr {
                    resolvedInit = try resolveExpr(expr, scope: nil, expectedEnumType: g.typeName.flatMap { enumTypeFor($0) })
                } else {
                    resolvedInit = nil
                }
                compiledGlobals.append(FluxCompiledGlobal(name: g.name, slot: idx, initExpr: resolvedInit))
            }

            let bytecode = FluxBytecodeCompiler.compile(
                globals: compiledGlobals,
                functions: compiledFuncs
            )

            return FluxProgram(
                engineVersion: FluxProgram.engineVersion,
                sourceSha256: sourceSha256,
                structs: compiledStructs,
                enums: compiledEnums,
                globalCount: compiledGlobals.count,
                bytecode: bytecode,
                entryFunctionId: entryInfo.id,
                staticEntryFunctionId: staticEntryId,
                boostFunctionId: boostId
            )
        }

        private func compileFunction(_ decl: FluxFuncDecl) throws -> FluxCompiledFunc {
            let builder = FuncScopeBuilder()
            for p in decl.params {
                _ = builder.declare(p.name)
            }
            let stmts = try resolveBlock(decl.body, scope: builder, inSwitchEnumType: nil)
            return FluxCompiledFunc(
                name: decl.name,
                paramCount: decl.params.count,
                localCount: builder.nextSlot,
                body: stmts
            )
        }

        private func compileStructComputedProp(
            structName: String,
            fieldIndex: [String: Int],
            field: FluxFieldDecl,
            computedBody: FluxExpr
        ) throws -> FluxCompiledFunc {
            let builder = FuncScopeBuilder()
            let selfSlot = builder.declare("self")
            let bodyExpr = try resolveExpr(
                computedBody,
                scope: builder,
                expectedEnumType: enumTypeFor(field.typeName),
                implicitSelfFields: (selfSlot, fieldIndex)
            )
            return FluxCompiledFunc(
                name: "\(structName).\(field.name)",
                paramCount: 1,
                localCount: builder.nextSlot,
                body: [.returnStmt(bodyExpr)]
            )
        }

        private func compileEnumComputedProp(enumName: String, prop: FluxEnumComputedProp) throws -> FluxCompiledFunc {
            let builder = FuncScopeBuilder()
            _ = builder.declare("self")
            let stmts = try resolveBlock(prop.body, scope: builder, inSwitchEnumType: enumName)
            return FluxCompiledFunc(
                name: "\(enumName).\(prop.name)",
                paramCount: 1,
                localCount: builder.nextSlot,
                body: stmts
            )
        }

        private func enumTypeFor(_ rawType: String) -> String? {
            let clean = rawType.replacingOccurrences(of: "?", with: "").trimmingCharacters(in: .whitespaces)
            if FluxHostSchema.hostEnumCases[clean] != nil || enumMap[clean] != nil {
                return clean
            }
            return nil
        }

        private func inferEnumTypeFromExpr(_ resolved: FluxResolvedExpr) -> String? {
            switch resolved {
            case .hostEnum(let tn, _):
                return tn
            case .userEnum(let tid, _):
                if tid >= 0 && tid < ast.enums.count {
                    return ast.enums[tid].name
                }
                return nil
            case .getField(_, let name, _, _, _):
                switch name {
                case "maneuver": return "NavigationManeuver"
                case "status": return "NavigationStatus"
                case "travelMode": return "NavigationTravelMode"
                case "floatingAnchor": return "KeepoutAnchor"
                case "level": return "PowerLevel"
                case "telemetrySource": return "TelemetrySource"
                case "batterySourceKind": return "BatterySourceKind"
                case "source": return "VehicleGearSource"
                case "kind": return "MetricKind"
                default: return nil
                }
            default:
                return nil
            }
        }

        private func resolveBlock(
            _ stmts: [FluxStmt],
            scope: FuncScopeBuilder,
            inSwitchEnumType: String?
        ) throws -> [FluxResolvedStmt] {
            var out: [FluxResolvedStmt] = []
            out.reserveCapacity(stmts.count)
            for s in stmts {
                out.append(try resolveStmt(s, scope: scope, inSwitchEnumType: inSwitchEnumType))
            }
            return out
        }

        private func resolveStmt(
            _ stmt: FluxStmt,
            scope: FuncScopeBuilder,
            inSwitchEnumType: String?
        ) throws -> FluxResolvedStmt {
            switch stmt {
            case .varDecl(let name, _, let typeName, let initExpr, _):
                let resolved: FluxResolvedExpr
                if let initExpr {
                    resolved = try resolveExpr(initExpr, scope: scope, expectedEnumType: typeName.flatMap { enumTypeFor($0) })
                } else {
                    resolved = .nilLit
                }
                if name == "_" {
                    return .exprStmt(resolved)
                }
                let slot = scope.declare(name)
                return .initLocal(slot: slot, expr: resolved)

            case .assign(let target, let op, let value, let line):
                let resolvedVal = try resolveExpr(value, scope: scope, expectedEnumType: nil)
                switch target {
                case .ident(let name, _):
                    if let slot = scope.lookup(name) {
                        return .assignLocal(slot: slot, op: op, expr: resolvedVal, line: line)
                    }
                    if let gSlot = globalMap[name] {
                        return .assignGlobal(slot: gSlot, op: op, expr: resolvedVal, line: line)
                    }
                    throw FluxVMError.compileError(line: line, message: "未定义的赋值目标变量：\(name)")
                case .member(let recv, let member, _):
                    let rRecv = try resolveExpr(recv, scope: scope, expectedEnumType: nil)
                    return .assignField(receiver: rRecv, name: member, fieldIndex: nil, op: op, expr: resolvedVal, line: line)
                case .index(let recv, let idx, _):
                    let rRecv = try resolveExpr(recv, scope: scope, expectedEnumType: nil)
                    let rIdx = try resolveExpr(idx, scope: scope, expectedEnumType: nil)
                    return .assignIndex(receiver: rRecv, index: rIdx, op: op, expr: resolvedVal, line: line)
                default:
                    throw FluxVMError.compileError(line: line, message: "无效的赋值目标表达式")
                }

            case .exprStmt(let expr, _):
                return .exprStmt(try resolveExpr(expr, scope: scope, expectedEnumType: nil))

            case .ifStmt(let conds, let thenBody, let elseBody, _):
                // Flatten long `else if` chains iteratively to avoid deep recursive stack frames under Debug `-Onone`.
                var chain: [([FluxBindingCondition], [FluxStmt])] = [(conds, thenBody)]
                var tailElse: [FluxStmt]? = elseBody
                while let eb = tailElse, eb.count == 1,
                      case .ifStmt(let nextConds, let nextThen, let nextElse, _) = eb[0] {
                    chain.append((nextConds, nextThen))
                    tailElse = nextElse
                }

                var resolvedChain: [([FluxResolvedBinding], [FluxResolvedStmt])] = []
                resolvedChain.reserveCapacity(chain.count)
                for (branchConds, branchThen) in chain {
                    scope.pushScope()
                    var resolvedConds: [FluxResolvedBinding] = []
                    resolvedConds.reserveCapacity(branchConds.count)
                    for c in branchConds {
                        let rExpr = try resolveExpr(c.expr, scope: scope, expectedEnumType: nil)
                        if let bName = c.name {
                            let slot = scope.declare(bName)
                            resolvedConds.append(FluxResolvedBinding(localSlot: slot, expr: rExpr))
                        } else {
                            resolvedConds.append(FluxResolvedBinding(localSlot: nil, expr: rExpr))
                        }
                    }
                    let rThen = try resolveBlock(branchThen, scope: scope, inSwitchEnumType: inSwitchEnumType)
                    scope.popScope()
                    resolvedChain.append((resolvedConds, rThen))
                }

                var currentElse: [FluxResolvedStmt]? = nil
                if let tailElse {
                    scope.pushScope()
                    currentElse = try resolveBlock(tailElse, scope: scope, inSwitchEnumType: inSwitchEnumType)
                    scope.popScope()
                }

                for (rConds, rThen) in resolvedChain.reversed() {
                    currentElse = [.ifStmt(conditions: rConds, thenBody: rThen, elseBody: currentElse)]
                }
                return currentElse?[0] ?? .ifStmt(conditions: [], thenBody: [], elseBody: nil)

            case .guardStmt(let conds, let elseBody, _):
                var pendingSlots: [(String?, FluxResolvedExpr)] = []
                for c in conds {
                    let rExpr = try resolveExpr(c.expr, scope: scope, expectedEnumType: nil)
                    pendingSlots.append((c.name, rExpr))
                }
                scope.pushScope()
                let rElse = try resolveBlock(elseBody, scope: scope, inSwitchEnumType: inSwitchEnumType)
                scope.popScope()

                var resolvedConds: [FluxResolvedBinding] = []
                for (name, rExpr) in pendingSlots {
                    if let bName = name {
                        let slot = scope.declare(bName)
                        resolvedConds.append(FluxResolvedBinding(localSlot: slot, expr: rExpr))
                    } else {
                        resolvedConds.append(FluxResolvedBinding(localSlot: nil, expr: rExpr))
                    }
                }
                return .guardStmt(conditions: resolvedConds, elseBody: rElse)

            case .switchStmt(let subject, let cases, _):
                let rSubj = try resolveExpr(subject, scope: scope, expectedEnumType: nil)
                let switchEnum = inSwitchEnumType ?? inferEnumTypeFromExpr(rSubj)
                var rCases: [FluxResolvedSwitchCase] = []
                for c in cases {
                    let rPats = try c.patterns.map { try resolveExpr($0, scope: scope, expectedEnumType: switchEnum) }
                    scope.pushScope()
                    let rBody = try resolveBlock(c.body, scope: scope, inSwitchEnumType: inSwitchEnumType)
                    scope.popScope()
                    rCases.append(FluxResolvedSwitchCase(patterns: rPats, body: rBody))
                }
                return .switchStmt(subject: rSubj, cases: rCases)

            case .forRange(let varName, let start, let end, let inclusive, let body, let line):
                let rStart = try resolveExpr(start, scope: scope, expectedEnumType: nil)
                let rEnd = try resolveExpr(end, scope: scope, expectedEnumType: nil)
                scope.pushScope()
                let slot = scope.declare(varName)
                let rBody = try resolveBlock(body, scope: scope, inSwitchEnumType: inSwitchEnumType)
                scope.popScope()
                return .forRange(varSlot: slot, start: rStart, end: rEnd, inclusive: inclusive, body: rBody, line: line)

            case .forEach(let varName, let iter, let body, let line):
                let rIter = try resolveExpr(iter, scope: scope, expectedEnumType: nil)
                scope.pushScope()
                let slot = scope.declare(varName)
                let rBody = try resolveBlock(body, scope: scope, inSwitchEnumType: inSwitchEnumType)
                scope.popScope()
                return .forEach(varSlot: slot, iterable: rIter, body: rBody, line: line)

            case .whileStmt(let cond, let body, _):
                let rCond = try resolveExpr(cond, scope: scope, expectedEnumType: nil)
                scope.pushScope()
                let rBody = try resolveBlock(body, scope: scope, inSwitchEnumType: inSwitchEnumType)
                scope.popScope()
                return .whileStmt(cond: rCond, body: rBody)

            case .breakStmt:
                return .breakStmt
            case .continueStmt:
                return .continueStmt
            case .returnStmt(let expr, _):
                let rExpr = try expr.map { try resolveExpr($0, scope: scope, expectedEnumType: nil) }
                return .returnStmt(rExpr)
            }
        }

        private func resolveExpr(
            _ expr: FluxExpr,
            scope: FuncScopeBuilder?,
            expectedEnumType: String?,
            implicitSelfFields: (Int, [String: Int])? = nil
        ) throws -> FluxResolvedExpr {
            switch expr {
            case .nilLit: return .nilLit
            case .boolLit(let b, _): return .boolLit(b)
            case .intLit(let i, _): return .intLit(i)
            case .doubleLit(let d, _): return .doubleLit(d)
            case .stringLit(let s, _): return .stringLit(s)
            case .stringInterp(let parts, _):
                return .stringInterp(try parts.map { try resolveExpr($0, scope: scope, expectedEnumType: nil, implicitSelfFields: implicitSelfFields) })
            case .arrayLit(let items, _):
                return .arrayLit(try items.map { try resolveExpr($0, scope: scope, expectedEnumType: nil, implicitSelfFields: implicitSelfFields) })

            case .ident(let name, let line):
                if let slot = scope?.lookup(name) {
                    return .loadLocal(slot)
                }
                if let (selfSlot, fieldMap) = implicitSelfFields, let fIdx = fieldMap[name] {
                    return .getField(receiver: .loadLocal(selfSlot), name: name, fieldIndex: fIdx, optional: false, line: line)
                }
                if let gSlot = globalMap[name] {
                    return .loadGlobal(gSlot)
                }
                if let hc = FluxHostSchema.hostConstants[name] {
                    return .hostConst(hc)
                }
                if let dRect = dialectRects[name] {
                    return .dialectRect(x: dRect.x, y: dRect.y, width: dRect.width, height: dRect.height)
                }
                throw FluxVMError.compileError(line: line, message: "未定义的标识符：\(name)")

            case .implicitMember(let member, let line):
                if let enumName = expectedEnumType {
                    if let cases = FluxHostSchema.hostEnumCases[enumName], cases.contains(member) {
                        return .hostEnum(typeName: enumName, caseName: member)
                    }
                    if let aliased = enumCaseAliases["\(enumName).\(member)"] {
                        return .hostEnum(typeName: aliased.typeName, caseName: aliased.caseName)
                    }
                    if let aliased = enumCaseAliases[member], aliased.typeName == enumName {
                        return .hostEnum(typeName: aliased.typeName, caseName: aliased.caseName)
                    }
                    if let uEnum = enumMap[enumName], let cIdx = uEnum.caseIndex[member] {
                        return .userEnum(enumTypeId: uEnum.id, caseIndex: cIdx)
                    }
                }
                // Check dialect shorthand alias (e.g., vendor enum case folded to canonical host enum)
                if let aliased = enumCaseAliases[member] {
                    return .hostEnum(typeName: aliased.typeName, caseName: aliased.caseName)
                }
                // Fallback: unique case match across host enums for ergonomic `.center` / `.heavy` / etc.
                var matches: [String] = []
                for (eName, cases) in FluxHostSchema.hostEnumCases where cases.contains(member) {
                    matches.append(eName)
                }
                if matches.count == 1 {
                    return .hostEnum(typeName: matches[0], caseName: member)
                }
                throw FluxVMError.compileError(line: line, message: "无法推导简写枚举成员 `.\(member)`，请写全类型名")

            case .unary(let op, let inner, let line):
                return .unary(op, try resolveExpr(inner, scope: scope, expectedEnumType: nil, implicitSelfFields: implicitSelfFields), line)

            case .binary(let op, let lhs, let rhs, let line):
                let rLhs = try resolveExpr(lhs, scope: scope, expectedEnumType: nil, implicitSelfFields: implicitSelfFields)
                var inferredEnum: String? = nil
                if op == .eq || op == .notEq {
                    inferredEnum = inferEnumTypeFromExpr(rLhs)
                }
                let rRhs = try resolveExpr(rhs, scope: scope, expectedEnumType: inferredEnum, implicitSelfFields: implicitSelfFields)
                return .binary(op, rLhs, rRhs, line)

            case .ternary(let cond, let t, let f, _):
                return .ternary(
                    try resolveExpr(cond, scope: scope, expectedEnumType: nil, implicitSelfFields: implicitSelfFields),
                    try resolveExpr(t, scope: scope, expectedEnumType: expectedEnumType, implicitSelfFields: implicitSelfFields),
                    try resolveExpr(f, scope: scope, expectedEnumType: expectedEnumType, implicitSelfFields: implicitSelfFields)
                )

            case .member(let recv, let member, let line):
                // Static enum access: `DashFontWeight.heavy`, dialect-aliased host enum, or user `MyEnum.foo`
                if case .ident(let typeName, _) = recv {
                    if let aliased = enumCaseAliases["\(typeName).\(member)"] {
                        return .hostEnum(typeName: aliased.typeName, caseName: aliased.caseName)
                    }
                    if let cases = FluxHostSchema.hostEnumCases[typeName] {
                        guard cases.contains(member) else {
                            throw FluxVMError.compileError(line: line, message: "枚举 \(typeName) 不包含成员 `.\(member)`")
                        }
                        return .hostEnum(typeName: typeName, caseName: member)
                    }
                    if let uEnum = enumMap[typeName] {
                        guard let cIdx = uEnum.caseIndex[member] else {
                            throw FluxVMError.compileError(line: line, message: "枚举 \(typeName) 不包含成员 `.\(member)`")
                        }
                        return .userEnum(enumTypeId: uEnum.id, caseIndex: cIdx)
                    }
                }
                let rRecv = try resolveExpr(recv, scope: scope, expectedEnumType: nil, implicitSelfFields: implicitSelfFields)
                return .getField(receiver: rRecv, name: member, fieldIndex: nil, optional: false, line: line)

            case .optionalMember(let recv, let member, let line):
                let rRecv = try resolveExpr(recv, scope: scope, expectedEnumType: nil, implicitSelfFields: implicitSelfFields)
                return .getField(receiver: rRecv, name: member, fieldIndex: nil, optional: true, line: line)

            case .index(let recv, let idx, let line):
                return .getIndex(
                    receiver: try resolveExpr(recv, scope: scope, expectedEnumType: nil, implicitSelfFields: implicitSelfFields),
                    index: try resolveExpr(idx, scope: scope, expectedEnumType: nil, implicitSelfFields: implicitSelfFields),
                    line: line
                )

            case .call(let callee, let args, let line):
                return try resolveCall(callee: callee, args: args, line: line, scope: scope, implicitSelfFields: implicitSelfFields)
            }
        }

        private func resolveCall(
            callee: FluxExpr,
            args: [FluxCallArg],
            line: Int,
            scope: FuncScopeBuilder?,
            implicitSelfFields: (Int, [String: Int])?
        ) throws -> FluxResolvedExpr {
            // 1. Direct identifier call: user func, user struct/class init, or host func/init.
            if case .ident(let rawName, _) = callee {
                let name = functionAliases[rawName] ?? rawName
                if let uFunc = funcMap[name] {
                    let mapped = try bindUserFuncArgs(params: uFunc.decl.params, args: args, callName: name, line: line, scope: scope, implicitSelfFields: implicitSelfFields)
                    return .callUserFunc(funcId: uFunc.id, args: mapped, line: line)
                }
                if let uStruct = structMap[name] {
                    let mapped = try bindStructInitArgs(
                        structName: name,
                        fields: uStruct.storedFields,
                        args: args,
                        line: line,
                        scope: scope,
                        implicitSelfFields: implicitSelfFields
                    )
                    return .constructStruct(structTypeId: uStruct.id, fieldArgs: mapped, line: line)
                }
                if let (hostFn, specs) = FluxHostSchema.hostFunctions[name] {
                    let mapped = try bindHostArgs(specs: specs, args: args, callName: name, line: line, scope: scope, implicitSelfFields: implicitSelfFields)
                    return .callHostFunc(funcId: hostFn, args: mapped, line: line)
                }
                throw FluxVMError.compileError(line: line, message: "未定义的函数或类型构造器：\(rawName)")
            }

            // 2. Member call: `TelemetrySnapshot.formatPower(...)`, `canvas.drawText(...)`, `path.moveTo(...)`, `rect.insetBy(...)`, `arr.append(...)`.
            if case .member(let recv, let rawMethodName, _) = callee {
                if case .ident(let staticType, _) = recv,
                   (staticType == "TelemetrySnapshot" || staticType == "CanvasTelemetrySnapshot"),
                   rawMethodName == "formatPower" {
                    let specs: [FluxHostParamSpec] = [.init(nil), .init("compact", defaultExpr: .boolLit(false))]
                    let mapped = try bindHostArgs(specs: specs, args: args, callName: "\(staticType).formatPower", line: line, scope: scope, implicitSelfFields: implicitSelfFields)
                    return .callHostFunc(funcId: .telemetryFormatPower, args: mapped, line: line)
                }

                if rawMethodName == "append" && args.count == 1 {
                    let rVal = try resolveExpr(args[0].expr, scope: scope, expectedEnumType: nil, implicitSelfFields: implicitSelfFields)
                    if case .ident(let varName, _) = recv {
                        if let slot = scope?.lookup(varName) {
                            return .callArrayAppend(targetSlot: slot, isGlobal: false, value: rVal, line: line)
                        }
                        if let gSlot = globalMap[varName] {
                            return .callArrayAppend(targetSlot: gSlot, isGlobal: true, value: rVal, line: line)
                        }
                    }
                    let rRecv = try resolveExpr(recv, scope: scope, expectedEnumType: nil, implicitSelfFields: implicitSelfFields)
                    return .callArrayAppendExpr(receiver: rRecv, value: rVal, line: line)
                }

                if rawMethodName == "contains" && args.count == 1 {
                    let rRecv = try resolveExpr(recv, scope: scope, expectedEnumType: nil, implicitSelfFields: implicitSelfFields)
                    let rVal = try resolveExpr(args[0].expr, scope: scope, expectedEnumType: nil, implicitSelfFields: implicitSelfFields)
                    return .callContains(receiver: rRecv, value: rVal, line: line)
                }

                if rawMethodName == "insetBy" {
                    let rRecv = try resolveExpr(recv, scope: scope, expectedEnumType: nil, implicitSelfFields: implicitSelfFields)
                    let specs: [FluxHostParamSpec] = [.init("dx"), .init("dy")]
                    let mapped = try bindHostArgs(specs: specs, args: args, callName: "DashRect.insetBy", line: line, scope: scope, implicitSelfFields: implicitSelfFields)
                    return .callRectInsetBy(receiver: rRecv, dx: mapped[0], dy: mapped[1], line: line)
                }

                let methodName = canvasMethodAliases[rawMethodName] ?? rawMethodName
                if let (cm, specs) = FluxHostSchema.canvasMethods[methodName] {
                    let rRecv = try resolveExpr(recv, scope: scope, expectedEnumType: nil, implicitSelfFields: implicitSelfFields)
                    let mapped = try bindHostArgs(specs: specs, args: args, callName: "DashCanvas.\(methodName)", line: line, scope: scope, implicitSelfFields: implicitSelfFields)
                    return .callCanvasMethod(receiver: rRecv, method: cm, args: mapped, line: line)
                }

                if let (pm, specs) = FluxHostSchema.pathMethods[rawMethodName] {
                    let rRecv = try resolveExpr(recv, scope: scope, expectedEnumType: nil, implicitSelfFields: implicitSelfFields)
                    let mapped = try bindHostArgs(specs: specs, args: args, callName: "DashPath.\(rawMethodName)", line: line, scope: scope, implicitSelfFields: implicitSelfFields)
                    return .callPathMethod(receiver: rRecv, method: pm, args: mapped, line: line)
                }

                throw FluxVMError.compileError(line: line, message: "不支持的方法调用 `.\(rawMethodName)(...)`")
            }

            throw FluxVMError.compileError(line: line, message: "不支持动态高阶函数/闭包调用")
        }

        private func bindHostArgs(
            specs: [FluxHostParamSpec],
            args: [FluxCallArg],
            callName: String,
            line: Int,
            scope: FuncScopeBuilder?,
            implicitSelfFields: (Int, [String: Int])?
        ) throws -> [FluxResolvedExpr] {
            var slots = [FluxResolvedExpr?](repeating: nil, count: specs.count)
            var nextPos = 0

            for arg in args {
                if let label = arg.label {
                    guard let idx = specs.firstIndex(where: { $0.label == label }) else {
                        throw FluxVMError.compileError(line: line, message: "调用 \(callName) 时包含未知参数标签 `\(label):`")
                    }
                    slots[idx] = try resolveExpr(arg.expr, scope: scope, expectedEnumType: specs[idx].expectedEnumType, implicitSelfFields: implicitSelfFields)
                    nextPos = max(nextPos, idx + 1)
                } else {
                    while nextPos < specs.count && slots[nextPos] != nil { nextPos += 1 }
                    guard nextPos < specs.count else {
                        throw FluxVMError.compileError(line: line, message: "调用 \(callName) 参数数量过多")
                    }
                    slots[nextPos] = try resolveExpr(arg.expr, scope: scope, expectedEnumType: specs[nextPos].expectedEnumType, implicitSelfFields: implicitSelfFields)
                    nextPos += 1
                }
            }

            var out: [FluxResolvedExpr] = []
            out.reserveCapacity(specs.count)
            for i in 0..<specs.count {
                if let val = slots[i] {
                    out.append(val)
                } else if let def = specs[i].defaultExpr {
                    out.append(def)
                } else {
                    let pDesc = specs[i].label ?? "#\(i)"
                    throw FluxVMError.compileError(line: line, message: "调用 \(callName) 缺少必填参数 `\(pDesc)`")
                }
            }
            return out
        }

        private func bindUserFuncArgs(
            params: [FluxParamDecl],
            args: [FluxCallArg],
            callName: String,
            line: Int,
            scope: FuncScopeBuilder?,
            implicitSelfFields: (Int, [String: Int])?
        ) throws -> [FluxResolvedExpr] {
            var slots = [FluxResolvedExpr?](repeating: nil, count: params.count)
            var nextPos = 0

            for arg in args {
                if let label = arg.label {
                    guard let idx = params.firstIndex(where: { $0.label == label || $0.name == label }) else {
                        throw FluxVMError.compileError(line: line, message: "调用 \(callName) 时包含未知参数标签 `\(label):`")
                    }
                    slots[idx] = try resolveExpr(arg.expr, scope: scope, expectedEnumType: enumTypeFor(params[idx].typeName), implicitSelfFields: implicitSelfFields)
                    nextPos = max(nextPos, idx + 1)
                } else {
                    while nextPos < params.count && slots[nextPos] != nil { nextPos += 1 }
                    guard nextPos < params.count else {
                        throw FluxVMError.compileError(line: line, message: "调用 \(callName) 参数数量过多")
                    }
                    slots[nextPos] = try resolveExpr(arg.expr, scope: scope, expectedEnumType: enumTypeFor(params[nextPos].typeName), implicitSelfFields: implicitSelfFields)
                    nextPos += 1
                }
            }

            var out: [FluxResolvedExpr] = []
            out.reserveCapacity(params.count)
            for i in 0..<params.count {
                if let val = slots[i] {
                    out.append(val)
                } else if let defAst = params[i].defaultExpr {
                    out.append(try resolveExpr(defAst, scope: nil, expectedEnumType: enumTypeFor(params[i].typeName)))
                } else {
                    throw FluxVMError.compileError(line: line, message: "调用 \(callName) 缺少必填参数 `\(params[i].name)`")
                }
            }
            return out
        }

        private func bindStructInitArgs(
            structName: String,
            fields: [FluxFieldDecl],
            args: [FluxCallArg],
            line: Int,
            scope: FuncScopeBuilder?,
            implicitSelfFields: (Int, [String: Int])?
        ) throws -> [FluxResolvedExpr] {
            var slots = [FluxResolvedExpr?](repeating: nil, count: fields.count)
            var nextPos = 0

            for arg in args {
                if let label = arg.label {
                    guard let idx = fields.firstIndex(where: { $0.name == label }) else {
                        throw FluxVMError.compileError(line: line, message: "构造 \(structName) 时包含未知字段 `\(label):`")
                    }
                    slots[idx] = try resolveExpr(arg.expr, scope: scope, expectedEnumType: enumTypeFor(fields[idx].typeName), implicitSelfFields: implicitSelfFields)
                    nextPos = max(nextPos, idx + 1)
                } else {
                    while nextPos < fields.count && slots[nextPos] != nil { nextPos += 1 }
                    guard nextPos < fields.count else {
                        throw FluxVMError.compileError(line: line, message: "构造 \(structName) 参数数量过多")
                    }
                    slots[nextPos] = try resolveExpr(arg.expr, scope: scope, expectedEnumType: enumTypeFor(fields[nextPos].typeName), implicitSelfFields: implicitSelfFields)
                    nextPos += 1
                }
            }

            var out: [FluxResolvedExpr] = []
            out.reserveCapacity(fields.count)
            for i in 0..<fields.count {
                if let val = slots[i] {
                    out.append(val)
                } else if let defAst = fields[i].defaultExpr {
                    out.append(try resolveExpr(defAst, scope: nil, expectedEnumType: enumTypeFor(fields[i].typeName)))
                } else {
                    throw FluxVMError.compileError(line: line, message: "构造 \(structName) 缺少必填字段 `\(fields[i].name)`")
                }
            }
            return out
        }
    }
}
