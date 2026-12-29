import Foundation
import FoundationModels

/// What the organizer knows about a tab.
struct TabSnapshot: Equatable {
    let number: Int
    let directory: String
    let gitRepository: String?
    let process: String?
    let lastSuccessfulCommand: String?
    let recentCommands: [String]
}

struct TabAssignment: Equatable {
    let number: Int
    let name: String
    let group: String
}

@Generable(description: "Names and groups for a set of terminal tabs")
struct TabOrganization {
    @Guide(description: "Exactly one entry for every tab that was provided")
    var tabs: [TabLabel]
}

@Generable(description: "The label for one terminal tab")
struct TabLabel {
    @Guide(description: "The tab number exactly as given")
    var number: Int
    @Guide(description: "One or two words saying what is being done, from the running program or the last successful command, such as 'Push', 'Run tests' or 'Edit'. Never a folder or project name")
    var activity: String
    @Guide(description: "The one folder name from the tab's directory path that best says where, copied exactly")
    var place: String
    @Guide(description: "A short group name of one or two words. Tabs working on the same project or task share exactly the same group name")
    var group: String
}

/// Names and groups tabs with the on-device Apple Intelligence model, with a
/// deterministic fallback (git repository / directory) when the model is unavailable.
final class TabOrganizer {
    enum Engine { case appleIntelligence, heuristic }

    private var session: LanguageModelSession?
    private var inFlight = false
    var isBusy: Bool { inFlight }
    private var lastInput: [TabSnapshot] = []

    var engine: Engine {
        if case .available = SystemLanguageModel.default.availability { return .appleIntelligence }
        return .heuristic
    }

    static var availabilityDescription: String {
        switch SystemLanguageModel.default.availability {
        case .available: return "Apple Intelligence is available."
        case .unavailable(let reason):
            switch reason {
            case .deviceNotEligible: return "This Mac does not support Apple Intelligence. Tabs are grouped by project instead."
            case .appleIntelligenceNotEnabled: return "Turn on Apple Intelligence in System Settings to use it. Tabs are grouped by project for now."
            case .modelNotReady: return "The Apple Intelligence model is still downloading. Tabs are grouped by project for now."
            @unknown default: return "Apple Intelligence is unavailable. Tabs are grouped by project instead."
            }
        }
    }

    /// Organizes the given tabs. Returns nil if a request is already running or nothing changed.
    func organize(_ tabs: [TabSnapshot], force: Bool = false) async -> [TabAssignment]? {
        guard !tabs.isEmpty, !inFlight else { return nil }
        if !force && tabs == lastInput { return nil }
        lastInput = tabs
        inFlight = true
        defer { inFlight = false }

        let fallback = TabOrganizer.heuristic(tabs)
        // With nothing but a folder to go on, the folder name is the best label; skip the model.
        let hasActivity = tabs.contains { !$0.recentCommands.isEmpty || $0.lastSuccessfulCommand != nil || $0.process != nil }
        guard engine == .appleIntelligence, hasActivity else { return fallback }
        do {
            let result = try await askModel(tabs)
            // Validate: every tab must be covered with non-empty, short labels.
            var byNumber: [Int: TabAssignment] = [:]
            for l in result.tabs {
                let group = TabOrganizer.clean(l.group, maxWords: 2)
                // With nothing done in it yet, a tab keeps its folder's name.
                guard let t = tabs.first(where: { $0.number == l.number }),
                      t.process != nil || t.lastSuccessfulCommand != nil,
                      let name = TabOrganizer.name(activity: l.activity, place: l.place, for: t) else { continue }
                byNumber[l.number] = TabAssignment(number: l.number, name: name, group: group)
            }
            return tabs.map { t in byNumber[t.number] ?? fallback.first { $0.number == t.number }! }
        } catch {
            session = nil
            return fallback
        }
    }

    private func askModel(_ tabs: [TabSnapshot]) async throws -> TabOrganization {
        let s = LanguageModelSession(instructions: """
            You organize the tabs of a macOS terminal app. For each tab you get its number, working \
            directory, git repository, the program running in it, the last command that succeeded and \
            other recent commands. For every tab say what is being done and where. For what: use the \
            running program if there is one, otherwise the last successful command; other recent \
            commands may have failed and are only background. For where: use the most telling folder \
            in the directory path. Put \
            tabs that belong to the same project or task into the same group. Use plain words, no \
            punctuation, no emoji. Prefer the project or repository name for the group.
            """)
        var prompt = "Tabs:\n"
        for t in tabs {
            prompt += "- Tab \(t.number): directory \(t.directory)"
            if let g = t.gitRepository { prompt += ", git repository \(g)" }
            if let p = t.process { prompt += ", running \(p)" }
            if let c = t.lastSuccessfulCommand { prompt += ", last successful command `\(c.prefix(120))`" }
            if !t.recentCommands.isEmpty {
                prompt += ", other recent commands: " + t.recentCommands.suffix(5).map { "`\($0.prefix(120))`" }.joined(separator: "; ")
            }
            prompt += "\n"
        }
        let response = try await s.respond(to: prompt, generating: TabOrganization.self,
                                           options: GenerationOptions(temperature: 0.2))
        return response.content
    }

    /// Joins the model's two answers, such as "Push" and "Website". A place that isn't in the
    /// tab's path was made up, so the tab's own folder is used. Nil if the activity is useless.
    static func name(activity: String, place: String, for t: TabSnapshot) -> String? {
        let generic: Set<String> = ["terminal", "shell", "zsh", "tab", "console", "command line", "home", "none", "unknown"]
        let what = clean(activity, maxWords: 2)
        guard !what.isEmpty, !generic.contains(what.lowercased()) else { return nil }
        let folders = t.directory.split(separator: "/").map(String.init).filter { $0 != "~" }
        guard let own = folders.last else { return what }   // the home folder needs no mention
        let match = folders.first { $0.caseInsensitiveCompare(place.trimmingCharacters(in: .whitespaces)) == .orderedSame }
        let whereName = match ?? own
        return what.localizedCaseInsensitiveContains(whereName) ? what : "\(what) \(whereName)"
    }

    static func clean(_ s: String, maxWords: Int) -> String {
        let allowed = s.filter { $0.isLetter || $0.isNumber || $0 == " " || $0 == "-" || $0 == "." || $0 == "_" }
        let maxLength = 28
        var out = ""
        for w in allowed.split(separator: " ").prefix(maxWords) {
            if out.isEmpty { out = String(w.prefix(maxLength)) }
            else if out.count + 1 + w.count <= maxLength { out += " " + w }
            else { break }   // whole words only
        }
        return out
    }

    // MARK: - Heuristic fallback

    /// What is going on and where: "git push · Website", or just the folder.
    static func plainName(activity: String?, directory: String) -> String {
        let folder = TerminalSession.abbreviate(directory)
        guard let activity else { return folder }
        return "\(activity.prefix(24)) · \(folder)"
    }

    static func heuristic(_ tabs: [TabSnapshot]) -> [TabAssignment] {
        tabs.map { t in
            let group = t.gitRepository ?? projectName(for: t.directory)
            let name = plainName(activity: t.process ?? t.lastSuccessfulCommand.flatMap(CommandSummary.summary),
                                 directory: t.directory)
            return TabAssignment(number: t.number, name: name, group: group)
        }
    }

    private static func projectName(for dir: String) -> String {
        let home = NSHomeDirectory()
        let dir = dir.hasPrefix("~") ? home + dir.dropFirst() : dir   // snapshots shorten the home folder
        if dir == home || !dir.hasPrefix(home) { return TerminalSession.abbreviate(dir) }
        // ~/Projects/foo/bar -> foo ; ~/foo/bar -> foo
        let rel = dir.dropFirst(home.count).split(separator: "/")
        let containers: Set<String> = ["Projects", "Developer", "Github", "GitHub", "src", "code", "Code", "repos", "work", "Documents", "Desktop"]
        if rel.count >= 2, containers.contains(String(rel[0])) { return String(rel[1]) }
        return rel.first.map(String.init) ?? "~"
    }

    /// Finds the git repository name containing `dir` (by walking up to a .git entry).
    static func gitRepository(for dir: String) -> String? {
        var url = URL(fileURLWithPath: dir)
        let fm = FileManager.default
        for _ in 0..<12 {
            if fm.fileExists(atPath: url.appendingPathComponent(".git").path) { return url.lastPathComponent }
            let parent = url.deletingLastPathComponent()
            if parent.path == url.path { break }
            url = parent
        }
        return nil
    }
}
