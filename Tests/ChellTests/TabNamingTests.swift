import Testing
import Foundation
@testable import Chell

@Test func commandSummaries() {
    let cases: [(String, String?)] = [
        ("git push origin main", "git push"),
        ("cd web && sudo npm run dev --port 80", "npm run"),
        ("swift test 2>&1 | tail -5", "swift test"),
        ("git commit -m \"fix a && b; c | d\"", "git commit"),
        ("API_KEY=secret ./scripts/deploy.sh --token abc", "deploy.sh"),
        ("vim ~/notes/todo.md", "vim todo.md"),
        ("make", "make"),
        ("git -C /tmp status", "git"),
        ("npm test; ls", "npm test"),
        ("ls -la", nil), ("cd ..", nil), ("", nil), ("clear", nil), ("FOO=1", nil),
    ]
    for (command, expected) in cases { #expect(CommandSummary.summary(of: command) == expected, "\(command)") }
}

@MainActor @Test func onlySuccessfulCommandsAreRemembered() {
    let s = TerminalSession(cwd: "/tmp/web")
    var refreshes = 0
    s.onMetadataChange = { _ in refreshes += 1 }
    func run(_ command: String, _ status: Int) {
        s.terminal.feed("\u{1b}]1337;ChellCommand=\(command)\u{07}")
        s.terminal.feed("\u{1b}]133;D;\(status)\u{07}\u{1b}]133;A\u{07}")
    }
    run("npm test", 0)
    #expect(s.lastSuccessfulCommand == "npm test")
    #expect(refreshes == 2)   // when it started and when it finished
    run("git push", 1)        // failed
    run("ls -la", 0)          // says nothing about the tab
    run("sleep 100", 130)     // interrupted
    #expect(s.lastSuccessfulCommand == "npm test")
    #expect(s.displayTitle == "npm test · web")
    run("git push", 0)
    #expect(s.displayTitle == "git push · web")
}

@Test func heuristicNamesUsePathAndLastSuccess() {
    func name(_ dir: String, repo: String? = nil, process: String? = nil, last: String? = nil) -> TabAssignment {
        TabOrganizer.heuristic([TabSnapshot(number: 1, directory: dir, gitRepository: repo, process: process,
                                            lastSuccessfulCommand: last, recentCommands: [])])[0]
    }
    #expect(name("~/Github/Chell/Sources", repo: "Chell", last: "swift build") ==
            TabAssignment(number: 1, name: "swift build · Sources", group: "Chell"))
    #expect(name("~/Github/foo/bar", process: "node", last: "npm test") ==
            TabAssignment(number: 1, name: "node · bar", group: "foo"))
    #expect(name("~", last: nil).name == "~")
}

@Test func modelNamesAlwaysSayWhere() {
    func name(_ activity: String, _ place: String, _ dir: String) -> String? {
        TabOrganizer.name(activity: activity, place: place, for: TabSnapshot(
            number: 1, directory: dir, gitRepository: nil, process: nil, lastSuccessfulCommand: "x", recentCommands: []))
    }
    #expect(name("Push", "futurism", "~/Github/Futurism") == "Push Futurism")
    #expect(name("Run tests", "Mimir", "~/Github/Mimir/server") == "Run tests Mimir")
    #expect(name("Build", "Invented", "~/Github/Mimir/server") == "Build server")
    #expect(name("Edit Sources", "Sources", "~/x/Sources") == "Edit Sources")
    #expect(name("Upgrade", "~", "~") == "Upgrade")
    #expect(name("Terminal", "x", "~/x") == nil)
}

@Test func labelsAreCutAtWords() {
    #expect(TabOrganizer.clean("Push Futurism fixes", maxWords: 4) == "Push Futurism fixes")
    #expect(TabOrganizer.clean("Testing extraordinarily-long-name integration", maxWords: 4) == "Testing")
}

@Test func lastSuccessfulCommandRoundTripsAndOldSessionsLoad() throws {
    var t = try JSONDecoder().decode(SavedTab.self, from: Data(#"{"cwd":"/tmp","ungrouped":false,"recentCommands":[]}"#.utf8))
    #expect(t.lastSuccessfulCommand == nil)
    t.lastSuccessfulCommand = "git push"
    #expect(try JSONDecoder().decode(SavedTab.self, from: JSONEncoder().encode(t)).lastSuccessfulCommand == "git push")
}
