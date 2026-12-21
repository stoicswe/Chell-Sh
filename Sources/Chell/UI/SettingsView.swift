import SwiftUI

struct SettingsView: View {
    @Bindable var settings = AppSettings.shared
    @State private var aiStatus = TabOrganizer.availabilityDescription

    var body: some View {
        TabView {
            Form {
                Picker("Theme", selection: $settings.theme) {
                    ForEach(ThemeMode.allCases) { Text($0.label).tag($0) }
                }
                Slider(value: $settings.backgroundOpacity, in: 0...1) { Text("Background tint") }
                    minimumValueLabel: { Image(systemName: "circle.dotted") }
                    maximumValueLabel: { Image(systemName: "circle.fill") }
                TextField("Font (blank for SF Mono)", text: $settings.fontName)
                Stepper("Font size: \(Int(settings.fontSize)) pt", value: $settings.fontSize, in: 8...40, step: 1)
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
        .frame(width: 500, height: 380)
        .onAppear { aiStatus = TabOrganizer.availabilityDescription }
    }
}
