import SwiftUI
import AppKit
import Observation

/// One tab: a shell process, its emulator state and its view.
@Observable
final class TerminalSession: Identifiable, TerminalDelegate {
    let id = UUID()
    /// Small stable number used when talking to the language model.
    let number: Int
    private static var counter = 0

    // Display metadata
    var shellTitle = ""
    var cwd: String
    var aiName: String?
    var userName: String?
    var group: String?
    var recentCommands: [String] = []
    /// The last command that exited with status 0, leaving out ones like `ls` and `cd`.
    var lastSuccessfulCommand: String?
    var runningCommand: String?
    var lastExitStatus: Int32?
    var isSecureInput = false
    var hasBell = false
    /// The user removed this tab from its group; automatic grouping leaves it alone.
    var ungrouped = false
    /// The user put this tab in its group; automatic organizing never moves it.
    var manualGroup = false
    /// A color the user picked for this tab: a CursorPresets id, or nil for none.
    var colorID: String?

    /// The tab's chosen color, from the cursor color presets.
    var tabColor: Color? {
        guard let colorID, let p = CursorPresets.all.first(where: { $0.id == colorID }) else { return nil }
        return Color(nsColor: p.color.nsColor)
    }

    @ObservationIgnored let terminal: Terminal
    @ObservationIgnored private(set) var process: PTYProcess?
    @ObservationIgnored private(set) lazy var view: TerminalView = TerminalView(session: self)
    @ObservationIgnored var onExit: ((TerminalSession) -> Void)?
    @ObservationIgnored var onMetadataChange: ((TerminalSession) -> Void)?
    /// Scrollback from a saved session, replayed before the new shell starts.
    @ObservationIgnored private var restoredHistory: String?

    var displayTitle: String {
        if let userName, !userName.isEmpty { return userName }
        if let aiName, !aiName.isEmpty { return aiName }
        return fallbackTitle
    }

    var fallbackTitle: String {
        TabOrganizer.plainName(activity: (runningCommand ?? lastSuccessfulCommand).flatMap(CommandSummary.summary),
                               directory: cwd)
    }

    static func abbreviate(_ path: String) -> String {
        let home = NSHomeDirectory()
        if path == home { return "~" }
        return (path as NSString).lastPathComponent
    }

    init(cwd: String?) {
        TerminalSession.counter += 1
        number = TerminalSession.counter
        let settings = AppSettings.shared
        self.cwd = cwd ?? NSHomeDirectory()
        terminal = Terminal(cols: 80, rows: 24, scrollbackLines: max(1000, settings.scrollbackLines))
        terminal.delegate = self
    }

    /// Fills in a tab from a saved session (before `start()`).
    func restore(from saved: SavedTab) {
        userName = saved.userName
        aiName = saved.aiName
        group = saved.group
        ungrouped = saved.ungrouped
        colorID = saved.colorID
        manualGroup = saved.manualGroup ?? false
        recentCommands = saved.recentCommands
        lastSuccessfulCommand = saved.lastSuccessfulCommand
        restoredHistory = saved.history
    }

    /// Starts the shell sized to the view's current grid.
    func start() {
        guard process == nil else { return }
        if let history = restoredHistory, !history.isEmpty {
            restoredHistory = nil
            terminal.feed(history)
            let stamp = Date().formatted(date: .abbreviated, time: .shortened)
            terminal.feed("\r\n\u{1b}[0;2m── restored \(stamp) ──\u{1b}[0m\r\n")
        }
        let settings = AppSettings.shared
        let shell = ShellIntegration.userShell
        let name = "-" + (shell as NSString).lastPathComponent   // login shell
        var dir: ObjCBool = false
        let start = FileManager.default.fileExists(atPath: cwd, isDirectory: &dir) && dir.boolValue ? cwd : NSHomeDirectory()
        let p = PTYProcess(executable: shell, args: [name], env: ShellIntegration.environment(settings: settings),
                           cwd: start, cols: terminal.cols, rows: terminal.rows)
        guard let p else {
            terminal.feed("\u{1b}[31mChell could not start \(shell).\u{1b}[0m\r\n")
            return
        }
        process = p
        p.onOutput = { [weak self] bytes in self?.receive(bytes) }
        p.onExit = { [weak self] _ in
            guard let self else { return }
            self.process = nil
            self.onExit?(self)
        }
        view.updatePTYSize()
    }

    private func receive(_ bytes: [UInt8]) {
        bytes.withUnsafeBufferPointer { terminal.feed($0) }
        view.terminalDidUpdate()
        SecureInputController.shared.refresh()
    }

    func send(_ bytes: [UInt8]) {
        process?.write(bytes)
    }

    func send(_ s: String) { send(Array(s.utf8)) }

    func close() {
        process?.terminate()
        process = nil
    }

    var isPasswordPrompt: Bool { process?.isPasswordPrompt ?? false }
    var hasRunningChild: Bool { process?.hasForegroundChild ?? false }
    var foregroundProcess: String? { process?.foregroundProcessName }

    // MARK: - TerminalDelegate

    func terminal(_ t: Terminal, send data: [UInt8]) { send(data) }

    func terminalTitleChanged(_ t: Terminal, title: String) {
        shellTitle = title
    }

    func terminalBell(_ t: Terminal) {
        if NSApp.isActive && view.window?.isKeyWindow == true && view.isActiveTab {
            view.flashBell()
        } else {
            hasBell = true
            NSApp.requestUserAttention(.informationalRequest)
        }
    }

    func terminal(_ t: Terminal, cwdChanged path: String) {
        let decoded = path.removingPercentEncoding ?? path
        guard decoded != cwd else { return }
        cwd = decoded
        onMetadataChange?(self)
    }

    func terminal(_ t: Terminal, setClipboard text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    func terminal(_ t: Terminal, commandStarted command: String) {
        let c = command.trimmingCharacters(in: .whitespaces)
        guard !c.isEmpty else { return }
        runningCommand = c
        recentCommands.append(c)
        if recentCommands.count > 12 { recentCommands.removeFirst(recentCommands.count - 12) }
        onMetadataChange?(self)
    }

    func terminal(_ t: Terminal, commandFinished status: Int32) {
        if status == 0, let c = runningCommand, CommandSummary.summary(of: c) != nil { lastSuccessfulCommand = c }
        runningCommand = nil
        lastExitStatus = status
        onMetadataChange?(self)
    }

    func terminalPromptShown(_ t: Terminal) {
        runningCommand = nil
    }
}
