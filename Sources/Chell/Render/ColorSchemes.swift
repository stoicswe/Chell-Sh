import AppKit

/// A named color scheme with a light and a dark variant; the variant follows the app's
/// appearance (system, or the Light/Dark choice in Settings).
struct ColorScheme: Identifiable {
    let id: String
    let name: String
    let light: Theme
    let dark: Theme
}

private func theme(_ dark: Bool, fg: UInt32, bg: UInt32, cursor: UInt32, selection: UInt32, _ ansi: [UInt32]) -> Theme {
    precondition(ansi.count == 16)
    return Theme(foreground: .init(fg), background: .init(bg), cursor: .init(cursor), selection: .init(selection),
                 ansi: ansi.map(Theme.RGB.init), isDark: dark)
}

/// Schemes match the syntax themes offered by Minimalist, paired into light/dark families.
enum ColorSchemes {
    static let defaultID = "default"

    static let all: [ColorScheme] = [
        ColorScheme(id: "default", name: "Default", light: .light, dark: .dark),

        ColorScheme(id: "atom-one", name: "Atom One",
            light: theme(false, fg: 0x383A42, bg: 0xFAFAFA, cursor: 0x526FFF, selection: 0xE5E5E6, [
                0x383A42, 0xE45649, 0x50A14F, 0xC18401, 0x4078F2, 0xA626A4, 0x0184BC, 0xA0A1A7,
                0x696C77, 0xCA1243, 0x50A14F, 0x986801, 0x4078F2, 0xA626A4, 0x0997B3, 0x4F525E]),
            dark: theme(true, fg: 0xABB2BF, bg: 0x282C34, cursor: 0x528BFF, selection: 0x3E4451, [
                0x3F4451, 0xE06C75, 0x98C379, 0xD19A66, 0x61AFEF, 0xC678DD, 0x56B6C2, 0xABB2BF,
                0x5C6370, 0xFF7A85, 0xB5E890, 0xE5C07B, 0x7CC2FF, 0xDE9BF0, 0x6FD1DC, 0xFFFFFF])),

        ColorScheme(id: "github", name: "GitHub",
            light: theme(false, fg: 0x24292F, bg: 0xFFFFFF, cursor: 0x0969DA, selection: 0xC8E1FF, [
                0x24292F, 0xCF222E, 0x116329, 0x4D2D00, 0x0969DA, 0x8250DF, 0x1B7C83, 0x6E7781,
                0x57606A, 0xA40E26, 0x1A7F37, 0x633C01, 0x218BFF, 0xA475F9, 0x3192AA, 0x8C959F]),
            dark: theme(true, fg: 0xE6EDF3, bg: 0x0D1117, cursor: 0x58A6FF, selection: 0x264F78, [
                0x484F58, 0xFF7B72, 0x3FB950, 0xD29922, 0x58A6FF, 0xBC8CFF, 0x39C5CF, 0xB1BAC4,
                0x6E7681, 0xFFA198, 0x56D364, 0xE3B341, 0x79C0FF, 0xD2A8FF, 0x56D4DD, 0xFFFFFF])),

        ColorScheme(id: "xcode", name: "Xcode",
            light: theme(false, fg: 0x262626, bg: 0xFFFFFF, cursor: 0x0F68A0, selection: 0xB4D8FD, [
                0x262626, 0xD12F1B, 0x3E8087, 0x78492A, 0x0F68A0, 0xAD3DA4, 0x0B4F79, 0x8A99A6,
                0x6C7986, 0xE0402C, 0x23575C, 0x956232, 0x0B4F79, 0x804FB8, 0x4B21B0, 0x3F3F3F]),
            dark: theme(true, fg: 0xDFDFE0, bg: 0x292A30, cursor: 0x6BDFFF, selection: 0x515B70, [
                0x414453, 0xFF8170, 0x78C2B3, 0xD9C97C, 0x4EB0CC, 0xFF7AB2, 0x6BDFFF, 0xDFDFE0,
                0x7F8C98, 0xFF9B8C, 0x8FD9CA, 0xE8DA97, 0x6BC6E0, 0xFF9AC6, 0x9BE9FF, 0xFFFFFF])),

        ColorScheme(id: "visual-studio", name: "Visual Studio",
            light: theme(false, fg: 0x333333, bg: 0xFFFFFF, cursor: 0x0451A5, selection: 0xADD6FF, [
                0x000000, 0xCD3131, 0x00BC00, 0x949800, 0x0451A5, 0xBC05BC, 0x0598BC, 0x555555,
                0x666666, 0xE04848, 0x14CE14, 0xB5BA00, 0x0B66C9, 0xD21DD2, 0x0AA8D0, 0x3A3A3A]),
            dark: theme(true, fg: 0xD4D4D4, bg: 0x1E1E1E, cursor: 0xAEAFAD, selection: 0x264F78, [
                0x000000, 0xCD3131, 0x0DBC79, 0xE5E510, 0x2472C8, 0xBC3FBC, 0x11A8CD, 0xE5E5E5,
                0x666666, 0xF14C4C, 0x23D18B, 0xF5F543, 0x3B8EEA, 0xD670D6, 0x29B8DB, 0xFFFFFF])),

        ColorScheme(id: "solarized", name: "Solarized",
            light: theme(false, fg: 0x586E75, bg: 0xFDF6E3, cursor: 0x268BD2, selection: 0xEEE8D5, [
                0x073642, 0xDC322F, 0x859900, 0xB58900, 0x268BD2, 0xD33682, 0x2AA198, 0x93A1A1,
                0x586E75, 0xCB4B16, 0x859900, 0xB58900, 0x268BD2, 0x6C71C4, 0x2AA198, 0x657B83]),
            dark: theme(true, fg: 0x93A1A1, bg: 0x002B36, cursor: 0x93A1A1, selection: 0x073642, [
                0x073642, 0xDC322F, 0x859900, 0xB58900, 0x268BD2, 0xD33682, 0x2AA198, 0xEEE8D5,
                0x586E75, 0xCB4B16, 0x9DB300, 0xD0A000, 0x45A2E6, 0x6C71C4, 0x35C2B6, 0xFDF6E3])),

        ColorScheme(id: "tomorrow", name: "Tomorrow",
            light: theme(false, fg: 0x4D4D4C, bg: 0xFFFFFF, cursor: 0x4271AE, selection: 0xD6D6D6, [
                0x1D1F21, 0xC82829, 0x718C00, 0xB38F00, 0x4271AE, 0x8959A8, 0x3E999F, 0x8E908C,
                0x6A6C68, 0xF5871F, 0x8AAA00, 0xC99E00, 0x5A8AC8, 0xA270C2, 0x4FB2B8, 0x3A3A39]),
            dark: theme(true, fg: 0xCCCCCC, bg: 0x2D2D2D, cursor: 0xCCCCCC, selection: 0x515151, [
                0x393939, 0xF2777A, 0x99CC99, 0xFFCC66, 0x6699CC, 0xCC99CC, 0x66CCCC, 0xCCCCCC,
                0x999999, 0xF99157, 0xB0DBB0, 0xFFDB8C, 0x8AB4DE, 0xDDB6DD, 0x8ADEDE, 0xFFFFFF])),

        ColorScheme(id: "tomorrow-night-bright", name: "Tomorrow Night Bright",
            light: theme(false, fg: 0x1D1F21, bg: 0xFFFFFF, cursor: 0x3B6CC2, selection: 0xD6D6D6, [
                0x1D1F21, 0xC82829, 0x5F7A00, 0xB38B00, 0x3B6CC2, 0x8959A8, 0x2F8A90, 0x8E908C,
                0x5A5C58, 0xD54E53, 0x718C00, 0xC99E00, 0x4271AE, 0xA270C2, 0x3E999F, 0x2D2D2D]),
            dark: theme(true, fg: 0xEAEAEA, bg: 0x000000, cursor: 0xEAEAEA, selection: 0x424242, [
                0x2A2A2A, 0xD54E53, 0xB9CA4A, 0xE7C547, 0x7AA6DA, 0xC397D8, 0x70C0B1, 0xEAEAEA,
                0x969896, 0xE78C45, 0xCEDC6A, 0xF0D56E, 0x9DBFE6, 0xD6B3E6, 0x91D3C7, 0xFFFFFF])),

        ColorScheme(id: "monokai", name: "Monokai",
            light: theme(false, fg: 0x272822, bg: 0xFAFAF8, cursor: 0xD7266A, selection: 0xE6E6E0, [
                0x272822, 0xD7266A, 0x5F8C0B, 0x9C8B00, 0x0F8AA8, 0x7E5BD6, 0x0F8F84, 0x8A8A80,
                0x75715E, 0xE5532F, 0x73A512, 0xB8A400, 0x1AA2C4, 0x9475E8, 0x14A89B, 0x49483E]),
            dark: theme(true, fg: 0xF8F8F2, bg: 0x272822, cursor: 0xF8F8F0, selection: 0x49483E, [
                0x3E3D32, 0xF92672, 0xA6E22E, 0xE6DB74, 0x66D9EF, 0xAE81FF, 0x66D9EF, 0xF8F8F2,
                0x75715E, 0xFD971F, 0xBDF156, 0xF1E99A, 0x8BE3F4, 0xC4A3FF, 0xA1EFE4, 0xFFFFFF])),

        ColorScheme(id: "dracula", name: "Dracula",
            light: theme(false, fg: 0x1F1F1F, bg: 0xFFFBEB, cursor: 0x644AC9, selection: 0xCFCFDE, [
                0x1F1F1F, 0xCB3A2A, 0x14710A, 0x846E15, 0x644AC9, 0xA3144D, 0x036A96, 0x6C664B,
                0x6C664B, 0xD9563E, 0x1D8A12, 0xA34D14, 0x7A62D8, 0xBF2A66, 0x0A82B3, 0x3A3A3A]),
            dark: theme(true, fg: 0xF8F8F2, bg: 0x282A36, cursor: 0xF8F8F2, selection: 0x44475A, [
                0x21222C, 0xFF5555, 0x50FA7B, 0xF1FA8C, 0xBD93F9, 0xFF79C6, 0x8BE9FD, 0xF8F8F2,
                0x6272A4, 0xFF6E6E, 0x69FF94, 0xFFFFA5, 0xD6ACFF, 0xFF92DF, 0xA4FFFF, 0xFFFFFF])),

        ColorScheme(id: "nord", name: "Nord",
            light: theme(false, fg: 0x2E3440, bg: 0xECEFF4, cursor: 0x5E81AC, selection: 0xD8DEE9, [
                0x3B4252, 0xBF616A, 0x5E8A4A, 0xA77F22, 0x5E81AC, 0x9A6B95, 0x3B8A9C, 0x7B8394,
                0x4C566A, 0xD08770, 0x6E9C58, 0xB98F2F, 0x6C91BF, 0xB48EAD, 0x4C9FB3, 0x434C5E]),
            dark: theme(true, fg: 0xD8DEE9, bg: 0x2E3440, cursor: 0xD8DEE9, selection: 0x434C5E, [
                0x3B4252, 0xBF616A, 0xA3BE8C, 0xEBCB8B, 0x81A1C1, 0xB48EAD, 0x88C0D0, 0xE5E9F0,
                0x4C566A, 0xD08770, 0xB5CEA0, 0xF0D8A8, 0x9DB6D0, 0xC6A7C1, 0x8FBCBB, 0xECEFF4])),
    ]

    static func scheme(id: String) -> ColorScheme {
        all.first { $0.id == id } ?? all[0]
    }
}

/// Cursor colors: Minimalist's accent presets.
struct CursorPreset: Identifiable {
    let id: String
    let name: String
    let color: Theme.RGB
}

enum CursorPresets {
    static let themeID = "theme"
    static let customID = "custom"

    static let all: [CursorPreset] = [
        CursorPreset(id: "matcha", name: "Matcha", color: rgb(0.55, 0.72, 0.42)),
        CursorPreset(id: "sakura", name: "Sakura", color: rgb(0.91, 0.65, 0.71)),
        CursorPreset(id: "ai", name: "Ai", color: rgb(0.36, 0.49, 0.65)),
        CursorPreset(id: "kintsugi", name: "Kintsugi", color: rgb(0.83, 0.63, 0.33)),
        CursorPreset(id: "hinoki", name: "Hinoki", color: rgb(0.79, 0.57, 0.37)),
        CursorPreset(id: "yugen", name: "Yūgen", color: rgb(0.48, 0.42, 0.58)),
        CursorPreset(id: "shibui", name: "Shibui", color: rgb(0.43, 0.64, 0.59)),
        CursorPreset(id: "sumi", name: "Sumi", color: rgb(0.30, 0.32, 0.36)),
        CursorPreset(id: "ataraxia", name: "Ataraxia", color: rgb(0.50, 0.62, 0.72)),
    ]

    private static func rgb(_ r: Double, _ g: Double, _ b: Double) -> Theme.RGB {
        Theme.RGB(r: UInt8((r * 255).rounded()), g: UInt8((g * 255).rounded()), b: UInt8((b * 255).rounded()))
    }

    /// The cursor color chosen in Settings, or nil to use the scheme's own.
    static func selected(_ settings: AppSettings) -> Theme.RGB? {
        switch settings.cursorColorID {
        case themeID: return nil
        case customID: return Theme.RGB(hexString: settings.customCursorColor)
        default: return all.first { $0.id == settings.cursorColorID }?.color
        }
    }
}

extension Theme.RGB {
    init?(hexString: String) {
        let s = hexString.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "#", with: "")
        guard s.count == 6, let v = UInt32(s, radix: 16) else { return nil }
        self.init(v)
    }

    var hexString: String { String(format: "#%02X%02X%02X", r, g, b) }

    init(_ color: NSColor) {
        let c = color.usingColorSpace(.sRGB) ?? .white
        self.init(r: UInt8((c.redComponent * 255).rounded()), g: UInt8((c.greenComponent * 255).rounded()),
                  b: UInt8((c.blueComponent * 255).rounded()))
    }
}
