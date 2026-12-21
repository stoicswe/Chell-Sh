import AppKit

/// A color scheme: 16 ANSI colors plus UI colors. Light and dark variants follow the appearance.
struct Theme {
    var foreground: RGB
    var background: RGB
    var cursor: RGB
    var selection: RGB
    var ansi: [RGB]   // 16 entries
    var isDark: Bool

    struct RGB: Equatable {
        var r: UInt8, g: UInt8, b: UInt8
        init(_ hex: UInt32) { r = UInt8(hex >> 16 & 0xff); g = UInt8(hex >> 8 & 0xff); b = UInt8(hex & 0xff) }
        init(r: UInt8, g: UInt8, b: UInt8) { self.r = r; self.g = g; self.b = b }
        var cgColor: CGColor { CGColor(srgbRed: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255, alpha: 1) }
        var nsColor: NSColor { NSColor(srgbRed: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255, alpha: 1) }
        var tuple: (UInt8, UInt8, UInt8) { (r, g, b) }
        /// Blends toward `other` by `amount` (0 = self, 1 = other).
        func mixed(with other: RGB, amount: Double) -> RGB {
            func m(_ a: UInt8, _ b: UInt8) -> UInt8 { UInt8((Double(a) * (1 - amount) + Double(b) * amount).rounded()) }
            return RGB(r: m(r, other.r), g: m(g, other.g), b: m(b, other.b))
        }
        var luminance: Double { (0.2126 * Double(r) + 0.7152 * Double(g) + 0.0722 * Double(b)) / 255 }
    }

    static let dark = Theme(
        foreground: RGB(0xE8E8ED), background: RGB(0x141418), cursor: RGB(0xA8C8FF), selection: RGB(0x3A5A8C),
        ansi: [0x1C1C1E, 0xFF6B6B, 0x5AD17A, 0xF5C451, 0x5AA9FF, 0xC987FF, 0x4FD1D9, 0xD1D1D6,
               0x6E6E73, 0xFF8A8A, 0x7BE495, 0xFFD97A, 0x82BFFF, 0xDAA6FF, 0x7FE3E9, 0xFFFFFF].map(RGB.init),
        isDark: true)

    static let light = Theme(
        foreground: RGB(0x1C1C1E), background: RGB(0xF7F7FA), cursor: RGB(0x2F6FE0), selection: RGB(0xB4CCF5),
        ansi: [0x1C1C1E, 0xC9302C, 0x1E8E3E, 0x9A6700, 0x0B5FD6, 0x8E3FC9, 0x00808C, 0x8E8E93,
               0x6E6E73, 0xE0484D, 0x2A9F4A, 0xB37E00, 0x2F7BFF, 0xA855E0, 0x0096A6, 0x48484A].map(RGB.init),
        isDark: false)

    /// The selected color scheme's variant for this appearance, with the cursor color override.
    static func current(for appearance: NSAppearance) -> Theme {
        let settings = AppSettings.shared
        let scheme = ColorSchemes.scheme(id: settings.colorSchemeID)
        var t = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? scheme.dark : scheme.light
        if let cursor = CursorPresets.selected(settings) {
            t.cursor = cursor
            // Selection takes the cursor color, mixed toward the background so text stays readable.
            t.selection = cursor.mixed(with: t.background, amount: t.isDark ? 0.45 : 0.6)
        }
        return t
    }

    /// The 256-color palette entry.
    func paletteColor(_ i: Int, overrides: [Int: (UInt8, UInt8, UInt8)]) -> RGB {
        if let o = overrides[i] { return RGB(r: o.0, g: o.1, b: o.2) }
        if i < 16 { return ansi[i] }
        if i < 232 {
            let n = i - 16
            let steps: [UInt8] = [0, 95, 135, 175, 215, 255]
            return RGB(r: steps[n / 36], g: steps[(n / 6) % 6], b: steps[n % 6])
        }
        let v = UInt8(8 + (i - 232) * 10)
        return RGB(r: v, g: v, b: v)
    }
}
