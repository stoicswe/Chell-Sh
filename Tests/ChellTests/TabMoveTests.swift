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

/// Clicks on the real tab bar must select even when the pointer wobbles a point or two, and
/// each tab's screen position must resolve to that tab as a drop target.
@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["CHELL_TEST_FAKE_HOME"] == "1"))
func tabBarClicksSurviveWobbleAndDropTargetsResolve() async throws {
    _ = NSApplication.shared
    let saved = AppSettings.shared.tabLayout
    AppSettings.shared.tabLayout = .horizontal
    defer { AppSettings.shared.tabLayout = saved }

    let c = TerminalWindowController(cwd: "/tmp")
    c.newTab(); c.newTab()
    defer { c.window?.close() }
    let w = try #require(c.window)
    w.setFrameOrigin(NSPoint(x: -6000, y: -6000))   // off-screen: nothing appears for the user
    w.orderFront(nil)
    c.root.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(600))

    let frames = (c.model.tabFrames[.bar] ?? [:]).compactMapValues(\.values.first)
    #expect(frames.count == 3)
    let host = c.root.tabBar
    func screen(_ p: CGPoint) -> NSPoint { w.convertPoint(toScreen: host.convert(p, to: nil)) }

    for tab in c.model.tabs {
        let f = try #require(frames[tab.id])
        #expect(c.dropTarget(atScreenPoint: screen(CGPoint(x: f.midX, y: f.midY))) == .tab(tab.id))
    }
    let rightmost = frames.values.map(\.maxX).max() ?? 0
    #expect(c.dropTarget(atScreenPoint: screen(CGPoint(x: rightmost + 40, y: 12))) == .bar)
    #expect(c.dropTarget(atScreenPoint: NSPoint(x: w.frame.midX, y: w.frame.minY + 20)) == nil)  // over the terminal

    // Click each tab with 0, 1 and 2 points of wobble.
    var misses: [String] = []
    for tab in c.model.tabs.reversed() {
        for wobble in [0.0, 1, 2] {
            c.selectTab(at: tab === c.model.tabs[0] ? 1 : 0)
            let f = try #require(c.model.frame(of: tab.id, in: .bar))
            let p = host.convert(CGPoint(x: f.midX, y: f.midY), to: nil)
            func send(_ t: NSEvent.EventType, _ dx: Double) {
                w.sendEvent(NSEvent.mouseEvent(with: t, location: NSPoint(x: p.x + dx, y: p.y), modifierFlags: [],
                                               timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber,
                                               context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!)
            }
            send(.leftMouseDown, 0)
            if wobble > 0 { send(.leftMouseDragged, wobble) }
            send(.leftMouseUp, wobble)
            try await Task.sleep(for: .milliseconds(250))
            if c.model.selectedID != tab.id { misses.append("tab \(tab.number) wobble \(Int(wobble))") }
        }
    }
    #expect(misses.isEmpty, "\(misses)")

    // "+" sits right after the last tab: clicking just past it opens a tab.
    func click(_ p: CGPoint) async throws {
        let wp = host.convert(p, to: nil)
        for t in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            w.sendEvent(NSEvent.mouseEvent(with: t, location: wp, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                           windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!)
        }
        try await Task.sleep(for: .milliseconds(400))
    }
    func lastTabFrame() throws -> CGRect {
        try #require(c.model.tabs.compactMap { c.model.frame(of: $0.id, in: .bar) }.max { $0.maxX < $1.maxX })
    }
    var last = try lastTabFrame()
    try await click(CGPoint(x: last.maxX + 8 + 12, y: last.midY))
    #expect(c.model.tabs.count == 4)

    // With more tabs than fit, "+" stays inside the bar: just left of the bar's right padding.
    for _ in 0..<14 { c.newTab() }
    try await Task.sleep(for: .milliseconds(800))
    let before = c.model.tabs.count
    try await click(CGPoint(x: host.bounds.width - 10 - 12, y: host.bounds.height / 2 + 1))
    #expect(c.model.tabs.count == before + 1)
    last = try lastTabFrame()
    _ = last
}
