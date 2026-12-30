import Foundation

public enum ZEvent: Equatable {
    case output(String)
    case needsLine(prompt: String)
    case needsChar(prompt: String)
    case saveRequested
    case restoreRequested
    case sound(number: Int, effect: Int, volume: Int, repeats: Int, routine: Int)
    case quit
    case stepLimit
}

public struct ZFrame: Codable, Equatable {
    public var locals: [UInt16] = []
    public var returnPC: Int = 0
    public var storeVar: Int? = nil
    public var stackDepth: Int = 0
    public var argCount: Int = 0
    public var discardResult: Bool = false
}

public struct ZSnapshot: Codable {
    public var storyID: String
    public var dynamicMemory: Data
    public var pc: Int
    public var stack: [UInt16]
    public var frames: [ZFrame]
    public var rngState: UInt32
    public var upperText: String
    public var resumeStoreVar: Int?
    public var resumeBranch: (offset: Int, branchOnTrue: Bool)?
    public var resumeIsBranch: Bool
    // Codable tuple workaround
    public var branchOffset: Int?
    public var branchOnTrue: Bool?
    public var pendingTextBuffer: Int?
    public var pendingParseBuffer: Int?
    public var pendingInputStore: Int?
    public var pendingCharStoreVar: Int?
    enum CodingKeys: String, CodingKey { case storyID, dynamicMemory, pc, stack, frames, rngState, upperText, resumeStoreVar, resumeIsBranch, branchOffset, branchOnTrue, pendingTextBuffer, pendingParseBuffer, pendingInputStore, pendingCharStoreVar }
    public init(storyID: String, dynamicMemory: Data, pc: Int, stack: [UInt16], frames: [ZFrame], rngState: UInt32, upperText: String, resumeStoreVar: Int?, resumeIsBranch: Bool, branchOffset: Int?, branchOnTrue: Bool?) {
        self.storyID = storyID; self.dynamicMemory = dynamicMemory; self.pc = pc; self.stack = stack
        self.frames = frames; self.rngState = rngState; self.upperText = upperText
        self.resumeStoreVar = resumeStoreVar; self.resumeIsBranch = resumeIsBranch
        self.branchOffset = branchOffset; self.branchOnTrue = branchOnTrue
        self.resumeBranch = nil
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        storyID = try c.decode(String.self, forKey: .storyID)
        dynamicMemory = try c.decode(Data.self, forKey: .dynamicMemory)
        pc = try c.decode(Int.self, forKey: .pc)
        stack = try c.decode([UInt16].self, forKey: .stack)
        frames = try c.decode([ZFrame].self, forKey: .frames)
        rngState = try c.decode(UInt32.self, forKey: .rngState)
        upperText = try c.decode(String.self, forKey: .upperText)
        resumeStoreVar = try c.decodeIfPresent(Int.self, forKey: .resumeStoreVar)
        resumeIsBranch = try c.decode(Bool.self, forKey: .resumeIsBranch)
        branchOffset = try c.decodeIfPresent(Int.self, forKey: .branchOffset)
        pendingTextBuffer = try c.decodeIfPresent(Int.self, forKey: .pendingTextBuffer)
        pendingParseBuffer = try c.decodeIfPresent(Int.self, forKey: .pendingParseBuffer)
        pendingInputStore = try c.decodeIfPresent(Int.self, forKey: .pendingInputStore)
        pendingCharStoreVar = try c.decodeIfPresent(Int.self, forKey: .pendingCharStoreVar)
        branchOnTrue = try c.decodeIfPresent(Bool.self, forKey: .branchOnTrue)
        resumeBranch = nil
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(storyID, forKey: .storyID); try c.encode(dynamicMemory, forKey: .dynamicMemory)
        try c.encode(pc, forKey: .pc); try c.encode(stack, forKey: .stack); try c.encode(frames, forKey: .frames)
        try c.encode(rngState, forKey: .rngState); try c.encode(upperText, forKey: .upperText)
        try c.encodeIfPresent(resumeStoreVar, forKey: .resumeStoreVar)
        try c.encode(resumeIsBranch, forKey: .resumeIsBranch)
        try c.encodeIfPresent(branchOffset, forKey: .branchOffset)
        try c.encodeIfPresent(branchOnTrue, forKey: .branchOnTrue)
        try c.encodeIfPresent(pendingTextBuffer, forKey: .pendingTextBuffer)
        try c.encodeIfPresent(pendingParseBuffer, forKey: .pendingParseBuffer)
        try c.encodeIfPresent(pendingInputStore, forKey: .pendingInputStore)
        try c.encodeIfPresent(pendingCharStoreVar, forKey: .pendingCharStoreVar)
    }
}

public enum ZError: Error, CustomStringConvertible {
    case badStory(String), runtime(String)
    public var description: String { switch self { case .badStory(let s), .runtime(let s): return s } }
}

public final class ZMachine {
    public let original: [UInt8]
    public private(set) var memory: [UInt8]
    public let version: Int
    public private(set) var pc: Int = 0
    public private(set) var stack: [UInt16] = []
    public private(set) var frames: [ZFrame] = [ZFrame()]
    public private(set) var upperText: String = ""
    public private(set) var lowerWindow: Bool = true
    public var transcript: String = ""
    private var outputBuffer = ""
    private var rngState: UInt32 = 0x12345678
    private var undoSnapshot: ZSnapshot?
    private var pendingInput: (text: Int, parse: Int, storeVar: Int?)? = nil
    private var pendingCharStore: Int? = nil
    private var pendingSaveStore: Int? = nil
    private var pendingSaveBranch: (Int, Bool)? = nil
    private var pendingRestoreStore: Int? = nil
    private var pendingRestoreBranch: (Int, Bool)? = nil
    private var outputStreams: [(table: Int, count: Int)] = []
    private var screenOn = true
    private var soundRoutine: Int = 0
    public var events: [ZEvent] = []

    public init(story: Data) throws {
        let bytes = [UInt8](story)
        guard bytes.count >= 64 else { throw ZError.badStory("Story file is too small (\(bytes.count) bytes).") }
        let v = Int(bytes[0])
        guard [1,2,3,4,5,6,7,8].contains(v) else { throw ZError.badStory("Not a Z-machine story: first byte is \(v), expected version 1 to 8.") }
        original = bytes; memory = bytes; version = v
        reset()
    }

    public var storyID: String {
        let rel = word(2); let serial = String(bytes: original[18..<24], encoding: .ascii) ?? ""
        return "z\(version)-r\(rel)-\(serial)-\(original.count)"
    }
    public var release: Int { word(2) }
    public var serial: String { String(bytes: original[18..<24], encoding: .ascii) ?? "" }

    public func reset() {
        memory = original; stack = []; frames = [ZFrame()]; upperText = ""; outputBuffer = ""
        undoSnapshot = nil; pendingInput = nil; pendingCharStore = nil; outputStreams = []; screenOn = true
        pc = version == 6 ? packedRoutine(word(6)) : word(6)
        // Header: tell the game what we can do.
        if version <= 3 {
            memory[1] &= ~0x10 // status line available (bit4 clear = available in v3 flags1? bit4: 1=no status)
            memory[1] |= 0x20 // screen splitting available
            memory[1] &= ~0x40 // variable pitch default
        } else {
            memory[1] |= 0x04 | 0x08 | 0x10 // bold, italic, fixed pitch
            memory[1] &= ~0x80 // no timed input
        }
        if memory.count > 33 { memory[32] = 25; memory[33] = 80 }
        setWord(34, 80); setWord(36, 25)
        if memory.count > 39 { memory[38] = 1; memory[39] = 1 }
        memory[30] = 6; memory[31] = 1 // interpreter number/version (generic)
        setWord(50, 0x0101) // standard 1.1
    }

    // MARK: memory
    public func byte(_ addr: Int) -> Int { (addr >= 0 && addr < memory.count) ? Int(memory[addr]) : 0 }
    public func word(_ addr: Int) -> Int { (byte(addr) << 8) | byte(addr + 1) }
    func setByte(_ addr: Int, _ v: Int) {
        guard addr >= 0 && addr < memory.count else { return }
        if addr >= staticBase && addr >= 64 { return } // static memory is read-only
        memory[addr] = UInt8(v & 0xFF)
    }
    func setWord(_ addr: Int, _ v: Int) { setByte(addr, v >> 8); setByte(addr + 1, v) }
    var staticBase: Int { word(14) }
    var dictionaryAddr: Int { word(8) }
    var objectTable: Int { word(10) }
    var globalsAddr: Int { word(12) }
    func packedRoutine(_ p: Int) -> Int {
        switch version { case 1,2,3: return p * 2; case 6,7: return p * 4 + word(40) * 8; case 8: return p * 8; default: return p * 4 }
    }
    func packedString(_ p: Int) -> Int {
        switch version { case 1,2,3: return p * 2; case 6,7: return p * 4 + word(42) * 8; case 8: return p * 8; default: return p * 4 }
    }

    // MARK: variables
    func getVar(_ n: Int) -> UInt16 {
        if n == 0 { return stack.popLast() ?? 0 }
        if n < 16 { let l = frames[frames.count-1].locals; return n-1 < l.count ? l[n-1] : 0 }
        return UInt16(word(globalsAddr + (n - 16) * 2))
    }
    func peekVar(_ n: Int) -> UInt16 { n == 0 ? (stack.last ?? 0) : getVar(n) }
    func setVar(_ n: Int, _ v: UInt16) {
        if n == 0 { stack.append(v); return }
        if n < 16 {
            while frames[frames.count-1].locals.count < n { frames[frames.count-1].locals.append(0) }
            frames[frames.count-1].locals[n-1] = v; return
        }
        setWord(globalsAddr + (n - 16) * 2, Int(v))
    }
    func signed(_ v: UInt16) -> Int { Int(Int16(bitPattern: v)) }

    // MARK: text
    static let a0 = Array("abcdefghijklmnopqrstuvwxyz")
    static let a1 = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ")
    static let a2: [Character] = ["\u{0}", "\n", "0","1","2","3","4","5","6","7","8","9", ".", ",", "!", "?", "_", "#", "'", "\"", "/", "\\", "-", ":", "(", ")"]
    func alphabetTable() -> [[Character]]? {
        let addr = word(52); guard addr != 0 else { return nil }
        var tables: [[Character]] = []
        for t in 0..<3 {
            var row: [Character] = []
            for i in 0..<26 { row.append(Character(UnicodeScalar(UInt8(byte(addr + t*26 + i))))) }
            tables.append(row)
        }
        return tables
    }
    func zsciiToString(_ code: Int) -> String {
        switch code {
        case 0: return ""
        case 9: return "\t"
        case 11: return " "
        case 13: return "\n"
        case 27: return ""
        case 32...126: return String(Character(UnicodeScalar(UInt8(code))))
        case 155...251:
            // Unicode translation table in header extension
            let ext = word(54)
            if ext != 0 {
                let table = word(ext + 6)
                if table != 0 {
                    let n = byte(table); let idx = code - 155
                    if idx < n { let u = word(table + 1 + idx*2); if let s = UnicodeScalar(u) { return String(Character(s)) } }
                }
            }
            let defaults = "äöüÄÖÜß»«ëïÿËÏŸáéíóúýÁÉÍÓÚÝàèìòùÀÈÌÒÙâêîôûÂÊÎÔÛåÅøØãñõÃÑÕæÆçÇþÞðÐ£œŒ¡¿"
            let arr = Array(defaults); let idx = code - 155
            return idx < arr.count ? String(arr[idx]) : "?"
        default: return ""
        }
    }
    public func decodeString(at addr: Int) -> (String, Int) {
        var a = addr; var out = ""; var shift = 0; var abbrev: Int? = nil; var escape: Int? = nil
        let custom = alphabetTable()
        while a + 1 < memory.count + 1 {
            let w = word(a); a += 2
            let end = (w & 0x8000) != 0
            for shiftBits in [10, 5, 0] {
                let z = (w >> shiftBits) & 0x1F
                if let ab = abbrev {
                    let num = 32 * ab + z; abbrev = nil
                    let table = word(24)
                    if table != 0 { let sAddr = word(table + num * 2) * 2; out += decodeString(at: sAddr).0 }
                    continue
                }
                if let hi = escape {
                    if hi == -1 { escape = z } else { out += zsciiToString(hi * 32 + z); escape = nil }
                    continue
                }
                switch z {
                case 0: out += " "
                case 1,2,3:
                    if version == 1 { out += "\n" } else { abbrev = z - 1 }
                case 4: shift = 1
                case 5: shift = 2
                default:
                    let idx = z - 6
                    if shift == 2 && z == 6 && custom == nil { escape = -1 }
                    else if let custom = custom { out.append(custom[shift][idx]) }
                    else if shift == 0 { out.append(Self.a0[idx]) }
                    else if shift == 1 { out.append(Self.a1[idx]) }
                    else { out.append(Self.a2[idx]) }
                    shift = 0
                }
            }
            if end { break }
        }
        return (out, a)
    }
    func encodeWord(_ text: String) -> [UInt8] {
        let maxChars = version <= 3 ? 6 : 9
        var zchars: [Int] = []
        for ch in text.lowercased() {
            if zchars.count >= maxChars { break }
            if let i = Self.a0.firstIndex(of: ch) { zchars.append(i + 6) }
            else if ch == " " { zchars.append(0) }
            else if let i = Self.a2.firstIndex(of: ch), i > 0 { zchars.append(5); zchars.append(i + 6) }
            else {
                let code = Int(ch.unicodeScalars.first?.value ?? 63)
                zchars.append(contentsOf: [5, 6, code >> 5, code & 31])
            }
        }
        zchars = Array(zchars.prefix(maxChars))
        while zchars.count < maxChars { zchars.append(5) }
        var bytes: [UInt8] = []
        for i in stride(from: 0, to: maxChars, by: 3) {
            var w = (zchars[i] << 10) | (zchars[i+1] << 5) | zchars[i+2]
            if i + 3 >= maxChars { w |= 0x8000 }
            bytes.append(UInt8(w >> 8)); bytes.append(UInt8(w & 0xFF))
        }
        return bytes
    }
    func dictionaryLookup(_ wordText: String, dict: Int) -> Int {
        let sepCount = byte(dict)
        let entryLen = byte(dict + 1 + sepCount)
        var count = word(dict + 2 + sepCount)
        if count >= 0x8000 { count = 0x10000 - count } // negative = unsorted, magnitude is count
        let start = dict + 4 + sepCount
        let encoded = encodeWord(wordText)
        for i in 0..<count {
            let e = start + i * entryLen
            var match = true
            for j in 0..<encoded.count { if byte(e + j) != Int(encoded[j]) { match = false; break } }
            if match { return e }
        }
        return 0
    }
    public func tokenise(textBuffer: Int, parseBuffer: Int, dict: Int = 0, flag: Bool = false) {
        let d = dict == 0 ? dictionaryAddr : dict
        let maxWords = byte(parseBuffer)
        // read input text
        var text = ""; var positions: [Int] = [] // 1-based positions in text buffer
        if version >= 5 {
            let len = byte(textBuffer + 1)
            for i in 0..<len { text.append(Character(UnicodeScalar(UInt8(byte(textBuffer + 2 + i))))); positions.append(i + 2) }
        } else {
            var i = 1
            while byte(textBuffer + i) != 0 && i < 256 { text.append(Character(UnicodeScalar(UInt8(byte(textBuffer + i))))); positions.append(i); i += 1 }
        }
        let sepCount = byte(d)
        var separators = Set<Character>()
        for i in 0..<sepCount { separators.insert(Character(UnicodeScalar(UInt8(byte(d + 1 + i))))) }
        var tokens: [(String, Int)] = []
        var cur = ""; var curPos = 0
        let chars = Array(text)
        for (i, ch) in chars.enumerated() {
            if ch == " " {
                if !cur.isEmpty { tokens.append((cur, curPos)); cur = "" }
            } else if separators.contains(ch) {
                if !cur.isEmpty { tokens.append((cur, curPos)); cur = "" }
                tokens.append((String(ch), positions[i]))
            } else {
                if cur.isEmpty { curPos = positions[i] }
                cur.append(ch)
            }
        }
        if !cur.isEmpty { tokens.append((cur, curPos)) }
        let n = min(tokens.count, maxWords)
        setByte(parseBuffer + 1, n)
        for i in 0..<n {
            let (w, pos) = tokens[i]
            let addr = dictionaryLookup(w, dict: d)
            let e = parseBuffer + 2 + i * 4
            if flag && addr == 0 { continue } // leave existing entry untouched
            setWord(e, addr); setByte(e + 2, w.count); setByte(e + 3, pos)
        }
    }

    // MARK: objects
    var objectEntrySize: Int { version <= 3 ? 9 : 14 }
    var objectDefaultsSize: Int { version <= 3 ? 62 : 126 }
    func objectAddr(_ obj: Int) -> Int { objectTable + objectDefaultsSize + (obj - 1) * objectEntrySize }
    func objParent(_ o: Int) -> Int { o == 0 ? 0 : (version <= 3 ? byte(objectAddr(o) + 4) : word(objectAddr(o) + 6)) }
    func objSibling(_ o: Int) -> Int { o == 0 ? 0 : (version <= 3 ? byte(objectAddr(o) + 5) : word(objectAddr(o) + 8)) }
    func objChild(_ o: Int) -> Int { o == 0 ? 0 : (version <= 3 ? byte(objectAddr(o) + 6) : word(objectAddr(o) + 10)) }
    func setObjParent(_ o: Int, _ v: Int) { if version <= 3 { setByte(objectAddr(o)+4, v) } else { setWord(objectAddr(o)+6, v) } }
    func setObjSibling(_ o: Int, _ v: Int) { if version <= 3 { setByte(objectAddr(o)+5, v) } else { setWord(objectAddr(o)+8, v) } }
    func setObjChild(_ o: Int, _ v: Int) { if version <= 3 { setByte(objectAddr(o)+6, v) } else { setWord(objectAddr(o)+10, v) } }
    func propTableAddr(_ o: Int) -> Int { version <= 3 ? word(objectAddr(o) + 7) : word(objectAddr(o) + 12) }
    public func objectName(_ o: Int) -> String {
        guard o != 0 else { return "" }
        let pt = propTableAddr(o); let len = byte(pt)
        if len == 0 { return "" }
        return decodeString(at: pt + 1).0
    }
    func firstPropAddr(_ o: Int) -> Int { let pt = propTableAddr(o); return pt + 1 + byte(pt) * 2 }
    // returns (propNumber, dataAddr, dataLen, nextAddr)
    func propAt(_ addr: Int) -> (Int, Int, Int, Int) {
        let b = byte(addr)
        if b == 0 { return (0, addr, 0, addr) }
        if version <= 3 {
            let len = (b >> 5) + 1; return (b & 31, addr + 1, len, addr + 1 + len)
        }
        let num = b & 63
        if (b & 0x80) != 0 {
            var len = byte(addr + 1) & 63; if len == 0 { len = 64 }
            return (num, addr + 2, len, addr + 2 + len)
        }
        let len = (b & 0x40) != 0 ? 2 : 1
        return (num, addr + 1, len, addr + 1 + len)
    }
    func findProp(_ o: Int, _ prop: Int) -> (Int, Int)? { // dataAddr, len
        var a = firstPropAddr(o)
        while true {
            let (num, data, len, next) = propAt(a)
            if num == 0 { return nil }
            if num == prop { return (data, len) }
            if num < prop { return nil }
            a = next
        }
    }
    func getProp(_ o: Int, _ prop: Int) -> UInt16 {
        if let (data, len) = findProp(o, prop) {
            if len == 1 { return UInt16(byte(data)) }
            return UInt16(word(data))
        }
        return UInt16(word(objectTable + (prop - 1) * 2))
    }
    func removeObject(_ o: Int) {
        let parent = objParent(o)
        if parent != 0 {
            if objChild(parent) == o { setObjChild(parent, objSibling(o)) }
            else {
                var sib = objChild(parent)
                while sib != 0 && objSibling(sib) != o { sib = objSibling(sib) }
                if sib != 0 { setObjSibling(sib, objSibling(o)) }
            }
        }
        setObjParent(o, 0); setObjSibling(o, 0)
    }
    func insertObject(_ o: Int, _ dest: Int) {
        removeObject(o)
        setObjSibling(o, objChild(dest)); setObjChild(dest, o); setObjParent(o, dest)
    }
    func testAttr(_ o: Int, _ attr: Int) -> Bool {
        let a = objectAddr(o) + attr / 8
        return (byte(a) & (0x80 >> (attr % 8))) != 0
    }
    func setAttr(_ o: Int, _ attr: Int, _ on: Bool) {
        let a = objectAddr(o) + attr / 8
        var v = byte(a)
        if on { v |= (0x80 >> (attr % 8)) } else { v &= ~(0x80 >> (attr % 8)) }
        setByte(a, v)
    }

    // MARK: output
    func printText(_ s: String) {
        if !outputStreams.isEmpty {
            var top = outputStreams.removeLast()
            for ch in s.unicodeScalars {
                setByte(top.table + 2 + top.count, Int(ch.value) & 0xFF); top.count += 1
            }
            setWord(top.table, top.count)
            outputStreams.append(top)
            return
        }
        if !screenOn { return }
        if lowerWindow { outputBuffer += s; transcript += s } else { upperText += s }
    }
    func flushOutput() -> String { let o = outputBuffer; outputBuffer = ""; return o }
    public var statusLine: String {
        if version <= 3 {
            // global 0 = location object, globals 1,2 = score/moves or time
            let loc = Int(getVar(16))
            let name = loc != 0 ? objectName(loc) : ""
            if (byte(1) & 0x02) != 0 {
                return "\(name). Time \(getVar(17)):\(String(format: "%02d", Int(getVar(18))))"
            }
            return "\(name). Score \(signed(getVar(17))), moves \(getVar(18))"
        }
        return upperText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: snapshot
    public func makeSnapshot(resumeStore: Int? = nil, resumeBranch: (Int, Bool)? = nil) -> ZSnapshot {
        var snap = ZSnapshot(storyID: storyID, dynamicMemory: Data(memory[0..<min(staticBase, memory.count)]),
                  pc: pc, stack: stack, frames: frames, rngState: rngState, upperText: upperText,
                  resumeStoreVar: resumeStore, resumeIsBranch: resumeBranch != nil,
                  branchOffset: resumeBranch?.0, branchOnTrue: resumeBranch?.1)
        snap.pendingTextBuffer = pendingInput?.text
        snap.pendingParseBuffer = pendingInput?.parse
        snap.pendingInputStore = pendingInput?.storeVar
        snap.pendingCharStoreVar = pendingCharStore
        return snap
    }
    public func loadSnapshot(_ s: ZSnapshot, result: UInt16) throws {
        guard s.storyID == storyID else { throw ZError.runtime("That saved game belongs to a different story (\(s.storyID)).") }
        memory = original
        for (i, b) in s.dynamicMemory.enumerated() where i < memory.count { memory[i] = b }
        pc = s.pc; stack = s.stack; frames = s.frames; rngState = s.rngState; upperText = s.upperText
        if let t = s.pendingTextBuffer { pendingInput = (t, s.pendingParseBuffer ?? 0, s.pendingInputStore) } else { pendingInput = nil }
        pendingCharStore = s.pendingCharStoreVar
        outputBuffer = ""
        if s.resumeIsBranch, let off = s.branchOffset, let onTrue = s.branchOnTrue {
            doBranch(offset: off, condition: onTrue) // restored: branch as success
        } else if let store = s.resumeStoreVar {
            setVar(store, result)
        }
    }

    // MARK: execution
    func fetchByte() -> Int { defer { pc += 1 }; return byte(pc) }
    func fetchWord() -> Int { defer { pc += 2 }; return word(pc) }
    func doBranch(offset: Int, condition: Bool) {
        if condition {
            if offset == 0 { returnFromRoutine(0) }
            else if offset == 1 { returnFromRoutine(1) }
            else { pc = pc + offset - 2 }
        }
    }
    func branch(condition: Bool) {
        let b = fetchByte()
        let onTrue = (b & 0x80) != 0
        var offset: Int
        if (b & 0x40) != 0 { offset = b & 0x3F }
        else {
            var v = ((b & 0x3F) << 8) | fetchByte()
            if v >= 0x2000 { v -= 0x4000 }
            offset = v
        }
        doBranch(offset: offset, condition: condition == onTrue)
    }
    func callRoutine(packed: Int, args: [UInt16], storeVar: Int?, discard: Bool) {
        if packed == 0 {
            if let s = storeVar, !discard { setVar(s, 0) }
            return
        }
        let addr = packedRoutine(packed)
        var p = addr
        let localCount = byte(p); p += 1
        var locals: [UInt16] = []
        for i in 0..<localCount {
            if version <= 4 { locals.append(UInt16(word(p))); p += 2 } else { locals.append(0) }
            _ = i
        }
        for (i, a) in args.enumerated() where i < locals.count { locals[i] = a }
        frames.append(ZFrame(locals: locals, returnPC: pc, storeVar: storeVar, stackDepth: stack.count, argCount: args.count, discardResult: discard))
        pc = p
    }
    func returnFromRoutine(_ value: UInt16) {
        guard frames.count > 1 else { events.append(.quit); pc = memory.count; return }
        let f = frames.removeLast()
        stack = Array(stack.prefix(f.stackDepth))
        pc = f.returnPC
        if let s = f.storeVar, !f.discardResult { setVar(s, value) }
    }

    /// Run until input/save/restore/quit/step-limit. Returns events; output is coalesced first.
    public func run(maxSteps: Int = 2_000_000) -> [ZEvent] {
        events = []
        var steps = 0
        do {
            while steps < maxSteps {
                steps += 1
                if try step() { break } // suspended or quit
            }
            if steps >= maxSteps && events.isEmpty { events.append(.stepLimit) }
        } catch let e as ZError {
            printText("\n[Interpreter error: \(e.description)]\n")
            events.append(.quit)
        } catch {
            printText("\n[Interpreter error: \(error)]\n"); events.append(.quit)
        }
        let out = flushOutput()
        var result: [ZEvent] = []
        if !out.isEmpty { result.append(.output(out)) }
        result.append(contentsOf: events)
        return result
    }

    public func provideLine(_ line: String) {
        guard let p = pendingInput else { return }
        pendingInput = nil
        let lower = line.lowercased()
        if version >= 5 {
            let maxLen = byte(p.text)
            let chars = Array(lower.prefix(max(0, maxLen)))
            setByte(p.text + 1, chars.count)
            for (i, ch) in chars.enumerated() { setByte(p.text + 2 + i, Int(ch.unicodeScalars.first?.value ?? 32)) }
        } else {
            let maxLen = byte(p.text)
            let chars = Array(lower.prefix(max(0, maxLen - 1)))
            for (i, ch) in chars.enumerated() { setByte(p.text + 1 + i, Int(ch.unicodeScalars.first?.value ?? 32)) }
            setByte(p.text + 1 + chars.count, 0)
        }
        if p.parse != 0 { tokenise(textBuffer: p.text, parseBuffer: p.parse) }
        if let s = p.storeVar { setVar(s, 13) } // terminating character: Return
    }
    public func provideChar(_ ch: Character) {
        guard let s = pendingCharStore else { return }
        pendingCharStore = nil
        let code: Int
        if ch == "\n" || ch == "\r" { code = 13 }
        else { code = Int(ch.unicodeScalars.first?.value ?? 32) }
        setVar(s, UInt16(code))
    }
    public func resumeSave(success: Bool) {
        if let s = pendingSaveStore { setVar(s, success ? 1 : 0); pendingSaveStore = nil }
        else if let (off, onTrue) = pendingSaveBranch { pendingSaveBranch = nil; doBranch(offset: off, condition: success == onTrue) }
    }
    public func resumeRestore(snapshot: ZSnapshot?) {
        if let snap = snapshot {
            pendingRestoreStore = nil; pendingRestoreBranch = nil
            do { try loadSnapshot(snap, result: 2) }
            catch { printText("\n[Restore failed: \(error)]\n") }
        } else {
            if let s = pendingRestoreStore { setVar(s, 0); pendingRestoreStore = nil }
            else if let (off, onTrue) = pendingRestoreBranch { pendingRestoreBranch = nil; doBranch(offset: off, condition: false == onTrue) }
        }
    }
    /// Snapshot to hand to the app when a save is requested (resume info included).
    public func pendingSaveSnapshot() -> ZSnapshot {
        makeSnapshot(resumeStore: pendingSaveStore, resumeBranch: pendingSaveBranch)
    }
    public func soundFinished() {
        if soundRoutine != 0 { let r = soundRoutine; soundRoutine = 0; callRoutine(packed: r, args: [], storeVar: nil, discard: true) }
    }

    // returns true if suspended/quit
    func step() throws -> Bool {
        let opcodeByte = fetchByte()
        var kind = 0 // 0=2OP 1=1OP 2=0OP 3=VAR 4=EXT
        var opcode = 0
        var operandTypes: [Int] = []
        if opcodeByte == 0xBE {
            kind = 4; opcode = fetchByte()
            let t = fetchByte()
            for s in [6,4,2,0] { let ty = (t >> s) & 3; if ty == 3 { break }; operandTypes.append(ty) }
        } else if opcodeByte < 0x80 {
            kind = 0; opcode = opcodeByte & 0x1F
            operandTypes = [((opcodeByte >> 6) & 1) == 0 ? 1 : 2, ((opcodeByte >> 5) & 1) == 0 ? 1 : 2]
        } else if opcodeByte < 0xC0 {
            let ty = (opcodeByte >> 4) & 3; opcode = opcodeByte & 0x0F
            if ty == 3 { kind = 2 } else { kind = 1; operandTypes = [ty] }
        } else {
            opcode = opcodeByte & 0x1F
            kind = ((opcodeByte >> 5) & 1) == 0 ? 0 : 3
            let t = fetchByte()
            for s in [6,4,2,0] { let ty = (t >> s) & 3; if ty == 3 { break }; operandTypes.append(ty) }
            if kind == 3 && (opcode == 12 || opcode == 26) {
                let t2 = fetchByte()
                for s in [6,4,2,0] { let ty = (t2 >> s) & 3; if ty == 3 { break }; operandTypes.append(ty) }
            }
        }
        var operands: [UInt16] = []
        var operandVars: [Int] = [] // variable number if type 2, else -1
        for ty in operandTypes {
            switch ty {
            case 0: operands.append(UInt16(fetchWord())); operandVars.append(-1)
            case 1: operands.append(UInt16(fetchByte())); operandVars.append(-1)
            default: let v = fetchByte(); operandVars.append(v); operands.append(getVar(v))
            }
        }
        func op(_ i: Int) -> UInt16 { i < operands.count ? operands[i] : 0 }
        func opVar(_ i: Int) -> Int {
            // For opcodes whose operand IS a variable number: if encoded as
            // variable, the number is the variable; if constant, its value.
            if i < operandVars.count && operandVars[i] >= 0 { return operandVars[i] }
            return Int(op(i))
        }
        func store(_ v: UInt16) { let s = fetchByte(); setVar(s, v) }

        switch kind {
        case 0: // 2OP
            switch opcode {
            case 1: branch(condition: operands.dropFirst().contains(op(0)))
            case 2: branch(condition: signed(op(0)) < signed(op(1)))
            case 3: branch(condition: signed(op(0)) > signed(op(1)))
            case 4: let v = opVar(0); let nv = UInt16(bitPattern: Int16(signed(getVar(v)) - 1)); setVar(v, nv); branch(condition: signed(nv) < signed(op(1)))
            case 5: let v = opVar(0); let nv = UInt16(bitPattern: Int16(signed(getVar(v)) + 1)); setVar(v, nv); branch(condition: signed(nv) > signed(op(1)))
            case 6: branch(condition: objParent(Int(op(0))) == Int(op(1)))
            case 7: branch(condition: (op(0) & op(1)) == op(1))
            case 8: store(op(0) | op(1))
            case 9: store(op(0) & op(1))
            case 10: branch(condition: testAttr(Int(op(0)), Int(op(1))))
            case 11: setAttr(Int(op(0)), Int(op(1)), true)
            case 12: setAttr(Int(op(0)), Int(op(1)), false)
            case 13: setVar(opVar(0), op(1))
            case 14: insertObject(Int(op(0)), Int(op(1)))
            case 15: store(UInt16(word(Int(op(0)) + Int(op(1)) * 2)))
            case 16: store(UInt16(byte(Int(op(0)) + Int(op(1)))))
            case 17: store(getProp(Int(op(0)), Int(op(1))))
            case 18: store(UInt16(findProp(Int(op(0)), Int(op(1)))?.0 ?? 0))
            case 19:
                let o = Int(op(0)); let p = Int(op(1))
                if p == 0 { store(UInt16(propAt(firstPropAddr(o)).0)) }
                else if let (data, len) = findProp(o, p) { store(UInt16(propAt(data + len).0)) }
                else { throw ZError.runtime("get_next_prop: object \(o) has no property \(p)") }
            case 20: store(UInt16(bitPattern: Int16(truncatingIfNeeded: signed(op(0)) + signed(op(1)))))
            case 21: store(UInt16(bitPattern: Int16(truncatingIfNeeded: signed(op(0)) - signed(op(1)))))
            case 22: store(UInt16(bitPattern: Int16(truncatingIfNeeded: signed(op(0)) * signed(op(1)))))
            case 23: guard signed(op(1)) != 0 else { throw ZError.runtime("Division by zero") }; store(UInt16(bitPattern: Int16(signed(op(0)) / signed(op(1)))))
            case 24: guard signed(op(1)) != 0 else { throw ZError.runtime("Modulo by zero") }; store(UInt16(bitPattern: Int16(signed(op(0)) % signed(op(1)))))
            case 25: let s = fetchByte(); callRoutine(packed: Int(op(0)), args: [op(1)], storeVar: s, discard: false)
            case 26: callRoutine(packed: Int(op(0)), args: [op(1)], storeVar: nil, discard: true)
            case 27: break // set_colour: ignore
            case 28: // throw
                let target = Int(op(1))
                if target >= 1 && target < frames.count {
                    while frames.count > target { _ = frames.removeLast() }
                    returnFromRoutine(op(0))
                } else { returnFromRoutine(op(0)) }
            default: throw ZError.runtime("Unknown 2OP opcode \(opcode)")
            }
        case 1: // 1OP
            switch opcode {
            case 0: branch(condition: op(0) == 0)
            case 1: let s = objSibling(Int(op(0))); store(UInt16(s)); branch(condition: s != 0)
            case 2: let c = objChild(Int(op(0))); store(UInt16(c)); branch(condition: c != 0)
            case 3: store(UInt16(objParent(Int(op(0)))))
            case 4:
                let addr = Int(op(0))
                if addr == 0 { store(0) } else {
                    // length byte(s) precede data
                    let b = byte(addr - 1)
                    if version <= 3 { store(UInt16((b >> 5) + 1)) }
                    else if (b & 0x80) != 0 { var l = b & 63; if l == 0 { l = 64 }; store(UInt16(l)) }
                    else { store(UInt16((b & 0x40) != 0 ? 2 : 1)) }
                }
            case 5: let v = opVar(0); setVar(v, UInt16(bitPattern: Int16(signed(getVar(v)) + 1)))
            case 6: let v = opVar(0); setVar(v, UInt16(bitPattern: Int16(signed(getVar(v)) - 1)))
            case 7: printText(decodeString(at: Int(op(0))).0)
            case 8: let s = fetchByte(); callRoutine(packed: Int(op(0)), args: [], storeVar: s, discard: false)
            case 9: removeObject(Int(op(0)))
            case 10: printText(objectName(Int(op(0))))
            case 11: returnFromRoutine(op(0))
            case 12: pc = pc + signed(op(0)) - 2
            case 13: printText(decodeString(at: packedString(Int(op(0)))).0)
            case 14: store(getVar(opVar(0)))
            case 15:
                if version >= 5 { callRoutine(packed: Int(op(0)), args: [], storeVar: nil, discard: true) }
                else { store(~op(0)) }
            default: throw ZError.runtime("Unknown 1OP opcode \(opcode)")
            }
        case 2: // 0OP
            switch opcode {
            case 0: returnFromRoutine(1)
            case 1: returnFromRoutine(0)
            case 2: let (s, np) = decodeString(at: pc); pc = np; printText(s)
            case 3: let (s, np) = decodeString(at: pc); pc = np; printText(s + "\n"); returnFromRoutine(1)
            case 4: break
            case 5, 6:
                let isSave = opcode == 5
                if version >= 5 { throw ZError.runtime("save/restore 0OP in version \(version)") }
                if version == 4 {
                    let s = fetchByte()
                    if isSave { pendingSaveStore = s; events.append(.saveRequested); return true }
                    pendingRestoreStore = s; events.append(.restoreRequested); return true
                }
                // branch form: peek branch bytes to record them, then suspend
                let savePC = pc
                let b = fetchByte(); let onTrue = (b & 0x80) != 0
                var offset: Int
                if (b & 0x40) != 0 { offset = b & 0x3F } else { var v = ((b & 0x3F) << 8) | fetchByte(); if v >= 0x2000 { v -= 0x4000 }; offset = v }
                _ = savePC
                if isSave { pendingSaveBranch = (offset, onTrue); events.append(.saveRequested) }
                else { pendingRestoreBranch = (offset, onTrue); events.append(.restoreRequested) }
                return true
            case 7: reset(); printText("\n[Restarted]\n")
            case 8: returnFromRoutine(stack.popLast() ?? 0)
            case 9:
                if version >= 5 { store(UInt16(frames.count)) } else { _ = stack.popLast() }
            case 10: events.append(.quit); return true
            case 11: printText("\n")
            case 12: break // show_status: UI reads statusLine
            case 13:
                let scale = version <= 3 ? 2 : (version == 8 ? 8 : 4)
                var len = word(26) * scale; if len == 0 || len > original.count { len = original.count }
                var sum = 0
                for i in 64..<len { sum = (sum + Int(original[i])) & 0xFFFF }
                branch(condition: sum == word(28))
            case 15: branch(condition: true) // piracy: claim original
            default: throw ZError.runtime("Unknown 0OP opcode \(opcode)")
            }
        case 3: // VAR
            switch opcode {
            case 0: let s = fetchByte(); callRoutine(packed: Int(op(0)), args: Array(operands.dropFirst()), storeVar: s, discard: false)
            case 1: setWord(Int(op(0)) + Int(op(1)) * 2, Int(op(2)))
            case 2: setByte(Int(op(0)) + Int(op(1)), Int(op(2)))
            case 3:
                if let (data, len) = findProp(Int(op(0)), Int(op(1))) {
                    if len == 1 { setByte(data, Int(op(2))) } else { setWord(data, Int(op(2))) }
                }
            case 4:
                var storeVar: Int? = nil
                if version >= 4 { storeVar = fetchByte() }
                pendingInput = (Int(op(0)), operands.count > 1 ? Int(op(1)) : 0, storeVar)
                events.append(.needsLine(prompt: ""))
                return true
            case 5: printText(zsciiToString(Int(op(0))))
            case 6: printText("\(signed(op(0)))")
            case 7:
                let range = signed(op(0))
                if range < 0 { rngState = UInt32(bitPattern: Int32(range)) &* 2654435761; store(0) }
                else if range == 0 { rngState = UInt32(Date().timeIntervalSince1970 * 1000) & 0xFFFFFFFF; store(0) }
                else {
                    rngState = rngState &* 1664525 &+ 1013904223
                    store(UInt16(Int(rngState >> 16) % range + 1))
                }
            case 8: stack.append(op(0))
            case 9: setVar(opVar(0), stack.popLast() ?? 0)
            case 10: break // split_window
            case 11: lowerWindow = op(0) == 0
            case 12: let s = fetchByte(); callRoutine(packed: Int(op(0)), args: Array(operands.dropFirst()), storeVar: s, discard: false)
            case 13:
                if signed(op(0)) == -1 { upperText = ""; outputBuffer = "" }
                else if op(0) == 1 { upperText = "" }
            case 14: break // erase_line
            case 15: // set_cursor row col (upper window)
                if !lowerWindow {
                    let row = Int(op(0)), col = Int(op(1))
                    var lines = upperText.components(separatedBy: "\n")
                    while lines.count < row { lines.append("") }
                    if row >= 1 {
                        var line = lines[row-1]
                        while line.count < col - 1 { line += " " }
                        lines[row-1] = String(line.prefix(max(0, col - 1)))
                    }
                    upperText = lines.joined(separator: "\n")
                }
            case 16: setWord(Int(op(0)), 1); setWord(Int(op(0)) + 2, 1)
            case 17, 18: break // text style / buffer mode
            case 19: // output_stream
                let n = signed(op(0))
                if n == 3 && operands.count > 1 { outputStreams.append((Int(op(1)), 0)); setWord(Int(op(1)), 0) }
                else if n == -3 { if !outputStreams.isEmpty { _ = outputStreams.removeLast() } }
                else if n == 1 { screenOn = true }
                else if n == -1 { screenOn = false }
            case 20: break // input_stream
            case 21: // sound_effect
                let number = Int(op(0)), effect = operands.count > 1 ? Int(op(1)) : 2
                let vol = operands.count > 2 ? Int(op(2)) : 0xFF
                let routine = operands.count > 3 ? Int(op(3)) : 0
                if effect == 2 { soundRoutine = routine }
                events.append(.sound(number: number, effect: effect, volume: vol & 0xFF, repeats: max(1, vol >> 8), routine: routine))
            case 22:
                let s = fetchByte(); pendingCharStore = s
                events.append(.needsChar(prompt: "")); return true
            case 23: // scan_table
                let x = op(0); var table = Int(op(1)); let len = Int(op(2))
                let form = operands.count > 3 ? Int(op(3)) : 0x82
                let entrySize = form & 0x7F; let wordEntries = (form & 0x80) != 0
                var found = 0
                for _ in 0..<len {
                    let v = wordEntries ? UInt16(word(table)) : UInt16(byte(table))
                    if v == x { found = table; break }
                    table += entrySize
                }
                store(UInt16(found)); branch(condition: found != 0)
            case 24: store(~op(0))
            case 25: callRoutine(packed: Int(op(0)), args: Array(operands.dropFirst()), storeVar: nil, discard: true)
            case 26: callRoutine(packed: Int(op(0)), args: Array(operands.dropFirst()), storeVar: nil, discard: true)
            case 27: tokenise(textBuffer: Int(op(0)), parseBuffer: Int(op(1)), dict: operands.count > 2 ? Int(op(2)) : 0, flag: operands.count > 3 && op(3) != 0)
            case 28: // encode_text
                let addr = Int(op(0)), len = Int(op(1)), from = Int(op(2)), coded = Int(op(3))
                var text = ""
                for i in 0..<len { text.append(Character(UnicodeScalar(UInt8(byte(addr + from + i))))) }
                for (i, b) in encodeWord(text).enumerated() { setByte(coded + i, Int(b)) }
            case 29: // copy_table
                let first = Int(op(0)), second = Int(op(1)); var size = signed(op(2))
                if second == 0 {
                    for i in 0..<abs(size) { setByte(first + i, 0) }
                } else if size >= 0 {
                    // copy as if via temporary buffer (overlap-safe)
                    var tmp: [UInt8] = []
                    for i in 0..<size { tmp.append(UInt8(byte(first + i))) }
                    for i in 0..<size { setByte(second + i, Int(tmp[i])) }
                } else {
                    size = -size
                    for i in 0..<size { setByte(second + i, byte(first + i)) }
                }
            case 30: // print_table
                let addr = Int(op(0)), width = Int(op(1))
                let height = operands.count > 2 ? Int(op(2)) : 1
                let skip = operands.count > 3 ? Int(op(3)) : 0
                var a = addr
                for row in 0..<height {
                    for _ in 0..<width { printText(zsciiToString(byte(a))); a += 1 }
                    if row < height - 1 { printText("\n"); a += skip }
                }
            case 31: // check_arg_count (v5+): branch if argument-number
                // (counting from 1) was provided by the call to this routine.
                let argumentNumber = Int(op(0))
                let provided = frames.last?.argCount ?? 0
                branch(condition: argumentNumber >= 1 && argumentNumber <= provided)
            default: throw ZError.runtime("Unknown VAR opcode \(opcode)")
            }
        case 4: // EXT
            switch opcode {
            case 0: let s = fetchByte(); pendingSaveStore = s; events.append(.saveRequested); return true
            case 1: let s = fetchByte(); pendingRestoreStore = s; events.append(.restoreRequested); return true
            case 2: let sh = signed(op(1)); store(sh >= 0 ? op(0) << sh : op(0) >> (-sh))
            case 3: let sh = signed(op(1)); let v = signed(op(0)); store(UInt16(bitPattern: Int16(truncatingIfNeeded: sh >= 0 ? v << sh : v >> (-sh))))
            case 4: store(1) // set_font: previous font 1
            case 6: branch(condition: false) // picture_data: no pictures
            case 9: undoSnapshot = makeSnapshot(); store(1)
            case 10:
                let s = fetchByte()
                if let snap = undoSnapshot {
                    do { try loadSnapshot(snap, result: 2); setVar(s, 2) } catch { setVar(s, 0) }
                } else { setVar(s, 0) }
            case 11:
                if let scalar = UnicodeScalar(Int(op(0))) { printText(String(Character(scalar))) }
            case 12: store(3) // check_unicode: can print and read
            case 15: branch(condition: frames[frames.count-1].argCount >= Int(op(0)))
            case 22: store(0) // buffer_screen
            default:
                // v6 window/picture opcodes: ignore where safe.
                if [5,7,8,13,16,18,19,21].contains(opcode) { break }
                throw ZError.runtime("Unknown EXT opcode \(opcode)")
            }
        default: throw ZError.runtime("Bad instruction kind")
        }
        return false
    }
}
