import AppKit
import SwiftUI

/// Root view: glass background, the tab bar on top or the tab sidebar on the left, and the
/// active terminal.
final class WindowRootView: NSView {
    let glass = NSGlassEffectView()
    let tint = NSView()
    let tabBar: NSView
    let sidebar: NSHostingView<VerticalTabsView>
    let terminalContainer = NSView()
    static let trafficLightWidth: CGFloat = 78
    static let sidebarWidth: CGFloat = 232
    private var sidebarHeader: CGFloat = 0

    /// Height of the tab strip: twice the traffic lights' vertical center, so tabs line up with them.
    var tabBarHeight: CGFloat {
        guard let button = window?.standardWindowButton(.closeButton), let sv = button.superview else { return 32 }
        let center = convert(NSPoint(x: 0, y: button.frame.midY), from: sv).y
        return max(30, (center * 2).rounded())
    }

    init(tabBar: NSView, sidebar: NSHostingView<VerticalTabsView>) {
        self.tabBar = tabBar
        self.sidebar = sidebar
        super.init(frame: NSRect(x: 0, y: 0, width: 900, height: 560))
        glass.style = .regular
        glass.cornerRadius = 0
        tint.wantsLayer = true
        addSubview(glass)
        addSubview(tint)
        addSubview(terminalContainer)
        addSubview(tabBar)
        addSubview(sidebar)
        updateTint()
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    func updateTint() {
        let theme = Theme.current(for: effectiveAppearance)
        let opacity = AppSettings.shared.backgroundOpacity
        tint.layer?.backgroundColor = theme.background.nsColor.withAlphaComponent(CGFloat(opacity)).cgColor
        glass.tintColor = theme.background.nsColor.withAlphaComponent(theme.isDark ? 0.25 : 0.15)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateTint()
    }

    override func layout() {
        super.layout()
        glass.frame = bounds
        tint.frame = bounds
        let fullScreen = window?.styleMask.contains(.fullScreen) ?? false
        let barH = fullScreen ? 34 : tabBarHeight
        if AppSettings.shared.tabLayout == .vertical {
            tabBar.isHidden = true
            sidebar.isHidden = false
            let w = WindowRootView.sidebarWidth
            sidebar.frame = NSRect(x: 0, y: 0, width: w, height: bounds.height)
            // The sidebar panel is inset 6pt; its header row holds the traffic lights.
            let header = max(30, barH - 6)
            if header != sidebarHeader {
                sidebarHeader = header
                sidebar.rootView = VerticalTabsView(model: sidebar.rootView.model, headerHeight: header)
            }
            terminalContainer.frame = NSRect(x: w, y: 8, width: max(0, bounds.width - w), height: max(0, bounds.height - 8))
        } else {
            tabBar.isHidden = false
            sidebar.isHidden = true
            let leading = fullScreen ? 8 : WindowRootView.trafficLightWidth
            tabBar.frame = NSRect(x: leading, y: 0, width: bounds.width - leading, height: barH)
            let top = barH + 4
            terminalContainer.frame = NSRect(x: 0, y: top, width: bounds.width, height: max(0, bounds.height - top))
        }
        for v in terminalContainer.subviews { v.frame = terminalContainer.bounds }
    }
}

final class TerminalWindowController: NSWindowController, NSWindowDelegate {
    let model = WindowModel()
    private let organizer = TabOrganizer()
    private var organizeTask: Task<Void, Never>?
    private var organizeAgain = false
    private(set) var root: WindowRootView!
    var onClose: ((TerminalWindowController) -> Void)?

    init(cwd: String? = nil, restoring saved: SavedWindow? = nil, adopting tab: TerminalSession? = nil) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 920, height: 580),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isOpaque = false
        window.backgroundColor = .clear
        window.tabbingMode = .disallowed
        window.minSize = NSSize(width: 420, height: 240)
        window.appearance = AppSettings.shared.appearance
        window.title = "Chell"
        window.isRestorable = false   // Chell restores its own sessions (SessionStore)
        super.init(window: window)
        window.delegate = self

        let host = TabBarHostingView(rootView: TabBarView(model: model))
        host.sizingOptions = []
        host.safeAreaRegions = []   // the bar lives in the title bar; don't inset it below
        let side = NSHostingView(rootView: VerticalTabsView(model: model, headerHeight: 30))
        side.sizingOptions = []
        side.safeAreaRegions = []
        root = WindowRootView(tabBar: host, sidebar: side)
        window.contentView = root

        model.onNewTab = { [weak self] in self?.newTab() }
        model.onSelect = { [weak self] tab in
            guard let self, self.model.tabs.contains(where: { $0 === tab }) else { return }   // not one just dragged away
            self.select(tab)
        }
        model.onClose = { [weak self] in self?.closeTab($0) }
        model.onRename = { [weak self] in self?.rename($0) }
        model.onOrganize = { [weak self] in self?.organizeNow(force: true) }
        model.onUngroup = { [weak self] tab in
            tab.ungrouped = true
            tab.manualGroup = false
            tab.group = nil
            self?.regroupOrder()
        }
        model.onNewGroup = { [weak self] tab in
            self?.promptForGroupName(title: "New Group", button: "Create", initial: "") { name in
                self?.assign(tab, to: name)
            }
        }
        model.onMoveToGroup = { [weak self] tab, name in self?.assign(tab, to: name) }
        model.onRenameGroup = { [weak self] old in
            self?.promptForGroupName(title: "Rename Group", button: "Rename", initial: old) { name in
                guard let self else { return }
                for t in self.model.tabs where t.group == old { t.group = name; t.manualGroup = true; t.ungrouped = false }
                if self.model.collapsedGroups.remove(old) != nil { self.model.collapsedGroups.insert(name) }
                self.regroupOrder()
            }
        }
        model.onDissolveGroup = { [weak self] name in
            guard let self else { return }
            for t in self.model.tabs where t.group == name { t.group = nil; t.manualGroup = false; t.ungrouped = true }
            self.model.collapsedGroups.remove(name)
            self.regroupOrder()
        }
        model.onNewTabInGroup = { [weak self] name in
            guard let self else { return }
            let anchor = self.model.tabs.last { $0.group == name }
            if let anchor { self.select(anchor) }
            self.newTab()
            if let s = self.selectedSession {
                s.group = name
                s.manualGroup = anchor?.manualGroup ?? true
                self.regroupOrder()
            }
        }

        NotificationCenter.default.addObserver(self, selector: #selector(settingsChanged), name: AppSettings.didChange, object: nil)
        if let saved, !saved.tabs.isEmpty {
            let frame = NSRectFromString(saved.frame)
            if frame.width >= window.minSize.width, NSScreen.screens.contains(where: { $0.visibleFrame.intersects(frame) }) {
                window.setFrame(frame, display: false)
            } else {
                window.center()
            }
            for tab in saved.tabs { newTab(cwd: tab.cwd, restoring: tab, organize: false) }
            selectTab(at: min(max(0, saved.selectedIndex), model.tabs.count - 1))
        } else if let tab {
            adopt(tab, at: nil)
            window.center()
        } else {
            newTab(cwd: cwd)
            window.center()
        }
        TerminalWindowController.all.append(WeakController(value: self))
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc private func settingsChanged() {
        window?.appearance = AppSettings.shared.appearance
        root.updateTint()
        root.needsLayout = true
        scheduleOrganize()
    }

    // MARK: - Tabs

    var selectedSession: TerminalSession? { model.selected }

    func newTab(cwd: String? = nil, restoring saved: SavedTab? = nil, organize: Bool = true) {
        let dir = cwd ?? selectedSession?.cwd
        let s = TerminalSession(cwd: dir)
        s.onExit = { [weak self] session in self?.removeTab(session) }
        s.onMetadataChange = { [weak self] _ in self?.scheduleOrganize() }
        root.layoutSubtreeIfNeeded()   // size the grid before the shell (or restored text) arrives
        if let saved {
            s.restore(from: saved)
            model.tabs.append(s)
        } else if let cur = selectedSession, let i = model.tabs.firstIndex(where: { $0 === cur }) {
            // Insert next to the current tab so related work stays together.
            s.group = cur.group
            s.manualGroup = cur.manualGroup
            model.tabs.insert(s, at: i + 1)
        } else {
            model.tabs.append(s)
        }
        s.view.frame = root.terminalContainer.bounds
        s.view.autoresizingMask = [.width, .height]
        root.terminalContainer.addSubview(s.view)
        select(s)
        s.start()
        if organize { scheduleOrganize() }
    }

    func select(_ s: TerminalSession) {
        model.selectedID = s.id
        if let g = s.group { model.collapsedGroups.remove(g) }
        s.hasBell = false
        for t in model.tabs {
            t.view.isHidden = t !== s
            t.view.isActiveTab = t === s
        }
        window?.makeFirstResponder(s.view)
        window?.title = s.displayTitle
        SecureInputController.shared.refresh()
    }

    func selectTab(at index: Int) {
        guard index >= 0, index < model.tabs.count else { return }
        select(model.tabs[index])
    }

    func selectRelative(_ delta: Int) {
        guard let cur = selectedSession, let i = model.tabs.firstIndex(where: { $0 === cur }), !model.tabs.isEmpty else { return }
        selectTab(at: (i + delta + model.tabs.count) % model.tabs.count)
    }

    func closeTab(_ s: TerminalSession) {
        if s.hasRunningChild, !confirmClose(message: "Close this tab?",
                                            info: "“\(s.foregroundProcess ?? "A process")” is still running in this tab.") { return }
        s.close()
        removeTab(s)
    }

    func closeSelectedTab() {
        if let s = selectedSession { closeTab(s) }
    }

    private func removeTab(_ s: TerminalSession) {
        guard let i = model.tabs.firstIndex(where: { $0 === s }) else { return }
        let wasSelected = model.selectedID == s.id
        model.tabs.remove(at: i)
        s.view.removeFromSuperview()
        if model.tabs.isEmpty {
            window?.close()
            return
        }
        if wasSelected { select(model.tabs[min(i, model.tabs.count - 1)]) }
        scheduleOrganize()
    }

    private func rename(_ s: TerminalSession) {
        let alert = NSAlert()
        alert.messageText = "Rename Tab"
        alert.informativeText = "Leave empty to let Chell name it automatically."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        field.stringValue = s.userName ?? s.displayTitle
        alert.accessoryView = field
        alert.addButton(withTitle: "Rename")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        guard let window else { return }
        alert.beginSheetModal(for: window) { resp in
            guard resp == .alertFirstButtonReturn else { return }
            let v = field.stringValue.trimmingCharacters(in: .whitespaces)
            s.userName = v.isEmpty ? nil : v
        }
    }

    private func confirmClose(message: String, info: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = message
        alert.informativeText = info
        alert.addButton(withTitle: "Close")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }

    // MARK: - Organizing

    func scheduleOrganize() {
        guard AppSettings.shared.aiTabOrganization else {
            for t in model.tabs where !t.manualGroup { t.aiName = nil; t.group = nil }
            return
        }
        organizeTask?.cancel()
        organizeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            self?.organizeNow(force: false)
        }
    }

    func organizeNow(force: Bool) {
        guard AppSettings.shared.aiTabOrganization else { return }
        // Something changed while the model was busy: look again when it is done.
        if organizer.isBusy { organizeAgain = true; return }
        let tabs = model.tabs
        let snapshots = tabs.map { t in
            let fg = t.foregroundProcess
            let shellName = (ShellIntegration.userShell as NSString).lastPathComponent
            return TabSnapshot(number: t.number, directory: t.cwd.replacingOccurrences(of: NSHomeDirectory(), with: "~"),
                               gitRepository: TabOrganizer.gitRepository(for: t.cwd),
                               process: (fg == nil || fg == shellName || fg == "login") ? nil : fg,
                               lastSuccessfulCommand: t.lastSuccessfulCommand,
                               recentCommands: t.recentCommands)
        }
        model.engineLabel = organizer.engine == .appleIntelligence ? "Apple Intelligence" : "project detection"
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.model.isOrganizing = self.organizer.engine == .appleIntelligence
            let result = await self.organizer.organize(snapshots, force: force)
            self.model.isOrganizing = false
            if self.organizeAgain { self.organizeAgain = false; self.scheduleOrganize() }
            // Don't move tabs around under a drag.
            while self.model.draggingID != nil { try? await Task.sleep(for: .milliseconds(200)) }
            guard let result, AppSettings.shared.aiTabOrganization else { return }
            self.apply(result)
        }
    }

    private func apply(_ assignments: [TabAssignment]) {
        for a in assignments {
            guard let t = model.tabs.first(where: { $0.number == a.number }) else { continue }
            t.aiName = a.name
            guard !t.manualGroup else { continue }   // the user's own grouping wins
            t.group = t.ungrouped || a.group.isEmpty ? nil : a.group
        }
        regroupOrder()
        if let s = selectedSession { window?.title = s.displayTitle }
    }

    // MARK: - Moving tabs

    /// Takes a tab from another window, keeping its shell running.
    func adopt(_ s: TerminalSession, at index: Int?) {
        s.onExit = { [weak self] session in self?.removeTab(session) }
        s.onMetadataChange = { [weak self] _ in self?.scheduleOrganize() }
        root.layoutSubtreeIfNeeded()
        model.tabs.insert(s, at: min(index ?? model.tabs.count, model.tabs.count))
        s.view.frame = root.terminalContainer.bounds
        s.view.autoresizingMask = [.width, .height]
        root.terminalContainer.addSubview(s.view)
        select(s)
        scheduleOrganize()
    }

    /// Removes a tab without ending its shell, so another window can adopt it. Closes this
    /// window if it was the last tab.
    func detach(_ s: TerminalSession) { removeTab(s) }

    /// Puts a dragged tab, from this or another window, where the gap is.
    func drop(_ id: UUID, in gap: TabGap) {
        guard let (source, s) = TerminalWindowController.owner(of: id) else { return }
        // A tab alone in its group brings the group along.
        let bringsGroup = !source.model.tabs.contains { $0 !== s && $0.group == s.group }
        if source === self {
            model.tabs.removeAll { $0 === s }
            model.tabs.insert(s, at: min(gap.index, model.tabs.count))
        } else {
            source.detach(s)
            adopt(s, at: gap.index)
        }
        if let g = gap.group {
            if s.group != g { s.group = g; s.manualGroup = true; s.ungrouped = false }
        } else if s.group != nil, !bringsGroup {
            s.group = nil; s.manualGroup = false; s.ungrouped = true
        }
        regroupOrder()
        select(s)
    }

    /// Where a tab sits on screen in one of the tab strips.
    func screenFrame(of id: UUID, in zone: TabZone) -> NSRect? {
        guard let window, let f = model.frame(of: id, in: zone) else { return nil }
        let host: NSView = zone == .sidebar ? root.sidebar : root.tabBar
        return window.convertToScreen(host.convert(f, to: nil))
    }

    /// The tab strip that is showing, and a screen point in its coordinates (top-left origin).
    private var strip: NSView { AppSettings.shared.tabLayout == .vertical ? root.sidebar : root.tabBar }
    func stripPoint(fromScreen p: NSPoint) -> CGPoint {
        // NSHostingView is flipped, matching SwiftUI's top-left coordinates.
        strip.convert(window?.convertPoint(fromScreen: p) ?? p, from: nil)
    }

    /// Where a dragged tab would land for a screen point; nil if it isn't over the tab strip.
    func gap(atScreenPoint p: NSPoint, dragging id: UUID, size: CGSize) -> TabGap? {
        let vertical = AppSettings.shared.tabLayout == .vertical
        let local = stripPoint(fromScreen: p)
        // A little slack below the bar, so the tab doesn't jump out while sliding along it.
        guard !strip.isHidden, strip.bounds.insetBy(dx: 0, dy: vertical ? 0 : -8).contains(local) else { return nil }
        return model.gap(at: vertical ? local.y : local.x, in: vertical ? .sidebar : .bar, dragging: id, size: size)
    }

    /// Every open window controller, for moving tabs between windows.
    nonisolated(unsafe) static var all: [WeakController] = []
    struct WeakController { weak var value: TerminalWindowController? }

    static func owner(of id: UUID) -> (TerminalWindowController, TerminalSession)? {
        for c in all.compactMap(\.value) {
            if let t = c.model.tabs.first(where: { $0.id == id }) { return (c, t) }
        }
        return nil
    }

    // MARK: - Groups

    private func assign(_ tab: TerminalSession, to name: String) {
        // Join at the end of the group, rather than pulling the group to the tab.
        if tab.group != name, let i = model.tabs.firstIndex(where: { $0 === tab }) {
            model.tabs.remove(at: i)
            let last = model.tabs.lastIndex { $0.group == name }
            model.tabs.insert(tab, at: last.map { $0 + 1 } ?? model.tabs.count)
        }
        tab.group = name
        tab.manualGroup = true
        tab.ungrouped = false
        model.collapsedGroups.remove(name)
        regroupOrder()
    }

    private func promptForGroupName(title: String, button: String, initial: String, _ done: @escaping (String) -> Void) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = "Tabs in a group you make stay together; automatic organizing won't move them."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        field.stringValue = initial
        field.placeholderString = "Group name"
        alert.accessoryView = field
        alert.addButton(withTitle: button)
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        guard let window else { return }
        alert.beginSheetModal(for: window) { resp in
            guard resp == .alertFirstButtonReturn else { return }
            let v = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if !v.isEmpty { done(String(v.prefix(40))) }
        }
    }

    /// Keeps tabs of a group next to each other, in order of first appearance.
    private func regroupOrder() {
        var order: [String] = []
        for t in model.tabs { let g = t.group ?? "\u{0}\(t.id)"; if !order.contains(g) { order.append(g) } }
        let sorted = model.tabs.sorted { a, b in
            let ga = order.firstIndex(of: a.group ?? "\u{0}\(a.id)")!, gb = order.firstIndex(of: b.group ?? "\u{0}\(b.id)")!
            if ga != gb { return ga < gb }
            return model.tabs.firstIndex(where: { $0 === a })! < model.tabs.firstIndex(where: { $0 === b })!
        }
        if sorted.map(\.id) != model.tabs.map(\.id) { model.tabs = sorted }
        root.needsLayout = true
    }

    // MARK: - NSWindowDelegate

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        let busy = model.tabs.filter(\.hasRunningChild)
        if !busy.isEmpty {
            return confirmClose(message: "Close this window?",
                                info: busy.count == 1 ? "A process is still running in one tab." : "Processes are still running in \(busy.count) tabs.")
        }
        return true
    }

    func windowWillClose(_ notification: Notification) {
        TerminalWindowController.all.removeAll { $0.value == nil || $0.value === self }
        organizeTask?.cancel()
        for t in model.tabs { t.close(); t.view.removeFromSuperview() }
        model.tabs.removeAll()
        onClose?(self)
    }

    func windowDidBecomeKey(_ notification: Notification) {
        if let s = selectedSession { window?.makeFirstResponder(s.view) }
        SecureInputController.shared.refresh()
    }

    func windowDidEnterFullScreen(_ notification: Notification) { root.needsLayout = true }
    func windowDidExitFullScreen(_ notification: Notification) { root.needsLayout = true }
}
