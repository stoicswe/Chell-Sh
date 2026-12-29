import Foundation

/// Shortens a shell command to the few words worth showing in a tab name.
enum CommandSummary {
    /// Commands that only look around or move about; they say nothing about what a tab is for.
    private static let trivial: Set<String> = [
        "cd", "ls", "ll", "la", "l", "pwd", "clear", "reset", "exit", "logout", "echo", "history", "which", "type",
        "true", "false", "pushd", "popd", "dirs", "z", "export", "unset", "alias", "source", ".", ":", "[", "test",
    ]
    /// Run another command, which is the one that matters.
    private static let wrappers: Set<String> = [
        "sudo", "doas", "nohup", "time", "exec", "command", "builtin", "noglob", "nocorrect", "env", "nice", "caffeinate",
    ]
    /// The word after these says what they do ("git push").
    private static let withSubcommand: Set<String> = [
        "git", "gh", "swift", "cargo", "go", "npm", "npx", "pnpm", "yarn", "bun", "deno", "docker", "podman", "kubectl",
        "helm", "terraform", "brew", "make", "just", "rake", "bundle", "rails", "pip", "pip3", "uv", "poetry", "conda",
        "dotnet", "mvn", "gradle", "gradlew", "flutter", "pod", "xcrun", "systemctl", "launchctl", "aws", "gcloud", "az",
    ]
    /// The file or host after these says what they are working on ("vim notes.md").
    private static let withTarget: Set<String> = [
        "vim", "nvim", "vi", "nano", "emacs", "hx", "less", "tail", "man", "ssh", "mosh", "python", "python3", "node",
        "ruby", "perl", "bash", "sh", "zsh",
    ]

    /// "cd web && sudo npm run dev --port 80" -> "npm run". Nil if nothing in it is worth a name.
    /// Options and other arguments are left out: they are long, and may hold secrets.
    static func summary(of command: String) -> String? {
        // The last meaningful step is the one that finished; in a pipeline, the first is the subject.
        for step in steps(of: command).reversed() {
            for words in step { if let s = summary(ofWords: words) { return s } }
        }
        return nil
    }

    private static func summary(ofWords words: [String]) -> String? {
        var rest = words[...]
        while let w = rest.first, wrappers.contains(w) || isAssignment(w) { rest = rest.dropFirst() }
        guard let first = rest.first, !first.hasPrefix("-") else { return nil }
        let tool = (first as NSString).lastPathComponent
        guard !tool.isEmpty, !trivial.contains(tool) else { return nil }
        if let next = rest.dropFirst().first, !next.hasPrefix("-"), !isAssignment(next) {
            if withSubcommand.contains(tool) { return "\(tool) \(next)" }
            if withTarget.contains(tool) { return "\(tool) \((next as NSString).lastPathComponent)" }
        }
        return tool
    }

    private static func isAssignment(_ w: String) -> Bool {
        guard let eq = w.firstIndex(of: "="), let c = w.first, c.isLetter || c == "_" else { return false }
        return w[..<eq].allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" }
    }

    /// Splits into steps (at ; && ||), each a pipeline of commands, each a list of words.
    /// Separators inside quotes are part of the word.
    private static func steps(of command: String) -> [[[String]]] {
        var steps: [[[String]]] = [[[]]]
        var word = "", inWord = false
        var quote: Character?
        func endWord() {
            if inWord { steps[steps.count - 1][steps[steps.count - 1].count - 1].append(word) }
            word = ""; inWord = false
        }
        let chars = Array(command)
        var i = 0
        while i < chars.count {
            let c = chars[i]
            let next = i + 1 < chars.count ? chars[i + 1] : nil
            if let q = quote {
                if c == q { quote = nil }
                else if c == "\\", q == "\"", let next { word.append(next); i += 1 }
                else { word.append(c) }
            } else if c == "'" || c == "\"" {
                quote = c; inWord = true
            } else if c == "\\", let next {
                word.append(next); inWord = true; i += 1
            } else if c.isWhitespace {
                endWord()
            } else if c == ";" || (c == "&" && next == "&") || (c == "|" && next == "|") {
                endWord()
                steps.append([[]])
                if c != ";" { i += 1 }
            } else if c == "|" {
                endWord()
                steps[steps.count - 1].append([])
            } else {
                word.append(c); inWord = true
            }
            i += 1
        }
        endWord()
        return steps
    }
}
