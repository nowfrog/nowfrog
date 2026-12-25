import SwiftUI
import WidgetKit
import NowfrogCore

/// Settings › Widgets: the default theme of every widget set to "App default" (each widget can still pick its own in
/// Edit Widget), and the credits of the fonts and paintings the themes use.
struct WidgetThemeSettingsView: View {
    @State private var selected = WidgetThemes.theme(id: WidgetContainer.defaultThemeID()) ?? WidgetThemes.defaultTheme

    var body: some View {
        Form {
            Section {
                ForEach(WidgetThemes.current, id: \.id) { row($0) }
            } header: {
                Text("Default theme")
            } footer: {
                Text("Widgets set to “App default” use it. To give one widget its own theme, touch and hold it, then Edit Widget › Theme.")
            }

            Section("Earlier themes") {
                ForEach(WidgetThemes.legacy, id: \.id) { row($0) }
            }

            Section {
                ForEach(WidgetThemes.fonts, id: \.postScriptName) { font in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(font.family).font(.body)
                        Text("\(font.author) · \(font.license)")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        if let url = URL(string: font.url) {
                            Link(font.url, destination: url).font(.footnote)
                        }
                    }
                    .padding(.vertical, 2)
                }
                Text("Impressionist shows this year’s Wrapped paintings, all in the public domain; each painting’s title, artist and year are credited in Wrapped.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } header: {
                Text("Credits")
            } footer: {
                Text("The fonts are bundled with the widgets under the SIL Open Font License 1.1; its full text ships next to each font.")
            }
        }
        .navigationTitle("Widgets")
    }

    private func row(_ theme: WidgetThemeInfo) -> some View {
        Button {
            selected = theme.id
            WidgetContainer.setDefaultTheme(theme.id)
            WidgetCenter.shared.reloadAllTimelines()
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(theme.name).foregroundStyle(.primary)
                    Text(theme.summary).font(.footnote).foregroundStyle(.secondary)
                    let fonts = WidgetThemes.fonts(for: theme.id)
                    if !fonts.isEmpty {
                        Text("Font: " + fonts.map(\.family).joined(separator: ", "))
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }
                Spacer()
                if theme.id == selected {
                    Image(systemName: "checkmark").foregroundStyle(.tint)
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(theme.id == selected ? .isSelected : [])
    }
}
