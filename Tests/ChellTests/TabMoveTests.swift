import Testing
import SwiftUI
@testable import Chell

/// One at a time: they share the app's settings and its one drag.
@MainActor @Suite(.serialized) struct TabMoveTests {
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
    func gap(_ index: Int, _ group: String? = nil) -> TabGap { TabGap(index: index, group: group, size: .zero) }
    // Indexes don't count the dragged tab.
    a.drop(a0.id, in: gap(2))
    #expect(a.model.tabs.map(\.id) == [a1.id, a2.id, a0.id])
    a.drop(a0.id, in: gap(0))
    #expect(a.model.tabs.map(\.id) == [a0.id, a1.id, a2.id])

    // Dropping inside a group joins it as the user's own.
    a2.group = "Work"; a2.manualGroup = true
    a.drop(a0.id, in: gap(2, "Work"))
    #expect(a0.group == "Work" && a0.manualGroup)
    #expect(a.model.tabs.map(\.id) == [a1.id, a2.id, a0.id])
    // Dropping outside leaves it.
    a.drop(a0.id, in: gap(0))
    #expect(a0.group == nil && a0.ungrouped)
    #expect(a.model.tabs.map(\.id) == [a0.id, a1.id, a2.id])
    // A tab alone in its group keeps it.
    a.drop(a2.id, in: gap(0))
    #expect(a2.group == "Work")
    a.drop(a2.id, in: gap(2))

    // Across windows: a1 dropped after b's tab moves there with the same session.
    let b0 = b.model.tabs[0]
    let pid = a1.process.map { ObjectIdentifier($0) }
    b.drop(a1.id, in: gap(1))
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

    // Dragging the first tab: left of another tab's middle lands before it, right of it after.
    let ids = c.model.tabs.map(\.id)
    func gap(_ p: NSPoint) -> TabGap? { c.gap(atScreenPoint: p, dragging: ids[0], size: CGSize(width: 64, height: 22)) }
    let second = try #require(frames[ids[1]]), third = try #require(frames[ids[2]])
    #expect(gap(screen(CGPoint(x: second.midX - 5, y: second.midY)))?.index == 0)
    #expect(gap(screen(CGPoint(x: second.midX + 5, y: second.midY)))?.index == 1)
    #expect(gap(screen(CGPoint(x: third.midX + 5, y: third.midY)))?.index == 2)
    #expect(gap(screen(CGPoint(x: third.maxX + 40, y: 12)))?.index == 2)
    #expect(gap(NSPoint(x: w.frame.midX, y: w.frame.minY + 20)) == nil)  // over the terminal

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
    try await Task.sleep(for: .milliseconds(600))

    // The new tab is scrolled fully into view, left of "+", and dropping on "+" means the end.
    let strip = c.model.tabStripFrame
    let newID = try #require(c.model.selectedID)
    last = try #require(c.model.frame(of: newID, in: .bar))
    #expect(last.minX >= strip.minX && last.maxX <= strip.maxX && strip.maxX < host.bounds.width - 10 - 24)
    #expect(gap(screen(CGPoint(x: host.bounds.width - 22, y: last.midY)))?.index == c.model.tabs.count - 1)   // at the end

    // Selecting a tab that is scrolled out of view brings it back.
    c.selectTab(at: 0)
    try await Task.sleep(for: .milliseconds(800))
    let first = try #require(c.model.frame(of: c.model.tabs[0].id, in: .bar))
    #expect(first.minX >= strip.minX && first.maxX <= strip.maxX)
    let label = c.model.groupFrames[.bar]?.values.first?.values.first
    #expect((label ?? first).minX >= strip.minX)
    // Ones in the middle, reached from either side, land clear of the fades.
    var middle = CGRect.zero
    for i in [14, 4] {
        c.selectTab(at: i)
        try await Task.sleep(for: .milliseconds(800))
        middle = try #require(c.model.frame(of: c.model.tabs[i].id, in: .bar))
        #expect(middle.minX >= strip.minX + 30 && middle.maxX <= strip.maxX - 30)
    }

    // A plain mouse wheel scrolls the tabs sideways, and stops at the end.
    func wheel(_ lines: Int32) async throws {
        let cg = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: lines, wheel2: 0, wheel3: 0))
        let event = try #require(NSEvent(cgEvent: cg))
        // Over a tab, a wheel turn goes to the bar itself, not the scroll view.
        let bar = try #require(host as? TabBarHostingView)
        bar.currentEvent = { event }
        defer { bar.currentEvent = { NSApp.currentEvent } }
        #expect(host.hitTest(host.convert(CGPoint(x: strip.midX, y: strip.midY), to: host.superview)) === host)
        host.scrollWheel(with: event)
        try await Task.sleep(for: .milliseconds(500))
    }
    try await wheel(-3)
    let scrolled = try #require(c.model.frame(of: c.model.tabs[4].id, in: .bar))
    #expect(scrolled.minX <= middle.minX - 50)
    try await wheel(-1000)
    last = try lastTabFrame()
    #expect(last.maxX <= strip.maxX && last.maxX > strip.maxX - 20)
}

/// Drags with real mouse events: the tab leaves the strip, a gap opens where it can go back in,
/// and letting go puts it there, back, or in a new window.
@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["CHELL_TEST_FAKE_HOME"] == "1"), arguments: [TabLayout.horizontal, .vertical])
func draggingTakesTheTabOutAndBackIn(layout: TabLayout) async throws {
    _ = NSApplication.shared
    let settings = AppSettings.shared
    let (savedLayout, savedAI) = (settings.tabLayout, settings.aiTabOrganization)
    settings.tabLayout = layout
    settings.aiTabOrganization = false
    let zone: TabZone = layout == .horizontal ? .bar : .sidebar
    let drag = TabDragCoordinator.shared
    var mouse = NSPoint.zero
    var detached: [UUID] = []
    let savedDetach = drag.onDetach
    drag.mouseLocation = { mouse }
    drag.onDetach = { id, _ in detached.append(id) }
    let c = TerminalWindowController(cwd: "/tmp")
    c.newTab(); c.newTab(); c.newTab()
    defer {
        drag.cancel()
        drag.mouseLocation = { NSEvent.mouseLocation }; drag.onDetach = savedDetach
        settings.tabLayout = savedLayout; settings.aiTabOrganization = savedAI
        c.window?.close()
    }
    let w = try #require(c.window)
    w.setFrameOrigin(NSPoint(x: -6000, y: -6000))
    w.orderFront(nil)
    let t = c.model.tabs
    for (i, name) in ["Push Futurism", "Test Mimir", "Edit Chell", "Logs"].enumerated() { t[i].userName = name }
    t[2].group = "Work"; t[2].manualGroup = true
    t[3].group = "Work"; t[3].manualGroup = true
    try await Task.sleep(for: .milliseconds(900))

    func send(_ type: NSEvent.EventType, _ p: NSPoint) async throws {
        mouse = p
        NSApp.sendEvent(try #require(NSEvent.mouseEvent(
            with: type, location: w.convertPoint(fromScreen: p), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
        try await Task.sleep(for: .milliseconds(20))
    }
    let settle = Duration.milliseconds(600)
    func rect(_ s: TerminalSession) throws -> NSRect { try #require(c.screenFrame(of: s.id, in: zone)) }
    /// A point along the strip past (or before, if negative) the middle of a tab.
    func along(_ r: NSRect, _ d: CGFloat) -> NSPoint {
        zone == .bar ? NSPoint(x: r.midX + d, y: r.midY) : NSPoint(x: r.midX, y: r.midY - d)
    }
    func pickUp(_ s: TerminalSession) async throws {
        let r = try rect(s)
        try await send(.leftMouseDown, along(r, 0))
        try await send(.leftMouseDragged, along(r, 6))
        drag.moved()
        #expect(drag.draggingID == s.id)
    }
    func move(_ p: NSPoint) async throws {
        try await send(.leftMouseDragged, p)
        drag.moved()
        try await Task.sleep(for: settle)
    }
    func letGo() async throws {
        try await send(.leftMouseUp, mouse)
        drag.drop()   // in case synthetic events bypass the monitor
        try await Task.sleep(for: settle)
        #expect(drag.preview == nil && drag.draggingID == nil && c.model.draggingID == nil && c.model.dropGap == nil)
    }
    func shown() -> [UUID] { c.model.clusters.flatMap(\.tabs).map(\.id) }

    // Picked up: the whole pill is under the pointer, out of the strip, its place held open.
    let start = try rect(t[0])
    let nextBefore = try rect(t[1])
    try await pickUp(t[0])
    let panel = try #require(drag.preview)
    #expect(panel.isVisible && panel.ignoresMouseEvents)
    let rim: CGFloat = zone == .bar ? 16 : 14
    let lifted = panel.frame.insetBy(dx: rim, dy: rim)
    #expect(abs(lifted.width - start.width) < 1 && abs(lifted.height - start.height) < 1)
    #expect(shown() == [t[1].id, t[2].id, t[3].id])
    #expect(c.model.dropGap?.index == 0)
    try await Task.sleep(for: settle)
    let held = try rect(t[1])
    #expect(abs(held.minX - nextBefore.minX) < 3 && abs(held.minY - nextBefore.minY) < 12)

    // Over the terminal: no gap, the strip closes up.
    try await move(NSPoint(x: w.frame.maxX - 200, y: w.frame.minY + 60))
    #expect(c.model.dropGap == nil)
    let closed = try rect(t[1])
    #expect(zone == .bar ? closed.minX < nextBefore.minX - 40 : closed.minY > nextBefore.minY + 20)
    // Let go there: back where it was.
    try await letGo()
    #expect(c.model.tabs.map(\.id) == t.map(\.id) && t[0].group == nil && detached.isEmpty)

    // Into the group, between its tabs. Holding still there doesn't make the gap flicker.
    try await pickUp(t[0])
    try await move(along(try rect(t[2]), 8))
    for _ in 0..<5 {
        drag.moved()
        #expect(c.model.dropGap?.index == 2 && c.model.dropGap?.group == "Work")
        try await Task.sleep(for: .milliseconds(60))
    }
    try await letGo()
    #expect(c.model.tabs.map(\.id) == [t[1].id, t[2].id, t[0].id, t[3].id] && t[0].group == "Work")

    // Out of the group again, to the front.
    try await pickUp(t[0])
    try await move(along(try rect(t[1]), -8))
    try await letGo()
    #expect(c.model.tabs.map(\.id) == t.map(\.id) && t[0].group == nil)

    // Esc changes nothing.
    try await pickUp(t[0])
    try await move(along(try rect(t[3]), 8))
    drag.cancel()
    #expect(c.model.tabs.map(\.id) == t.map(\.id) && drag.preview == nil)
    try await Task.sleep(for: settle)

    // Let go outside the window: a new window for it.
    try await pickUp(t[0])
    try await move(NSPoint(x: w.frame.minX + 100, y: w.frame.minY - 300))
    #expect(detached.isEmpty)
    try await letGo()
    #expect(detached == [t[0].id])
}
}
