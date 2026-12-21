import Testing
@testable import Chell

@Test func historyRoundTripsColorsAndWraps() {
    let t = Terminal(cols: 10, rows: 4, scrollbackLines: 100)
    t.feed("\u{1b}[1;31mred\u{1b}[0m plain\r\n0123456789abc\r\n\u{1b}[38;2;1;2;3mrgb\u{1b}[0m")
    let saved = t.serializedHistory(maxLines: 100)

    let r = Terminal(cols: 20, rows: 4, scrollbackLines: 100)
    r.feed(saved)
    #expect(r.screen.lines[0].text() == "red plain")
    #expect(r.screen.lines[0].cells[0].fg == .palette(1) && r.screen.lines[0].cells[0].flags.contains(.bold))
    #expect(r.screen.lines[0].cells[4].fg == .default)
    #expect(r.screen.lines[1].text() == "0123456789abc")   // soft wrap re-joined at the wider width
    #expect(r.screen.lines[2].cells[0].fg == .rgb(1, 2, 3))
}

@Test func historyOmitsAlternateScreen() {
    let t = Terminal(cols: 10, rows: 3, scrollbackLines: 100)
    t.feed("shell\u{1b}[?1049h\u{1b}[Hvim stuff")
    #expect(t.serializedHistory(maxLines: 100).contains("shell"))
    #expect(!t.serializedHistory(maxLines: 100).contains("vim"))
}

@Test func releaseTagParsing() {
    #expect(UpdateChecker.buildNumber(fromTag: "v2026.12.21-173738") == 20261221173738)
    #expect(UpdateChecker.buildNumber(fromTag: "v2027.1.5-000102") == 20270105000102)
    #expect(UpdateChecker.buildNumber(fromTag: "v1.0") == nil)
}

@Test func tabColorIsSavedAndOldSessionsStillLoad() throws {
    let old = #"{"cwd":"/tmp","ungrouped":false,"recentCommands":[]}"#
    let legacy = try JSONDecoder().decode(SavedTab.self, from: Data(old.utf8))
    #expect(legacy.colorID == nil)

    var tab = legacy
    tab.colorID = "sakura"
    let back = try JSONDecoder().decode(SavedTab.self, from: JSONEncoder().encode(tab))
    #expect(back.colorID == "sakura")
    #expect(CursorPresets.all.contains { $0.id == back.colorID })
}
import Foundation
