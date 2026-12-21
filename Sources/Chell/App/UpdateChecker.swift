import AppKit
import CryptoKit

/// Checks the GitHub repository's latest release and installs it in place.
///
/// Release tags look like `v2026.12.21-173738` (see .github/workflows/release.yml); the
/// matching build number is `20261221173738`, the app's CFBundleVersion.
final class UpdateChecker {
    static let shared = UpdateChecker()

    struct Release: Decodable {
        let tag_name: String
        let name: String?
        let html_url: String
        let body: String?
        let draft: Bool
        let prerelease: Bool
        let assets: [Asset]
        struct Asset: Decodable {
            let name: String
            let browser_download_url: String
            let size: Int
        }

        var buildNumber: Int? { UpdateChecker.buildNumber(fromTag: tag_name) }
        var displayVersion: String {
            tag_name.hasPrefix("v") ? String(tag_name.dropFirst()) : tag_name
        }
    }

    enum UpdateError: LocalizedError {
        case noAsset, checksumMismatch, badArchive, signatureInvalid, notWritable(String), http(Int), noReleases
        var errorDescription: String? {
            switch self {
            case .noAsset: "The release has no app download."
            case .checksumMismatch: "The download did not match its published checksum."
            case .badArchive: "The download did not contain Chell.app."
            case .signatureInvalid: "The downloaded app's code signature is not valid."
            case .notWritable(let p): "Chell can't replace itself at \(p). Move Chell to your Applications folder and try again."
            case .http(let code): "GitHub returned an error (\(code))."
            case .noReleases: "No releases have been published yet."
            }
        }
    }

    let repository = Bundle.main.object(forInfoDictionaryKey: "ChellUpdateRepository") as? String ?? "stoicswe/Chell-Sh"
    private var timer: Timer?
    private var checking = false
    /// Set once an update is staged; it is swapped in after Chell quits.
    private var stagedApp: URL?
    private var progressWindow: NSPanel?

    static var currentBuild: Int? {
        guard let s = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String,
              s.count == 14, let n = Int(s) else { return nil }
        return n
    }

    static var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
    }

    static func buildNumber(fromTag tag: String) -> Int? {
        // v2026.12.21-173738 -> 20261221173738
        let t = tag.hasPrefix("v") ? tag.dropFirst() : Substring(tag)
        let parts = t.split(whereSeparator: { $0 == "." || $0 == "-" })
        guard parts.count == 4, let y = Int(parts[0]), let m = Int(parts[1]), let d = Int(parts[2]),
              parts[3].count == 6, let hms = Int(parts[3]) else { return nil }
        return Int(String(format: "%04d%02d%02d%06d", y, m, d, hms))
    }

    /// Starts daily background checks (the first one shortly after launch).
    func startAutomaticChecks() {
        timer?.invalidate()
        guard AppSettings.shared.automaticUpdateChecks else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self] in self?.check(userInitiated: false) }
        timer = Timer.scheduledTimer(withTimeInterval: 24 * 3600, repeats: true) { [weak self] _ in
            self?.check(userInitiated: false)
        }
    }

    func check(userInitiated: Bool) {
        guard !checking, stagedApp == nil else { return }
        if !userInitiated && !AppSettings.shared.automaticUpdateChecks { return }
        // Development builds (no date build number) only check when asked.
        if !userInitiated && UpdateChecker.currentBuild == nil { return }
        checking = true
        Task { @MainActor in
            defer { checking = false }
            do {
                let release = try await fetchLatest()
                handle(release, userInitiated: userInitiated)
            } catch {
                if userInitiated { showError("Couldn't check for updates", error) }
            }
        }
    }

    private func fetchLatest() async throws -> Release {
        var req = URLRequest(url: URL(string: "https://api.github.com/repos/\(repository)/releases/latest")!)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("Chell-Updater", forHTTPHeaderField: "User-Agent")
        req.cachePolicy = .reloadIgnoringLocalCacheData
        let (data, resp) = try await URLSession.shared.data(for: req)
        if let http = resp as? HTTPURLResponse, http.statusCode != 200 {
            throw http.statusCode == 404 ? UpdateError.noReleases : UpdateError.http(http.statusCode)
        }
        return try JSONDecoder().decode(Release.self, from: data)
    }

    @MainActor
    private func handle(_ release: Release, userInitiated: Bool) {
        let current = UpdateChecker.currentBuild
        let newer: Bool
        if let latest = release.buildNumber, let current { newer = latest > current } else { newer = current == nil }
        let skipped = UserDefaults.standard.string(forKey: "skippedUpdateTag")

        guard newer, !release.draft, !release.prerelease else {
            if userInitiated {
                let a = NSAlert()
                a.messageText = "Chell is up to date"
                a.informativeText = "You have version \(UpdateChecker.currentVersion), the newest release."
                a.runModal()
            }
            return
        }
        if !userInitiated && skipped == release.tag_name { return }

        let a = NSAlert()
        a.messageText = "A new version of Chell is available"
        a.informativeText = "Chell \(release.displayVersion) is available. You have \(UpdateChecker.currentVersion)"
            + (current == nil ? " (a development build)." : ".")
            + "\n\nInstalling restarts Chell. Your windows and tabs are restored, but running programs are stopped."
        a.addButton(withTitle: "Install and Relaunch")
        a.addButton(withTitle: "View Release")
        a.addButton(withTitle: "Later")
        if !userInitiated {
            a.showsSuppressionButton = true
            a.suppressionButton?.title = "Skip this version"
        }
        let resp = a.runModal()
        if a.suppressionButton?.state == .on { UserDefaults.standard.set(release.tag_name, forKey: "skippedUpdateTag") }
        switch resp {
        case .alertFirstButtonReturn: install(release)
        case .alertSecondButtonReturn: if let u = URL(string: release.html_url) { NSWorkspace.shared.open(u) }
        default: break
        }
    }

    // MARK: - Install

    @MainActor
    private func install(_ release: Release) {
        guard let zip = release.assets.first(where: { $0.name.hasSuffix(".zip") }),
              let zipURL = URL(string: zip.browser_download_url) else { showError("Couldn't install the update", UpdateError.noAsset); return }
        let sumURL = release.assets.first(where: { $0.name == zip.name + ".sha256" }).flatMap { URL(string: $0.browser_download_url) }
        let dest = Bundle.main.bundleURL
        guard FileManager.default.isWritableFile(atPath: dest.deletingLastPathComponent().path) else {
            showError("Couldn't install the update", UpdateError.notWritable(dest.deletingLastPathComponent().path)); return
        }
        showProgress("Downloading Chell \(release.displayVersion)…")
        Task { @MainActor in
            do {
                let app = try await download(zipURL, checksum: sumURL)
                hideProgress()
                stagedApp = app
                // Swap the bundle once Chell has quit (session is saved on the way out).
                NSApp.terminate(nil)
                // If the user cancelled quitting, keep the staged update for the next quit.
            } catch {
                hideProgress()
                showError("Couldn't install the update", error)
            }
        }
    }

    private func download(_ url: URL, checksum: URL?) async throws -> URL {
        let (file, resp) = try await URLSession.shared.download(from: url)
        if let http = resp as? HTTPURLResponse, http.statusCode != 200 { throw UpdateError.http(http.statusCode) }
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("ChellUpdate-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        let zip = work.appendingPathComponent("Chell.zip")
        try FileManager.default.moveItem(at: file, to: zip)

        if let checksum {
            let (sumData, _) = try await URLSession.shared.data(from: checksum)
            let expected = String(decoding: sumData, as: UTF8.self).split(separator: " ").first.map(String.init)?.lowercased()
            let actual = SHA256.hash(data: try Data(contentsOf: zip)).map { String(format: "%02x", $0) }.joined()
            guard expected == actual else { throw UpdateError.checksumMismatch }
        }

        try run("/usr/bin/ditto", ["-x", "-k", zip.path, work.path])
        let app = work.appendingPathComponent("Chell.app")
        guard FileManager.default.fileExists(atPath: app.appendingPathComponent("Contents/MacOS/Chell").path),
              Bundle(url: app)?.bundleIdentifier == Bundle.main.bundleIdentifier else { throw UpdateError.badArchive }
        guard (try? run("/usr/bin/codesign", ["--verify", "--deep", "--strict", app.path])) != nil else { throw UpdateError.signatureInvalid }
        return app
    }

    @discardableResult
    private func run(_ tool: String, _ args: [String]) throws -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw UpdateError.badArchive }
        return p.terminationStatus
    }

    /// Called from applicationWillTerminate: hands the swap to a tiny script that waits for
    /// Chell to exit, replaces the bundle and opens the new version.
    func applyStagedUpdateOnExit() {
        guard let staged = stagedApp else { return }
        let dest = Bundle.main.bundleURL.path
        let script = """
        pid=$1; new=$2; dest=$3
        for i in $(seq 1 300); do kill -0 "$pid" 2>/dev/null || break; sleep 0.1; done
        rm -rf "$dest.old"
        mv "$dest" "$dest.old" && mv "$new" "$dest" && rm -rf "$dest.old" || { [ -d "$dest" ] || mv "$dest.old" "$dest"; }
        open "$dest"
        """
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", script, "chell-update", String(getpid()), staged.path, dest]
        try? p.run()
    }

    // MARK: - UI helpers

    @MainActor
    private func showProgress(_ text: String) {
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 320, height: 84), styleMask: [.titled, .hudWindow, .utilityWindow],
                            backing: .buffered, defer: false)
        panel.title = "Software Update"
        let label = NSTextField(labelWithString: text)
        let spinner = NSProgressIndicator()
        spinner.style = .bar
        spinner.isIndeterminate = true
        spinner.startAnimation(nil)
        let stack = NSStackView(views: [label, spinner])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.edgeInsets = NSEdgeInsets(top: 16, left: 20, bottom: 16, right: 20)
        spinner.widthAnchor.constraint(equalToConstant: 280).isActive = true
        panel.contentView = stack
        panel.center()
        panel.makeKeyAndOrderFront(nil)
        progressWindow = panel
    }

    @MainActor
    private func hideProgress() {
        progressWindow?.close()
        progressWindow = nil
    }

    @MainActor
    private func showError(_ title: String, _ error: Error) {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = error.localizedDescription
        a.alertStyle = .warning
        a.runModal()
    }
}
