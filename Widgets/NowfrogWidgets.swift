import SwiftUI
import WidgetKit
import NowfrogCore

// nowfrog's widgets: "Today" for the Home Screen (small, medium, large and, with the iOS 27 SDK, the 4×6 extra-large
// portrait page) and "Up Next" for the Lock Screen. They read the snapshot the app writes into the App Group
// (`WidgetPublisher`); taps open the item in the app (`nowfrog://open/…`), the circles check reminders off.

@main
struct NowfrogWidgetBundle: WidgetBundle {
    var body: some Widget {
        TodayWidget()
        UpNextLockWidget()
    }
}

struct TodayWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: WidgetContainer.homeKind, intent: TodayWidgetIntent.self, provider: TodayProvider()) { entry in
            TodayWidgetView(entry: entry)
        }
        .configurationDisplayName("Today")
        .description("What's on today and what's next: agenda, reminders, and what you're watching, reading, playing and hearing.")
        .supportedFamilies(Self.families)
        .contentMarginsDisabled()
    }

    static var families: [WidgetFamily] {
        var f: [WidgetFamily] = [.systemSmall, .systemMedium, .systemLarge]
        // Set by CI when the SDK has the iOS 27 family (Xcode 27); older SDKs build without it.
        #if WIDGET_XL_PORTRAIT
        if #available(iOS 27.0, *) { f.append(.systemExtraLargePortrait) }
        #endif
        return f
    }
}

struct UpNextLockWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetContainer.lockKind, provider: LockProvider()) { entry in
            LockWidgetView(entry: entry)
        }
        .configurationDisplayName("Up Next")
        .description("The next event or reminder, the next episode and what's due today.")
        .supportedFamilies([.accessoryRectangular, .accessoryCircular, .accessoryInline])
    }
}

struct TodayWidgetView: View {
    let entry: TodayEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        content
            .containerBackground(for: .widget) {
                HeroBackdrop(item: entry.moment.hero)
            }
            .environment(\.colorScheme, .dark)
    }

    @ViewBuilder private var content: some View {
        if !entry.hasData {
            OpenAppPrompt()
        } else {
            switch family {
            case .systemSmall: SmallTodayView(moment: entry.moment)
            case .systemMedium: MediumTodayView(moment: entry.moment)
            case .systemLarge: LargeTodayView(moment: entry.moment)
            default:
                #if WIDGET_XL_PORTRAIT
                if #available(iOS 27.0, *), family == .systemExtraLargePortrait {
                    MagazineTodayView(moment: entry.moment)
                } else {
                    LargeTodayView(moment: entry.moment)
                }
                #else
                LargeTodayView(moment: entry.moment)
                #endif
            }
        }
    }
}

/// Before the app's first snapshot.
struct OpenAppPrompt: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Image(systemName: "sun.max.fill")
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(WidgetPalette.accent)
                .widgetAccentable()
            Spacer(minLength: 0)
            Text("Open nowfrog")
                .font(WidgetFonts.display(18))
            Text("Today shows up here after the app runs once.")
                .font(WidgetFonts.label(12))
                .foregroundStyle(WidgetPalette.secondary)
        }
        .foregroundStyle(.white)
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }
}
