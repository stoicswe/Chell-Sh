import AppKit
import Observation

enum ThemeMode: String, CaseIterable, Identifiable {
    case system, light, dark
    var id: String { rawValue }
    var label: String {
        switch self {
        case .system: "Match System"
        case .light: "Light"
        case .dark: "Dark"
        }
    }
}

/// User preferences, persisted in UserDefaults.
@Observable
final class AppSettings {
    static let shared = AppSettings()
    @ObservationIgnored private let d = UserDefaults.standard

    var theme: ThemeMode { didSet { d.set(theme.rawValue, forKey: "theme"); notify() } }
    var fontName: String { didSet { d.set(fontName, forKey: "fontName"); notify() } }
    var fontSize: Double { didSet { d.set(fontSize, forKey: "fontSize"); notify() } }
    var lineSpacing: Double { didSet { d.set(lineSpacing, forKey: "lineSpacing"); notify() } }
    /// 0 = fully clear glass, 1 = opaque theme background.
    var backgroundOpacity: Double { didSet { d.set(backgroundOpacity, forKey: "backgroundOpacity"); notify() } }
    var cursorBlink: Bool { didSet { d.set(cursorBlink, forKey: "cursorBlink"); notify() } }
    var optionAsMeta: Bool { didSet { d.set(optionAsMeta, forKey: "optionAsMeta") } }
    var aiTabOrganization: Bool { didSet { d.set(aiTabOrganization, forKey: "aiTabOrganization"); notify() } }
    var automaticSecureInput: Bool { didSet { d.set(automaticSecureInput, forKey: "automaticSecureInput"); notify() } }
    var shellIntegration: Bool { didSet { d.set(shellIntegration, forKey: "shellIntegration") } }
    var syntaxHighlighting: Bool { didSet { d.set(syntaxHighlighting, forKey: "syntaxHighlighting") } }
    var autosuggestions: Bool { didSet { d.set(autosuggestions, forKey: "autosuggestions") } }
    var scrollbackLines: Int { didSet { d.set(scrollbackLines, forKey: "scrollbackLines") } }

    private init() {
        d.register(defaults: [
            "theme": ThemeMode.system.rawValue,
            "fontName": "",
            "fontSize": 13.0,
            "lineSpacing": 1.15,
            "backgroundOpacity": 0.35,
            "cursorBlink": false,
            "optionAsMeta": false,
            "aiTabOrganization": true,
            "automaticSecureInput": true,
            "shellIntegration": true,
            "syntaxHighlighting": true,
            "autosuggestions": true,
            "scrollbackLines": 10_000,
        ])
        theme = ThemeMode(rawValue: d.string(forKey: "theme") ?? "") ?? .system
        fontName = d.string(forKey: "fontName") ?? ""
        fontSize = d.double(forKey: "fontSize")
        lineSpacing = d.double(forKey: "lineSpacing")
        backgroundOpacity = d.double(forKey: "backgroundOpacity")
        cursorBlink = d.bool(forKey: "cursorBlink")
        optionAsMeta = d.bool(forKey: "optionAsMeta")
        aiTabOrganization = d.bool(forKey: "aiTabOrganization")
        automaticSecureInput = d.bool(forKey: "automaticSecureInput")
        shellIntegration = d.bool(forKey: "shellIntegration")
        syntaxHighlighting = d.bool(forKey: "syntaxHighlighting")
        autosuggestions = d.bool(forKey: "autosuggestions")
        scrollbackLines = d.integer(forKey: "scrollbackLines")
    }

    static let didChange = Notification.Name("ChellSettingsDidChange")
    private func notify() { NotificationCenter.default.post(name: AppSettings.didChange, object: self) }

    var font: NSFont {
        let size = CGFloat(min(max(fontSize, 8), 40))
        if !fontName.isEmpty, let f = NSFont(name: fontName, size: size) { return f }
        return NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
    }

    var appearance: NSAppearance? {
        switch theme {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }
}
