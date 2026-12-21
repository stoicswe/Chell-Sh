import AppKit
import CoreText

/// Draws a `Terminal` grid and turns keyboard/mouse input into bytes for the shell.
final class TerminalView: NSView, NSTextInputClient {
    unowned let session: TerminalSession
    var terminal: Terminal { session.terminal }

    // Metrics
    private(set) var cellW: CGFloat = 8
    private(set) var cellH: CGFloat = 16
    private var ascent: CGFloat = 12
    private var descent: CGFloat = 4
    private var fonts: [CTFont] = []            // regular, bold, italic, bold-italic
    let inset = NSSize(width: 12, height: 6)

    // State
    private(set) var theme: Theme = .dark
    private var scrollOffset = 0
    private var scrollAccumulator: CGFloat = 0
    private var lastTopAbs = 0
    private var colorCache: [UInt32: CGColor] = [:]
    private var lineCache: [ObjectIdentifier: LineRender] = [:]
    private var frameNumber = 0
    private var syncTimer: Timer?
    private var blinkTimer: Timer?
    private var blinkOn = true
    private var scrollIndicatorAlpha: CGFloat = 0
    private var scrollIndicatorTimer: Timer?
    var isActiveTab = false { didSet { if isActiveTab != oldValue { updateCursor(animated: false) } } }

    // Selection (absolute rows)
    private struct Point: Comparable {
        var row: Int, col: Int
        static func < (a: Point, b: Point) -> Bool { a.row < b.row || (a.row == b.row && a.col < b.col) }
    }
    private enum SelectMode { case char, word, line }
    private var selAnchor: Point?
    private var selHead: Point?
    private var selMode: SelectMode = .char
    private var selAnchorEnd: Point?
    private var mouseReportingDrag = false
    private var lastMouseCell: (Int, Int)?

    // IME
    private var markedText = NSMutableAttributedString()
    private var markedSelected = NSRange(location: 0, length: 0)
    private var keyHandledByIME = false

    // Overlays
    private let glassCursor = NSGlassEffectView()
    private let bellView = NSView()
    private let secureBadge = NSGlassEffectView()

    private final class LineRender {
        weak var line: Line?
        var version: Int
        var runs: [(x: CGFloat, line: CTLine)] = []
        var lastUsed = 0
        init(line: Line, version: Int) { self.line = line; self.version = version }
    }

    init(session: TerminalSession) {
        self.session = session
        super.init(frame: NSRect(x: 0, y: 0, width: 800, height: 500))
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        setupFonts()
        setupOverlays()
        updateTheme()
        terminal.colorResolver = { [weak self] idx in
            guard let self else { return (0, 0, 0) }
            switch idx {
            case -1: return self.theme.foreground.tuple
            case -2: return self.theme.background.tuple
            case -3: return self.theme.cursor.tuple
            default: return self.theme.paletteColor(idx, overrides: self.terminal.paletteOverrides).tuple
            }
        }
        NotificationCenter.default.addObserver(self, selector: #selector(settingsChanged), name: AppSettings.didChange, object: nil)
        registerForDraggedTypes([.fileURL, .string])
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit {
        NotificationCenter.default.removeObserver(self)
        blinkTimer?.invalidate()
        syncTimer?.invalidate()
    }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var isOpaque: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // MARK: - Setup

    private func setupFonts() {
        let base = AppSettings.shared.font as CTFont
        let size = CTFontGetSize(base)
        func variant(_ traits: CTFontSymbolicTraits) -> CTFont {
            CTFontCreateCopyWithSymbolicTraits(base, size, nil, traits, traits) ?? base
        }
        var bold = variant(.traitBold)
        if CTFontCopyPostScriptName(bold) == CTFontCopyPostScriptName(base) {
            bold = NSFont.monospacedSystemFont(ofSize: size, weight: .bold) as CTFont
        }
        var italic = variant(.traitItalic)
        if CTFontCopyPostScriptName(italic) == CTFontCopyPostScriptName(base) {
            // System mono has no italic: synthesize with a skew matrix.
            var m = CGAffineTransform(a: 1, b: 0, c: 0.2, d: 1, tx: 0, ty: 0)
            italic = CTFontCreateCopyWithAttributes(base, size, &m, nil)
        }
        var boldItalic = CTFontCreateCopyWithSymbolicTraits(bold, size, nil, .traitItalic, .traitItalic) ?? bold
        if CTFontCopyPostScriptName(boldItalic) == CTFontCopyPostScriptName(bold) {
            var m = CGAffineTransform(a: 1, b: 0, c: 0.2, d: 1, tx: 0, ty: 0)
            boldItalic = CTFontCreateCopyWithAttributes(bold, size, &m, nil)
        }
        fonts = [base, bold, italic, boldItalic]

        var glyph = CGGlyph(0)
        var ch: UniChar = 0x4D // "M"
        CTFontGetGlyphsForCharacters(base, &ch, &glyph, 1)
        var adv = CGSize.zero
        CTFontGetAdvancesForGlyphs(base, .horizontal, &glyph, &adv, 1)
        ascent = CTFontGetAscent(base)
        descent = CTFontGetDescent(base)
        let leading = CTFontGetLeading(base)
        cellW = max(1, adv.width.rounded(.toNearestOrAwayFromZero) == 0 ? adv.width : adv.width)
        let scale = window?.backingScaleFactor ?? 2
        cellW = (adv.width * scale).rounded() / scale
        cellH = ((ascent + descent + leading) * CGFloat(AppSettings.shared.lineSpacing) * scale).rounded(.up) / scale
        lineCache.removeAll()
    }

    private func setupOverlays() {
        glassCursor.style = .clear
        glassCursor.cornerRadius = 3
        glassCursor.isHidden = true
        addSubview(glassCursor)

        bellView.wantsLayer = true
        bellView.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.08).cgColor
        bellView.alphaValue = 0
        addSubview(bellView)

        secureBadge.style = .regular
        secureBadge.cornerRadius = 11
        secureBadge.isHidden = true
        let label = NSTextField(labelWithString: "")
        let attach = NSTextAttachment()
        attach.image = NSImage(systemSymbolName: "lock.fill", accessibilityDescription: "Secure input")?
            .withSymbolConfiguration(.init(pointSize: 10, weight: .semibold))
        let s = NSMutableAttributedString(attachment: attach)
        s.append(NSAttributedString(string: "  Secure Input"))
        s.addAttributes([.font: NSFont.systemFont(ofSize: 11, weight: .medium), .foregroundColor: NSColor.labelColor],
                        range: NSRange(location: 0, length: s.length))
        label.attributedStringValue = s
        label.alignment = .center
        secureBadge.contentView = label
        secureBadge.toolTip = "Secure Keyboard Entry is on while this prompt is asking for a password."
        addSubview(secureBadge)
    }

    @objc private func settingsChanged() {
        setupFonts()
        updateTheme()
        updatePTYSize()
        restartBlink()
        needsDisplay = true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateTheme()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        setupFonts()
        updatePTYSize()
    }

    private func updateTheme() {
        theme = Theme.current(for: effectiveAppearance)
        colorCache.removeAll()
        lineCache.removeAll()
        glassCursor.tintColor = theme.cursor.nsColor.withAlphaComponent(0.45)
        needsDisplay = true
        updateCursor(animated: false)
    }

    // MARK: - Geometry

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        updatePTYSize()
    }

    override func layout() {
        super.layout()
        bellView.frame = bounds
        let w: CGFloat = 118
        secureBadge.frame = NSRect(x: bounds.width - w - 14, y: 8, width: w, height: 22)
    }

    func updatePTYSize() {
        let cols = max(2, Int((bounds.width - inset.width * 2) / cellW))
        let rows = max(1, Int((bounds.height - inset.height * 2) / cellH))
        let scale = window?.backingScaleFactor ?? 2
        terminal.cellPixelWidth = Double(cellW * scale)
        terminal.cellPixelHeight = Double(cellH * scale)
        if cols != terminal.cols || rows != terminal.rows {
            terminal.resize(cols: cols, rows: rows)
            scrollOffset = min(scrollOffset, terminal.scrollbackCount)
            lastTopAbs = terminal.topAbsRow
            needsDisplay = true
        }
        session.process?.resize(cols: cols, rows: rows, pixelWidth: Int(CGFloat(cols) * cellW * scale),
                                pixelHeight: Int(CGFloat(rows) * cellH * scale))
        updateCursor(animated: false)
    }

    private func cellRect(col: Int, row: Int, width: Int = 1) -> NSRect {
        NSRect(x: inset.width + CGFloat(col) * cellW, y: inset.height + CGFloat(row) * cellH,
               width: CGFloat(width) * cellW, height: cellH)
    }

    private func cellAt(_ p: NSPoint, clampToGrid: Bool = true) -> (col: Int, row: Int) {
        var col = Int(((p.x - inset.width) / cellW).rounded(.down))
        var row = Int(((p.y - inset.height) / cellH).rounded(.down))
        if clampToGrid {
            col = min(max(0, col), terminal.cols - 1)
            row = min(max(0, row), terminal.rows - 1)
        }
        return (col, row)
    }

    // MARK: - Updates from the terminal

    func terminalDidUpdate() {
        // Keep the viewport anchored when scrolled back while output arrives.
        let top = terminal.topAbsRow
        if scrollOffset > 0 {
            scrollOffset = min(scrollOffset + (top - lastTopAbs), terminal.scrollbackCount)
        }
        lastTopAbs = top
        if terminal.synchronizedOutput {
            if syncTimer == nil {
                syncTimer = Timer.scheduledTimer(withTimeInterval: 0.15, repeats: false) { [weak self] _ in
                    self?.syncTimer = nil
                    self?.needsDisplay = true
                    self?.updateCursor(animated: false)
                }
            }
            return
        }
        syncTimer?.invalidate(); syncTimer = nil
        needsDisplay = true
        updateCursor(animated: true)
        if terminal.cursorBlink || AppSettings.shared.cursorBlink { if blinkTimer == nil { restartBlink() } }
        else if blinkTimer != nil { blinkTimer?.invalidate(); blinkTimer = nil; blinkOn = true }
    }

    func flashBell() {
        bellView.alphaValue = 1
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.25
            bellView.animator().alphaValue = 0
        }
    }

    func setSecureInputBadge(_ on: Bool) {
        guard secureBadge.isHidden == on else { return }
        if on {
            secureBadge.alphaValue = 0
            secureBadge.isHidden = false
            NSAnimationContext.runAnimationGroup { $0.duration = 0.2; secureBadge.animator().alphaValue = 1 }
        } else {
            NSAnimationContext.runAnimationGroup({ $0.duration = 0.2; secureBadge.animator().alphaValue = 0 },
                                                 completionHandler: { [weak self] in self?.secureBadge.isHidden = true })
        }
    }

    // MARK: - Cursor

    private var isFocused: Bool { window?.isKeyWindow == true && window?.firstResponder === self && NSApp.isActive }

    private func restartBlink() {
        blinkTimer?.invalidate()
        blinkTimer = nil
        blinkOn = true
        guard terminal.cursorBlink || AppSettings.shared.cursorBlink else { updateCursor(animated: false); return }
        blinkTimer = Timer.scheduledTimer(withTimeInterval: 0.6, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.blinkOn.toggle()
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.25
                self.glassCursor.animator().alphaValue = self.blinkOn ? 1 : 0.15
            }
        }
    }

    func updateCursor(animated: Bool) {
        let visible = terminal.cursorVisible && scrollOffset == 0 && isActiveTab && markedText.length == 0
        guard visible else { glassCursor.isHidden = true; needsDisplay = true; return }
        var rect = cursorRect()
        switch terminal.cursorShape {
        case .block: rect = rect.insetBy(dx: -0.5, dy: 0.5)
        case .underline: rect = NSRect(x: rect.minX, y: rect.maxY - 3, width: rect.width, height: 3)
        case .bar: rect = NSRect(x: rect.minX - 0.5, y: rect.minY, width: 3, height: rect.height)
        }
        glassCursor.cornerRadius = terminal.cursorShape == .block ? min(4, cellW * 0.3) : 1.5
        // Unfocused: show a hollow outline (drawn in draw()) instead of the glass block.
        let focused = isFocused
        glassCursor.isHidden = !focused
        if focused {
            let jump = abs(glassCursor.frame.minY - rect.minY) > cellH * 0.5 || abs(glassCursor.frame.minX - rect.minX) > cellW * 6
            if animated && !jump && !glassCursor.frame.isEmpty {
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.07
                    ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                    glassCursor.animator().frame = rect
                }
            } else {
                glassCursor.frame = rect
            }
            if blinkTimer == nil { glassCursor.alphaValue = 1 }
        }
        needsDisplay = true
    }

    private func cursorRect() -> NSRect {
        let x = terminal.cursorX, y = terminal.cursorY
        let wide = terminal.screen.lines[safe: y]?.cells[safe: x]?.flags.contains(.wide) ?? false
        return cellRect(col: x, row: y, width: wide ? 2 : 1)
    }

    override func becomeFirstResponder() -> Bool {
        if terminal.focusReporting { session.send("\u{1b}[I") }
        DispatchQueue.main.async { [weak self] in self?.updateCursor(animated: false) }
        return true
    }

    override func resignFirstResponder() -> Bool {
        if terminal.focusReporting { session.send("\u{1b}[O") }
        DispatchQueue.main.async { [weak self] in self?.updateCursor(animated: false) }
        return true
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self, name: NSWindow.didBecomeKeyNotification, object: nil)
        NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
        if let w = window {
            NotificationCenter.default.addObserver(self, selector: #selector(windowKeyChanged), name: NSWindow.didBecomeKeyNotification, object: w)
            NotificationCenter.default.addObserver(self, selector: #selector(windowKeyChanged), name: NSWindow.didResignKeyNotification, object: w)
            setupFonts()
            updatePTYSize()
        }
    }

    @objc private func windowKeyChanged() { updateCursor(animated: false) }

    // MARK: - Drawing

    private func color(_ c: TermColor, foreground: Bool) -> CGColor {
        if let cached = colorCache[c.raw | (foreground ? 0x8000_0000 : 0)] { return cached }
        let rgb: Theme.RGB
        if c.isDefault { rgb = foreground ? theme.foreground : theme.background }
        else if c.isPalette { rgb = theme.paletteColor(c.paletteIndex, overrides: terminal.paletteOverrides) }
        else { let (r, g, b) = c.rgbComponents; rgb = Theme.RGB(r: r, g: g, b: b) }
        let cg = rgb.cgColor
        colorCache[c.raw | (foreground ? 0x8000_0000 : 0)] = cg
        return cg
    }

    /// Effective (fg, bg) for a cell; bg is nil when it should show the glass background.
    private func resolveColors(_ cell: Cell) -> (fg: CGColor, bg: CGColor?) {
        var inverse = cell.flags.contains(.inverse)
        if terminal.reverseVideo { inverse.toggle() }
        var fg: CGColor, bg: CGColor?
        if inverse {
            fg = color(cell.bg, foreground: false)
            bg = color(cell.fg, foreground: true)
        } else {
            fg = color(cell.fg, foreground: true)
            bg = cell.bg.isDefault ? nil : color(cell.bg, foreground: false)
        }
        if cell.flags.contains(.faint) { fg = fg.copy(alpha: 0.55) ?? fg }
        if cell.flags.contains(.invisible) { fg = .clear }
        if cell.flags.contains(.blink) && !blinkOn { fg = fg.copy(alpha: 0.3) ?? fg }
        return (fg, bg)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        frameNumber &+= 1
        let t = terminal
        let rows = t.rows, cols = t.cols
        ctx.setShouldSmoothFonts(false)
        ctx.setAllowsFontSmoothing(true)
        ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)

        let selRange = normalizedSelection()
        let topAbs = t.topAbsRow - scrollOffset
        let firstRow = max(0, Int(((dirtyRect.minY - inset.height) / cellH).rounded(.down)))
        let lastRow = min(rows - 1, Int(((dirtyRect.maxY - inset.height) / cellH).rounded(.up)))
        guard firstRow <= lastRow else { return }

        let selColor = theme.selection.cgColor.copy(alpha: theme.isDark ? 0.7 : 0.8)!

        for r in firstRow...lastRow {
            guard let line = t.displayLine(r, scrollOffset: scrollOffset) else { continue }
            let abs = topAbs + r
            let y = inset.height + CGFloat(r) * cellH
            let cells = line.cells
            let n = min(cols, cells.count)

            // Backgrounds (runs of equal color).
            var c = 0
            while c < n {
                let (_, bg) = resolveColors(cells[c])
                guard let bg else { c += 1; continue }
                var e = c + 1
                while e < n, let b2 = resolveColors(cells[e]).bg, b2 == bg { e += 1 }
                ctx.setFillColor(bg)
                // Extend the edge columns into the padding so full-width bars look seamless.
                var rect = cellRect(col: c, row: r, width: e - c)
                if c == 0 { rect.origin.x -= inset.width; rect.size.width += inset.width }
                if e == cols { rect.size.width += inset.width }
                ctx.fill(rect)
                c = e
            }

            // Selection.
            if let (s, e) = selRange, abs >= s.row, abs <= e.row {
                let from = abs == s.row ? s.col : 0
                let to = abs == e.row ? e.col : cols - 1
                if to >= from {
                    ctx.setFillColor(selColor)
                    ctx.fill(cellRect(col: from, row: r, width: to - from + 1))
                }
            }

            // Prompt status marker in the left padding.
            switch line.prompt {
            case .finished(let status):
                let mark = NSRect(x: 3, y: y + cellH * 0.2, width: 3, height: cellH * 0.6)
                ctx.setFillColor(status == 0 ? theme.ansi[2].cgColor.copy(alpha: 0.75)! : theme.ansi[1].cgColor)
                ctx.addPath(CGPath(roundedRect: mark, cornerWidth: 1.5, cornerHeight: 1.5, transform: nil))
                ctx.fillPath()
            default: break
            }

            drawText(line: line, row: r, y: y, ctx: ctx)
            drawDecorations(line: line, row: r, ctx: ctx)
        }

        drawImages(ctx: ctx, topAbs: topAbs)
        drawCursorBacking(ctx: ctx)
        drawMarkedText(ctx: ctx)
        drawScrollIndicator(ctx: ctx)
        pruneCache()
    }

    private func fontIndex(_ f: CellFlags) -> Int {
        (f.contains(.bold) ? 1 : 0) + (f.contains(.italic) ? 2 : 0)
    }

    private func drawText(line: Line, row: Int, y: CGFloat, ctx: CGContext) {
        let render: LineRender
        let id = ObjectIdentifier(line)
        if let cached = lineCache[id], cached.line === line, cached.version == line.version {
            render = cached
        } else {
            render = LineRender(line: line, version: line.version)
            buildRuns(line: line, into: render)
            lineCache[id] = render
        }
        render.lastUsed = frameNumber
        let baseline = y + ((cellH - (ascent + descent)) / 2).rounded() + ascent
        for run in render.runs {
            ctx.textPosition = CGPoint(x: run.x, y: baseline)
            CTLineDraw(run.line, ctx)
        }
        // Procedurally drawn glyphs (box drawing, blocks, powerline) are not cached as text.
        let cells = line.cells
        for c in 0..<min(cells.count, terminal.cols) {
            let code = cells[c].code
            if code >= 0x2500, BoxDrawing.handles(code) || (0xE0B0...0xE0B6).contains(code) {
                let (fg, _) = resolveColors(cells[c])
                BoxDrawing.draw(code, in: cellRect(col: c, row: row), color: fg, ctx: ctx)
            }
        }
    }

    private func buildRuns(line: Line, into render: LineRender) {
        let cells = line.cells
        let n = min(cells.count, terminal.cols)
        var c = 0
        var buffer = ""
        while c < n {
            let cell = cells[c]
            if cell.code == 0 || cell.code == 0x20 || cell.flags.contains(.wideTail) || cell.flags.contains(.invisible) { c += 1; continue }
            if cell.code >= 0x2500, BoxDrawing.handles(cell.code) || (0xE0B0...0xE0B6).contains(cell.code) { c += 1; continue }
            let (fg, _) = resolveColors(cell)
            let fi = fontIndex(cell.flags)
            let x = inset.width + CGFloat(c) * cellW
            if cell.code < 0x80 && line.extras[c] == nil {
                // ASCII run with identical style; spaces inside the run are kept.
                buffer.removeAll(keepingCapacity: true)
                var e = c
                while e < n {
                    let ce = cells[e]
                    let isSpace = ce.code == 0 || ce.code == 0x20
                    if !isSpace {
                        if ce.code >= 0x80 || line.extras[e] != nil || fontIndex(ce.flags) != fi || ce.flags.contains(.invisible) { break }
                        if resolveColors(ce).fg != fg { break }
                    }
                    buffer.unicodeScalars.append(Unicode.Scalar(isSpace ? 0x20 : UInt8(ce.code)))
                    e += 1
                }
                while buffer.last == " " { buffer.removeLast() }
                render.runs.append((x, makeLine(buffer, font: fonts[fi], color: fg)))
                c = e
            } else {
                let g = line.grapheme(at: c)
                let width: CGFloat = cell.flags.contains(.wide) ? 2 * cellW : cellW
                let ct = makeLine(g, font: fonts[fi], color: fg)
                // Center fallback glyphs (emoji, CJK) in their cells; shrink if they overflow.
                let w = CGFloat(CTLineGetTypographicBounds(ct, nil, nil, nil))
                if w > width + 0.5 {
                    let scaled = CTFontCreateCopyWithAttributes(fonts[fi], CTFontGetSize(fonts[fi]) * width / w, nil, nil)
                    render.runs.append((x, makeLine(g, font: scaled, color: fg)))
                } else {
                    render.runs.append((x + max(0, (width - w) / 2), ct))
                }
                c += cell.flags.contains(.wide) ? 2 : 1
            }
        }
    }

    private func makeLine(_ s: String, font: CTFont, color: CGColor) -> CTLine {
        let attrs: [CFString: Any] = [kCTFontAttributeName: font, kCTForegroundColorAttributeName: color,
                                      kCTLigatureAttributeName: 0]
        let a = CFAttributedStringCreate(nil, s as CFString, attrs as CFDictionary)!
        return CTLineCreateWithAttributedString(a)
    }

    private func drawDecorations(line: Line, row: Int, ctx: CGContext) {
        let cells = line.cells
        let n = min(cells.count, terminal.cols)
        let y = inset.height + CGFloat(row) * cellH
        let baseline = y + ((cellH - (ascent + descent)) / 2).rounded() + ascent
        let thickness = max(1, (CTFontGetUnderlineThickness(fonts[0]) * 2).rounded() / 2)
        for c in 0..<n {
            let cell = cells[c]
            let f = cell.flags
            let hasLink = cell.link != 0
            guard !f.isDisjoint(with: [.underline, .doubleUL, .curlyUL, .dottedUL, .dashedUL, .strike, .overline]) || hasLink else { continue }
            let x = inset.width + CGFloat(c) * cellW
            let (fg, _) = resolveColors(cell)
            let ul = cell.ulColor.isDefault ? fg : color(cell.ulColor, foreground: true)
            let uy = baseline + max(1.5, descent * 0.45)
            ctx.setLineWidth(thickness)
            if f.contains(.underline) || (hasLink && f.isDisjoint(with: CellFlags.anyUnderline)) {
                ctx.setStrokeColor(hasLink && !f.contains(.underline) ? ul.copy(alpha: 0.5)! : ul)
                if hasLink && !f.contains(.underline) { ctx.setLineDash(phase: 0, lengths: [1, 2]) }
                ctx.move(to: CGPoint(x: x, y: uy)); ctx.addLine(to: CGPoint(x: x + cellW, y: uy)); ctx.strokePath()
                ctx.setLineDash(phase: 0, lengths: [])
            }
            if f.contains(.doubleUL) {
                ctx.setStrokeColor(ul)
                for dy in [-thickness, thickness * 1.5] {
                    ctx.move(to: CGPoint(x: x, y: uy + dy)); ctx.addLine(to: CGPoint(x: x + cellW, y: uy + dy))
                }
                ctx.strokePath()
            }
            if f.contains(.curlyUL) {
                ctx.setStrokeColor(ul)
                let amp: CGFloat = max(1, descent * 0.3)
                ctx.move(to: CGPoint(x: x, y: uy))
                ctx.addCurve(to: CGPoint(x: x + cellW, y: uy), control1: CGPoint(x: x + cellW / 3, y: uy - amp * 2),
                             control2: CGPoint(x: x + cellW * 2 / 3, y: uy + amp * 2))
                ctx.strokePath()
            }
            if f.contains(.dottedUL) || f.contains(.dashedUL) {
                ctx.setStrokeColor(ul)
                ctx.setLineDash(phase: 0, lengths: f.contains(.dottedUL) ? [thickness, thickness * 2] : [cellW / 2, cellW / 4])
                ctx.move(to: CGPoint(x: x, y: uy)); ctx.addLine(to: CGPoint(x: x + cellW, y: uy)); ctx.strokePath()
                ctx.setLineDash(phase: 0, lengths: [])
            }
            if f.contains(.strike) {
                ctx.setStrokeColor(fg)
                let sy = baseline - CTFontGetXHeight(fonts[0]) / 2
                ctx.move(to: CGPoint(x: x, y: sy)); ctx.addLine(to: CGPoint(x: x + cellW, y: sy)); ctx.strokePath()
            }
            if f.contains(.overline) {
                ctx.setStrokeColor(fg)
                ctx.move(to: CGPoint(x: x, y: y + thickness)); ctx.addLine(to: CGPoint(x: x + cellW, y: y + thickness)); ctx.strokePath()
            }
        }
    }

    private func drawImages(ctx: CGContext, topAbs: Int) {
        let imgs = terminal.images(forDisplayRows: terminal.rows, scrollOffset: scrollOffset)
        guard !imgs.isEmpty else { return }
        ctx.saveGState()
        ctx.clip(to: NSRect(x: 0, y: inset.height, width: bounds.width, height: CGFloat(terminal.rows) * cellH))
        ctx.interpolationQuality = .high
        for p in imgs {
            let box = NSRect(x: inset.width + CGFloat(p.col) * cellW, y: inset.height + CGFloat(p.absRow - topAbs) * cellH,
                             width: CGFloat(p.cols) * cellW, height: CGFloat(p.rows) * cellH)
            let iw = CGFloat(p.image.width), ih = CGFloat(p.image.height)
            let scale = min(box.width / iw, box.height / ih)
            let rect = NSRect(x: box.minX, y: box.minY, width: iw * scale, height: ih * scale)
            ctx.saveGState()
            ctx.translateBy(x: rect.minX, y: rect.maxY)
            ctx.scaleBy(x: 1, y: -1)
            ctx.draw(p.image, in: CGRect(origin: .zero, size: rect.size))
            ctx.restoreGState()
        }
        ctx.restoreGState()
    }

    /// A tinted fill under the glass cursor (or an outline when the window is not focused).
    private func drawCursorBacking(ctx: CGContext) {
        guard terminal.cursorVisible, scrollOffset == 0, isActiveTab, markedText.length == 0 else { return }
        let rect = cursorRect()
        let cursor = theme.cursor.cgColor
        if isFocused {
            guard terminal.cursorShape == .block else { return }
            ctx.setFillColor(cursor.copy(alpha: blinkOn ? (theme.isDark ? 0.32 : 0.25) : 0.08)!)
            ctx.addPath(CGPath(roundedRect: rect.insetBy(dx: -0.5, dy: 0.5), cornerWidth: min(4, cellW * 0.3), cornerHeight: min(4, cellW * 0.3), transform: nil))
            ctx.fillPath()
        } else {
            ctx.setStrokeColor(cursor.copy(alpha: 0.8)!)
            ctx.setLineWidth(1)
            ctx.addPath(CGPath(roundedRect: rect.insetBy(dx: 0.5, dy: 1), cornerWidth: 3, cornerHeight: 3, transform: nil))
            ctx.strokePath()
        }
    }

    private func drawMarkedText(ctx: CGContext) {
        guard markedText.length > 0 else { return }
        let rect = cursorRect()
        let ct = makeLine(markedText.string, font: fonts[0], color: theme.foreground.cgColor)
        let w = CGFloat(CTLineGetTypographicBounds(ct, nil, nil, nil))
        ctx.setFillColor(color(.default, foreground: false).copy(alpha: 0.9)!)
        ctx.fill(NSRect(x: rect.minX, y: rect.minY, width: w + 2, height: cellH))
        let baseline = rect.minY + ((cellH - (ascent + descent)) / 2).rounded() + ascent
        ctx.textPosition = CGPoint(x: rect.minX + 1, y: baseline)
        CTLineDraw(ct, ctx)
        ctx.setStrokeColor(theme.cursor.cgColor)
        ctx.setLineWidth(1.5)
        ctx.move(to: CGPoint(x: rect.minX, y: rect.maxY - 1)); ctx.addLine(to: CGPoint(x: rect.minX + w + 2, y: rect.maxY - 1))
        ctx.strokePath()
    }

    private func drawScrollIndicator(ctx: CGContext) {
        let total = terminal.scrollbackCount + terminal.rows
        guard scrollIndicatorAlpha > 0, total > terminal.rows else { return }
        let h = bounds.height - 12
        let thumbH = max(24, h * CGFloat(terminal.rows) / CGFloat(total))
        let pos = CGFloat(terminal.scrollbackCount - scrollOffset) / CGFloat(max(1, terminal.scrollbackCount))
        let y = 6 + (h - thumbH) * pos
        ctx.setFillColor(theme.foreground.cgColor.copy(alpha: 0.35 * scrollIndicatorAlpha)!)
        ctx.addPath(CGPath(roundedRect: NSRect(x: bounds.width - 7, y: y, width: 4, height: thumbH), cornerWidth: 2, cornerHeight: 2, transform: nil))
        ctx.fillPath()
    }

    private func showScrollIndicator() {
        scrollIndicatorAlpha = 1
        scrollIndicatorTimer?.invalidate()
        scrollIndicatorTimer = Timer.scheduledTimer(withTimeInterval: 1.2, repeats: false) { [weak self] _ in
            self?.scrollIndicatorAlpha = 0
            self?.needsDisplay = true
        }
    }

    private func pruneCache() {
        guard lineCache.count > terminal.rows * 4 + 64 else { return }
        let keepAfter = frameNumber - 2
        lineCache = lineCache.filter { $0.value.line != nil && $0.value.lastUsed >= keepAfter }
    }

    // MARK: - Scrolling

    private func scroll(to offset: Int) {
        let o = min(max(0, offset), terminal.scrollbackCount)
        guard o != scrollOffset else { return }
        scrollOffset = o
        showScrollIndicator()
        needsDisplay = true
        updateCursor(animated: false)
    }

    func scrollToBottom() { scroll(to: 0) }

    override func scrollWheel(with event: NSEvent) {
        let t = terminal
        let delta = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY / cellH : event.scrollingDeltaY * 3
        scrollAccumulator += delta
        let lines = Int(scrollAccumulator.rounded(.towardZero))
        guard lines != 0 else { return }
        scrollAccumulator -= CGFloat(lines)

        if t.mouseMode != .none && !event.modifierFlags.contains(.shift) {
            let (col, row) = cellAt(convert(event.locationInWindow, from: nil))
            for _ in 0..<min(abs(lines), 10) { sendMouse(button: lines > 0 ? 64 : 65, col: col, row: row, press: true, event: event) }
            return
        }
        if t.isAlternate && t.altScroll {
            let seq = lines > 0 ? (t.appCursorKeys ? "\u{1b}OA" : "\u{1b}[A") : (t.appCursorKeys ? "\u{1b}OB" : "\u{1b}[B")
            session.send(String(repeating: seq, count: min(abs(lines), 10)))
            return
        }
        scroll(to: scrollOffset + lines)
    }

    /// Scrolls so the previous (-1) or next (+1) prompt is at the top.
    func jumpToPrompt(_ direction: Int) {
        let prompts = terminal.promptRows()
        let top = terminal.topAbsRow - scrollOffset
        let target: Int?
        if direction < 0 { target = prompts.last(where: { $0 < top }) } else { target = prompts.first(where: { $0 > top }) }
        guard let target else { if direction > 0 { scroll(to: 0) }; return }
        scroll(to: terminal.topAbsRow - target)
    }

    // MARK: - Keyboard

    override func keyDown(with event: NSEvent) {
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if mods.contains(.command) { super.keyDown(with: event); return }
        NSCursor.setHiddenUntilMouseMoves(true)

        // While composing with an input method, everything goes to the input context.
        if markedText.length > 0 {
            inputContext?.handleEvent(event)
            return
        }
        if let seq = specialKeySequence(event, mods: mods) {
            scrollToBottom()
            clearSelection()
            session.send(seq)
            return
        }
        if mods.contains(.control), let seq = controlSequence(event) {
            scrollToBottom()
            session.send(seq)
            return
        }
        if mods.contains(.option) && AppSettings.shared.optionAsMeta, let chars = event.charactersIgnoringModifiers, !chars.isEmpty {
            scrollToBottom()
            session.send("\u{1b}" + chars)
            return
        }
        keyHandledByIME = false
        inputContext?.handleEvent(event)
    }

    private func modifierParam(_ mods: NSEvent.ModifierFlags) -> Int {
        var m = 0
        if mods.contains(.shift) { m |= 1 }
        if mods.contains(.option) { m |= 2 }
        if mods.contains(.control) { m |= 4 }
        return m == 0 ? 0 : m + 1
    }

    private func specialKeySequence(_ event: NSEvent, mods: NSEvent.ModifierFlags) -> [UInt8]? {
        let t = terminal
        let m = modifierParam(mods)
        let onlyOption = mods.intersection([.shift, .control, .option]) == .option
        func csi(_ final: String, _ appMode: Bool = false) -> [UInt8] {
            if m != 0 { return Array("\u{1b}[1;\(m)\(final)".utf8) }
            return Array((appMode ? "\u{1b}O\(final)" : "\u{1b}[\(final)").utf8)
        }
        func tilde(_ n: Int) -> [UInt8] {
            Array((m != 0 ? "\u{1b}[\(n);\(m)~" : "\u{1b}[\(n)~").utf8)
        }
        switch event.keyCode {
        case 36, 76: return onlyOption ? [0x1b, 0x0d] : [0x0d]                          // return, enter
        case 48: return mods.contains(.shift) ? Array("\u{1b}[Z".utf8) : [0x09]          // tab
        case 51:                                                                       // delete
            if onlyOption { return [0x1b, 0x7f] }
            return mods.contains(.control) ? [0x08] : [0x7f]
        case 53: return [0x1b]                                                         // escape
        case 117: return tilde(3)                                                      // forward delete
        case 123: return onlyOption ? Array("\u{1b}b".utf8) : csi("D", t.appCursorKeys)  // left
        case 124: return onlyOption ? Array("\u{1b}f".utf8) : csi("C", t.appCursorKeys)  // right
        case 125: return csi("B", t.appCursorKeys)                                     // down
        case 126: return csi("A", t.appCursorKeys)                                     // up
        case 115: return csi("H", t.appCursorKeys)                                     // home
        case 119: return csi("F", t.appCursorKeys)                                     // end
        case 116:                                                                      // page up
            if mods.contains(.shift) { scroll(to: scrollOffset + t.rows - 1); return [] }
            return tilde(5)
        case 121:
            if mods.contains(.shift) { scroll(to: scrollOffset - t.rows + 1); return [] }
            return tilde(6)
        case 122: return m != 0 ? Array("\u{1b}[1;\(m)P".utf8) : Array("\u{1b}OP".utf8)  // F1
        case 120: return m != 0 ? Array("\u{1b}[1;\(m)Q".utf8) : Array("\u{1b}OQ".utf8)  // F2
        case 99: return m != 0 ? Array("\u{1b}[1;\(m)R".utf8) : Array("\u{1b}OR".utf8)   // F3
        case 118: return m != 0 ? Array("\u{1b}[1;\(m)S".utf8) : Array("\u{1b}OS".utf8)  // F4
        case 96: return tilde(15)
        case 97: return tilde(17)
        case 98: return tilde(18)
        case 100: return tilde(19)
        case 101: return tilde(20)
        case 109: return tilde(21)
        case 103: return tilde(23)
        case 111: return tilde(24)
        default: return nil
        }
    }

    private func controlSequence(_ event: NSEvent) -> [UInt8]? {
        guard let s = event.charactersIgnoringModifiers?.unicodeScalars.first else { return nil }
        let v = s.value
        let prefix: [UInt8] = event.modifierFlags.contains(.option) ? [0x1b] : []
        switch v {
        case 0x61...0x7A: return prefix + [UInt8(v - 0x60)]          // a-z
        case 0x41...0x5A: return prefix + [UInt8(v - 0x40)]          // A-Z
        case 0x20, 0x40, 0x32: return prefix + [0x00]                // space, @, 2
        case 0x5B, 0x33: return prefix + [0x1b]                      // [ 3
        case 0x5C, 0x34: return prefix + [0x1c]                      // \ 4
        case 0x5D, 0x35: return prefix + [0x1d]                      // ] 5
        case 0x5E, 0x36: return prefix + [0x1e]                      // ^ 6
        case 0x5F, 0x2F, 0x37, 0x2D: return prefix + [0x1f]          // _ / 7 -
        case 0x38: return prefix + [0x7f]
        default: return nil
        }
    }

    // NSTextInputClient

    func insertText(_ string: Any, replacementRange: NSRange) {
        let s = (string as? NSAttributedString)?.string ?? (string as? String) ?? ""
        markedText = NSMutableAttributedString()
        guard !s.isEmpty else { return }
        scrollToBottom()
        clearSelection()
        session.send(s)
        updateCursor(animated: true)
    }

    override func doCommand(by selector: Selector) {
        // Keys we did not translate ourselves: ignore rather than beep.
    }

    func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        if let a = string as? NSAttributedString { markedText = NSMutableAttributedString(attributedString: a) }
        else { markedText = NSMutableAttributedString(string: string as? String ?? "") }
        markedSelected = selectedRange
        updateCursor(animated: false)
        needsDisplay = true
    }

    func unmarkText() {
        markedText = NSMutableAttributedString()
        needsDisplay = true
        updateCursor(animated: false)
    }

    func selectedRange() -> NSRange { NSRange(location: NSNotFound, length: 0) }
    func markedRange() -> NSRange { markedText.length > 0 ? NSRange(location: 0, length: markedText.length) : NSRange(location: NSNotFound, length: 0) }
    func hasMarkedText() -> Bool { markedText.length > 0 }
    func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? { nil }
    func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }
    func characterIndex(for point: NSPoint) -> Int { NSNotFound }

    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        let r = convert(cursorRect(), to: nil)
        return window?.convertToScreen(r) ?? r
    }

    // MARK: - Clipboard

    @objc func copy(_ sender: Any?) {
        guard let text = selectedText(), !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    @objc func paste(_ sender: Any?) {
        guard let s = NSPasteboard.general.string(forType: .string) else { return }
        pasteString(s)
    }

    func pasteString(_ s: String) {
        scrollToBottom()
        var text = s.replacingOccurrences(of: "\r\n", with: "\r").replacingOccurrences(of: "\n", with: "\r")
        if terminal.bracketedPaste {
            // Strip any embedded end-of-paste marker so pasted text cannot escape the bracket.
            text = text.replacingOccurrences(of: "\u{1b}[201~", with: "")
            session.send("\u{1b}[200~" + text + "\u{1b}[201~")
        } else {
            session.send(text)
        }
    }

    @objc override func selectAll(_ sender: Any?) {
        selAnchor = Point(row: terminal.firstAbsRow, col: 0)
        selHead = Point(row: terminal.topAbsRow + terminal.rows - 1, col: terminal.cols - 1)
        selMode = .char
        needsDisplay = true
    }

    @objc func clearBuffer(_ sender: Any?) {
        // Clear scrollback and screen, then ask the shell to redraw its prompt.
        terminal.feed("\u{1b}[H\u{1b}[2J\u{1b}[3J")
        scrollOffset = 0
        clearSelection()
        session.send([0x0c])
        needsDisplay = true
    }

    func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(copy(_:)) { return selAnchor != nil }
        return true
    }

    // MARK: - Selection

    private func clearSelection() {
        guard selAnchor != nil else { return }
        selAnchor = nil; selHead = nil; selAnchorEnd = nil
        needsDisplay = true
    }

    private func normalizedSelection() -> (Point, Point)? {
        guard var a = selAnchor, var b = selHead else { return nil }
        if b < a { swap(&a, &b); if let ae = selAnchorEnd, selMode != .char { b = max(b, ae) } }
        else if let ae = selAnchorEnd, selMode != .char { a = min(a, selAnchor!); b = max(b, ae) }
        if a == b && selMode == .char { return nil }
        switch selMode {
        case .line:
            a.col = 0; b.col = terminal.cols - 1
        case .word:
            a = wordBoundary(a, forward: false); b = wordBoundary(b, forward: true)
        case .char:
            if b.col > 0 || b.row > a.row { b.col -= 1 }
            if b < a { return nil }
        }
        return (a, b)
    }

    private func isWordChar(_ s: String) -> Bool {
        guard let ch = s.unicodeScalars.first else { return false }
        if CharacterSet.alphanumerics.contains(ch) { return true }
        return "-_./~:@%+?=&#$,".unicodeScalars.contains(ch)
    }

    private func wordBoundary(_ p: Point, forward: Bool) -> Point {
        guard let line = terminal.line(abs: p.row) else { return p }
        var c = min(p.col, line.cells.count - 1)
        guard isWordChar(line.grapheme(at: c)) else { return p }
        if forward {
            while c + 1 < line.cells.count, isWordChar(line.grapheme(at: c + 1)) { c += 1 }
        } else {
            while c > 0, isWordChar(line.grapheme(at: c - 1)) { c -= 1 }
        }
        return Point(row: p.row, col: c)
    }

    func selectedText() -> String? {
        guard let (a, b) = normalizedSelection() else { return nil }
        var out = ""
        for r in a.row...b.row {
            guard let line = terminal.line(abs: r) else { continue }
            let from = r == a.row ? a.col : 0
            let to = r == b.row ? b.col + 1 : line.cells.count
            out += line.text(from: from, to: to, trim: true)
            if r != b.row && !line.wrapped { out += "\n" }
        }
        return out
    }

    private func absPoint(for event: NSEvent) -> Point {
        let p = convert(event.locationInWindow, from: nil)
        let (col, row) = cellAt(p)
        var c = col
        // Clicking in the right half of a cell selects up to and including it.
        let x = (p.x - inset.width) / cellW
        if x - CGFloat(col) > 0.5 && selMode == .char { c = col + 1 }
        return Point(row: terminal.topAbsRow - scrollOffset + row, col: min(c, terminal.cols))
    }

    // MARK: - Mouse

    private var mouseReporting: Bool { terminal.mouseMode != .none }

    private func sendMouse(button: Int, col: Int, row: Int, press: Bool, event: NSEvent, motion: Bool = false) {
        var b = button
        let mods = event.modifierFlags
        if mods.contains(.shift) { b |= 4 }
        if mods.contains(.option) { b |= 8 }
        if mods.contains(.control) { b |= 16 }
        if motion { b |= 32 }
        if terminal.mouseSGR {
            session.send("\u{1b}[<\(b);\(col + 1);\(row + 1)\(press ? "M" : "m")")
        } else {
            let code = press ? b : (3 | (b & ~3))
            guard col < 223, row < 223 else { return }
            session.send([0x1b, 0x5b, 0x4d, UInt8(32 + code), UInt8(33 + col), UInt8(33 + row)])
        }
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let p = convert(event.locationInWindow, from: nil)
        if mouseReporting && !event.modifierFlags.contains(.shift) {
            let (c, r) = cellAt(p)
            mouseReportingDrag = true
            lastMouseCell = (c, r)
            sendMouse(button: 0, col: c, row: r, press: true, event: event)
            return
        }
        if event.modifierFlags.contains(.command), openLink(at: p) { return }
        switch event.clickCount {
        case 2: selMode = .word
        case 3...: selMode = .line
        default: selMode = .char
        }
        if event.modifierFlags.contains(.shift), selAnchor != nil {
            selHead = absPoint(for: event)
        } else {
            let pt = absPoint(for: event)
            selAnchor = pt
            selHead = pt
            selAnchorEnd = selMode == .char ? nil : pt
        }
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if mouseReportingDrag {
            let (c, r) = cellAt(p)
            if terminal.mouseMode == .buttonEvent || terminal.mouseMode == .anyEvent, lastMouseCell.map({ $0 != (c, r) }) ?? true {
                lastMouseCell = (c, r)
                sendMouse(button: 0, col: c, row: r, press: true, event: event, motion: true)
            }
            return
        }
        // Auto-scroll when dragging past the edges.
        if p.y < 0 { scroll(to: scrollOffset + 1) } else if p.y > bounds.height { scroll(to: scrollOffset - 1) }
        selHead = absPoint(for: event)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        if mouseReportingDrag {
            mouseReportingDrag = false
            let (c, r) = cellAt(convert(event.locationInWindow, from: nil))
            sendMouse(button: 0, col: c, row: r, press: false, event: event)
            return
        }
        if normalizedSelection() == nil { selAnchor = nil; selHead = nil; needsDisplay = true }
    }

    override func rightMouseDown(with event: NSEvent) {
        if mouseReporting && !event.modifierFlags.contains(.shift) {
            let (c, r) = cellAt(convert(event.locationInWindow, from: nil))
            sendMouse(button: 2, col: c, row: r, press: true, event: event)
            return
        }
        super.rightMouseDown(with: event)
    }

    override func rightMouseUp(with event: NSEvent) {
        if mouseReporting && !event.modifierFlags.contains(.shift) {
            let (c, r) = cellAt(convert(event.locationInWindow, from: nil))
            sendMouse(button: 2, col: c, row: r, press: false, event: event)
        }
    }

    override func otherMouseDown(with event: NSEvent) {
        let (c, r) = cellAt(convert(event.locationInWindow, from: nil))
        if mouseReporting { sendMouse(button: 1, col: c, row: r, press: true, event: event) }
    }

    override func otherMouseUp(with event: NSEvent) {
        let (c, r) = cellAt(convert(event.locationInWindow, from: nil))
        if mouseReporting { sendMouse(button: 1, col: c, row: r, press: false, event: event) }
    }

    override func mouseMoved(with event: NSEvent) {
        guard terminal.mouseMode == .anyEvent else { return }
        let (c, r) = cellAt(convert(event.locationInWindow, from: nil))
        guard lastMouseCell.map({ $0 != (c, r) }) ?? true else { return }
        lastMouseCell = (c, r)
        sendMouse(button: 3, col: c, row: r, press: true, event: event, motion: true)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect, .cursorUpdate], owner: self))
    }

    override func cursorUpdate(with event: NSEvent) { NSCursor.iBeam.set() }

    override func menu(for event: NSEvent) -> NSMenu? {
        let m = NSMenu()
        m.addItem(withTitle: "Copy", action: #selector(copy(_:)), keyEquivalent: "")
        m.addItem(withTitle: "Paste", action: #selector(paste(_:)), keyEquivalent: "")
        m.addItem(.separator())
        m.addItem(withTitle: "Clear", action: #selector(clearBuffer(_:)), keyEquivalent: "")
        return m
    }

    /// Opens an OSC 8 hyperlink or a plain URL under the point. Returns true if one was opened.
    private func openLink(at p: NSPoint) -> Bool {
        let (col, row) = cellAt(p)
        guard let line = terminal.displayLine(row, scrollOffset: scrollOffset) else { return false }
        let cell = line.cells[col]
        var url: URL?
        if cell.link != 0, Int(cell.link) < terminal.hyperlinks.count { url = URL(string: terminal.hyperlinks[Int(cell.link)]) }
        if url == nil {
            let text = line.text(trim: false)
            if let det = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) {
                for m in det.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                    if let r = Range(m.range, in: text) {
                        let start = text.distance(from: text.startIndex, to: r.lowerBound)
                        let end = text.distance(from: text.startIndex, to: r.upperBound)
                        if col >= start && col < end { url = m.url }
                    }
                }
            }
        }
        guard let url, ["http", "https", "file", "mailto"].contains(url.scheme?.lowercased() ?? "") else { return false }
        NSWorkspace.shared.open(url)
        return true
    }

    // MARK: - Drag and drop (paths are pasted, shell-escaped)

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { .copy }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let pb = sender.draggingPasteboard
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            pasteString(urls.map { TerminalView.shellEscape($0.path) }.joined(separator: " ") + " ")
            return true
        }
        if let s = pb.string(forType: .string) { pasteString(s); return true }
        return false
    }

    static func shellEscape(_ s: String) -> String {
        let safe = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_./~+,:@%")
        if s.unicodeScalars.allSatisfy({ safe.contains($0) }) { return s }
        return "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
