import Foundation

/// A packed terminal color: default, one of the 256 palette entries, or 24-bit RGB.
struct TermColor: Hashable {
    var raw: UInt32

    static let `default` = TermColor(raw: 0)
    static func palette(_ i: Int) -> TermColor { TermColor(raw: 0x0100_0000 | UInt32(i & 0xff)) }
    static func rgb(_ r: Int, _ g: Int, _ b: Int) -> TermColor {
        TermColor(raw: 0x0200_0000 | UInt32(r & 0xff) << 16 | UInt32(g & 0xff) << 8 | UInt32(b & 0xff))
    }

    var isDefault: Bool { raw == 0 }
    var isPalette: Bool { raw >> 24 == 1 }
    var isRGB: Bool { raw >> 24 == 2 }
    var paletteIndex: Int { Int(raw & 0xff) }
    var rgbComponents: (UInt8, UInt8, UInt8) {
        (UInt8((raw >> 16) & 0xff), UInt8((raw >> 8) & 0xff), UInt8(raw & 0xff))
    }
}

struct CellFlags: OptionSet, Hashable {
    let rawValue: UInt16
    static let bold        = CellFlags(rawValue: 1 << 0)
    static let faint       = CellFlags(rawValue: 1 << 1)
    static let italic      = CellFlags(rawValue: 1 << 2)
    static let underline   = CellFlags(rawValue: 1 << 3)
    static let blink       = CellFlags(rawValue: 1 << 4)
    static let inverse     = CellFlags(rawValue: 1 << 5)
    static let invisible   = CellFlags(rawValue: 1 << 6)
    static let strike      = CellFlags(rawValue: 1 << 7)
    static let overline    = CellFlags(rawValue: 1 << 8)
    static let wide        = CellFlags(rawValue: 1 << 9)   // first half of a double-width glyph
    static let wideTail    = CellFlags(rawValue: 1 << 10)  // second half (no glyph of its own)
    static let doubleUL    = CellFlags(rawValue: 1 << 11)
    static let curlyUL     = CellFlags(rawValue: 1 << 12)
    static let dottedUL    = CellFlags(rawValue: 1 << 13)
    static let dashedUL    = CellFlags(rawValue: 1 << 14)

    static let anyUnderline: CellFlags = [.underline, .doubleUL, .curlyUL, .dottedUL, .dashedUL]
}

struct Cell: Equatable {
    /// Unicode scalar value; 0 means an empty cell (rendered as a space).
    var code: UInt32 = 0
    var fg: TermColor = .default
    var bg: TermColor = .default
    var flags: CellFlags = []
    var ulColor: TermColor = .default
    var link: UInt16 = 0

    static let blank = Cell()

    /// A blank cell that keeps the background of `pen` (background color erase).
    static func erased(with pen: Cell) -> Cell {
        var c = Cell()
        c.bg = pen.bg
        return c
    }

    var isEmpty: Bool { code == 0 || code == 0x20 }
}

enum PromptStatus: Equatable {
    case none
    case prompt            // a prompt was drawn on this line
    case finished(Int32)   // the command started from this prompt exited with a status
}

/// One row of the grid. A class so lines can move between the screen and scrollback cheaply.
final class Line {
    var cells: [Cell] { didSet { version &+= 1 } }
    /// The line continues onto the next one because of an automatic wrap.
    var wrapped = false { didSet { version &+= 1 } }
    /// Full grapheme strings for cells that carry combining marks or joined emoji.
    var extras: [Int: String] = [:] { didSet { version &+= 1 } }
    var prompt: PromptStatus = .none { didSet { version &+= 1 } }
    private(set) var version: Int = 0

    init(cols: Int, fill: Cell = .blank) {
        cells = Array(repeating: fill, count: cols)
    }

    func touch() { version &+= 1 }

    func resize(_ cols: Int) {
        if cols < cells.count {
            cells.removeLast(cells.count - cols)
            extras = extras.filter { $0.key < cols }
            if let last = cells.last, last.flags.contains(.wide) { cells[cols - 1] = .blank }
        } else if cols > cells.count {
            cells.append(contentsOf: repeatElement(.blank, count: cols - cells.count))
        }
    }

    func clear(from start: Int, to end: Int, with pen: Cell) {
        let s = max(0, start), e = min(cells.count, end)
        guard s < e else { return }
        let blank = Cell.erased(with: pen)
        for i in s..<e { cells[i] = blank }
        if !extras.isEmpty { extras = extras.filter { $0.key < s || $0.key >= e } }
        // Never leave half of a wide glyph behind.
        if s > 0, cells[s - 1].flags.contains(.wide) { cells[s - 1] = blank }
        if e < cells.count, cells[e].flags.contains(.wideTail) { cells[e] = blank }
    }

    func grapheme(at col: Int) -> String {
        if let s = extras[col] { return s }
        let c = cells[col].code
        if c == 0 { return " " }
        return String(Character(Unicode.Scalar(c) ?? " "))
    }

    /// Text of the line, trimming trailing blanks unless the line wraps.
    func text(from start: Int = 0, to end: Int? = nil, trim: Bool = true) -> String {
        let e = min(end ?? cells.count, cells.count)
        var s = ""
        var i = max(0, start)
        while i < e {
            if !cells[i].flags.contains(.wideTail) { s += grapheme(at: i) }
            i += 1
        }
        if trim && !wrapped {
            while s.last == " " { s.removeLast() }
        }
        return s
    }
}

/// Fixed-capacity ring buffer used for scrollback.
struct Ring<T> {
    private var storage: [T?]
    private var head = 0
    private(set) var count = 0
    let capacity: Int

    init(capacity: Int) {
        self.capacity = max(1, capacity)
        storage = Array(repeating: nil, count: self.capacity)
    }

    /// Appends an element; returns true if the oldest element was dropped.
    @discardableResult
    mutating func append(_ v: T) -> Bool {
        if count < capacity {
            storage[(head + count) % capacity] = v
            count += 1
            return false
        }
        storage[head] = v
        head = (head + 1) % capacity
        return true
    }

    mutating func removeLast() -> T? {
        guard count > 0 else { return nil }
        let idx = (head + count - 1) % capacity
        let v = storage[idx]
        storage[idx] = nil
        count -= 1
        return v
    }

    mutating func removeAll() {
        storage = Array(repeating: nil, count: capacity)
        head = 0
        count = 0
    }

    subscript(i: Int) -> T { storage[(head + i) % capacity]! }
}
