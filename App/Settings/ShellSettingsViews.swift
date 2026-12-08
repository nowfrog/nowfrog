import SwiftUI
import UIKit
import NowfrogCore

/// Settings › Tab Bar: pick and order up to four tabs (Search is always last) and the tab that opens at launch.
struct TabBarSettingsView: View {
    @Environment(AppEnvironment.self) private var env

    var body: some View {
        let shell = env.shell
        let tabs = shell.tabs
        let canAdd = tabs.count < ShellPreferences.maxTabs
        List {
            Section {
                ForEach(tabs, id: \.self) { tab in
                    TabRow(tab: tab)
                        .deleteDisabled(tabs.count <= 1)
                }
                .onMove { from, to in
                    var t = tabs
                    t.move(fromOffsets: from, toOffset: to)
                    shell.update { $0.setTabs(t) }
                }
                .onDelete { offsets in
                    var t = tabs
                    t.remove(atOffsets: offsets)
                    shell.update { $0.setTabs(t) }
                }
                TabRow(tab: .search)
                    .foregroundStyle(.secondary)
                    .moveDisabled(true)
                    .deleteDisabled(true)
            } header: {
                Text("In the Tab Bar")
            } footer: {
                Text("Up to \(ShellPreferences.maxTabs) tabs, plus Search. Drag to reorder. Sections stay in their group; groups that are not in the bar are under Library › More and in Search.")
            }

            addSection("Groups", ShellTab.groups.filter { !tabs.contains($0) }, tabs: tabs, canAdd: canAdd)
            ForEach([RootTab.library, .diary, .social, .life], id: \.self) { group in
                let sections = SectionRegistry.entries(in: group).map { ShellTab.section($0.id) }.filter { !tabs.contains($0) }
                addSection("\(group.groupTitle) Sections", sections, tabs: tabs, canAdd: canAdd)
            }

            Section {
                Picker("Open at Launch", selection: Binding(get: { shell.preferences.launchTab },
                                                            set: { tab in shell.update { $0.setLaunchTab(tab) } })) {
                    ForEach(tabs + [.search], id: \.self) { tab in
                        Label(tab.title, systemImage: tab.symbol).tag(tab)
                    }
                }
                .pickerStyle(.menu)
            } footer: {
                Text("The tab nowfrog shows when it starts.")
            }

            if let error = shell.lastError {
                Section { Text(error).foregroundStyle(.red) }
            }
        }
        // Always editing, like the iOS customisation lists: minus to remove, handles to reorder, plus to add.
        .environment(\.editMode, .constant(.active))
        .navigationTitle("Tab Bar")
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder
    private func addSection(_ title: String, _ list: [ShellTab], tabs: [ShellTab], canAdd: Bool) -> some View {
        if !list.isEmpty {
            Section(title) {
                ForEach(list, id: \.self) { tab in
                    Button {
                        env.shell.update { $0.setTabs(tabs + [tab]) }
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "plus.circle.fill")
                                .font(.title3)
                                .symbolRenderingMode(.palette)
                                .foregroundStyle(.white, canAdd ? Color.green : Color.secondary.opacity(0.4))
                                .accessibilityHidden(true)
                            TabRow(tab: tab)
                        }
                    }
                    .buttonStyle(.plain)
                    .disabled(!canAdd)
                    .accessibilityLabel("Add \(tab.title)")
                    .accessibilityHint(canAdd ? "" : "The tab bar is full. Remove a tab first.")
                }
            }
        }
    }
}

private struct TabRow: View {
    let tab: ShellTab

    var body: some View {
        HStack(spacing: 12) {
            TabBadge(tab: tab)
            VStack(alignment: .leading, spacing: 1) {
                Text(tab.title)
                Text(tab.summary)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

private extension RootTab {
    var groupTitle: String {
        switch self {
        case .today: return "Today"
        case .library: return "Library"
        case .diary: return "Diary"
        case .social: return "Social"
        case .life: return "Life"
        case .search: return "Search"
        }
    }
}

/// Settings › Appearance: the accent colour of the nowfrog shell (Music keeps Spotifrog's own).
struct AppearanceSettingsView: View {
    @Environment(AppEnvironment.self) private var env
    @ScaledMetric(relativeTo: .body) private var swatch: CGFloat = 36

    var body: some View {
        let shell = env.shell
        let current = shell.preferences.accentHex
        let selected = AccentPalette.preset(for: current)
        Form {
            Section {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: swatch + 12), spacing: 12)], spacing: 14) {
                    ForEach(AccentPalette.presets) { preset in
                        let isOn = preset == selected
                        Button {
                            // The default preset is stored as "no choice", so a new default later applies.
                            shell.update { $0.setAccent(preset == AccentPalette.defaultPreset ? nil : preset.hex) }
                        } label: {
                            Circle()
                                .fill(Color(hex: AccentPalette.rgb(preset.hex) ?? 0))
                                .frame(width: swatch, height: swatch)
                                .overlay {
                                    if isOn {
                                        Image(systemName: "checkmark")
                                            .font(.system(size: swatch * 0.42, weight: .bold))
                                            .foregroundStyle(.white)
                                    }
                                }
                                .padding(3)
                                .overlay(Circle().strokeBorder(isOn ? Color.primary.opacity(0.35) : .clear, lineWidth: 2))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(preset.name)
                        .accessibilityAddTraits(isOn ? .isSelected : [])
                    }
                }
                .padding(.vertical, 6)

                ColorPicker(selection: Binding(get: { shell.accent ?? Color(hex: AccentPalette.rgb(AccentPalette.defaultPreset.hex) ?? 0) },
                                               set: { color in shell.update { $0.setAccent(Self.hex(color)) } }),
                            supportsOpacity: false) {
                    HStack {
                        Text("Custom Colour")
                        if selected == nil {
                            Spacer()
                            Text(current ?? "").font(.footnote.monospaced()).foregroundStyle(.secondary)
                        }
                    }
                }
            } header: {
                Text("Accent Colour")
            } footer: {
                Text((selected.map { "\($0.name)." } ?? "Custom colour.")
                     + " Buttons, links, switches and the selected tab use it. Music keeps its own colours.")
            }

            Section("Preview") {
                Toggle("Switch", isOn: .constant(true))
                ProgressView(value: 0.62)
                Button("Button") {}
                    .buttonStyle(.borderedProminent)
            }

            if current != nil {
                Section {
                    Button("Restore Default Colour") { shell.update { $0.setAccent(nil) } }
                }
            }
        }
        .navigationTitle("Appearance")
        .navigationBarTitleDisplayMode(.inline)
    }

    /// `#RRGGBB` from a picked colour (sRGB, clamped).
    private static func hex(_ color: Color) -> String {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(color).getRed(&r, green: &g, blue: &b, alpha: &a)
        return AccentPalette.hex(red: Double(r), green: Double(g), blue: Double(b))
    }
}
