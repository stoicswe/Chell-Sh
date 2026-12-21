import Foundation

extension Terminal {
    /// The primary screen and the end of scrollback as text with SGR color codes, one logical
    /// line per row (soft wraps are joined so the text re-wraps to any width when replayed).
    /// Trailing blank rows are dropped.
    func serializedHistory(maxLines: Int) -> String {
        let first = max(firstAbsRow, topAbsRow + rows - maxLines)
        let last = topAbsRow + rows - 1
        // Primary buffer only: content of full-screen apps (alternate screen) is not history.
        var lines: [Line] = []
        var a = first
        while a <= last {
            if let l = primaryLine(abs: a) { lines.append(l) }
            a += 1
        }
        while let l = lines.last, l.text().isEmpty { lines.removeLast() }

        var out = ""
        out.reserveCapacity(lines.count * 40)
        var pen = Cell()
        for (i, line) in lines.enumerated() {
            let cells = line.cells
            var end = cells.count
            if !line.wrapped {
                while end > 0, cells[end - 1].code == 0 || cells[end - 1].code == 0x20, cells[end - 1].bg.isDefault,
                      !cells[end - 1].flags.contains(.inverse) { end -= 1 }
            }
            var c = 0
            while c < end {
                let cell = cells[c]
                if cell.flags.contains(.wideTail) { c += 1; continue }
                if !Terminal.sameStyle(cell, pen) {
                    out += Terminal.sgr(for: cell)
                    pen = cell
                }
                out += line.grapheme(at: c)
                c += 1
            }
            if !line.wrapped && i < lines.count - 1 {
                if !pen.bg.isDefault || pen.flags.contains(.inverse) { out += "\u{1b}[0m"; pen = Cell() }
                out += "\r\n"
            }
        }
        out += "\u{1b}[0m"
        return out
    }

    private func primaryLine(abs: Int) -> Line? {
        let idx = abs - trimmedCount
        guard idx >= 0 else { return nil }
        if idx < scrollback.count { return scrollback[idx] }
        let i = idx - scrollback.count
        return i < primary.lines.count ? primary.lines[i] : nil
    }

    private static let styleFlags: CellFlags = [.bold, .faint, .italic, .underline, .blink, .inverse, .invisible,
                                                .strike, .overline, .doubleUL, .curlyUL, .dottedUL, .dashedUL]

    private static func sameStyle(_ a: Cell, _ b: Cell) -> Bool {
        a.fg == b.fg && a.bg == b.bg && a.ulColor == b.ulColor
            && a.flags.intersection(styleFlags) == b.flags.intersection(styleFlags)
    }

    private static func color(_ c: TermColor, base: Int) -> String? {
        if c.isDefault { return nil }
        if c.isPalette { return "\(base + 8);5;\(c.paletteIndex)" }
        let (r, g, b) = c.rgbComponents
        return "\(base + 8);2;\(r);\(g);\(b)"
    }

    static func sgr(for cell: Cell) -> String {
        var parts = ["0"]
        let f = cell.flags
        if f.contains(.bold) { parts.append("1") }
        if f.contains(.faint) { parts.append("2") }
        if f.contains(.italic) { parts.append("3") }
        if f.contains(.underline) { parts.append("4") }
        if f.contains(.doubleUL) { parts.append("4:2") }
        if f.contains(.curlyUL) { parts.append("4:3") }
        if f.contains(.dottedUL) { parts.append("4:4") }
        if f.contains(.dashedUL) { parts.append("4:5") }
        if f.contains(.blink) { parts.append("5") }
        if f.contains(.inverse) { parts.append("7") }
        if f.contains(.invisible) { parts.append("8") }
        if f.contains(.strike) { parts.append("9") }
        if f.contains(.overline) { parts.append("53") }
        if let fg = color(cell.fg, base: 30) { parts.append(fg) }
        if let bg = color(cell.bg, base: 40) { parts.append(bg) }
        if let ul = color(cell.ulColor, base: 50) { parts.append(ul) }
        return "\u{1b}[" + parts.joined(separator: ";") + "m"
    }
}
