import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    private var windows: [TerminalWindowController] = []
    private var settingsWindow: NSWindow?
    private var autosaveTimer: Timer?
    /// The Mac is restarting, shutting down or logging out: never block that with a prompt.
    private var systemIsPoweringOff = false
    /// Quitting has been confirmed: the session is captured and window closes no longer count
    /// as the user discarding windows.
    private var isTerminating = false

    /// Saves the session once, at the first moment a quit is certain.
    private func captureSessionForQuit() {
        guard !isTerminating else { return }
        isTerminating = true
        SessionStore.save(windows)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        ShellIntegration.install()
        NSApp.mainMenu = buildMenu()
        TabDragCoordinator.shared.onDetach = { [weak self] id, point in self?.detachTab(id, at: point) }
        SecureInputController.shared.focusedSession = { [weak self] in self?.activeController?.selectedSession }

        if let state = SessionStore.load() {
            for saved in state.windows { openWindow(restoring: saved) }
        }
        if windows.isEmpty { newWindow(nil) }
        NSApp.activate()

        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willPowerOffNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.systemIsPoweringOff = true
            self.captureSessionForQuit()
        }
        // Save regularly so a crash or forced restart loses little.
        autosaveTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            guard let self, !self.windows.isEmpty else { return }
            SessionStore.save(self.windows)
        }
        autosaveTimer?.tolerance = 5
        UpdateChecker.shared.startAutomaticChecks()
    }

    func applicationWillTerminate(_ notification: Notification) {
        captureSessionForQuit()
        UpdateChecker.shared.applyStagedUpdateOnExit()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if isTerminating || systemIsPoweringOff { captureSessionForQuit(); return .terminateNow }
        let busy = windows.flatMap(\.model.tabs).filter(\.hasRunningChild).count
        if busy > 0 {
            let alert = NSAlert()
            alert.messageText = "Quit Chell?"
            alert.informativeText = busy == 1 ? "A process is still running." : "Processes are still running in \(busy) tabs."
            alert.addButton(withTitle: "Quit")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return .terminateCancel }
        }
        // Capture now, before AppKit starts tearing windows down.
        captureSessionForQuit()
        return .terminateNow
    }

    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let m = NSMenu()
        m.addItem(withTitle: "New Window", action: #selector(newWindow(_:)), keyEquivalent: "")
        return m
    }

    private var activeController: TerminalWindowController? {
        (NSApp.keyWindow?.windowController as? TerminalWindowController)
            ?? (NSApp.mainWindow?.windowController as? TerminalWindowController)
    }

    private var activeView: TerminalView? { activeController?.selectedSession?.view }

    // MARK: - Actions

    /// Opens a dragged-out tab in its own window where it was dropped.
    private func detachTab(_ id: UUID, at point: NSPoint) {
        guard let (source, tab) = TerminalWindowController.owner(of: id) else { return }
        let topLeft = NSPoint(x: point.x - 120, y: point.y + 14)
        // A window's only tab: the window itself goes there.
        guard source.model.tabs.count > 1 else { source.window?.setFrameTopLeftPoint(topLeft); return }
        source.detach(tab)
        let wc = TerminalWindowController(adopting: tab)
        if let w = wc.window, let size = source.window?.frame.size { w.setFrame(NSRect(origin: w.frame.origin, size: size), display: false) }
        wc.window?.setFrameTopLeftPoint(topLeft)
        track(wc)
    }

    @objc func newWindow(_ sender: Any?) {
        let wc = TerminalWindowController(cwd: activeController?.selectedSession?.cwd)
        if let last = NSApp.keyWindow {
            wc.window?.setFrameTopLeftPoint(NSPoint(x: last.frame.minX + 28, y: last.frame.maxY - 28))
        }
        track(wc)
    }

    private func openWindow(restoring saved: SavedWindow) {
        track(TerminalWindowController(restoring: saved))
    }

    private func track(_ wc: TerminalWindowController) {
        wc.onClose = { [weak self] c in
            guard let self else { return }
            // Windows closing as part of quitting stay in the saved session.
            guard !self.isTerminating else { return }
            self.windows.removeAll { $0 === c }
            // A window the user closed should not come back; the last one closing quits
            // the app, which leaves an empty session (a fresh window next launch).
            SessionStore.save(self.windows)
        }
        windows.append(wc)
        wc.showWindow(nil)
    }

    @objc func checkForUpdates(_ sender: Any?) { UpdateChecker.shared.check(userInitiated: true) }
    @objc func toggleVerticalTabs(_ sender: Any?) {
        AppSettings.shared.tabLayout = AppSettings.shared.tabLayout == .vertical ? .horizontal : .vertical
    }

    @objc func newTab(_ sender: Any?) {
        if let c = activeController { c.newTab() } else { newWindow(nil) }
    }

    @objc func closeTab(_ sender: Any?) {
        if let c = activeController { c.closeSelectedTab() } else { NSApp.keyWindow?.performClose(nil) }
    }

    @objc func closeWindow(_ sender: Any?) { NSApp.keyWindow?.performClose(nil) }
    @objc func nextTab(_ sender: Any?) { activeController?.selectRelative(1) }
    @objc func previousTab(_ sender: Any?) { activeController?.selectRelative(-1) }
    @objc func selectTabNumber(_ sender: NSMenuItem) {
        guard let c = activeController else { return }
        c.selectTab(at: sender.tag == 9 ? c.model.tabs.count - 1 : sender.tag - 1)
    }
    @objc func organizeTabs(_ sender: Any?) { activeController?.organizeNow(force: true) }
    @objc func toggleAITabs(_ sender: Any?) { AppSettings.shared.aiTabOrganization.toggle() }
    @objc func biggerFont(_ sender: Any?) { AppSettings.shared.fontSize = min(40, AppSettings.shared.fontSize + 1) }
    @objc func smallerFont(_ sender: Any?) { AppSettings.shared.fontSize = max(8, AppSettings.shared.fontSize - 1) }
    @objc func resetFont(_ sender: Any?) { AppSettings.shared.fontSize = 13 }
    @objc func previousPrompt(_ sender: Any?) { activeView?.jumpToPrompt(-1) }
    @objc func nextPrompt(_ sender: Any?) { activeView?.jumpToPrompt(1) }
    @objc func setColorScheme(_ sender: NSMenuItem) {
        AppSettings.shared.colorSchemeID = ColorSchemes.all[sender.tag].id
    }
    @objc func setTheme(_ sender: NSMenuItem) {
        AppSettings.shared.theme = ThemeMode.allCases[sender.tag]
    }

    @objc func showSettings(_ sender: Any?) {
        if settingsWindow == nil {
            let w = NSWindow(contentViewController: NSHostingController(rootView: SettingsView()))
            w.title = "Chell Settings"
            w.styleMask = [.titled, .closable]
            w.isReleasedWhenClosed = false
            w.center()
            settingsWindow = w
        }
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(toggleVerticalTabs(_:)):
            item.state = AppSettings.shared.tabLayout == .vertical ? .on : .off
        case #selector(toggleAITabs(_:)):
            item.state = AppSettings.shared.aiTabOrganization ? .on : .off
        case #selector(setColorScheme(_:)):
            item.state = ColorSchemes.all[item.tag].id == AppSettings.shared.colorSchemeID ? .on : .off
        case #selector(setTheme(_:)):
            item.state = ThemeMode.allCases[item.tag] == AppSettings.shared.theme ? .on : .off
        case #selector(organizeTabs(_:)):
            return AppSettings.shared.aiTabOrganization && activeController != nil
        case #selector(selectTabNumber(_:)):
            guard let c = activeController else { return false }
            return item.tag == 9 ? !c.model.tabs.isEmpty : item.tag <= c.model.tabs.count
        default: break
        }
        return true
    }

    // MARK: - Menu

    private func buildMenu() -> NSMenu {
        let main = NSMenu()

        func menu(_ title: String, _ items: [NSMenuItem]) {
            let m = NSMenu(title: title)
            items.forEach(m.addItem)
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.submenu = m
            main.addItem(item)
        }
        func item(_ title: String, _ action: Selector?, _ key: String = "", _ mods: NSEvent.ModifierFlags = .command, tag: Int = 0) -> NSMenuItem {
            let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
            i.keyEquivalentModifierMask = mods
            i.tag = tag
            return i
        }

        menu("Chell", [
            item("About Chell", #selector(NSApplication.orderFrontStandardAboutPanel(_:))),
            item("Check for Updates…", #selector(checkForUpdates(_:))),
            .separator(),
            item("Settings…", #selector(showSettings(_:)), ","),
            .separator(),
            item("Hide Chell", #selector(NSApplication.hide(_:)), "h"),
            item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]),
            item("Show All", #selector(NSApplication.unhideAllApplications(_:))),
            .separator(),
            item("Quit Chell", #selector(NSApplication.terminate(_:)), "q"),
        ])

        menu("Shell", [
            item("New Tab", #selector(newTab(_:)), "n"),
            item("New Window", #selector(newWindow(_:)), "n", [.command, .shift]),
            item("New Tab", #selector(newTab(_:)), "t").hiddenAlternate(),
            .separator(),
            item("Close Tab", #selector(closeTab(_:)), "w"),
            item("Close Window", #selector(closeWindow(_:)), "w", [.command, .shift]),
        ])

        menu("Edit", [
            item("Copy", #selector(TerminalView.copy(_:)), "c"),
            item("Paste", #selector(TerminalView.paste(_:)), "v"),
            item("Select All", #selector(NSResponder.selectAll(_:)), "a"),
            .separator(),
            item("Clear Scrollback", #selector(TerminalView.clearBuffer(_:)), "k"),
        ])

        let themes = NSMenu(title: "Theme")
        for (i, t) in ThemeMode.allCases.enumerated() { themes.addItem(item(t.label, #selector(setTheme(_:)), tag: i)) }
        let themeItem = NSMenuItem(title: "Appearance", action: nil, keyEquivalent: "")
        themeItem.submenu = themes

        let schemes = NSMenu(title: "Color Scheme")
        for (i, scheme) in ColorSchemes.all.enumerated() { schemes.addItem(item(scheme.name, #selector(setColorScheme(_:)), tag: i)) }
        let schemeItem = NSMenuItem(title: "Color Scheme", action: nil, keyEquivalent: "")
        schemeItem.submenu = schemes

        menu("View", [
            item("Bigger", #selector(biggerFont(_:)), "+"),
            item("Bigger", #selector(biggerFont(_:)), "=").hiddenAlternate(),
            item("Smaller", #selector(smallerFont(_:)), "-"),
            item("Actual Size", #selector(resetFont(_:)), "0"),
            .separator(),
            themeItem,
            schemeItem,
            item("Vertical Tabs", #selector(toggleVerticalTabs(_:)), "s", [.command, .control]),
            .separator(),
            item("Jump to Previous Prompt", #selector(previousPrompt(_:)), String(UnicodeScalar(NSUpArrowFunctionKey)!)),
            item("Jump to Next Prompt", #selector(nextPrompt(_:)), String(UnicodeScalar(NSDownArrowFunctionKey)!)),
            .separator(),
            item("Organize Tabs with Apple Intelligence", #selector(toggleAITabs(_:))),
            item("Organize Tabs Now", #selector(organizeTabs(_:)), "o", [.command, .option]),
            .separator(),
            item("Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control]),
        ])

        var windowItems: [NSMenuItem] = [
            item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"),
            item("Zoom", #selector(NSWindow.performZoom(_:))),
            .separator(),
            item("Show Next Tab", #selector(nextTab(_:)), "]", [.command, .shift]),
            item("Show Previous Tab", #selector(previousTab(_:)), "[", [.command, .shift]),
            item("Show Next Tab", #selector(nextTab(_:)), "\t", .control).hiddenAlternate(),
            item("Show Previous Tab", #selector(previousTab(_:)), "\t", [.control, .shift]).hiddenAlternate(),
            .separator(),
        ]
        for n in 1...9 {
            windowItems.append(item(n == 9 ? "Select Last Tab" : "Select Tab \(n)", #selector(selectTabNumber(_:)), "\(n)", tag: n))
        }
        windowItems += [.separator(), item("Bring All to Front", #selector(NSApplication.arrangeInFront(_:)))]
        menu("Window", windowItems)
        NSApp.windowsMenu = main.items.last?.submenu

        menu("Help", [])
        NSApp.helpMenu = main.items.last?.submenu
        return main
    }
}

private extension NSMenuItem {
    /// A second shortcut for the same action that does not clutter the menu.
    func hiddenAlternate() -> NSMenuItem {
        isHidden = true
        allowsKeyEquivalentWhenHidden = true
        return self
    }
}
