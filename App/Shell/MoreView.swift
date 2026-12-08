import SwiftUI
import NowfrogCore

/// Our own "More" tab, shaped like the iOS one: every group and section that is not in the bar, pushed inside this
/// tab's single NavigationStack (one bar, one back button). Edit opens the tab bar customisation.
struct MoreView: View {
    @Environment(AppEnvironment.self) private var env
    @State private var editing = false

    var body: some View {
        let shell = env.shell
        let tabs = shell.tabs
        let groups = shell.preferences.hiddenGroups
        List {
            if !groups.isEmpty {
                Section {
                    ForEach(groups, id: \.self) { group in
                        NavigationLink(value: ShellRoute.group(group)) {
                            Label(group.title, systemImage: group.symbol)
                        }
                    }
                }
            }
            ForEach([RootTab.library, .diary, .social, .life], id: \.self) { group in
                let entries = SectionRegistry.entries(in: group).filter { !tabs.contains(.section($0.id)) }
                if !entries.isEmpty {
                    Section(ShellTab.group(for: group).title) {
                        ForEach(entries) { entry in
                            row(entry)
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("More")
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button("Edit") { editing = true }
                    .accessibilityHint("Choose the tabs in the bar")
            }
        }
        .sheet(isPresented: $editing) {
            NavigationStack {
                TabBarSettingsView()
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { editing = false }
                        }
                    }
            }
            .tint(shell.accent)
        }
    }

    @ViewBuilder private func row(_ entry: SectionEntry) -> some View {
        let symbol = SectionArt.art(for: entry.id).symbol
        if entry.id == .music {
            // Music is the Spotifrog world: it opens full screen.
            Button { env.openMusic() } label: {
                HStack {
                    Label {
                        Text(entry.title).foregroundStyle(.primary)
                    } icon: {
                        Image(systemName: symbol).foregroundStyle(.tint)
                    }
                    Spacer()
                    Image(systemName: "chevron.forward")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
        } else {
            NavigationLink(value: ShellRoute.section(entry.id)) {
                Label(entry.title, systemImage: symbol)
            }
        }
    }
}

extension ShellTab {
    static func group(for tab: RootTab) -> ShellTab {
        switch tab {
        case .today: return .today
        case .library: return .library
        case .diary: return .diary
        case .social: return .social
        case .life: return .life
        case .search: return .search
        }
    }
}
