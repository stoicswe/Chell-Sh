import SwiftUI

struct SettingsView: View {
    @Bindable var settings = AppSettings.shared
    @State private var aiStatus = TabOrganizer.availabilityDescription

    /// The picker shows families; the setting stores the family's regular PostScript name.
    private var fontFamilyBinding: Binding<String> {
        Binding(
            get: { MonospacedFonts.family(ofFontNamed: settings.fontName) ?? "" },
            set: { settings.fontName = $0.isEmpty ? "" : (MonospacedFonts.regularFontName(family: $0) ?? "") })
    }

    private var customCursorBinding: Binding<Color> {
        Binding(
            get: { Color(nsColor: (Theme.RGB(hexString: settings.customCursorColor) ?? Theme.RGB(0x8BB86B)).nsColor) },
            set: { settings.customCursorColor = Theme.RGB(NSColor($0)).hexString })
    }

    private func swatch(_ c: Theme.RGB?) -> some View {
        Image(nsImage: SchemeSwatch.dot(c?.nsColor))
    }

    var body: some View {
        TabView {
            Form {
                Picker("Tabs", selection: $settings.tabLayout) {
                    ForEach(TabLayout.allCases) { Text($0.label).tag($0) }
                }
                Toggle("Reopen windows and tabs when Chell starts", isOn: $settings.restoreSessions)
                Toggle("Include scrollback", isOn: $settings.restoreScrollback)
                    .disabled(!settings.restoreSessions)
                Text("Restored tabs start a fresh shell in their old folder. Saved scrollback (up to \(SessionStore.maxHistoryLines) lines per tab) is stored only on this Mac, readable only by you.")
                    .font(.footnote).foregroundStyle(.secondary)
                Divider()
                Toggle("Check for updates automatically", isOn: $settings.automaticUpdateChecks)
                HStack {
                    Text("Version \(UpdateChecker.currentVersion)").foregroundStyle(.secondary)
                    Spacer()
                    Button("Check Now") { UpdateChecker.shared.check(userInitiated: true) }
                }
            }
            .tabItem { Label("General", systemImage: "gearshape") }

            Form {
                Picker("Appearance", selection: $settings.theme) {
                    ForEach(ThemeMode.allCases) { Text($0.label).tag($0) }
                }
                Picker("Color scheme", selection: $settings.colorSchemeID) {
                    ForEach(ColorSchemes.all) { scheme in
                        HStack {
                            SchemeSwatch(theme: scheme.light)
                            SchemeSwatch(theme: scheme.dark)
                            Text(scheme.name)
                        }
                        .tag(scheme.id)
                    }
                }
                .pickerStyle(.menu)
                Picker("Cursor color", selection: $settings.cursorColorID) {
                    Label { Text("Scheme Default") } icon: { swatch(nil) }.tag(CursorPresets.themeID)
                    Divider()
                    ForEach(CursorPresets.all) { p in
                        Label { Text(p.name) } icon: { swatch(p.color) }.tag(p.id)
                    }
                    Divider()
                    Label { Text("Custom") } icon: { swatch(Theme.RGB(hexString: settings.customCursorColor)) }.tag(CursorPresets.customID)
                }
                if settings.cursorColorID == CursorPresets.customID {
                    ColorPicker("Custom cursor color", selection: customCursorBinding, supportsOpacity: false)
                }
                Slider(value: $settings.backgroundOpacity, in: 0...1) { Text("Background tint") }
                    minimumValueLabel: { Image(systemName: "circle.dotted") }
                    maximumValueLabel: { Image(systemName: "circle.fill") }
                Picker("Font", selection: fontFamilyBinding) {
                    Text("SF Mono (Default)").tag("")
                    Divider()
                    ForEach(MonospacedFonts.families, id: \.self) { family in
                        Text(family).font(.custom(family, size: 13)).tag(family)
                    }
                }
                if !settings.fontName.isEmpty, !MonospacedFonts.isInstalled(settings.fontName) {
                    Text("“\(settings.fontName)” isn't installed, so the default font is used.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Stepper("Font size: \(Int(settings.fontSize)) pt", value: $settings.fontSize, in: 8...40, step: 1)
                Text("ls -la ~/src  →  {} [] () 0O 1lI")
                    .font(Font(settings.font))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if !settings.fontName.isEmpty || settings.fontSize != 13 {
                    Button("Use Default Font") { settings.fontName = ""; settings.fontSize = 13 }
                }
                Slider(value: $settings.lineSpacing, in: 1.0...1.6) { Text("Line spacing") }
                Toggle("Blinking cursor", isOn: $settings.cursorBlink)
            }
            .tabItem { Label("Appearance", systemImage: "paintpalette") }

            Form {
                Toggle("Shell integration", isOn: $settings.shellIntegration)
                Toggle("Syntax highlighting while typing", isOn: $settings.syntaxHighlighting)
                    .disabled(!settings.shellIntegration)
                Toggle("Suggestions from history (→ to accept)", isOn: $settings.autosuggestions)
                    .disabled(!settings.shellIntegration)
                Toggle("Use Option as Meta key", isOn: $settings.optionAsMeta)
                Stepper("Scrollback: \(settings.scrollbackLines) lines", value: $settings.scrollbackLines, in: 1000...200_000, step: 1000)
                Text("Shell changes apply to new tabs. Chell steps aside for zsh-syntax-highlighting and zsh-autosuggestions if you already use them.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            .tabItem { Label("Shell", systemImage: "terminal") }

            Form {
                Toggle("Name and group tabs with Apple Intelligence", isOn: $settings.aiTabOrganization)
                Text(aiStatus).font(.footnote).foregroundStyle(.secondary)
                Text("Tab details (folder, program and recent commands) are processed on this Mac by the on-device model and never leave it.")
                    .font(.footnote).foregroundStyle(.secondary)
                Divider()
                Toggle("Secure Keyboard Entry at password prompts", isOn: $settings.automaticSecureInput)
                Text("Chell turns Secure Keyboard Entry on only while a program is asking for a password, and off again right after, so other apps can't read what you type there.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            .tabItem { Label("Intelligence & Privacy", systemImage: "sparkles") }
        }
        .formStyle(.grouped)
        .frame(width: 520, height: 400)
        .onAppear { aiStatus = TabOrganizer.availabilityDescription }
    }
}


/// A tiny preview of a scheme variant: its background with four accent colors.
struct SchemeSwatch: View {
    let theme: Theme

    var body: some View {
        Image(nsImage: SchemeSwatch.image(theme))
    }

    /// Menus render images, not arbitrary views, so swatches are drawn as NSImages.
    static func image(_ t: Theme) -> NSImage {
        NSImage(size: NSSize(width: 34, height: 14), flipped: false) { r in
            NSBezierPath(roundedRect: r.insetBy(dx: 0.5, dy: 0.5), xRadius: 3.5, yRadius: 3.5).fill(with: t.background.nsColor)
            NSColor.separatorColor.setStroke()
            NSBezierPath(roundedRect: r.insetBy(dx: 0.5, dy: 0.5), xRadius: 3.5, yRadius: 3.5).stroke()
            for (i, idx) in [1, 2, 4, 5].enumerated() {
                t.ansi[idx].nsColor.setFill()
                NSBezierPath(ovalIn: NSRect(x: 4 + CGFloat(i) * 7.5, y: 4, width: 6, height: 6)).fill()
            }
            return true
        }
    }

    static func dot(_ c: NSColor?) -> NSImage {
        NSImage(size: NSSize(width: 12, height: 12), flipped: false) { r in
            let path = NSBezierPath(ovalIn: r.insetBy(dx: 1, dy: 1))
            if let c { c.setFill(); path.fill() } else {
                NSColor.tertiaryLabelColor.setStroke()
                path.lineWidth = 1.2
                path.stroke()
            }
            return true
        }
    }
}

private extension NSBezierPath {
    func fill(with color: NSColor) { color.setFill(); fill() }
}


/// Installed fixed-pitch font families: a terminal needs every glyph the same width.
enum MonospacedFonts {
    static let families: [String] = {
        let fm = NSFontManager.shared
        let names = Set(fm.availableFontNames(with: .fixedPitchFontMask) ?? [])
        let fams = names.compactMap { NSFont(name: $0, size: 12)?.familyName }
        // Hide private system families (".SF NS Mono…") and the default, which is listed first.
        return Set(fams).filter { !$0.hasPrefix(".") && $0 != "SF Mono" }.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }()

    static func isInstalled(_ name: String) -> Bool { NSFont(name: name, size: 12) != nil }

    static func family(ofFontNamed name: String) -> String? {
        guard !name.isEmpty, let f = NSFont(name: name, size: 12), let fam = f.familyName else { return nil }
        return fam == "SF Mono" ? nil : fam
    }

    /// The family's regular (non-bold, non-italic) face; the terminal derives bold and italic itself.
    static func regularFontName(family: String) -> String? {
        let members = NSFontManager.shared.availableMembers(ofFontFamily: family) ?? []
        let regular = members.first { m in
            guard m.count >= 4, let traits = m[3] as? UInt else { return false }
            let t = NSFontTraitMask(rawValue: traits)
            return !t.contains(.boldFontMask) && !t.contains(.italicFontMask)
        } ?? members.first
        return regular?.first as? String
    }
}
