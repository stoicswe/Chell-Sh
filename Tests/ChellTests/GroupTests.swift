import Testing
import Foundation
@testable import Chell

@MainActor @Test func manualGroupsShowWithOneTabAndWithoutAI() {
    let s = AppSettings.shared
    let savedAI = s.aiTabOrganization
    defer { s.aiTabOrganization = savedAI }

    let m = WindowModel()
    let a = TerminalSession(cwd: "/tmp"), b = TerminalSession(cwd: "/tmp"), c = TerminalSession(cwd: "/tmp")
    a.group = "Work"; a.manualGroup = true          // a user group of one
    b.group = "auto"; c.group = "auto"              // an automatic group of two
    m.tabs = [a, b, c]

    s.aiTabOrganization = true
    #expect(m.clusters.map(\.name) == ["Work", "auto"])
    #expect(m.groupNames == ["Work", "auto"])

    s.aiTabOrganization = false
    // Automatic groups hide with AI off; the user's own group stays.
    #expect(m.clusters.map(\.name) == ["Work", nil, nil])
    #expect(m.groupNames == ["Work"])
}

@Test func manualGroupFlagRoundTripsAndOldSessionsLoad() throws {
    let legacy = try JSONDecoder().decode(SavedTab.self, from: Data(#"{"cwd":"/tmp","ungrouped":false,"recentCommands":[]}"#.utf8))
    #expect(legacy.manualGroup == nil)
    var t = legacy; t.group = "Work"; t.manualGroup = true
    let back = try JSONDecoder().decode(SavedTab.self, from: JSONEncoder().encode(t))
    #expect(back.manualGroup == true && back.group == "Work")
}
