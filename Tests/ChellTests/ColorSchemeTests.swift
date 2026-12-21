import Testing
@testable import Chell

private func lin(_ c: UInt8) -> Double {
    let v = Double(c) / 255
    return v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
}
private func lum(_ c: Theme.RGB) -> Double { 0.2126 * lin(c.r) + 0.7152 * lin(c.g) + 0.0722 * lin(c.b) }
private func contrast(_ a: Theme.RGB, _ b: Theme.RGB) -> Double {
    let (x, y) = (lum(a), lum(b))
    return (max(x, y) + 0.05) / (min(x, y) + 0.05)
}

@Test func everySchemeHasReadableLightAndDarkVariants() {
    #expect(ColorSchemes.all.first?.id == "default")
    #expect(Set(ColorSchemes.all.map(\.id)).count == ColorSchemes.all.count)
    for s in ColorSchemes.all {
        for (variant, t) in [("light", s.light), ("dark", s.dark)] {
            #expect(t.isDark == (variant == "dark"), "\(s.name) \(variant) isDark")
            #expect(t.ansi.count == 16)
            #expect(contrast(t.foreground, t.background) >= 4.5, "\(s.name) \(variant) text contrast")
            // Normal colors red…cyan must stay legible on the background.
            for i in 1...6 {
                let c = contrast(t.ansi[i], t.background)
                #expect(c >= 2.0, "\(s.name) \(variant) ansi \(i) contrast \(c)")
            }
        }
    }
}

@Test func cursorHexRoundTrip() {
    #expect(Theme.RGB(hexString: "#8BB86B")?.hexString == "#8BB86B")
    #expect(Theme.RGB(hexString: "nope") == nil)
}

import Foundation

@Test func selectionFollowsCursorPreset() {
    let s = AppSettings.shared
    let saved = (s.cursorColorID, s.colorSchemeID)
    defer { s.cursorColorID = saved.0; s.colorSchemeID = saved.1 }
    s.colorSchemeID = "default"
    s.cursorColorID = CursorPresets.themeID
    let dark = NSAppearance(named: .darkAqua)!
    #expect(Theme.current(for: dark).selection == Theme.dark.selection)
    s.cursorColorID = "sakura"
    let t = Theme.current(for: dark)
    let sakura = CursorPresets.all.first { $0.id == "sakura" }!.color
    #expect(t.cursor == sakura)
    #expect(t.selection == sakura.mixed(with: t.background, amount: 0.45))
}

import AppKit

@Test func monospacedFontPicker() {
    #expect(MonospacedFonts.families.contains("Menlo"))
    #expect(!MonospacedFonts.families.contains("SF Mono"))
    #expect(MonospacedFonts.families.allSatisfy { !$0.hasPrefix(".") })
    let menlo = MonospacedFonts.regularFontName(family: "Menlo")
    #expect(menlo == "Menlo-Regular")
    #expect(MonospacedFonts.family(ofFontNamed: menlo ?? "") == "Menlo")
    #expect(MonospacedFonts.family(ofFontNamed: "") == nil)
}
