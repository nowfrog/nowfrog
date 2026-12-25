import SwiftUI
import WidgetKit
import NowfrogCore

// nowfrog's widgets. Home Screen: "Today" (everything at a glance) plus one widget per kind — Reminders, Agenda,
// Watch, Read, Play, Listen, Counters, Next up — in small, medium, large and, with the iOS 27 SDK, the 4×6
// extra-large portrait page; and two extra-large-only pages, "Focus" and "Everything". Each draws a theme
// (`WidgetTheme.swift`): its own choice in Edit Widget or the app's default (Liquid Glass until one is picked in
// Settings › Widgets). Lock Screen: "Up Next", in the theme's type. They read the snapshot the app writes into the App
// Group (`WidgetPublisher`); taps open the item in the app (`nowfrog://open/…`), the check boxes check reminders off.

// The preview renderer (tools/widget-previews) compiles these views into a test bundle, which has no entry point.
#if !WIDGET_PREVIEWS
@main
struct NowfrogWidgetBundle: WidgetBundle {
    var body: some Widget {
        TodayWidget()
        UpNextLockWidget()
        KindWidgets().body
        PageWidgets().body
        NewWidgets().body
        MusicWidgets().body
    }
}
#endif

/// One widget per kind of content.
struct KindWidgets: WidgetBundle {
    var body: some Widget {
        RemindersWidget()
        AgendaWidget()
        WatchWidget()
        ReadWidget()
        PlayWidget()
        ListenWidget()
        CountersWidget()
        NextUpWidget()
    }
}

/// The extra-large portrait pages.
struct PageWidgets: WidgetBundle {
    var body: some Widget {
        FocusWidget()
        EverythingWidget()
    }
}

enum HomeFamilies {
    /// Small, medium, large and (iOS 27 SDK) the 4×6 extra-large portrait page.
    static var all: [WidgetFamily] {
        var f: [WidgetFamily] = [.systemSmall, .systemMedium, .systemLarge]
        // Set by CI when the SDK has the iOS 27 family (Xcode 27); older SDKs build without it.
        #if WIDGET_XL_PORTRAIT
        if #available(iOS 27.0, *) { f.append(.systemExtraLargePortrait) }
        #endif
        return f
    }

    /// The extra-large portrait page only (large where the system has no such family).
    static var page: [WidgetFamily] {
        #if WIDGET_XL_PORTRAIT
        if #available(iOS 27.0, *) { return [.systemExtraLargePortrait] }
        #endif
        return [.systemLarge]
    }
}

struct TodayWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: WidgetContainer.homeKind, intent: TodayWidgetIntent.self, provider: TodayProvider()) { entry in
            TodayWidgetView(entry: entry)
        }
        .configurationDisplayName("Today")
        .description("What's on today and what's next: agenda, reminders, and what you're watching, reading, playing and hearing.")
        .supportedFamilies(HomeFamilies.all)
        // the small hero and the Poster style draw a cover edge to edge; the text is inset by `widgetInsets`
        .contentMarginsDisabled()
    }
}

struct UpNextLockWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: WidgetContainer.lockKind, intent: StyleWidgetIntent.self, provider: LockProvider()) { entry in
            LockWidgetView(entry: entry)
        }
        .configurationDisplayName("Up Next")
        .description("The next event or reminder, the next episode and what's due today.")
        .supportedFamilies([.accessoryRectangular, .accessoryCircular, .accessoryInline])
    }
}

/// Puts the style's theme and the content insets into the environment, and the style's background (decorations
/// included) behind, as the container background so the content padding stays the system's.
struct ThemedWidget<Content: View>: View {
    let theme: WidgetThemeID
    let hero: WidgetItem?
    /// The entry's date (Aurora's sky, Impressionist's painting of the day).
    var date = Date()
    /// False when the configuration disables the system content margins (a full-bleed cover).
    var marginsApplied = false
    @ViewBuilder let content: Content
    @Environment(\.shownRenderingMode) private var mode
    @Environment(\.shownFamily) private var family
    @Environment(\.shownContentMargins) private var margins
    /// The system's Light or Dark Mode (read here, before the theme sets its own scheme for what it draws).
    @Environment(\.colorScheme) private var systemScheme
    @Environment(\.widgetPreview) private var preview

    var body: some View {
        let theme = WidgetTheme(self.theme, fullColor: mode == .fullColor,
                                appearance: systemScheme == .dark ? .dark : .light)
        let themed = content
            .overlay {
                // full-bleed pages fill the widget, so the decorations line up with its corners
                if !marginsApplied { ThemeDecoration(theme: theme, date: date) }
            }
            .environment(\.widgetTheme, theme)
            .environment(\.widgetInsets, WidgetEdges.insets(family, margins: margins, marginsApplied: marginsApplied))
            .environment(\.colorScheme, theme.colorScheme)
        if preview != nil {
            // outside WidgetKit: the system margins and the container background are drawn here
            themed
                .padding(marginsApplied ? margins : EdgeInsets())
                .background {
                    if mode == .fullColor {
                        ThemeBackground(theme: theme, hero: hero, date: date, decorated: marginsApplied)
                    }
                }
        } else {
            themed
                .containerBackground(for: .widget) {
                    ThemeBackground(theme: theme, hero: hero, date: date, decorated: marginsApplied)
                }
        }
    }
}

struct TodayWidgetView: View {
    let entry: TodayEntry
    @Environment(\.shownFamily) private var family

    var body: some View {
        ThemedWidget(theme: entry.theme, hero: entry.moment.hero, date: entry.date) {
            content
        }
    }

    @ViewBuilder private var content: some View {
        if !entry.hasData {
            OpenAppPrompt()
        } else if WidgetThemes.info(entry.theme).traits.posterLayout, let hero = entry.moment.hero {
            TodayPosterView(moment: entry.moment, hero: hero, family: family)
        } else {
            switch family {
            case .systemSmall: SmallTodayView(moment: entry.moment)
            case .systemMedium: MediumTodayView(moment: entry.moment)
            case .systemLarge: LargeTodayView(moment: entry.moment)
            default:
                if family.isPage {
                    MagazineTodayView(moment: entry.moment)
                } else {
                    LargeTodayView(moment: entry.moment)
                }
            }
        }
    }
}

extension WidgetFamily {
    /// The iOS 27 extra-large portrait page.
    var isPage: Bool {
        #if WIDGET_XL_PORTRAIT
        if #available(iOS 27.0, *), self == .systemExtraLargePortrait { return true }
        #endif
        return false
    }
}

/// Today as a poster: the hero's cover fills the widget, its title on top, and on the bigger sizes the next few
/// agenda rows under it.
struct TodayPosterView: View {
    let moment: WidgetMoment
    let hero: WidgetItem
    let family: WidgetFamily
    @Environment(\.widgetInsets) private var insets

    var body: some View {
        let rows = family == .systemLarge ? 3 : (family.isPage ? 6 : 0)
        PosterPage(item: hero, kicker: SmallTodayView.label(hero, now: moment.date), title: hero.title,
                   subtitle: WidgetText.subtitle(hero, now: moment.date),
                   titleSize: family == .systemSmall ? 20 : (family.isPage ? 38 : 30), titleLines: 3,
                   useBackdrop: family == .systemMedium) {
            if rows > 0 && moment.agendaCount > 0 {
                AgendaList(moment: moment, limit: rows, size: 13, spacing: 6)
                    .padding(.top, 8)
            }
        }
        .overlay(alignment: .topTrailing) { DuePill(moment: moment).cornerInset(insets, .topTrailing) }
        .widgetURL(URL(string: hero.link))
    }
}

/// Before the app's first snapshot.
struct OpenAppPrompt: View {
    @Environment(\.widgetTheme) private var theme
    @Environment(\.widgetInsets) private var insets

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ThemeSymbol(name: "sun.max.fill", size: 22)
                .foregroundStyle(theme.accent)
                .widgetAccentable()
            Spacer(minLength: 0)
            Text(theme.words.openApp)
                .font(theme.display(theme.isCyber ? 15 : 18))
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            Text("Your widgets fill in after the app runs once.")
                .font(theme.label(12))
                .foregroundStyle(theme.secondary)
                .lineLimit(4)
                .minimumScaleFactor(0.85)
        }
        .foregroundStyle(theme.primary)
        .padding(insets)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }
}
