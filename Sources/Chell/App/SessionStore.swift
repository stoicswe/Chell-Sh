import AppKit

/// Saved windows and tabs, so Chell comes back as it was after quitting, an app update or a
/// restart of the Mac. Shell processes cannot survive, so each tab starts a fresh shell in
/// its old folder, with its name, group, recent commands and (optionally) scrollback.
struct SavedState: Codable {
    var version = 1
    var savedAt = Date()
    var windows: [SavedWindow] = []
}

struct SavedWindow: Codable {
    var frame: String          // NSStringFromRect
    var selectedIndex: Int
    var tabs: [SavedTab]
}

struct SavedTab: Codable {
    var cwd: String
    var userName: String?
    var aiName: String?
    var group: String?
    var ungrouped: Bool
    var colorID: String? = nil  // absent in sessions saved by older builds
    var manualGroup: Bool? = nil
    var recentCommands: [String]
    var lastSuccessfulCommand: String? = nil
    var history: String?       // ANSI text of scrollback + screen
}

enum SessionStore {
    static let maxHistoryLines = 2_000

    static var url: URL {
        // Lets tests and side-by-side builds use their own file.
        if let path = ProcessInfo.processInfo.environment["CHELL_SESSION_PATH"] { return URL(fileURLWithPath: path) }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Chell/session.json")
    }

    static func snapshot(of controllers: [TerminalWindowController]) -> SavedState {
        let withHistory = AppSettings.shared.restoreScrollback
        var state = SavedState()
        // Front-to-back window order, so the frontmost window is restored on top.
        let ordered = controllers.sorted { a, b in
            (a.window?.orderedIndex ?? .max) > (b.window?.orderedIndex ?? .max)
        }
        for c in ordered {
            guard let w = c.window, !c.model.tabs.isEmpty else { continue }
            let tabs = c.model.tabs.map { t in
                SavedTab(cwd: t.cwd, userName: t.userName, aiName: t.aiName, group: t.group, ungrouped: t.ungrouped,
                         colorID: t.colorID, manualGroup: t.manualGroup, recentCommands: t.recentCommands,
                         lastSuccessfulCommand: t.lastSuccessfulCommand,
                         history: withHistory ? t.terminal.serializedHistory(maxLines: maxHistoryLines) : nil)
            }
            let sel = c.model.tabs.firstIndex { $0.id == c.model.selectedID } ?? 0
            state.windows.append(SavedWindow(frame: NSStringFromRect(w.frame), selectedIndex: sel, tabs: tabs))
        }
        return state
    }

    static func save(_ controllers: [TerminalWindowController]) {
        guard AppSettings.shared.restoreSessions else { clear(); return }
        let state = snapshot(of: controllers)
        do {
            let data = try JSONEncoder().encode(state)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: [.atomic])
            // Scrollback can contain sensitive output: keep the file private to this user.
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        } catch {
            NSLog("Chell: could not save session: \(error)")
        }
    }

    static func load() -> SavedState? {
        guard AppSettings.shared.restoreSessions,
              let data = try? Data(contentsOf: url),
              let state = try? JSONDecoder().decode(SavedState.self, from: data),
              !state.windows.isEmpty else { return nil }
        return state
    }

    static func clear() {
        try? FileManager.default.removeItem(at: url)
    }
}
