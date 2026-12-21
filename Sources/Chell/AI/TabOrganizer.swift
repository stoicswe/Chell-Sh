import Foundation
import FoundationModels

/// What the organizer knows about a tab.
struct TabSnapshot: Equatable {
    let number: Int
    let directory: String
    let gitRepository: String?
    let process: String?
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
    @Guide(description: "A short name of one to three words describing what the tab is being used for, such as 'API server', 'Git rebase' or 'Logs'")
    var name: String
    @Guide(description: "A short group name of one or two words. Tabs working on the same project or task share exactly the same group name")
    var group: String
}

/// Names and groups tabs with the on-device Apple Intelligence model, with a
/// deterministic fallback (git repository / directory) when the model is unavailable.
final class TabOrganizer {
    enum Engine { case appleIntelligence, heuristic }

    private var session: LanguageModelSession?
    private var inFlight = false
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
        let hasActivity = tabs.contains { !$0.recentCommands.isEmpty || $0.process != nil }
        guard engine == .appleIntelligence, hasActivity else { return fallback }
        do {
            let result = try await askModel(tabs)
            // Validate: every tab must be covered with non-empty, short labels.
            var byNumber: [Int: TabAssignment] = [:]
            for l in result.tabs {
                let name = TabOrganizer.clean(l.name, maxWords: 3)
                let group = TabOrganizer.clean(l.group, maxWords: 2)
                let generic: Set<String> = ["terminal", "shell", "zsh", "tab", "console", "command line", "home"]
                guard tabs.contains(where: { $0.number == l.number }), !name.isEmpty,
                      !generic.contains(name.lowercased()) else { continue }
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
            directory, git repository, the program running in it and the most recent shell commands. \
            Give every tab a short, specific name describing what the person is doing in it, and put \
            tabs that belong to the same project or task into the same group. Use plain words, no \
            punctuation, no emoji. Prefer the project or repository name for the group.
            """)
        var prompt = "Tabs:\n"
        for t in tabs {
            prompt += "- Tab \(t.number): directory \(t.directory)"
            if let g = t.gitRepository { prompt += ", git repository \(g)" }
            if let p = t.process { prompt += ", running \(p)" }
            if !t.recentCommands.isEmpty {
                prompt += ", recent commands: " + t.recentCommands.suffix(5).map { "`\($0.prefix(120))`" }.joined(separator: "; ")
            }
            prompt += "\n"
        }
        let response = try await s.respond(to: prompt, generating: TabOrganization.self,
                                           options: GenerationOptions(temperature: 0.2))
        return response.content
    }

    private static func clean(_ s: String, maxWords: Int) -> String {
        let allowed = s.filter { $0.isLetter || $0.isNumber || $0 == " " || $0 == "-" || $0 == "." || $0 == "_" }
        let words = allowed.split(separator: " ").prefix(maxWords)
        return String(words.joined(separator: " ").prefix(24))
    }

    // MARK: - Heuristic fallback

    static func heuristic(_ tabs: [TabSnapshot]) -> [TabAssignment] {
        tabs.map { t in
            let group = t.gitRepository ?? projectName(for: t.directory)
            var name: String
            if let p = t.process { name = p }
            else if let last = t.recentCommands.last?.split(separator: " ").first.map(String.init), t.recentCommands.count > 0,
                    ["vim", "nvim", "ssh", "htop", "top", "less", "man", "python3", "node"].contains(last) { name = last }
            else { name = TerminalSession.abbreviate(t.directory) }
            if name == group { name = TerminalSession.abbreviate(t.directory) }
            return TabAssignment(number: t.number, name: name, group: group)
        }
    }

    private static func projectName(for dir: String) -> String {
        let home = NSHomeDirectory()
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
