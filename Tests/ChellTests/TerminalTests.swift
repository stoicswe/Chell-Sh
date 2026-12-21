import Testing
@testable import Chell

private final class Recorder: TerminalDelegate {
    var sent: [String] = []
    var title = ""
    var cwd = ""
    var commands: [String] = []
    var statuses: [Int32] = []
    func terminal(_ t: Terminal, send data: [UInt8]) { sent.append(String(decoding: data, as: UTF8.self)) }
    func terminalTitleChanged(_ t: Terminal, title: String) { self.title = title }
    func terminalBell(_ t: Terminal) {}
    func terminal(_ t: Terminal, cwdChanged path: String) { cwd = path }
    func terminal(_ t: Terminal, setClipboard text: String) {}
    func terminal(_ t: Terminal, commandStarted command: String) { commands.append(command) }
    func terminal(_ t: Terminal, commandFinished status: Int32) { statuses.append(status) }
    func terminalPromptShown(_ t: Terminal) {}
}

private func make(_ cols: Int = 20, _ rows: Int = 5) -> (Terminal, Recorder) {
    let t = Terminal(cols: cols, rows: rows, scrollbackLines: 100)
    let r = Recorder()
    t.delegate = r
    return (t, r)
}

private func row(_ t: Terminal, _ y: Int) -> String { t.screen.lines[y].text() }

@Test func printsAndWraps() {
    let (t, _) = make(5, 3)
    t.feed("hello world")
    #expect(row(t, 0) == "hello")
    #expect(row(t, 1) == " worl")
    #expect(row(t, 2) == "d")
    #expect(t.screen.lines[0].wrapped)
    #expect(t.cursorX == 1 && t.cursorY == 2)
}

@Test func scrollsIntoScrollback() {
    let (t, _) = make(10, 3)
    t.feed("1\r\n2\r\n3\r\n4\r\n5")
    #expect(t.scrollbackCount == 2)
    #expect(row(t, 0) == "3")
    #expect(row(t, 2) == "5")
    #expect(t.line(abs: 0)?.text() == "1")
}

@Test func cursorMovementAndErase() {
    let (t, _) = make(10, 4)
    t.feed("abcdefghij\u{1b}[1;4H\u{1b}[K")
    #expect(row(t, 0) == "abc")
    t.feed("\u{1b}[2;1HXYZ\u{1b}[2;2H\u{1b}[P")
    #expect(row(t, 1) == "XZ")
    t.feed("\u{1b}[2;1H\u{1b}[2@")
    #expect(row(t, 1) == "  XZ")
    t.feed("\u{1b}[2J")
    #expect((0..<4).allSatisfy { row(t, $0).isEmpty })
}

@Test func sgrColorsIncludingColonForms() {
    let (t, _) = make()
    t.feed("\u{1b}[1;31mA\u{1b}[38;5;200mB\u{1b}[38;2;1;2;3mC\u{1b}[38:2::4:5:6mD\u{1b}[4:3mE\u{1b}[0mF")
    let c = t.screen.lines[0].cells
    #expect(c[0].fg == .palette(1) && c[0].flags.contains(.bold))
    #expect(c[1].fg == .palette(200))
    #expect(c[2].fg == .rgb(1, 2, 3))
    #expect(c[3].fg == .rgb(4, 5, 6))
    #expect(c[4].flags.contains(.curlyUL))
    #expect(c[5].fg == .default && c[5].flags.isEmpty)
}

@Test func wideAndCombiningCharacters() {
    let (t, _) = make(10, 2)
    t.feed("a漢b")
    let c = t.screen.lines[0].cells
    #expect(c[1].flags.contains(.wide) && c[2].flags.contains(.wideTail))
    #expect(t.cursorX == 4)
    t.feed("\r\ne\u{301}x")
    #expect(t.screen.lines[1].grapheme(at: 0) == "e\u{301}")
    #expect(t.screen.lines[1].text() == "e\u{301}x")
}

@Test func utf8SplitAcrossFeeds() {
    let (t, _) = make()
    let bytes = Array("é漢".utf8)
    t.feed(Array(bytes[0..<1])); t.feed(Array(bytes[1..<3])); t.feed(Array(bytes[3...]))
    #expect(row(t, 0) == "é漢")
}

@Test func alternateScreenPreservesPrimary() {
    let (t, _) = make(10, 3)
    t.feed("main")
    t.feed("\u{1b}[?1049h")
    #expect(t.isAlternate)
    t.feed("\u{1b}[Halt")
    #expect(row(t, 0) == "alt")
    t.feed("\u{1b}[?1049l")
    #expect(!t.isAlternate)
    #expect(row(t, 0) == "main")
    #expect(t.cursorX == 4)
}

@Test func scrollRegion() {
    let (t, _) = make(10, 5)
    t.feed("A\r\nB\r\nC\r\nD\r\nE")
    t.feed("\u{1b}[2;4r\u{1b}[4;1H\n")
    #expect(row(t, 0) == "A")
    #expect(row(t, 1) == "C")
    #expect(row(t, 2) == "D")
    #expect(row(t, 3) == "")
    #expect(row(t, 4) == "E")
    #expect(t.scrollbackCount == 0)
}

@Test func deviceReports() {
    let (t, r) = make(10, 5)
    t.feed("\u{1b}[3;4H\u{1b}[6n\u{1b}[c\u{1b}[?2026$p")
    #expect(r.sent == ["\u{1b}[3;4R", "\u{1b}[?62;4;22c", "\u{1b}[?2026;2$y"])
}

@Test func oscTitleCwdAndShellMarks() {
    let (t, r) = make()
    t.feed("\u{1b}]2;my title\u{07}")
    t.feed("\u{1b}]7;file://host/Users/me/My%20Dir\u{1b}\\")
    t.feed("\u{1b}]133;A\u{07}$ \u{1b}]1337;ChellCommand=git status\u{07}\u{1b}]133;D;1\u{07}")
    #expect(r.title == "my title")
    #expect(r.cwd == "/Users/me/My Dir")
    #expect(r.commands == ["git status"])
    #expect(r.statuses == [1])
    #expect(t.screen.lines[0].prompt == .finished(1))
}

@Test func decSpecialGraphics() {
    let (t, _) = make()
    t.feed("\u{1b}(0lqk\u{1b}(B")
    #expect(row(t, 0) == "┌─┐")
}

@Test func sixelImageIsPlaced() {
    let (t, _) = make(20, 10)
    t.cellPixelWidth = 10; t.cellPixelHeight = 20
    // 12x12 red square: two sixel bands.
    t.feed("\u{1b}Pq#0;2;100;0;0#0!12~-#0!12~\u{1b}\\")
    let imgs = t.images(forDisplayRows: 10, scrollOffset: 0)
    #expect(imgs.count == 1)
    #expect(imgs.first?.image.width == 12 && imgs.first?.image.height == 12)
    #expect(imgs.first?.cols == 2 && imgs.first?.rows == 1)
}

@Test func kittyImageQueryAndPlacement() {
    let (t, r) = make(20, 10)
    t.cellPixelWidth = 10; t.cellPixelHeight = 20
    // 2x1 RGB image
    let payload = [UInt8]([255, 0, 0, 0, 255, 0])
    let b64 = Data(payload).base64EncodedString()
    t.feed("\u{1b}_Gi=7,a=T,f=24,s=2,v=1;\(b64)\u{1b}\\")
    #expect(r.sent.last == "\u{1b}_Gi=7;OK\u{1b}\\")
    #expect(t.images(forDisplayRows: 10, scrollOffset: 0).count == 1)
}

@Test func resizeReflowsWrappedLines() {
    let (t, _) = make(10, 4)
    t.feed("0123456789abcde")   // wraps after 10
    t.resize(cols: 20, rows: 4)
    #expect(row(t, 0) == "0123456789abcde")
    #expect(t.cursorX == 15 && t.cursorY == 0)
    t.resize(cols: 5, rows: 4)
    #expect(row(t, 0) == "01234")
    #expect(row(t, 2) == "abcde")
}

@Test func boxDrawingTableCoversCommonGlyphs() {
    for c: UInt32 in [0x2500, 0x2502, 0x250C, 0x2510, 0x2514, 0x2518, 0x251C, 0x2524, 0x252C, 0x2534, 0x253C,
                      0x2550, 0x2551, 0x2554, 0x255D, 0x256D, 0x2570, 0x2580, 0x2588, 0x2591, 0x259F] {
        #expect(BoxDrawing.handles(c), "U+\(String(c, radix: 16))")
    }
}

import Foundation
