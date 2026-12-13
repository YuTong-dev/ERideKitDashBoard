import ERideDomain
import ERideRendering
import Foundation

// MARK: - Reusable Per-Instance VM Scratch Buffers (Zero Steady-State Stack Allocation)

internal struct FluxCallFrame {
    var funcId: Int // -1 for initGlobals, >= 0 for bytecode.functions[funcId]
    var ip: Int
    var localsBase: Int
    var localsEnd: Int
    var operandBase: Int
}

internal final class FluxVMScratchBuffers {
    var locals: [FluxValue]
    var operandStack: [FluxValue]
    var callStack: [FluxCallFrame]

    init(initialLocals: Int = 256, initialOperands: Int = 256) {
        self.locals = [FluxValue](repeating: .null, count: initialLocals)
        self.operandStack = [FluxValue](repeating: .null, count: initialOperands)
        self.callStack = []
        self.callStack.reserveCapacity(FluxRuntime.maxCallDepth + 2)
    }

    func ensureLocalsCapacity(_ needed: Int) {
        if needed > locals.count {
            locals.append(contentsOf: repeatElement(.null, count: needed - locals.count + 128))
        }
    }

    func ensureOperandCapacity(_ needed: Int) {
        if needed > operandStack.count {
            operandStack.append(contentsOf: repeatElement(.null, count: needed - operandStack.count + 128))
        }
    }
}

// MARK: - Zero-Recursion Iterative Stack Bytecode VM

internal final class FluxBytecodeVM {
    private let program: FluxProgram
    private let bytecode: FluxBytecodeModule
    private let constValues: [FluxValue]
    private let structFieldLookup: [[String: Int]]
    private let buffers: FluxVMScratchBuffers
    private let instructionLimit: Int
    private let timeoutSeconds: Double
    private let deadlineSec: Double
    private let phase: String

    var globals: [FluxValue]
    private var instructions: Int = 0
    private var sp: Int = 0
    private var lp: Int = 0
    private var maxSP: Int = 0
    private var maxLP: Int = 0

    init(
        program: FluxProgram,
        constValues: [FluxValue],
        globals: [FluxValue],
        structFieldLookup: [[String: Int]],
        buffers: FluxVMScratchBuffers,
        instructionLimit: Int,
        timeoutSeconds: Double,
        phase: String
    ) {
        self.program = program
        self.bytecode = program.bytecode
        self.constValues = constValues
        self.globals = globals
        self.structFieldLookup = structFieldLookup
        self.buffers = buffers
        self.instructionLimit = instructionLimit
        self.timeoutSeconds = timeoutSeconds
        self.deadlineSec = ProcessInfo.processInfo.systemUptime + timeoutSeconds
        self.phase = phase
    }

    @discardableResult
    func run(funcId: Int, args: [FluxValue]) throws -> FluxValue {
        buffers.callStack.removeAll(keepingCapacity: true)
        sp = 0
        lp = 0
        maxSP = 0
        maxLP = 0
        instructions = 0

        defer {
            let clearSP = min(maxSP, buffers.operandStack.count)
            for i in 0..<clearSP {
                buffers.operandStack[i] = .null
            }
            let clearLP = min(maxLP, buffers.locals.count)
            for i in 0..<clearLP {
                buffers.locals[i] = .null
            }
            buffers.callStack.removeAll(keepingCapacity: true)
            sp = 0
            lp = 0
        }

        try pushEntryFrame(funcId: funcId, args: args)
        return try executeLoop()
    }

    @inline(__always)
    private func push(_ v: FluxValue) {
        if sp >= buffers.operandStack.count {
            buffers.ensureOperandCapacity(sp + 1)
        }
        buffers.operandStack[sp] = v
        sp += 1
        if sp > maxSP { maxSP = sp }
    }

    @inline(__always)
    private func pop() -> FluxValue {
        sp -= 1
        let v = buffers.operandStack[sp]
        buffers.operandStack[sp] = .null
        return v
    }

    private func functionFor(_ funcId: Int) -> FluxBytecodeFunction {
        funcId < 0 ? bytecode.initGlobals : bytecode.functions[funcId]
    }

    private func pushEntryFrame(funcId: Int, args: [FluxValue]) throws {
        if buffers.callStack.count >= FluxRuntime.maxCallDepth {
            throw FluxVMError.callDepthExceeded(limit: FluxRuntime.maxCallDepth)
        }
        let fn = functionFor(funcId)
        let frameLocals = max(fn.localCount, args.count)
        let localsBase = lp
        let localsEnd = localsBase + frameLocals
        buffers.ensureLocalsCapacity(localsEnd)
        lp = localsEnd
        if lp > maxLP { maxLP = lp }

        for i in 0..<args.count {
            buffers.locals[localsBase + i] = args[i].copyForValueSemantics()
        }
        for i in args.count..<frameLocals {
            buffers.locals[localsBase + i] = .null
        }
        buffers.callStack.append(FluxCallFrame(
            funcId: funcId,
            ip: 0,
            localsBase: localsBase,
            localsEnd: localsEnd,
            operandBase: sp
        ))
    }

    private func pushCallFrameFromStack(funcId: Int, argCount: Int) throws {
        if buffers.callStack.count >= FluxRuntime.maxCallDepth {
            throw FluxVMError.callDepthExceeded(limit: FluxRuntime.maxCallDepth)
        }
        let fn = functionFor(funcId)
        let frameLocals = max(fn.localCount, argCount)
        let argBase = sp - argCount
        let localsBase = lp
        let localsEnd = localsBase + frameLocals
        buffers.ensureLocalsCapacity(localsEnd)
        lp = localsEnd
        if lp > maxLP { maxLP = lp }

        for i in 0..<argCount {
            buffers.locals[localsBase + i] = buffers.operandStack[argBase + i].copyForValueSemantics()
            buffers.operandStack[argBase + i] = .null
        }
        for i in argCount..<frameLocals {
            buffers.locals[localsBase + i] = .null
        }
        sp = argBase

        buffers.callStack.append(FluxCallFrame(
            funcId: funcId,
            ip: 0,
            localsBase: localsBase,
            localsEnd: localsEnd,
            operandBase: sp
        ))
    }

    private func pushSingleArgFrame(funcId: Int, arg0: FluxValue) throws {
        if buffers.callStack.count >= FluxRuntime.maxCallDepth {
            throw FluxVMError.callDepthExceeded(limit: FluxRuntime.maxCallDepth)
        }
        let fn = functionFor(funcId)
        let frameLocals = max(fn.localCount, 1)
        let localsBase = lp
        let localsEnd = localsBase + frameLocals
        buffers.ensureLocalsCapacity(localsEnd)
        lp = localsEnd
        if lp > maxLP { maxLP = lp }

        buffers.locals[localsBase] = arg0.copyForValueSemantics()
        for i in 1..<frameLocals {
            buffers.locals[localsBase + i] = .null
        }
        buffers.callStack.append(FluxCallFrame(
            funcId: funcId,
            ip: 0,
            localsBase: localsBase,
            localsEnd: localsEnd,
            operandBase: sp
        ))
    }

    private func executeLoop() throws -> FluxValue {
        let names = bytecode.names
        var frameIdx = buffers.callStack.count - 1
        var curFn = functionFor(buffers.callStack[frameIdx].funcId)
        var code = curFn.code
        var lines = curFn.lines
        var ip = buffers.callStack[frameIdx].ip
        var localsBase = buffers.callStack[frameIdx].localsBase

        while true {
            guard ip < code.count else {
                // Implicit return nil if somehow reaching end without explicit `ret`
                let poppedFrame = buffers.callStack.removeLast()
                for i in poppedFrame.localsBase..<poppedFrame.localsEnd {
                    buffers.locals[i] = .null
                }
                lp = poppedFrame.localsBase
                while sp > poppedFrame.operandBase {
                    sp -= 1
                    buffers.operandStack[sp] = .null
                }
                if buffers.callStack.isEmpty {
                    return .null
                }
                push(.null)
                frameIdx = buffers.callStack.count - 1
                curFn = functionFor(buffers.callStack[frameIdx].funcId)
                code = curFn.code
                lines = curFn.lines
                ip = buffers.callStack[frameIdx].ip
                localsBase = buffers.callStack[frameIdx].localsBase
                continue
            }

            instructions += 1
            if instructions > instructionLimit {
                throw FluxVMError.instructionLimitExceeded(limit: instructionLimit, phase: phase)
            }
            if (instructions & 63) == 0 {
                if ProcessInfo.processInfo.systemUptime > deadlineSec {
                    throw FluxVMError.timeLimitExceeded(seconds: timeoutSeconds, phase: phase)
                }
            }

            let op = code[ip]
            let line = lines[ip]
            ip += 1

            switch op {
            case .loadConst(let idx):
                push(constValues[idx])

            case .loadNull:
                push(.null)

            case .loadLocal(let slot):
                push(buffers.locals[localsBase + slot])

            case .storeLocal(let slot):
                buffers.locals[localsBase + slot] = pop()

            case .storeLocalCopy(let slot):
                buffers.locals[localsBase + slot] = pop().copyForValueSemantics()

            case .loadGlobal(let slot):
                push(globals[slot])

            case .storeGlobalCopy(let slot):
                globals[slot] = pop().copyForValueSemantics()

            case .compoundAssignLocal(let slot, let assignOp):
                let rhs = pop()
                let cur = buffers.locals[localsBase + slot]
                buffers.locals[localsBase + slot] = try Self.applyAssignOp(assignOp, cur: cur, rhs: rhs, line: line)

            case .compoundAssignGlobal(let slot, let assignOp):
                let rhs = pop()
                let cur = globals[slot]
                globals[slot] = try Self.applyAssignOp(assignOp, cur: cur, rhs: rhs, line: line)

            case .pop:
                _ = pop()

            case .unaryNeg:
                let v = pop()
                switch v {
                case .int(let i): push(.int(0 &- i))
                case .double(let d): push(.double(-d))
                default: throw FluxVMError.runtimeError(line: line, message: "一元负号仅支持数值")
                }

            case .unaryNot:
                let b = try pop().asBool(line: line)
                push(.bool(!b))

            case .add:
                let r = pop(); let l = pop()
                push(try Self.evalAdd(l, r, line: line))
            case .sub:
                let r = pop(); let l = pop()
                push(try Self.evalSub(l, r, line: line))
            case .mul:
                let r = pop(); let l = pop()
                push(try Self.evalMul(l, r, line: line))
            case .div:
                let r = pop(); let l = pop()
                push(try Self.evalDiv(l, r, line: line))
            case .mod:
                let r = pop(); let l = pop()
                push(try Self.evalMod(l, r, line: line))
            case .eq:
                let r = pop(); let l = pop()
                push(.bool(FluxValue.isEqual(l, r)))
            case .notEq:
                let r = pop(); let l = pop()
                push(.bool(!FluxValue.isEqual(l, r)))
            case .lt:
                let r = pop(); let l = pop()
                push(try Self.evalCompare(.lt, l, r, line: line))
            case .ltEq:
                let r = pop(); let l = pop()
                push(try Self.evalCompare(.ltEq, l, r, line: line))
            case .gt:
                let r = pop(); let l = pop()
                push(try Self.evalCompare(.gt, l, r, line: line))
            case .gtEq:
                let r = pop(); let l = pop()
                push(try Self.evalCompare(.gtEq, l, r, line: line))
            case .bitAnd:
                let r = try pop().asInt(line: line); let l = try pop().asInt(line: line)
                push(.int(l & r))
            case .bitOr:
                let r = try pop().asInt(line: line); let l = try pop().asInt(line: line)
                push(.int(l | r))
            case .bitXor:
                let r = try pop().asInt(line: line); let l = try pop().asInt(line: line)
                push(.int(l ^ r))
            case .shl:
                let r = try pop().asInt(line: line); let l = try pop().asInt(line: line)
                push(.int(l << r))
            case .shr:
                let r = try pop().asInt(line: line); let l = try pop().asInt(line: line)
                push(.int(l >> r))

            case .assertBool:
                let b = try pop().asBool(line: line)
                push(.bool(b))

            case .jump(let target):
                ip = target

            case .jumpIfNotTrue(let target):
                let v = pop()
                if case .bool(true) = v {
                    // fall through
                } else {
                    ip = target
                }

            case .jumpIfTrue(let target):
                let v = pop()
                if case .bool(true) = v {
                    ip = target
                }

            case .jumpIfFalseKeepBool(let target):
                let b = try buffers.operandStack[sp - 1].asBool(line: line)
                if !b {
                    buffers.operandStack[sp - 1] = .bool(false)
                    ip = target
                } else {
                    _ = pop()
                }

            case .jumpIfTrueKeepBool(let target):
                let b = try buffers.operandStack[sp - 1].asBool(line: line)
                if b {
                    buffers.operandStack[sp - 1] = .bool(true)
                    ip = target
                } else {
                    _ = pop()
                }

            case .jumpIfNotNilKeep(let target):
                if !buffers.operandStack[sp - 1].isNull {
                    ip = target
                } else {
                    _ = pop()
                }

            case .jumpIfNilOrBindLocal(let slot, let target):
                let v = pop()
                if v.isNull {
                    ip = target
                } else {
                    buffers.locals[localsBase + slot] = v.copyForValueSemantics()
                }

            case .forRangeInit(let iterSlot, let upperSlot, let inclusive, let exitTarget):
                let eVal = try pop().asInt(line: line)
                let sVal = try pop().asInt(line: line)
                if !inclusive && eVal == Int.min {
                    ip = exitTarget
                } else {
                    let upper = inclusive ? eVal : (eVal - 1)
                    if sVal > upper {
                        ip = exitTarget
                    } else {
                        buffers.locals[localsBase + iterSlot] = .int(sVal)
                        buffers.locals[localsBase + upperSlot] = .int(upper)
                    }
                }

            case .forRangeStep(let iterSlot, let upperSlot, let bodyTarget):
                if case .int(let cur) = buffers.locals[localsBase + iterSlot],
                   case .int(let upper) = buffers.locals[localsBase + upperSlot],
                   cur < upper && cur != Int.max {
                    buffers.locals[localsBase + iterSlot] = .int(cur + 1)
                    ip = bodyTarget
                }

            case .forEachInit(let seqSlot, let idxSlot, let exitTarget):
                let iterVal = pop()
                switch iterVal {
                case .array(let box):
                    if box.elements.isEmpty {
                        ip = exitTarget
                    } else {
                        buffers.locals[localsBase + seqSlot] = .array(FluxArrayBox(box.elements))
                        buffers.locals[localsBase + idxSlot] = .int(0)
                    }
                case .string(let str):
                    if str.isEmpty {
                        ip = exitTarget
                    } else {
                        let chars = str.map { FluxValue.string(String($0)) }
                        buffers.locals[localsBase + seqSlot] = .array(FluxArrayBox(chars))
                        buffers.locals[localsBase + idxSlot] = .int(0)
                    }
                default:
                    throw FluxVMError.runtimeError(line: line, message: "for-in 仅支持遍历数组或字符串")
                }

            case .forEachLoad(let seqSlot, let idxSlot, let varSlot):
                if case .array(let box) = buffers.locals[localsBase + seqSlot],
                   case .int(let idx) = buffers.locals[localsBase + idxSlot],
                   idx >= 0 && idx < box.elements.count {
                    buffers.locals[localsBase + varSlot] = box.elements[idx].copyForValueSemantics()
                }

            case .forEachStep(let seqSlot, let idxSlot, let bodyTarget):
                if case .array(let box) = buffers.locals[localsBase + seqSlot],
                   case .int(let idx) = buffers.locals[localsBase + idxSlot] {
                    let nextIdx = idx + 1
                    if nextIdx < box.elements.count {
                        buffers.locals[localsBase + idxSlot] = .int(nextIdx)
                        ip = bodyTarget
                    }
                }

            case .makeArray(let count):
                if count > FluxRuntime.maxArrayElements {
                    throw FluxVMError.arraySizeLimitExceeded(limit: FluxRuntime.maxArrayElements)
                }
                let base = sp - count
                var arr: [FluxValue] = []
                arr.reserveCapacity(count)
                for i in base..<sp {
                    arr.append(buffers.operandStack[i].copyForValueSemantics())
                    buffers.operandStack[i] = .null
                }
                sp = base
                push(.array(FluxArrayBox(arr)))

            case .stringInterp(let count):
                let base = sp - count
                var out = ""
                for i in base..<sp {
                    out += buffers.operandStack[i].stringify()
                    buffers.operandStack[i] = .null
                }
                sp = base
                push(.string(out))

            case .getIndex:
                let idx = try pop().asInt(line: line)
                let recv = pop()
                guard case .array(let box) = recv else {
                    throw FluxVMError.runtimeError(line: line, message: "下标读取仅支持数组")
                }
                guard idx >= 0 && idx < box.elements.count else {
                    throw FluxVMError.runtimeError(line: line, message: "数组下标越界：\(idx)（长度 \(box.elements.count)）")
                }
                push(box.elements[idx])

            case .setIndex(let assignOp):
                let rhs = pop()
                let idx = try pop().asInt(line: line)
                let recv = pop()
                guard case .array(let box) = recv else {
                    throw FluxVMError.runtimeError(line: line, message: "下标赋值目标不是数组")
                }
                guard idx >= 0 && idx < box.elements.count else {
                    throw FluxVMError.runtimeError(line: line, message: "数组下标越界：\(idx)（长度 \(box.elements.count)）")
                }
                if assignOp == .assign {
                    box.elements[idx] = rhs.copyForValueSemantics()
                } else {
                    box.elements[idx] = try Self.applyAssignOp(assignOp, cur: box.elements[idx], rhs: rhs, line: line)
                }

            case .makeStruct(let typeId, let argCount):
                let meta = program.structs[typeId]
                let base = sp - argCount
                var fields: [FluxValue] = []
                fields.reserveCapacity(argCount)
                for i in base..<sp {
                    fields.append(buffers.operandStack[i].copyForValueSemantics())
                    buffers.operandStack[i] = .null
                }
                sp = base
                push(.instance(FluxInstanceBox(typeId: typeId, isClass: meta.isClass, fields: fields)))

            case .getField(let nameId, let fieldIndex, let optional):
                let recv = pop()
                let memberName = names[nameId]
                if recv.isNull {
                    if optional {
                        push(.null)
                        continue
                    }
                    throw FluxVMError.runtimeError(line: line, message: "尝试在 nil 上读取属性 `.\(memberName)`")
                }
                switch recv {
                case .color(let c):
                    push(try FluxHostBindings.getColorProperty(c, name: memberName, line: line))
                case .point(let p):
                    push(try FluxHostBindings.getPointProperty(p, name: memberName, line: line))
                case .rect(let r):
                    push(try FluxHostBindings.getRectProperty(r, name: memberName, line: line))
                case .array(let box):
                    if memberName == "count" { push(.int(box.elements.count)) }
                    else if memberName == "isEmpty" { push(.bool(box.elements.isEmpty)) }
                    else { throw FluxVMError.runtimeError(line: line, message: "数组不支持属性 `.\(memberName)`") }
                case .string(let s):
                    if memberName == "count" { push(.int(s.count)) }
                    else if memberName == "isEmpty" { push(.bool(s.isEmpty)) }
                    else { throw FluxVMError.runtimeError(line: line, message: "字符串不支持属性 `.\(memberName)`") }
                case .instance(let box):
                    if let fIdx = fieldIndex, fIdx >= 0, fIdx < box.fields.count {
                        push(box.fields[fIdx])
                    } else if let found = structFieldLookup[box.typeId][memberName], found >= 0, found < box.fields.count {
                        push(box.fields[found])
                    } else if let compFn = program.structs[box.typeId].computedPropFuncs[memberName] {
                        buffers.callStack[frameIdx].ip = ip
                        try pushSingleArgFrame(funcId: compFn, arg0: recv)
                        frameIdx = buffers.callStack.count - 1
                        curFn = functionFor(compFn)
                        code = curFn.code
                        lines = curFn.lines
                        ip = 0
                        localsBase = buffers.callStack[frameIdx].localsBase
                    } else {
                        throw FluxVMError.runtimeError(line: line, message: "结构体不包含属性 `.\(memberName)`")
                    }
                case .userEnum(let enumId, _):
                    if let compFn = program.enums[enumId].computedPropFuncs[memberName] {
                        buffers.callStack[frameIdx].ip = ip
                        try pushSingleArgFrame(funcId: compFn, arg0: recv)
                        frameIdx = buffers.callStack.count - 1
                        curFn = functionFor(compFn)
                        code = curFn.code
                        lines = curFn.lines
                        ip = 0
                        localsBase = buffers.callStack[frameIdx].localsBase
                    } else {
                        throw FluxVMError.runtimeError(line: line, message: "枚举不包含属性 `.\(memberName)`")
                    }
                case .host(let hb):
                    push(try FluxHostBindings.getHostProperty(hb.object, name: memberName, line: line))
                default:
                    throw FluxVMError.runtimeError(line: line, message: "不支持在该值上访问属性 `.\(memberName)`")
                }

            case .setField(let nameId, let fieldIndex, let assignOp):
                let rhs = pop()
                let recv = pop()
                let memberName = names[nameId]
                try handleSetField(recv: recv, memberName: memberName, fieldIndex: fieldIndex, op: assignOp, rhs: rhs, line: line)

            case .arrayAppendLocal(let slot):
                let val = pop()
                guard case .array(let box) = buffers.locals[localsBase + slot] else {
                    throw FluxVMError.runtimeError(line: line, message: "append 仅支持数组变量")
                }
                if box.elements.count >= FluxRuntime.maxArrayElements {
                    throw FluxVMError.arraySizeLimitExceeded(limit: FluxRuntime.maxArrayElements)
                }
                box.elements.append(val.copyForValueSemantics())
                push(.null)

            case .arrayAppendGlobal(let slot):
                let val = pop()
                guard case .array(let box) = globals[slot] else {
                    throw FluxVMError.runtimeError(line: line, message: "append 仅支持数组变量")
                }
                if box.elements.count >= FluxRuntime.maxArrayElements {
                    throw FluxVMError.arraySizeLimitExceeded(limit: FluxRuntime.maxArrayElements)
                }
                box.elements.append(val.copyForValueSemantics())
                push(.null)

            case .arrayAppendExpr:
                let val = pop()
                let recv = pop()
                guard case .array(let box) = recv else {
                    throw FluxVMError.runtimeError(line: line, message: "append 仅支持数组")
                }
                if box.elements.count >= FluxRuntime.maxArrayElements {
                    throw FluxVMError.arraySizeLimitExceeded(limit: FluxRuntime.maxArrayElements)
                }
                box.elements.append(val.copyForValueSemantics())
                push(.null)

            case .contains:
                let needle = pop()
                let recv = pop()
                switch recv {
                case .string(let s):
                    push(.bool(s.contains(try needle.asString(line: line))))
                case .array(let box):
                    push(.bool(box.elements.contains(where: { FluxValue.isEqual($0, needle) })))
                default:
                    throw FluxVMError.runtimeError(line: line, message: "contains 仅支持字符串或数组")
                }

            case .rectInsetBy:
                let dy = try pop().asDouble(line: line)
                let dx = try pop().asDouble(line: line)
                let recv = pop()
                guard case .rect(let r) = recv else {
                    throw FluxVMError.runtimeError(line: line, message: "insetBy 仅支持 DashRect")
                }
                push(.rect(r.insetBy(dx: dx, dy: dy)))

            case .callUser(let funcId, let argCount):
                buffers.callStack[frameIdx].ip = ip
                try pushCallFrameFromStack(funcId: funcId, argCount: argCount)
                frameIdx = buffers.callStack.count - 1
                curFn = functionFor(funcId)
                code = curFn.code
                lines = curFn.lines
                ip = 0
                localsBase = buffers.callStack[frameIdx].localsBase

            case .callHostFunc(let hostFn, let argCount):
                let argBase = sp - argCount
                let result = try FluxHostBindings.evalHostFunc(hostFn, stack: buffers.operandStack, base: argBase, line: line)
                for i in argBase..<sp { buffers.operandStack[i] = .null }
                sp = argBase
                push(result)

            case .callCanvas(let method, let argCount):
                let recvIdx = sp - argCount - 1
                let argBase = sp - argCount
                guard case .host(let hb) = buffers.operandStack[recvIdx],
                      case .canvas(let canvas) = hb.object else {
                    throw FluxVMError.runtimeError(line: line, message: "期望 DashCanvas 接收者")
                }
                let result = try FluxHostBindings.evalCanvasMethod(
                    canvas: canvas,
                    method: method,
                    stack: buffers.operandStack,
                    base: argBase,
                    line: line
                )
                for i in recvIdx..<sp { buffers.operandStack[i] = .null }
                sp = recvIdx
                push(result)

            case .callPath(let method, let argCount):
                let recvIdx = sp - argCount - 1
                let argBase = sp - argCount
                guard case .host(let hb) = buffers.operandStack[recvIdx],
                      case .path(let path) = hb.object else {
                    throw FluxVMError.runtimeError(line: line, message: "期望 DashPath 接收者")
                }
                let result = try FluxHostBindings.evalPathMethod(
                    path: path,
                    method: method,
                    stack: buffers.operandStack,
                    base: argBase,
                    line: line
                )
                for i in recvIdx..<sp { buffers.operandStack[i] = .null }
                sp = recvIdx
                push(result)

            case .ret:
                let retVal = pop()
                let poppedFrame = buffers.callStack.removeLast()
                for i in poppedFrame.localsBase..<poppedFrame.localsEnd {
                    buffers.locals[i] = .null
                }
                lp = poppedFrame.localsBase
                while sp > poppedFrame.operandBase {
                    sp -= 1
                    buffers.operandStack[sp] = .null
                }
                if buffers.callStack.isEmpty {
                    return retVal
                }
                push(retVal)
                frameIdx = buffers.callStack.count - 1
                curFn = functionFor(buffers.callStack[frameIdx].funcId)
                code = curFn.code
                lines = curFn.lines
                ip = buffers.callStack[frameIdx].ip
                localsBase = buffers.callStack[frameIdx].localsBase
            }
        }
    }

    // MARK: - Out-of-Line Helpers (Keep Main Dispatch Loop Stack Frame Minimal)

    @inline(never)
    private func handleSetField(
        recv: FluxValue,
        memberName: String,
        fieldIndex: Int?,
        op: FluxAssignOp,
        rhs: FluxValue,
        line: Int
    ) throws {
        switch recv {
        case .instance(let box):
            let idx: Int
            if let f = fieldIndex, f >= 0, f < box.fields.count {
                idx = f
            } else if let found = structFieldLookup[box.typeId][memberName], found >= 0, found < box.fields.count {
                idx = found
            } else {
                throw FluxVMError.runtimeError(line: line, message: "结构体不包含属性 `.\(memberName)`")
            }
            if op == .assign {
                box.fields[idx] = rhs.copyForValueSemantics()
            } else {
                box.fields[idx] = try Self.applyAssignOp(op, cur: box.fields[idx], rhs: rhs, line: line)
            }
        case .host(let hb):
            let h = hb.object
            let newVal: FluxValue
            if op == .assign {
                newVal = rhs
            } else {
                let cur = try FluxHostBindings.getHostProperty(h, name: memberName, line: line)
                newVal = try Self.applyAssignOp(op, cur: cur, rhs: rhs, line: line)
            }
            try FluxHostBindings.setHostProperty(h, name: memberName, value: newVal, line: line)
        default:
            throw FluxVMError.runtimeError(line: line, message: "无法给非对象成员 `.\(memberName)` 赋值")
        }
    }

    @inline(never)
    private static func applyAssignOp(_ op: FluxAssignOp, cur: FluxValue, rhs: FluxValue, line: Int) throws -> FluxValue {
        switch op {
        case .assign: return rhs.copyForValueSemantics()
        case .addAssign: return try evalAdd(cur, rhs, line: line)
        case .subAssign: return try evalSub(cur, rhs, line: line)
        case .mulAssign: return try evalMul(cur, rhs, line: line)
        case .divAssign: return try evalDiv(cur, rhs, line: line)
        }
    }

    @inline(never)
    private static func evalAdd(_ l: FluxValue, _ r: FluxValue, line: Int) throws -> FluxValue {
        switch (l, r) {
        case (.int(let a), .int(let b)): return .int(a &+ b)
        case (.double(let a), .double(let b)): return .double(a + b)
        case (.int(let a), .double(let b)): return .double(Double(a) + b)
        case (.double(let a), .int(let b)): return .double(a + Double(b))
        case (.string(let a), .string(let b)): return .string(a + b)
        default: throw FluxVMError.runtimeError(line: line, message: "`+` 运算类型不匹配")
        }
    }

    @inline(never)
    private static func evalSub(_ l: FluxValue, _ r: FluxValue, line: Int) throws -> FluxValue {
        switch (l, r) {
        case (.int(let a), .int(let b)): return .int(a &- b)
        case (.double(let a), .double(let b)): return .double(a - b)
        case (.int(let a), .double(let b)): return .double(Double(a) - b)
        case (.double(let a), .int(let b)): return .double(a - Double(b))
        default: throw FluxVMError.runtimeError(line: line, message: "`-` 运算类型不匹配")
        }
    }

    @inline(never)
    private static func evalMul(_ l: FluxValue, _ r: FluxValue, line: Int) throws -> FluxValue {
        switch (l, r) {
        case (.int(let a), .int(let b)): return .int(a &* b)
        case (.double(let a), .double(let b)): return .double(a * b)
        case (.int(let a), .double(let b)): return .double(Double(a) * b)
        case (.double(let a), .int(let b)): return .double(a * Double(b))
        default: throw FluxVMError.runtimeError(line: line, message: "`*` 运算类型不匹配")
        }
    }

    @inline(never)
    private static func evalDiv(_ l: FluxValue, _ r: FluxValue, line: Int) throws -> FluxValue {
        switch (l, r) {
        case (.int(let a), .int(let b)):
            guard b != 0 else { throw FluxVMError.runtimeError(line: line, message: "整数除零错误") }
            guard !(a == Int.min && b == -1) else {
                throw FluxVMError.runtimeError(line: line, message: "整数除法溢出错误")
            }
            return .int(a / b)
        case (.double(let a), .double(let b)):
            return .double(b == 0.0 ? 0.0 : (a / b))
        case (.int(let a), .double(let b)):
            return .double(b == 0.0 ? 0.0 : (Double(a) / b))
        case (.double(let a), .int(let b)):
            return .double(b == 0 ? 0.0 : (a / Double(b)))
        default:
            throw FluxVMError.runtimeError(line: line, message: "`/` 运算类型不匹配")
        }
    }

    @inline(never)
    private static func evalMod(_ l: FluxValue, _ r: FluxValue, line: Int) throws -> FluxValue {
        let a = try l.asInt(line: line)
        let b = try r.asInt(line: line)
        guard b != 0 else { throw FluxVMError.runtimeError(line: line, message: "取模除零错误") }
        if a == Int.min && b == -1 { return .int(0) }
        return .int(a % b)
    }

    @inline(never)
    private static func evalCompare(_ op: FluxBinOp, _ l: FluxValue, _ r: FluxValue, line: Int) throws -> FluxValue {
        switch op {
        case .lt:
            switch (l, r) {
            case (.int(let a), .int(let b)): return .bool(a < b)
            case (.double(let a), .double(let b)): return .bool(a < b)
            case (.int(let a), .double(let b)): return .bool(Double(a) < b)
            case (.double(let a), .int(let b)): return .bool(a < Double(b))
            default: throw FluxVMError.runtimeError(line: line, message: "`<` 比较类型不匹配")
            }
        case .ltEq:
            switch (l, r) {
            case (.int(let a), .int(let b)): return .bool(a <= b)
            case (.double(let a), .double(let b)): return .bool(a <= b)
            case (.int(let a), .double(let b)): return .bool(Double(a) <= b)
            case (.double(let a), .int(let b)): return .bool(a <= Double(b))
            default: throw FluxVMError.runtimeError(line: line, message: "`<=` 比较类型不匹配")
            }
        case .gt:
            switch (l, r) {
            case (.int(let a), .int(let b)): return .bool(a > b)
            case (.double(let a), .double(let b)): return .bool(a > b)
            case (.int(let a), .double(let b)): return .bool(Double(a) > b)
            case (.double(let a), .int(let b)): return .bool(a > Double(b))
            default: throw FluxVMError.runtimeError(line: line, message: "`>` 比较类型不匹配")
            }
        case .gtEq:
            switch (l, r) {
            case (.int(let a), .int(let b)): return .bool(a >= b)
            case (.double(let a), .double(let b)): return .bool(a >= b)
            case (.int(let a), .double(let b)): return .bool(Double(a) >= b)
            case (.double(let a), .int(let b)): return .bool(a >= Double(b))
            default: throw FluxVMError.runtimeError(line: line, message: "`>=` 比较类型不匹配")
            }
        default:
            return .bool(false)
        }
    }
}
