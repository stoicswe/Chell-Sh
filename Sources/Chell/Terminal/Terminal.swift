import Foundation
import CoreGraphics

protocol TerminalDelegate: AnyObject {
    func terminal(_ t: Terminal, send data: [UInt8])
    func terminalTitleChanged(_ t: Terminal, title: String)
    func terminalBell(_ t: Terminal)
    func terminal(_ t: Terminal, cwdChanged path: String)
    func terminal(_ t: Terminal, setClipboard text: String)
    func terminal(_ t: Terminal, commandStarted command: String)
    func terminal(_ t: Terminal, commandFinished status: Int32)
    func terminalPromptShown(_ t: Terminal)
}

enum CursorShape: Equatable { case block, underline, bar }

enum MouseMode: Equatable { case none, x10, normal, buttonEvent, anyEvent }

struct ImagePlacement {
    let id: Int
    let image: CGImage
    var absRow: Int
    var col: Int
    var cols: Int
    var rows: Int
}

/// Screen state for one buffer (primary or alternate).
final class ScreenBuffer {
    var lines: [Line]
    var savedCursor: SavedCursor?
    var images: [ImagePlacement] = []

    init(cols: Int, rows: Int) {
        lines = (0..<rows).map { _ in Line(cols: cols) }
    }
}

struct SavedCursor {
    var x: Int, y: Int
    var pen: Cell
    var originMode: Bool
    var g0Graphics: Bool, g1Graphics: Bool, useG1: Bool
    var pendingWrap: Bool
}

/// The terminal emulator model: an xterm-compatible VT state machine.
final class Terminal: ParserHandler {
    weak var delegate: TerminalDelegate?

    private(set) var cols: Int
    private(set) var rows: Int

    // Buffers
    private(set) var primary: ScreenBuffer
    private(set) var alternate: ScreenBuffer
    private(set) var isAlternate = false
    var screen: ScreenBuffer { isAlternate ? alternate : primary }
    private(set) var scrollback: Ring<Line>
    /// Lines dropped off the top of scrollback (keeps absolute row numbers stable).
    private(set) var trimmedCount = 0

    // Cursor & pen
    private(set) var cursorX = 0
    private(set) var cursorY = 0
    private var pendingWrap = false
    var pen = Cell()
    private var lastPrinted: (row: Int, col: Int)? = nil
    private var lastScalar: UInt32 = 0x20
    private var joinNext = false

    // Charsets
    private var g0Graphics = false
    private var g1Graphics = false
    private var useG1 = false

    // Scroll region & tabs
    private var scrollTop = 0
    private var scrollBottom: Int
    private var tabStops: [Bool]

    // Modes
    private(set) var appCursorKeys = false
    private(set) var appKeypad = false
    private(set) var autowrap = true
    private(set) var originMode = false
    private(set) var insertMode = false
    private(set) var newlineMode = false
    private(set) var cursorVisible = true
    private(set) var reverseVideo = false
    private(set) var bracketedPaste = false
    private(set) var mouseMode: MouseMode = .none
    private(set) var mouseSGR = false
    private(set) var focusReporting = false
    private(set) var altScroll = true
    private(set) var synchronizedOutput = false
    private(set) var cursorShape: CursorShape = .block
    private(set) var cursorBlink = false

    // Metadata
    private(set) var title = ""
    private(set) var hyperlinks: [String] = [""]   // index 0 = no link
    private var hyperlinkIDs: [String: UInt16] = [:]
    var paletteOverrides: [Int: (UInt8, UInt8, UInt8)] = [:]
    private var promptLine: Line?

    /// Device pixel size of one cell; set by the view (used for images and size reports).
    var cellPixelWidth: Double = 16
    var cellPixelHeight: Double = 32
    /// Resolves colors for OSC 10/11/4 queries: index -1 = foreground, -2 = background, -3 = cursor.
    var colorResolver: ((Int) -> (UInt8, UInt8, UInt8))?

    let parser = Parser()
    lazy var graphics = Graphics(terminal: self)
    private var nextImageID = 1

    init(cols: Int, rows: Int, scrollbackLines: Int = 10_000) {
        self.cols = max(2, cols)
        self.rows = max(1, rows)
        primary = ScreenBuffer(cols: self.cols, rows: self.rows)
        alternate = ScreenBuffer(cols: self.cols, rows: self.rows)
        scrollback = Ring(capacity: scrollbackLines)
        scrollBottom = self.rows - 1
        tabStops = Terminal.defaultTabs(self.cols)
        parser.handler = self
    }

    private static func defaultTabs(_ cols: Int) -> [Bool] {
        (0..<cols).map { $0 % 8 == 0 && $0 != 0 }
    }

    // MARK: - Input

    func feed(_ bytes: UnsafeBufferPointer<UInt8>) { parser.feed(bytes) }
    func feed(_ bytes: [UInt8]) { parser.feed(bytes) }
    func feed(_ s: String) { feed(Array(s.utf8)) }

    private func send(_ s: String) { delegate?.terminal(self, send: Array(s.utf8)) }

    // MARK: - Geometry helpers for the view

    /// Absolute row number of screen row 0.
    var topAbsRow: Int { trimmedCount + (isAlternate ? 0 : scrollback.count) }
    var scrollbackCount: Int { isAlternate ? 0 : scrollback.count }
    var firstAbsRow: Int { trimmedCount }

    func line(abs: Int) -> Line? {
        let idx = abs - trimmedCount
        guard idx >= 0 else { return nil }
        if isAlternate {
            let i = abs - topAbsRow
            return (i >= 0 && i < rows) ? alternate.lines[i] : nil
        }
        if idx < scrollback.count { return scrollback[idx] }
        let i = idx - scrollback.count
        return i < rows ? primary.lines[i] : nil
    }

    /// Line shown at display row `r` when scrolled back by `offset` lines.
    func displayLine(_ r: Int, scrollOffset: Int) -> Line? {
        line(abs: topAbsRow - scrollOffset + r)
    }

    // MARK: - Printing

    func printASCII(_ bytes: UnsafeBufferPointer<UInt8>) {
        if g0Graphics && !useG1 || g1Graphics && useG1 || insertMode || joinNext {
            for b in bytes { printScalar(UInt32(b)) }
            return
        }
        var line = screen.lines[cursorY]
        var cells = line.cells
        var dirty = false
        for b in bytes {
            if pendingWrap {
                if dirty { line.cells = cells; dirty = false }
                if autowrap {
                    line.wrapped = true
                    cursorX = 0
                    index()
                    line = screen.lines[cursorY]
                    cells = line.cells
                }
                pendingWrap = false
            }
            let x = cursorX
            if cells[x].flags.contains(.wideTail) || cells[x].flags.contains(.wide) {
                // Overwriting half of a wide glyph: blank the other half.
                if cells[x].flags.contains(.wideTail), x > 0 { cells[x - 1] = Cell.erased(with: pen) }
                if cells[x].flags.contains(.wide), x + 1 < cols { cells[x + 1] = Cell.erased(with: pen) }
            }
            var c = pen
            c.code = UInt32(b)
            c.flags.subtract([.wide, .wideTail])
            cells[x] = c
            dirty = true
            if !line.extras.isEmpty, line.extras[x] != nil { line.extras[x] = nil }
            lastPrinted = (cursorY, x)
            lastScalar = UInt32(b)
            if x + 1 >= cols { pendingWrap = true } else { cursorX = x + 1 }
        }
        if dirty { line.cells = cells }
    }

    func printScalar(_ code: UInt32) {
        var c = code
        let graphics = useG1 ? g1Graphics : g0Graphics
        if graphics, c >= 0x5F, c <= 0x7E { c = Terminal.decSpecial[Int(c - 0x5F)] }

        let w = CharWidth.of(c)
        if w == 0 || joinNext {
            if c == 0x200D { joinNext = true } else if w != 0 { joinNext = false }
            attachToPrevious(c)
            return
        }
        // Regional indicator pairs (flags) join into one glyph.
        if (0x1F1E6...0x1F1FF).contains(c), (0x1F1E6...0x1F1FF).contains(lastScalar),
           let lp = lastPrinted, let l = screen.lines[safe: lp.row], l.extras[lp.col].map({ $0.unicodeScalars.count == 1 }) ?? true {
            attachToPrevious(c)
            lastScalar = 0
            return
        }

        if pendingWrap {
            if autowrap {
                screen.lines[cursorY].wrapped = true
                cursorX = 0
                index()
            }
            pendingWrap = false
        }
        if w == 2 && cursorX == cols - 1 {
            if autowrap {
                screen.lines[cursorY].clear(from: cursorX, to: cols, with: pen)
                screen.lines[cursorY].wrapped = true
                cursorX = 0
                index()
            } else { return }
        }

        let line = screen.lines[cursorY]
        if insertMode { insertBlanks(w) }
        let x = cursorX
        var cells = line.cells
        if cells[x].flags.contains(.wideTail), x > 0 { cells[x - 1] = Cell.erased(with: pen) }
        let end = x + w
        if end < cols, cells[end - 1].flags.contains(.wide) { cells[end] = Cell.erased(with: pen) }
        var cell = pen
        cell.code = c
        cell.flags.subtract([.wide, .wideTail])
        if w == 2 { cell.flags.insert(.wide) }
        cells[x] = cell
        if w == 2 {
            var tail = pen
            tail.code = 0
            tail.flags.subtract(.wide)
            tail.flags.insert(.wideTail)
            cells[x + 1] = tail
        }
        line.cells = cells
        if !line.extras.isEmpty {
            line.extras[x] = nil
            if w == 2 { line.extras[x + 1] = nil }
        }
        lastPrinted = (cursorY, x)
        lastScalar = c
        if x + w >= cols { cursorX = cols - 1; pendingWrap = true } else { cursorX = x + w }
    }

    private func attachToPrevious(_ c: UInt32) {
        guard let lp = lastPrinted, lp.row < rows, let line = screen.lines[safe: lp.row], lp.col < cols else { return }
        guard let scalar = Unicode.Scalar(c) else { return }
        var s = line.extras[lp.col] ?? line.grapheme(at: lp.col)
        s.unicodeScalars.append(scalar)
        line.extras[lp.col] = s
        // Emoji presentation selector or joined emoji widen a narrow cell when possible.
        if (c == 0xFE0F || c == 0x200D || (0x1F1E6...0x1F1FF).contains(c)),
           !line.cells[lp.col].flags.contains(.wide), lp.col + 1 < cols, lp.row == cursorY, cursorX == lp.col + 1 {
            line.cells[lp.col].flags.insert(.wide)
            var tail = pen
            tail.code = 0
            tail.flags = [.wideTail]
            line.cells[lp.col + 1] = tail
            if lp.col + 2 >= cols { pendingWrap = true } else { cursorX = lp.col + 2 }
        }
    }

    // DEC special graphics for 0x5F...0x7E
    private static let decSpecial: [UInt32] = [
        0x00A0, 0x25C6, 0x2592, 0x2409, 0x240C, 0x240D, 0x240A, 0x00B0, 0x00B1, 0x2424, 0x240B,
        0x2518, 0x2510, 0x250C, 0x2514, 0x253C, 0x23BA, 0x23BB, 0x2500, 0x23BC, 0x23BD, 0x251C,
        0x2524, 0x2534, 0x252C, 0x2502, 0x2264, 0x2265, 0x03C0, 0x2260, 0x00A3, 0x00B7,
    ]

    // MARK: - C0 controls

    func execute(_ b: UInt8) {
        switch b {
        case 0x07: delegate?.terminalBell(self)
        case 0x08: // BS
            if pendingWrap { pendingWrap = false } else if cursorX > 0 { cursorX -= 1 }
        case 0x09: tab(1)
        case 0x0A, 0x0B, 0x0C:
            index()
            if newlineMode { cursorX = 0 }
        case 0x0D: cursorX = 0; pendingWrap = false
        case 0x0E: useG1 = true
        case 0x0F: useG1 = false
        default: break
        }
    }

    private func tab(_ n: Int) {
        guard n > 0 else { return }
        for _ in 0..<n {
            var x = cursorX + 1
            while x < cols - 1 && !tabStops[x] { x += 1 }
            cursorX = min(x, cols - 1)
        }
        pendingWrap = false
    }

    private func backTab(_ n: Int) {
        for _ in 0..<n {
            var x = cursorX - 1
            while x > 0 && !tabStops[x] { x -= 1 }
            cursorX = max(0, x)
        }
        pendingWrap = false
    }

    // MARK: - Scrolling

    /// Line feed: move down, scrolling the region at the bottom margin.
    func index() {
        pendingWrap = false
        if cursorY == scrollBottom {
            scrollUp(1)
        } else if cursorY < rows - 1 {
            cursorY += 1
        }
    }

    private func reverseIndex() {
        pendingWrap = false
        if cursorY == scrollTop { scrollDown(1) } else if cursorY > 0 { cursorY -= 1 }
    }

    private func scrollUp(_ n: Int) {
        let n = min(n, scrollBottom - scrollTop + 1)
        guard n > 0 else { return }
        let buf = screen
        let fullScreen = scrollTop == 0 && scrollBottom == rows - 1
        for _ in 0..<n {
            let removed = buf.lines.remove(at: scrollTop)
            if !isAlternate && scrollTop == 0 {
                if scrollback.append(removed) { trimmedCount += 1; pruneImages() }
            }
            buf.lines.insert(Line(cols: cols, fill: Cell.erased(with: pen)), at: scrollBottom)
            if !fullScreen || isAlternate {
                // Images inside a scrolled region move with it.
                shiftImages(fromRow: scrollTop, toRow: scrollBottom, by: -1)
            }
        }
        if let lp = lastPrinted { lastPrinted = lp.row - n >= 0 ? (lp.row - n, lp.col) : nil }
    }

    private func scrollDown(_ n: Int) {
        let n = min(n, scrollBottom - scrollTop + 1)
        guard n > 0 else { return }
        let buf = screen
        for _ in 0..<n {
            buf.lines.remove(at: scrollBottom)
            buf.lines.insert(Line(cols: cols, fill: Cell.erased(with: pen)), at: scrollTop)
            shiftImages(fromRow: scrollTop, toRow: scrollBottom, by: 1)
        }
    }

    private func shiftImages(fromRow: Int, toRow: Int, by delta: Int) {
        guard !screen.images.isEmpty else { return }
        let top = topAbsRow
        screen.images = screen.images.compactMap { p in
            var p = p
            let r = p.absRow - top
            guard r >= fromRow && r <= toRow else { return p }
            p.absRow += delta
            let nr = p.absRow - top
            if nr + p.rows <= fromRow || nr > toRow { return nil }
            return p
        }
    }

    private func pruneImages() {
        guard !primary.images.isEmpty else { return }
        primary.images.removeAll { $0.absRow + $0.rows <= trimmedCount }
    }

    // MARK: - Erasing & editing

    private func eraseInDisplay(_ mode: Int) {
        switch mode {
        case 0:
            screen.lines[cursorY].clear(from: cursorX, to: cols, with: pen)
            for y in (cursorY + 1)..<max(cursorY + 1, rows) { screen.lines[y].clear(from: 0, to: cols, with: pen); screen.lines[y].wrapped = false }
            removeImages(rows: (cursorY + 1)..<rows)
        case 1:
            for y in 0..<cursorY { screen.lines[y].clear(from: 0, to: cols, with: pen); screen.lines[y].wrapped = false }
            screen.lines[cursorY].clear(from: 0, to: cursorX + 1, with: pen)
            removeImages(rows: 0..<cursorY)
        case 2:
            for y in 0..<rows {
                screen.lines[y].clear(from: 0, to: cols, with: pen)
                screen.lines[y].wrapped = false
                screen.lines[y].prompt = .none
            }
            removeImages(rows: 0..<rows)
        case 3:
            if !isAlternate {
                scrollback.removeAll()
                primary.images.removeAll { $0.absRow < topAbsRow }
            }
        default: break
        }
        pendingWrap = false
    }

    private func removeImages(rows range: Range<Int>) {
        guard !screen.images.isEmpty, !range.isEmpty else { return }
        let top = topAbsRow
        screen.images.removeAll { p in
            let r = p.absRow - top
            return r >= range.lowerBound && r < range.upperBound
        }
    }

    private func eraseInLine(_ mode: Int) {
        let l = screen.lines[cursorY]
        switch mode {
        case 0: l.clear(from: cursorX, to: cols, with: pen); l.wrapped = false
        case 1: l.clear(from: 0, to: cursorX + 1, with: pen)
        case 2: l.clear(from: 0, to: cols, with: pen); l.wrapped = false
        default: break
        }
        pendingWrap = false
    }

    private func insertBlanks(_ n: Int) {
        let l = screen.lines[cursorY]
        let n = min(n, cols - cursorX)
        guard n > 0 else { return }
        var cells = l.cells
        cells.removeLast(n)
        cells.insert(contentsOf: repeatElement(Cell.erased(with: pen), count: n), at: cursorX)
        if let last = cells.last, last.flags.contains(.wide) { cells[cols - 1] = .blank }
        l.cells = cells
        if !l.extras.isEmpty {
            var e: [Int: String] = [:]
            for (k, v) in l.extras { if k < cursorX { e[k] = v } else if k + n < cols { e[k + n] = v } }
            l.extras = e
        }
    }

    private func deleteChars(_ n: Int) {
        let l = screen.lines[cursorY]
        let n = min(n, cols - cursorX)
        guard n > 0 else { return }
        var cells = l.cells
        cells.removeSubrange(cursorX..<(cursorX + n))
        cells.append(contentsOf: repeatElement(Cell.erased(with: pen), count: n))
        if cells[cursorX].flags.contains(.wideTail) { cells[cursorX] = Cell.erased(with: pen) }
        l.cells = cells
        if !l.extras.isEmpty {
            var e: [Int: String] = [:]
            for (k, v) in l.extras { if k < cursorX { e[k] = v } else if k >= cursorX + n { e[k - n] = v } }
            l.extras = e
        }
        pendingWrap = false
    }

    private func insertLines(_ n: Int) {
        guard cursorY >= scrollTop && cursorY <= scrollBottom else { return }
        let n = min(n, scrollBottom - cursorY + 1)
        for _ in 0..<n {
            screen.lines.remove(at: scrollBottom)
            screen.lines.insert(Line(cols: cols, fill: Cell.erased(with: pen)), at: cursorY)
        }
        cursorX = 0
        pendingWrap = false
    }

    private func deleteLines(_ n: Int) {
        guard cursorY >= scrollTop && cursorY <= scrollBottom else { return }
        let n = min(n, scrollBottom - cursorY + 1)
        for _ in 0..<n {
            screen.lines.remove(at: cursorY)
            screen.lines.insert(Line(cols: cols, fill: Cell.erased(with: pen)), at: scrollBottom)
        }
        cursorX = 0
        pendingWrap = false
    }

    // MARK: - Cursor movement

    private func moveTo(x: Int, y: Int) {
        let top = originMode ? scrollTop : 0
        let bottom = originMode ? scrollBottom : rows - 1
        cursorX = min(max(0, x), cols - 1)
        cursorY = min(max(top, y + top), bottom)
        pendingWrap = false
    }

    private func moveRelative(dx: Int, dy: Int) {
        cursorX = min(max(0, cursorX + dx), cols - 1)
        var y = cursorY + dy
        // Vertical moves stop at the scroll margins when starting inside them.
        if cursorY >= scrollTop && cursorY <= scrollBottom {
            y = min(max(scrollTop, y), scrollBottom)
        } else {
            y = min(max(0, y), rows - 1)
        }
        cursorY = y
        pendingWrap = false
    }

    private func saveCursor() {
        screen.savedCursor = SavedCursor(x: cursorX, y: cursorY, pen: pen, originMode: originMode,
                                         g0Graphics: g0Graphics, g1Graphics: g1Graphics, useG1: useG1,
                                         pendingWrap: pendingWrap)
    }

    private func restoreCursor() {
        guard let s = screen.savedCursor else {
            cursorX = 0; cursorY = 0; pen = Cell(); originMode = false; return
        }
        cursorX = min(s.x, cols - 1)
        cursorY = min(s.y, rows - 1)
        pen = s.pen
        originMode = s.originMode
        g0Graphics = s.g0Graphics; g1Graphics = s.g1Graphics; useG1 = s.useG1
        pendingWrap = s.pendingWrap
    }

    // MARK: - Alternate screen

    private func switchToAlternate(clear: Bool, save: Bool) {
        guard !isAlternate else { return }
        if save { saveCursor() }
        isAlternate = true
        if clear {
            for l in alternate.lines { l.clear(from: 0, to: cols, with: Cell()); l.wrapped = false }
            alternate.images.removeAll()
        }
        lastPrinted = nil
    }

    private func switchToPrimary(restore: Bool) {
        guard isAlternate else { return }
        isAlternate = false
        if restore { restoreCursor() }
        lastPrinted = nil
    }

    // MARK: - Reset

    func fullReset() {
        primary = ScreenBuffer(cols: cols, rows: rows)
        alternate = ScreenBuffer(cols: cols, rows: rows)
        scrollback.removeAll()
        isAlternate = false
        cursorX = 0; cursorY = 0; pendingWrap = false
        pen = Cell()
        g0Graphics = false; g1Graphics = false; useG1 = false
        scrollTop = 0; scrollBottom = rows - 1
        tabStops = Terminal.defaultTabs(cols)
        appCursorKeys = false; appKeypad = false; autowrap = true; originMode = false
        insertMode = false; newlineMode = false; cursorVisible = true; reverseVideo = false
        bracketedPaste = false; mouseMode = .none; mouseSGR = false; focusReporting = false
        synchronizedOutput = false; cursorShape = .block; cursorBlink = false
        paletteOverrides = [:]
        lastPrinted = nil
    }

    // MARK: - Resize

    func resize(cols newCols: Int, rows newRows: Int) {
        let newCols = max(2, newCols), newRows = max(1, newRows)
        guard newCols != cols || newRows != rows else { return }

        if newCols != cols && !isAlternate {
            reflowPrimary(newCols: newCols)
        } else {
            for l in primary.lines { l.resize(newCols) }
        }
        for l in alternate.lines { l.resize(newCols) }
        cols = newCols

        // Rows: primary pushes into / pulls from scrollback so the cursor line stays visible.
        if newRows < rows {
            let excess = rows - newRows
            // Remove blank lines below the cursor first.
            var removable = 0
            for y in stride(from: rows - 1, to: cursorY, by: -1) {
                if primary.lines[y].text().isEmpty, removable < excess { removable += 1 } else { break }
            }
            primary.lines.removeLast(removable)
            let push = excess - removable
            for _ in 0..<push {
                let l = primary.lines.removeFirst()
                if scrollback.append(l) { trimmedCount += 1 }
            }
            if !isAlternate { cursorY = max(0, cursorY - push) }
            if alternate.lines.count > newRows { alternate.lines.removeLast(alternate.lines.count - newRows) }
            if isAlternate { cursorY = min(cursorY, newRows - 1) }
        } else if newRows > rows {
            var add = newRows - rows
            if !isAlternate {
                while add > 0, scrollback.count > 0, let l = scrollback.removeLast() {
                    l.resize(cols)
                    primary.lines.insert(l, at: 0)
                    cursorY += 1
                    add -= 1
                }
            } else {
                // Pull lines for the hidden primary as well so it does not lose rows.
                var padd = newRows - rows
                while padd > 0, scrollback.count > 0, let l = scrollback.removeLast() {
                    l.resize(cols); primary.lines.insert(l, at: 0); padd -= 1
                }
                for _ in 0..<padd { primary.lines.append(Line(cols: cols)) }
            }
            if !isAlternate { for _ in 0..<add { primary.lines.append(Line(cols: cols)) } }
            for _ in 0..<(newRows - alternate.lines.count) { alternate.lines.append(Line(cols: cols)) }
        }
        if primary.lines.count < newRows {
            for _ in 0..<(newRows - primary.lines.count) { primary.lines.append(Line(cols: cols)) }
        }
        rows = newRows
        cursorX = min(cursorX, cols - 1)
        cursorY = min(max(0, cursorY), rows - 1)
        scrollTop = 0
        scrollBottom = rows - 1
        tabStops = Terminal.defaultTabs(cols)
        pendingWrap = false
        lastPrinted = nil
    }

    /// Re-wraps soft-wrapped lines of scrollback + primary screen to a new width.
    private func reflowPrimary(newCols: Int) {
        // Collect logical lines (joined soft wraps), remembering the cursor position.
        var all: [Line] = []
        all.reserveCapacity(scrollback.count + rows)
        for i in 0..<scrollback.count { all.append(scrollback[i]) }
        let screenStart = all.count
        all.append(contentsOf: primary.lines)
        let cursorAbs = screenStart + cursorY

        // Trailing blank screen lines below the cursor are not content.
        var lastContent = all.count - 1
        while lastContent > cursorAbs, all[lastContent].text().isEmpty, all[lastContent].prompt == .none { lastContent -= 1 }

        var out: [Line] = []
        var newCursorRow = 0, newCursorCol = cursorX
        var i = 0
        while i <= lastContent {
            // Gather a logical line.
            var cells: [Cell] = []
            var extras: [Int: String] = [:]
            var cursorOffset: Int? = nil
            let prompt = all[i].prompt
            while true {
                let l = all[i]
                if i == cursorAbs { cursorOffset = cells.count + cursorX }
                var lc = l.cells
                if !l.wrapped {
                    // Trim trailing blanks with default background.
                    while let last = lc.last, last.code == 0, last.bg.isDefault, last.flags.isDisjoint(with: [.inverse]) { lc.removeLast() }
                }
                for (k, v) in l.extras where k < lc.count { extras[cells.count + k] = v }
                cells.append(contentsOf: lc)
                if l.wrapped && i < lastContent { i += 1 } else { break }
            }
            // Split into rows of newCols, never splitting a wide glyph.
            var start = 0
            var first = true
            repeat {
                var end = min(start + newCols, cells.count)
                if end < cells.count, end > start, cells[end - 1].flags.contains(.wide) { end -= 1 }
                let nl = Line(cols: newCols)
                var row = Array(cells[start..<end])
                row.append(contentsOf: repeatElement(Cell.blank, count: newCols - row.count))
                nl.cells = row
                var ex: [Int: String] = [:]
                for (k, v) in extras where k >= start && k < end { ex[k - start] = v }
                if !ex.isEmpty { nl.extras = ex }
                nl.wrapped = end < cells.count
                if first { nl.prompt = prompt; first = false }
                if let co = cursorOffset, co >= start, co < end || (end == cells.count && co >= end) {
                    if co < start + newCols || end == cells.count {
                        newCursorRow = out.count
                        newCursorCol = min(co - start, newCols - 1)
                        cursorOffset = nil
                    }
                }
                out.append(nl)
                start = end
            } while start < cells.count
            if let co = cursorOffset { // cursor beyond the content of this logical line
                newCursorRow = out.count - 1 + (co - start) / max(1, newCols)
                newCursorCol = min(co % newCols, newCols - 1)
                while out.count <= newCursorRow { out.append(Line(cols: newCols)) }
            }
            i += 1
        }
        if out.isEmpty { out.append(Line(cols: newCols)) }

        // Split back into scrollback + screen.
        let screenTop = max(0, newCursorRow - (rows - 1))
        let screenLines = Array(out[screenTop...])
        scrollback.removeAll()
        trimmedCount = 0
        for l in out[..<screenTop] { if scrollback.append(l) { trimmedCount += 1 } }
        var lines = Array(screenLines.prefix(rows))
        while lines.count < rows { lines.append(Line(cols: newCols)) }
        primary.lines = lines
        cursorY = newCursorRow - screenTop
        cursorX = newCursorCol
        primary.images.removeAll()
        promptLine = nil
    }

    // MARK: - ESC dispatch

    func escDispatch(_ final: UInt8, intermediates: [UInt8]) {
        if let i = intermediates.first {
            switch (i, final) {
            case (0x28, 0x30): g0Graphics = true           // ESC ( 0
            case (0x28, _): g0Graphics = false             // ESC ( B etc
            case (0x29, 0x30): g1Graphics = true
            case (0x29, _): g1Graphics = false
            case (0x23, 0x38):                             // DECALN
                for l in screen.lines { var c = Cell(); c.code = 0x45; l.cells = Array(repeating: c, count: cols) }
            default: break
            }
            return
        }
        switch final {
        case 0x37: saveCursor()                 // 7
        case 0x38: restoreCursor()              // 8
        case 0x44: index()                      // D
        case 0x45: index(); cursorX = 0         // E
        case 0x48: if cursorX < cols { tabStops[cursorX] = true }  // H
        case 0x4D: reverseIndex()               // M
        case 0x63: fullReset()                  // c
        case 0x3D: appKeypad = true             // =
        case 0x3E: appKeypad = false            // >
        default: break
        }
    }

    // MARK: - CSI dispatch

    func csiDispatch(_ final: UInt8, params p: CSIParams, intermediates: [UInt8], privateMarker: UInt8) {
        let inter = intermediates.first ?? 0
        if privateMarker == 0x3F { // '?'
            switch final {
            case 0x68: setPrivateModes(p, true)     // h
            case 0x6C: setPrivateModes(p, false)    // l
            case 0x70 where inter == 0x24:          // ? Ps $ p  DECRQM
                let m = p.raw(0)
                let state: Int
                switch m {
                case 1: state = appCursorKeys ? 1 : 2
                case 7: state = autowrap ? 1 : 2
                case 25: state = cursorVisible ? 1 : 2
                case 1000, 1002, 1003: state = 2
                case 1004: state = focusReporting ? 1 : 2
                case 1006: state = mouseSGR ? 1 : 2
                case 1049: state = isAlternate ? 1 : 2
                case 2004: state = bracketedPaste ? 1 : 2
                case 2026: state = synchronizedOutput ? 1 : 2
                default: state = 0
                }
                send("\u{1b}[?\(m);\(state)$y")
            case 0x6E: // DSR private
                if p.raw(0) == 6 { send("\u{1b}[?\(cursorY + 1);\(cursorX + 1)R") }
            case 0x4A: eraseInDisplay(p.raw(0))     // DECSED
            case 0x4B: eraseInLine(p.raw(0))        // DECSEL
            case 0x75: send("\u{1b}[?0u")           // kitty keyboard query: flags 0
            default: break
            }
            return
        }
        if privateMarker == 0x3E { // '>'
            switch final {
            case 0x63: send("\u{1b}[>1;10;0c")                    // DA2
            case 0x71: send("\u{1b}P>|Chell \(AppInfo.version)\u{1b}\\")  // XTVERSION
            default: break
            }
            return
        }
        if privateMarker != 0 { return }

        switch (inter, final) {
        case (0x20, 0x71): // DECSCUSR
            switch p.raw(0) {
            case 0, 1: cursorShape = .block; cursorBlink = true
            case 2: cursorShape = .block; cursorBlink = false
            case 3: cursorShape = .underline; cursorBlink = true
            case 4: cursorShape = .underline; cursorBlink = false
            case 5: cursorShape = .bar; cursorBlink = true
            case 6: cursorShape = .bar; cursorBlink = false
            default: break
            }
            return
        case (0x21, 0x70): // DECSTR soft reset
            pen = Cell(); cursorVisible = true; originMode = false; autowrap = true; insertMode = false
            scrollTop = 0; scrollBottom = rows - 1; appCursorKeys = false
            return
        case (0x22, 0x71): return // DECSCA
        case (0, _): break
        default: return
        }

        switch final {
        case 0x40: insertBlanks(p.get(0, 1))                                  // @ ICH
        case 0x41: moveRelative(dx: 0, dy: -p.get(0, 1))                      // A CUU
        case 0x42, 0x65: moveRelative(dx: 0, dy: p.get(0, 1))                 // B CUD, e VPR
        case 0x43, 0x61: moveRelative(dx: p.get(0, 1), dy: 0)                 // C CUF, a HPR
        case 0x44: moveRelative(dx: -p.get(0, 1), dy: 0)                      // D CUB
        case 0x45: moveRelative(dx: 0, dy: p.get(0, 1)); cursorX = 0          // E CNL
        case 0x46: moveRelative(dx: 0, dy: -p.get(0, 1)); cursorX = 0         // F CPL
        case 0x47, 0x60: cursorX = min(p.get(0, 1) - 1, cols - 1); pendingWrap = false  // G CHA, ` HPA
        case 0x48, 0x66: moveTo(x: p.get(1, 1) - 1, y: p.get(0, 1) - 1)       // H CUP, f HVP
        case 0x49: tab(p.get(0, 1))                                           // I CHT
        case 0x4A: eraseInDisplay(p.raw(0))                                   // J ED
        case 0x4B: eraseInLine(p.raw(0))                                      // K EL
        case 0x4C: insertLines(p.get(0, 1))                                   // L IL
        case 0x4D: deleteLines(p.get(0, 1))                                   // M DL
        case 0x50: deleteChars(p.get(0, 1))                                   // P DCH
        case 0x53: scrollUp(p.get(0, 1))                                      // S SU
        case 0x54: if p.count <= 1 { scrollDown(p.get(0, 1)) }                // T SD
        case 0x58:                                                            // X ECH
            screen.lines[cursorY].clear(from: cursorX, to: cursorX + p.get(0, 1), with: pen)
            pendingWrap = false
        case 0x5A: backTab(p.get(0, 1))                                       // Z CBT
        case 0x62:                                                            // b REP
            let n = min(p.get(0, 1), 65535)
            let c = lastScalar
            for _ in 0..<n { printScalar(c) }
        case 0x63: if p.raw(0) == 0 { send("\u{1b}[?62;4;22c") }             // c DA1 (4 = sixel)
        case 0x64:                                                            // d VPA
            moveTo(x: cursorX, y: p.get(0, 1) - 1)
        case 0x67:                                                            // g TBC
            switch p.raw(0) {
            case 0: if cursorX < cols { tabStops[cursorX] = false }
            case 3: tabStops = Array(repeating: false, count: cols)
            default: break
            }
        case 0x68: setANSIModes(p, true)                                      // h SM
        case 0x6C: setANSIModes(p, false)                                     // l RM
        case 0x6D: sgr(p)                                                     // m SGR
        case 0x6E:                                                            // n DSR
            switch p.raw(0) {
            case 5: send("\u{1b}[0n")
            case 6:
                let y = originMode ? cursorY - scrollTop : cursorY
                send("\u{1b}[\(y + 1);\(cursorX + 1)R")
            default: break
            }
        case 0x72:                                                            // r DECSTBM
            let top = p.get(0, 1) - 1
            let bottom = min(p.get(1, rows) - 1, rows - 1)
            if top < bottom {
                scrollTop = top; scrollBottom = bottom
                moveTo(x: 0, y: 0)
            }
        case 0x73: saveCursor()                                               // s
        case 0x75: restoreCursor()                                            // u
        case 0x74: windowOps(p)                                               // t
        default: break
        }
    }

    private func windowOps(_ p: CSIParams) {
        switch p.raw(0) {
        case 14: send("\u{1b}[4;\(Int(cellPixelHeight) * rows);\(Int(cellPixelWidth) * cols)t")
        case 16: send("\u{1b}[6;\(Int(cellPixelHeight));\(Int(cellPixelWidth))t")
        case 18: send("\u{1b}[8;\(rows);\(cols)t")
        default: break
        }
    }

    private func setANSIModes(_ p: CSIParams, _ on: Bool) {
        for m in p.values {
            switch m {
            case 4: insertMode = on
            case 20: newlineMode = on
            default: break
            }
        }
    }

    private func setPrivateModes(_ p: CSIParams, _ on: Bool) {
        for m in p.values {
            switch m {
            case 1: appCursorKeys = on
            case 3: // DECCOLM: clear screen, keep size
                eraseInDisplay(2); moveTo(x: 0, y: 0)
            case 5: reverseVideo = on
            case 6: originMode = on; moveTo(x: 0, y: 0)
            case 7: autowrap = on
            case 12: cursorBlink = on
            case 25: cursorVisible = on
            case 9: mouseMode = on ? .x10 : .none
            case 1000: mouseMode = on ? .normal : .none
            case 1002: mouseMode = on ? .buttonEvent : .none
            case 1003: mouseMode = on ? .anyEvent : .none
            case 1004: focusReporting = on
            case 1006: mouseSGR = on
            case 1007: altScroll = on
            case 47, 1047:
                if on { switchToAlternate(clear: m == 1047, save: false) } else {
                    if m == 1047 { for l in alternate.lines { l.clear(from: 0, to: cols, with: Cell()) } }
                    switchToPrimary(restore: false)
                }
            case 1048: if on { saveCursor() } else { restoreCursor() }
            case 1049:
                if on { switchToAlternate(clear: true, save: true) } else { switchToPrimary(restore: true) }
            case 2004: bracketedPaste = on
            case 2026: synchronizedOutput = on
            default: break
            }
        }
    }

    // MARK: - SGR

    private func sgr(_ p: CSIParams) {
        if p.count == 0 { pen = Cell(); pen.link = currentLink; return }
        var i = 0
        let v = p.values
        while i < v.count {
            let code = v[i]
            switch code {
            case 0: let l = pen.link; pen = Cell(); pen.link = l
            case 1: pen.flags.insert(.bold)
            case 2: pen.flags.insert(.faint)
            case 3: pen.flags.insert(.italic)
            case 4:
                pen.flags.subtract(CellFlags.anyUnderline)
                if i + 1 < v.count, p.isSub[i + 1] {
                    i += 1
                    switch v[i] {
                    case 0: break
                    case 2: pen.flags.insert(.doubleUL)
                    case 3: pen.flags.insert(.curlyUL)
                    case 4: pen.flags.insert(.dottedUL)
                    case 5: pen.flags.insert(.dashedUL)
                    default: pen.flags.insert(.underline)
                    }
                } else {
                    pen.flags.insert(.underline)
                }
            case 5, 6: pen.flags.insert(.blink)
            case 7: pen.flags.insert(.inverse)
            case 8: pen.flags.insert(.invisible)
            case 9: pen.flags.insert(.strike)
            case 21: pen.flags.subtract(CellFlags.anyUnderline); pen.flags.insert(.doubleUL)
            case 22: pen.flags.subtract([.bold, .faint])
            case 23: pen.flags.remove(.italic)
            case 24: pen.flags.subtract(CellFlags.anyUnderline)
            case 25: pen.flags.remove(.blink)
            case 27: pen.flags.remove(.inverse)
            case 28: pen.flags.remove(.invisible)
            case 29: pen.flags.remove(.strike)
            case 30...37: pen.fg = .palette(code - 30)
            case 38, 48, 58:
                let (color, consumed) = parseExtendedColor(p, at: i)
                if let color {
                    if code == 38 { pen.fg = color } else if code == 48 { pen.bg = color } else { pen.ulColor = color }
                }
                i += consumed
            case 39: pen.fg = .default
            case 40...47: pen.bg = .palette(code - 40)
            case 49: pen.bg = .default
            case 53: pen.flags.insert(.overline)
            case 55: pen.flags.remove(.overline)
            case 59: pen.ulColor = .default
            case 90...97: pen.fg = .palette(code - 90 + 8)
            case 100...107: pen.bg = .palette(code - 100 + 8)
            default: break
            }
            i += 1
        }
    }

    /// Parses 38/48/58 color forms (semicolon or colon). Returns the color and extra params consumed.
    private func parseExtendedColor(_ p: CSIParams, at i: Int) -> (TermColor?, Int) {
        let v = p.values
        guard i + 1 < v.count else { return (nil, 0) }
        let colon = p.isSub[i + 1]
        let mode = v[i + 1]
        if mode == 5 {
            guard i + 2 < v.count else { return (nil, 1) }
            return (.palette(v[i + 2]), 2)
        }
        if mode == 2 {
            // Colon form may include a color-space id: 38:2:<cs>:r:g:b
            if colon {
                var j = i + 2
                var comps: [Int] = []
                while j < v.count, p.isSub[j] { comps.append(v[j]); j += 1 }
                if comps.count >= 4 { comps.removeFirst() }
                guard comps.count >= 3 else { return (nil, j - i - 1) }
                return (.rgb(comps[0], comps[1], comps[2]), j - i - 1)
            }
            guard i + 4 < v.count else { return (nil, v.count - i - 1) }
            return (.rgb(v[i + 2], v[i + 3], v[i + 4]), 4)
        }
        return (nil, 1)
    }

    private var currentLink: UInt16 = 0

    // MARK: - OSC

    func oscDispatch(_ data: [UInt8]) {
        guard let semi = data.firstIndex(of: 0x3B) else {
            if let s = String(bytes: data, encoding: .utf8), s == "104" { paletteOverrides = [:] }
            return
        }
        let cmd = String(decoding: data[..<semi], as: UTF8.self)
        let rest = data[(semi + 1)...]
        switch cmd {
        case "0", "2":
            title = String(decoding: rest, as: UTF8.self)
            delegate?.terminalTitleChanged(self, title: title)
        case "1": break
        case "4": osc4(String(decoding: rest, as: UTF8.self))
        case "104":
            let s = String(decoding: rest, as: UTF8.self)
            if s.isEmpty { paletteOverrides = [:] } else {
                for part in s.split(separator: ";") { if let i = Int(part) { paletteOverrides[i] = nil } }
            }
        case "7":
            let s = String(decoding: rest, as: UTF8.self)
            if let url = URL(string: s), url.isFileURL {
                delegate?.terminal(self, cwdChanged: url.path)
            } else if s.hasPrefix("/") {
                delegate?.terminal(self, cwdChanged: s)
            }
        case "8": osc8(String(decoding: rest, as: UTF8.self))
        case "10", "11", "12":
            let s = String(decoding: rest, as: UTF8.self)
            if s == "?", let r = colorResolver {
                let idx = cmd == "10" ? -1 : (cmd == "11" ? -2 : -3)
                send("\u{1b}]\(cmd);\(Terminal.xparse(r(idx)))\u{1b}\\")
            }
        case "52":
            // Clipboard write only; reading the clipboard from programs is not allowed.
            let s = String(decoding: rest, as: UTF8.self)
            let parts = s.split(separator: ";", maxSplits: 1, omittingEmptySubsequences: false)
            if parts.count == 2, parts[1] != "?",
               let d = Data(base64Encoded: String(parts[1]), options: .ignoreUnknownCharacters),
               let text = String(data: d, encoding: .utf8) {
                delegate?.terminal(self, setClipboard: text)
            }
        case "133": osc133(String(decoding: rest, as: UTF8.self))
        case "1337": osc1337(rest)
        default: break
        }
    }

    private static func xparse(_ c: (UInt8, UInt8, UInt8)) -> String {
        String(format: "rgb:%02x%02x/%02x%02x/%02x%02x", c.0, c.0, c.1, c.1, c.2, c.2)
    }

    private func osc4(_ s: String) {
        let parts = s.split(separator: ";", omittingEmptySubsequences: false)
        var i = 0
        while i + 1 < parts.count {
            guard let idx = Int(parts[i]), idx >= 0, idx < 256 else { i += 2; continue }
            let spec = String(parts[i + 1])
            if spec == "?" {
                if let r = colorResolver { send("\u{1b}]4;\(idx);\(Terminal.xparse(r(idx)))\u{1b}\\") }
            } else if let rgb = Terminal.parseColorSpec(spec) {
                paletteOverrides[idx] = rgb
            }
            i += 2
        }
    }

    static func parseColorSpec(_ spec: String) -> (UInt8, UInt8, UInt8)? {
        if spec.hasPrefix("rgb:") {
            let comps = spec.dropFirst(4).split(separator: "/")
            guard comps.count == 3 else { return nil }
            func comp(_ s: Substring) -> UInt8? {
                guard let v = UInt32(s, radix: 16), !s.isEmpty, s.count <= 4 else { return nil }
                let max = (1 << (4 * s.count)) - 1
                return UInt8(Int(v) * 255 / max)
            }
            guard let r = comp(comps[0]), let g = comp(comps[1]), let b = comp(comps[2]) else { return nil }
            return (r, g, b)
        }
        if spec.hasPrefix("#"), spec.count == 7, let v = UInt32(spec.dropFirst(), radix: 16) {
            return (UInt8(v >> 16 & 0xff), UInt8(v >> 8 & 0xff), UInt8(v & 0xff))
        }
        return nil
    }

    private func osc8(_ s: String) {
        // OSC 8 ; params ; URI
        guard let semi = s.firstIndex(of: ";") else { return }
        let uri = String(s[s.index(after: semi)...])
        if uri.isEmpty { currentLink = 0; pen.link = 0; return }
        if let id = hyperlinkIDs[uri] { currentLink = id } else if hyperlinks.count < 65_000 {
            let id = UInt16(hyperlinks.count)
            hyperlinks.append(uri)
            hyperlinkIDs[uri] = id
            currentLink = id
        }
        pen.link = currentLink
    }

    private func osc133(_ s: String) {
        guard let kind = s.first else { return }
        switch kind {
        case "A":
            let l = screen.lines[cursorY]
            l.prompt = .prompt
            promptLine = l
            delegate?.terminalPromptShown(self)
        case "D":
            let parts = s.split(separator: ";")
            let status = parts.count > 1 ? Int32(parts[1]) ?? 0 : 0
            if let l = promptLine, case .prompt = l.prompt { l.prompt = .finished(status) }
            delegate?.terminal(self, commandFinished: status)
        default: break
        }
    }

    private func osc1337(_ rest: ArraySlice<UInt8>) {
        let prefixFile = Array("File=".utf8)
        let prefixCmd = Array("ChellCommand=".utf8)
        if rest.starts(with: prefixFile) {
            graphics.handleITermFile(Array(rest.dropFirst(prefixFile.count)))
        } else if rest.starts(with: prefixCmd) {
            let cmd = String(decoding: rest.dropFirst(prefixCmd.count), as: UTF8.self)
            delegate?.terminal(self, commandStarted: cmd)
        }
    }

    // MARK: - DCS / APC

    func dcsDispatch(_ final: UInt8, params: CSIParams, intermediates: [UInt8], privateMarker: UInt8, data: [UInt8]) {
        if final == 0x71 && intermediates.isEmpty && privateMarker == 0 { // sixel
            graphics.handleSixel(params: params, data: data)
        } else if final == 0x71 && intermediates == [0x2B] { // XTGETTCAP: not supported
            send("\u{1b}P0+r\u{1b}\\")
        } else if final == 0x71 && intermediates == [0x24] { // DECRQSS
            let req = String(decoding: data, as: UTF8.self)
            if req == "m" { send("\u{1b}P1$r0m\u{1b}\\") }
            else if req == "r" { send("\u{1b}P1$r\(scrollTop + 1);\(scrollBottom + 1)r\u{1b}\\") }
            else if req == " q" {
                let n: Int
                switch cursorShape {
                case .block: n = cursorBlink ? 1 : 2
                case .underline: n = cursorBlink ? 3 : 4
                case .bar: n = cursorBlink ? 5 : 6
                }
                send("\u{1b}P1$r\(n) q\u{1b}\\")
            } else { send("\u{1b}P0$r\u{1b}\\") }
        }
    }

    func apcDispatch(_ data: [UInt8]) {
        if data.first == 0x47 { graphics.handleKitty(Array(data.dropFirst())) } // 'G'
    }

    // MARK: - Images (called by Graphics)

    /// Places an image at the cursor, occupying cells, and advances the cursor past it.
    func placeImage(_ image: CGImage, cols c: Int, rows r: Int, moveCursor: Bool = true, kittyStyle: Bool = false) {
        let c = max(1, min(c, cols)), r = max(1, r)
        let id = nextImageID
        nextImageID += 1
        let startCol = cursorX
        let anchorScreenRow = cursorY
        let anchorAbs = topAbsRow + anchorScreenRow
        screen.images.append(ImagePlacement(id: id, image: image, absRow: anchorAbs, col: startCol, cols: c, rows: r))
        // Bound total images to keep memory in check.
        if screen.images.count > 256 { screen.images.removeFirst(screen.images.count - 256) }
        guard moveCursor else { return }
        // Reserve the rows by moving down (scrolling when needed).
        for _ in 0..<(r - 1) { index() }
        if kittyStyle {
            cursorX = min(startCol + c, cols - 1)
        } else {
            index()
            cursorX = 0
        }
        pendingWrap = false
        screen.lines[cursorY].touch()
    }

    func reply(_ s: String) { send(s) }

    /// Visible image placements for a scrolled view.
    func images(forDisplayRows count: Int, scrollOffset: Int) -> [ImagePlacement] {
        let top = topAbsRow - scrollOffset
        return screen.images.filter { $0.absRow + $0.rows > top && $0.absRow < top + count }
    }

    var displayTopAbs: Int { topAbsRow }

    // MARK: - Prompt navigation

    /// Absolute rows of lines marked as prompts (for jump-to-prompt).
    func promptRows() -> [Int] {
        var out: [Int] = []
        let start = trimmedCount
        let end = topAbsRow + rows
        var a = start
        while a < end {
            if let l = line(abs: a), l.prompt != .none { out.append(a) }
            a += 1
        }
        return out
    }
}

extension Array {
    subscript(safe i: Int) -> Element? { i >= 0 && i < count ? self[i] : nil }
}

enum AppInfo {
    static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
}
