import Foundation

/// Receives parsed actions. Implemented by `Terminal`.
protocol ParserHandler: AnyObject {
    func printASCII(_ bytes: UnsafeBufferPointer<UInt8>)
    func printScalar(_ c: UInt32)
    func execute(_ c: UInt8)
    func csiDispatch(_ final: UInt8, params: CSIParams, intermediates: [UInt8], privateMarker: UInt8)
    func escDispatch(_ final: UInt8, intermediates: [UInt8])
    func oscDispatch(_ data: [UInt8])
    func dcsDispatch(_ final: UInt8, params: CSIParams, intermediates: [UInt8], privateMarker: UInt8, data: [UInt8])
    func apcDispatch(_ data: [UInt8])
}

/// CSI parameters with xterm colon sub-parameter support.
struct CSIParams {
    var values: [Int] = []
    /// `isSub[i]` is true when values[i] was introduced by ':' (a sub-parameter of the previous one).
    var isSub: [Bool] = []

    var count: Int { values.count }

    /// Parameter `i`, treating missing or 0 as `def`.
    func get(_ i: Int, _ def: Int) -> Int {
        guard i < values.count else { return def }
        let v = values[i]
        return v <= 0 ? def : v
    }

    /// Raw parameter (0 when absent).
    func raw(_ i: Int) -> Int { i < values.count ? max(0, values[i]) : 0 }

    mutating func reset() {
        values.removeAll(keepingCapacity: true)
        isSub.removeAll(keepingCapacity: true)
    }
}

/// A DEC/ANSI escape sequence parser (after Paul Williams' state diagram), with UTF-8 decoding.
final class Parser {
    private enum State {
        case ground, escape, escapeIntermediate
        case csiEntry, csiParam, csiIntermediate, csiIgnore
        case oscString, dcsEntry, dcsParam, dcsIntermediate, dcsPassthrough, dcsIgnore
        case sosPmString, apcString
    }

    weak var handler: ParserHandler?

    private var state: State = .ground
    private var params = CSIParams()
    private var currentParam: Int = -1   // -1: no digits seen yet
    private var nextIsSub = false
    private var intermediates: [UInt8] = []
    private var privateMarker: UInt8 = 0
    private var stringBuf: [UInt8] = []
    private var dcsFinal: UInt8 = 0
    private var stringEscPending = false   // saw ESC inside a string; waiting for '\'
    private let maxString = 64 * 1024 * 1024

    // UTF-8 decoding state
    private var utf8Need = 0
    private var utf8Acc: UInt32 = 0

    func feed(_ data: UnsafeBufferPointer<UInt8>) {
        guard let base = data.baseAddress, let handler else { return }
        let n = data.count
        var i = 0
        while i < n {
            let b = base[i]
            if state == .ground && utf8Need == 0 {
                // Fast path: a run of printable ASCII.
                if b >= 0x20 && b < 0x7F {
                    var j = i + 1
                    while j < n, base[j] >= 0x20, base[j] < 0x7F { j += 1 }
                    handler.printASCII(UnsafeBufferPointer(start: base + i, count: j - i))
                    i = j
                    continue
                }
            }
            step(b, handler)
            i += 1
        }
    }

    func feed(_ bytes: [UInt8]) {
        bytes.withUnsafeBufferPointer { feed($0) }
    }

    @inline(__always)
    private func step(_ b: UInt8, _ h: ParserHandler) {
        // String states consume nearly everything.
        switch state {
        case .oscString, .dcsPassthrough, .dcsIgnore, .sosPmString, .apcString:
            stringByte(b, h)
            return
        default: break
        }

        // UTF-8 continuation in ground state.
        if state == .ground {
            if utf8Need > 0 {
                if b & 0xC0 == 0x80 {
                    utf8Acc = (utf8Acc << 6) | UInt32(b & 0x3F)
                    utf8Need -= 1
                    if utf8Need == 0 { h.printScalar(utf8Acc) }
                    return
                }
                utf8Need = 0
                h.printScalar(0xFFFD)
                // fall through and handle b normally
            }
            if b >= 0xC2 && b <= 0xF4 {
                if b < 0xE0 { utf8Need = 1; utf8Acc = UInt32(b & 0x1F) }
                else if b < 0xF0 { utf8Need = 2; utf8Acc = UInt32(b & 0x0F) }
                else { utf8Need = 3; utf8Acc = UInt32(b & 0x07) }
                return
            }
            if b >= 0x80 { h.printScalar(0xFFFD); return }
        }

        // "Anywhere" transitions.
        if b == 0x1B { enterEscape(); return }
        if b == 0x18 || b == 0x1A { state = .ground; return }

        if b < 0x20 {
            h.execute(b)
            return
        }
        if b == 0x7F { return }

        switch state {
        case .ground:
            h.printScalar(UInt32(b))

        case .escape:
            switch b {
            case 0x20...0x2F: intermediates.append(b); state = .escapeIntermediate
            case 0x5B: enterCSI()                          // [
            case 0x5D: stringBuf.removeAll(keepingCapacity: true); state = .oscString  // ]
            case 0x50: enterDCS()                          // P
            case 0x58, 0x5E: stringBuf.removeAll(); state = .sosPmString  // X ^
            case 0x5F: stringBuf.removeAll(keepingCapacity: true); state = .apcString   // _
            default:
                h.escDispatch(b, intermediates: intermediates)
                state = .ground
            }

        case .escapeIntermediate:
            if b <= 0x2F { intermediates.append(b) } else {
                h.escDispatch(b, intermediates: intermediates)
                state = .ground
            }

        case .csiEntry, .csiParam:
            switch b {
            case 0x30...0x39:
                currentParam = (currentParam < 0 ? 0 : currentParam) &* 10 &+ Int(b - 0x30)
                if currentParam > 0xFFFF { currentParam = 0xFFFF }
                state = .csiParam
            case 0x3B, 0x3A:
                pushParam()
                nextIsSub = (b == 0x3A)
                state = .csiParam
            case 0x3C...0x3F:
                if state == .csiEntry { privateMarker = b } else { state = .csiIgnore }
            case 0x20...0x2F:
                pushParamIfNeeded()
                intermediates.append(b)
                state = .csiIntermediate
            case 0x40...0x7E:
                pushParamIfNeeded()
                h.csiDispatch(b, params: params, intermediates: intermediates, privateMarker: privateMarker)
                state = .ground
            default: break
            }

        case .csiIntermediate:
            switch b {
            case 0x20...0x2F: intermediates.append(b)
            case 0x40...0x7E:
                h.csiDispatch(b, params: params, intermediates: intermediates, privateMarker: privateMarker)
                state = .ground
            default: state = .csiIgnore
            }

        case .csiIgnore:
            if b >= 0x40 && b <= 0x7E { state = .ground }

        case .dcsEntry, .dcsParam:
            switch b {
            case 0x30...0x39:
                currentParam = (currentParam < 0 ? 0 : currentParam) &* 10 &+ Int(b - 0x30)
                if currentParam > 0xFFFF { currentParam = 0xFFFF }
                state = .dcsParam
            case 0x3B, 0x3A:
                pushParam(); nextIsSub = (b == 0x3A); state = .dcsParam
            case 0x3C...0x3F:
                if state == .dcsEntry { privateMarker = b } else { state = .dcsIgnore }
            case 0x20...0x2F:
                pushParamIfNeeded(); intermediates.append(b); state = .dcsIntermediate
            case 0x40...0x7E:
                pushParamIfNeeded(); dcsFinal = b
                stringBuf.removeAll(keepingCapacity: true)
                state = .dcsPassthrough
            default: break
            }

        case .dcsIntermediate:
            switch b {
            case 0x20...0x2F: intermediates.append(b)
            case 0x40...0x7E:
                dcsFinal = b; stringBuf.removeAll(keepingCapacity: true); state = .dcsPassthrough
            default: state = .dcsIgnore
            }

        default: break
        }
    }

    private func stringByte(_ b: UInt8, _ h: ParserHandler) {
        if stringEscPending {
            stringEscPending = false
            if b == 0x5C { finishString(h); return }   // ESC \ = ST
            // ESC followed by something else aborts the string and starts a new escape.
            finishString(h)
            enterEscape()
            step(b, h)
            return
        }
        switch b {
        case 0x1B: stringEscPending = true
        case 0x07:
            if state == .oscString { finishString(h) } else { appendString(b) }
        case 0x18, 0x1A: state = .ground
        default: appendString(b)
        }
    }

    @inline(__always)
    private func appendString(_ b: UInt8) {
        if stringBuf.count < maxString { stringBuf.append(b) }
    }

    private func finishString(_ h: ParserHandler) {
        switch state {
        case .oscString: h.oscDispatch(stringBuf)
        case .dcsPassthrough:
            h.dcsDispatch(dcsFinal, params: params, intermediates: intermediates, privateMarker: privateMarker, data: stringBuf)
        case .apcString: h.apcDispatch(stringBuf)
        default: break
        }
        stringBuf.removeAll(keepingCapacity: stringBuf.count < 1 << 20)
        state = .ground
    }

    private func enterEscape() {
        state = .escape
        intermediates.removeAll(keepingCapacity: true)
        utf8Need = 0
    }

    private func enterCSI() {
        state = .csiEntry
        params.reset()
        currentParam = -1
        nextIsSub = false
        intermediates.removeAll(keepingCapacity: true)
        privateMarker = 0
    }

    private func enterDCS() {
        enterCSI()
        state = .dcsEntry
    }

    private func pushParam() {
        if params.values.count < 32 {
            params.values.append(currentParam < 0 ? 0 : currentParam)
            params.isSub.append(nextIsSub)
        }
        currentParam = -1
        nextIsSub = false
    }

    private func pushParamIfNeeded() {
        if currentParam >= 0 || !params.values.isEmpty || nextIsSub { pushParam() }
    }
}
