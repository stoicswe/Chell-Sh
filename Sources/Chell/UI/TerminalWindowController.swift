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
    private var root: WindowRootView!
    var onClose: ((TerminalWindowController) -> Void)?

    init(cwd: String? = nil, restoring saved: SavedWindow? = nil) {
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

        let host = NSHostingView(rootView: TabBarView(model: model))
        host.sizingOptions = []
        host.safeAreaRegions = []   // the bar lives in the title bar; don't inset it below
        let side = NSHostingView(rootView: VerticalTabsView(model: model, headerHeight: 30))
        side.sizingOptions = []
        side.safeAreaRegions = []
        root = WindowRootView(tabBar: host, sidebar: side)
        window.contentView = root

        model.onNewTab = { [weak self] in self?.newTab() }
        model.onSelect = { [weak self] in self?.select($0) }
        model.onClose = { [weak self] in self?.closeTab($0) }
        model.onRename = { [weak self] in self?.rename($0) }
        model.onOrganize = { [weak self] in self?.organizeNow(force: true) }
        model.onUngroup = { [weak self] tab in
            tab.ungrouped = true
            tab.group = nil
            self?.root.needsLayout = true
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
        } else {
            newTab(cwd: cwd)
            window.center()
        }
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
            for t in model.tabs { t.aiName = nil; t.group = nil }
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
        let tabs = model.tabs
        let snapshots = tabs.map { t in
            let fg = t.foregroundProcess
            let shellName = (ShellIntegration.userShell as NSString).lastPathComponent
            return TabSnapshot(number: t.number, directory: t.cwd.replacingOccurrences(of: NSHomeDirectory(), with: "~"),
                               gitRepository: TabOrganizer.gitRepository(for: t.cwd),
                               process: (fg == nil || fg == shellName || fg == "login") ? nil : fg,
                               recentCommands: t.recentCommands)
        }
        model.engineLabel = organizer.engine == .appleIntelligence ? "Apple Intelligence" : "project detection"
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.model.isOrganizing = self.organizer.engine == .appleIntelligence
            let result = await self.organizer.organize(snapshots, force: force)
            self.model.isOrganizing = false
            guard let result, AppSettings.shared.aiTabOrganization else { return }
            self.apply(result)
        }
    }

    private func apply(_ assignments: [TabAssignment]) {
        for a in assignments {
            guard let t = model.tabs.first(where: { $0.number == a.number }) else { continue }
            t.aiName = a.name
            t.group = t.ungrouped || a.group.isEmpty ? nil : a.group
        }
        // Keep tabs of a group next to each other, in order of first appearance.
        var order: [String] = []
        for t in model.tabs { let g = t.group ?? "\u{0}\(t.id)"; if !order.contains(g) { order.append(g) } }
        let sorted = model.tabs.sorted { a, b in
            let ga = order.firstIndex(of: a.group ?? "\u{0}\(a.id)")!, gb = order.firstIndex(of: b.group ?? "\u{0}\(b.id)")!
            if ga != gb { return ga < gb }
            return model.tabs.firstIndex(where: { $0 === a })! < model.tabs.firstIndex(where: { $0 === b })!
        }
        if sorted.map(\.id) != model.tabs.map(\.id) { model.tabs = sorted }
        if let s = selectedSession { window?.title = s.displayTitle }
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
