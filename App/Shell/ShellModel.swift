import SwiftUI
import NowfrogCore

/// The bottom bar, launch tab and accent. `Documents/Profile/preferences.json` is the truth (it travels with the
/// backup): re-read when the app comes to the foreground and after every backup or restore.
@MainActor @Observable
final class ShellModel {
    private(set) var preferences: ShellPreferences
    /// The selected tab of the root TabView.
    var selection: ShellTab
    private(set) var lastError: String?
    let store: ShellPreferencesStore

    init(store: ShellPreferencesStore) {
        self.store = store
        let loaded = (try? store.load()) ?? .default
        preferences = loaded
        selection = Self.visibleLaunch(loaded)
    }

    /// The tabs in the bar, without any section this build does not have.
    var tabs: [ShellTab] { Self.available(preferences) }

    var accent: Color? { AccentPalette.rgb(preferences.accentHex).map { Color(hex: $0) } }

    func reload() {
        do {
            let loaded = try store.load()
            if loaded != preferences { preferences = loaded }
            lastError = nil
        } catch {
            // A corrupt file has been moved aside by JSONFileStore; the defaults apply.
            preferences = .default
            lastError = error.localizedDescription
        }
        keepSelectionVisible()
    }

    func update(_ change: (inout ShellPreferences) -> Void) {
        var p = preferences
        change(&p)
        guard p != preferences else { return }
        preferences = p
        do { try store.save(p); lastError = nil } catch { lastError = error.localizedDescription }
        keepSelectionVisible()
    }

    private func keepSelectionVisible() {
        if !selection.isFixed, !tabs.contains(selection) { selection = Self.visibleLaunch(preferences) }
    }

    private static func available(_ p: ShellPreferences) -> [ShellTab] {
        let list = p.tabs.filter { isAvailable($0) }
        return list.isEmpty ? ShellPreferences.defaultTabs : list
    }

    private static func visibleLaunch(_ p: ShellPreferences) -> ShellTab {
        let tabs = available(p)
        return p.launchTab.isFixed || tabs.contains(p.launchTab) ? p.launchTab : tabs[0]
    }

    /// Groups always exist; a section only when the registry has it.
    static func isAvailable(_ tab: ShellTab) -> Bool {
        switch tab {
        case .section(let s): return SectionRegistry.entries.contains { $0.id == s }
        case .search, .more: return false
        default: return true
        }
    }

    /// Everything that can go in the bar: the groups, then every section in registry order.
    static var candidates: [ShellTab] {
        ShellTab.groups + SectionRegistry.entries.map { .section($0.id) }
    }
}

extension ShellTab {
    @MainActor var title: String {
        switch self {
        case .today: return "Today"
        case .library: return "Library"
        case .diary: return "Diary"
        case .social: return "Social"
        case .life: return "Life"
        case .more: return "More"
        case .search: return "Search"
        case .section(let s): return SectionRegistry.entry(s).title
        }
    }

    @MainActor var symbol: String {
        switch self {
        case .today: return "sun.max"
        case .library: return "square.grid.2x2"
        case .diary: return "lock"
        case .social: return "megaphone"
        case .life: return "heart.text.square"
        case .more: return "ellipsis"
        case .search: return "magnifyingglass"
        case .section(let s): return SectionArt.art(for: s).symbol
        }
    }

    /// The sections a group screen shows, as the registry and search scopes know them.
    var rootTab: RootTab? {
        switch self {
        case .today: return .today
        case .library: return .library
        case .diary: return .diary
        case .social: return .social
        case .life: return .life
        case .search: return .search
        case .section, .more: return nil
        }
    }

    /// A one-line description for lists: the group's sections, or the section's subtitle.
    @MainActor var summary: String {
        switch self {
        case .today: return "Your day at a glance"
        case .search: return "Everything, everywhere"
        case .more: return "Every group and section not in the bar"
        case .section(let s): return SectionRegistry.entry(s).subtitle
        default: return SectionRegistry.entries(in: rootTab ?? .today).map(\.title).joined(separator: ", ")
        }
    }

    /// The colours of a small icon badge (Settings-style rounded square).
    @MainActor var badgeColors: [Color] {
        switch self {
        case .today: return [Color(hex: 0xffb340), Color(hex: 0xf26b1d)]
        case .library: return [Color(hex: 0x5e8bff), Color(hex: 0x2a4bd1)]
        case .diary: return [Color(hex: 0x6fb6ff), Color(hex: 0x1b4f8a)]
        case .social: return [Color(hex: 0xd0459b), Color(hex: 0x7a1f5c)]
        case .life: return [Color(hex: 0x3ed07a), Color(hex: 0x14803f)]
        case .search, .more: return [Color(hex: 0x8e8e93), Color(hex: 0x48484a)]
        case .section(let s): return SectionRegistry.entry(s).tint
        }
    }
}

/// A Settings-style icon: white symbol on a small rounded gradient square.
struct TabBadge: View {
    let tab: ShellTab
    @ScaledMetric(relativeTo: .body) private var size: CGFloat = 29

    var body: some View {
        Image(systemName: tab.symbol)
            .font(.system(size: size * 0.52, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(LinearGradient(colors: tab.badgeColors, startPoint: .top, endPoint: .bottom),
                        in: .rect(cornerRadius: size * 0.26, style: .continuous))
            .accessibilityHidden(true)
    }
}

/// Keeps the shell preferences in step with the file (foreground, after backup or restore).
struct ShellPreferencesSync: ViewModifier {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        content
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { env.shell.reload() }
            }
            .onChange(of: env.isBackingUp) { _, busy in
                if !busy { env.shell.reload() }
            }
    }
}
