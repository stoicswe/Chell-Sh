import Testing
import AppKit
@testable import Chell

/// Runs real window controllers (never shown) with shells. Only run with HOME pointing at an
/// empty folder: see the CHELL_TEST_FAKE_HOME guard.
@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["CHELL_TEST_FAKE_HOME"] == "1"))
func draggingTabsReordersGroupsAndMovesBetweenWindows() throws {
    _ = NSApplication.shared
    let a = TerminalWindowController(cwd: "/tmp")
    a.newTab(); a.newTab()
    let b = TerminalWindowController(cwd: "/tmp")
    defer { a.window?.close(); b.window?.close() }

    let (a0, a1, a2) = (a.model.tabs[0], a.model.tabs[1], a.model.tabs[2])
    // Reorder rightwards: a0 dropped on a2 lands after it.
    a.model.onDropTab(a0.id, a2)
    #expect(a.model.tabs.map(\.id) == [a1.id, a2.id, a0.id])
    // Leftwards: a0 dropped on a1 lands before it.
    a.model.onDropTab(a0.id, a1)
    #expect(a.model.tabs.map(\.id) == [a0.id, a1.id, a2.id])

    // Dropping on a group header joins the group as the user's own.
    a2.group = "Work"; a2.manualGroup = true
    a.model.onDropOnGroup(a0.id, "Work")
    #expect(a0.group == "Work" && a0.manualGroup)
    #expect(a.model.tabs.map(\.id) == [a1.id, a2.id, a0.id])   // moved to the end of the group
    // Dropping on an ungrouped tab leaves the group.
    a.model.onDropTab(a0.id, a1)
    #expect(a0.group == nil && a0.ungrouped)

    // Across windows: a1 dropped on b's tab moves there with the same session.
    let b0 = b.model.tabs[0]
    let pid = a1.process.map { ObjectIdentifier($0) }
    b.model.onDropTab(a1.id, b0)
    #expect(a.model.tabs.count == 2)
    #expect(b.model.tabs.map(\.id) == [b0.id, a1.id])
    #expect(a1.process.map { ObjectIdentifier($0) } == pid)   // shell kept, not restarted
    #expect(a1.view.superview === b.root.terminalContainer)
    #expect(b.model.selectedID == a1.id)

    // A window adopting a detached tab.
    a.detach(a2)
    let c = TerminalWindowController(adopting: a2)
    defer { c.window?.close() }
    #expect(c.model.tabs.map(\.id) == [a2.id])
    #expect(a.model.tabs.map(\.id) == [a0.id])
}
