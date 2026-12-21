import AppKit
import Carbon

/// Turns Secure Keyboard Entry on only while the focused tab is at a password prompt
/// (the program on the terminal has echo off in canonical mode, as sudo, ssh and passwd do),
/// and off again as soon as it is not, or when Chell is not the active app.
///
/// Keeping it off the rest of the time matters: while it is on, other apps (text expanders,
/// accessibility tools, input methods) cannot see any keystrokes system-wide.
final class SecureInputController {
    static let shared = SecureInputController()

    private(set) var isEnabled = false
    private var timer: Timer?
    /// Returns the session whose keystrokes are currently being typed, if any.
    var focusedSession: () -> TerminalSession? = { nil }
    private var lastSession: TerminalSession?

    private init() {
        let nc = NotificationCenter.default
        nc.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in self?.refresh() }
        nc.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in self?.refresh() }
        nc.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { [weak self] _ in self?.refresh() }
        nc.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in self?.set(false) }
        // Prompts can change echo state without printing anything, so poll lightly as well.
        timer = Timer.scheduledTimer(withTimeInterval: 0.35, repeats: true) { [weak self] _ in self?.refresh() }
        timer?.tolerance = 0.1
    }

    func refresh() {
        let session = AppSettings.shared.automaticSecureInput ? focusedSession() : nil
        let wantOn = NSApp.isActive && (session?.isPasswordPrompt ?? false)
        if lastSession !== session, let old = lastSession {
            old.isSecureInput = false
            old.view.setSecureInputBadge(false)
        }
        lastSession = session
        if let session, session.isSecureInput != wantOn {
            session.isSecureInput = wantOn
            session.view.setSecureInputBadge(wantOn)
        }
        set(wantOn)
    }

    private func set(_ on: Bool) {
        guard on != isEnabled else { return }
        isEnabled = on
        if on { EnableSecureEventInput() } else { DisableSecureEventInput() }
        NotificationCenter.default.post(name: SecureInputController.didChange, object: self)
    }

    static let didChange = Notification.Name("ChellSecureInputDidChange")
}
