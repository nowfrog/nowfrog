import SwiftUI
import NowfrogCore

/// "Your Wrapped": every year there is one for, newest first, with its theme and cover painting. A saved year opens
/// exactly as it was; a past year never opened is made once (from today's data) and then kept.
struct WrappedArchiveView: View {
    @Environment(AppEnvironment.self) private var env
    @AppStorage(WrappedSettings.photosPageKey) private var photosPage = true

    var body: some View {
        let model = env.wrapped
        List {
            if model.entries.isEmpty {
                ContentUnavailableView {
                    Label("No Wrapped yet", systemImage: "paintpalette")
                } description: {
                    Text("Your year in review comes out on December 1, painted in a new style every year.")
                }
                .listRowBackground(Color.clear)
            } else {
                Section {
                    ForEach(model.entries) { entry in
                        // the row is the zoom's source: nothing on it changes on a tap (no press dimming, no
                        // disabled dimming; `open` ignores a second tap while one is being prepared)
                        Button {
                            model.open(entry.year, env: env)
                        } label: {
                            WrappedArchiveRow(entry: entry, preparing: model.preparing == entry.year)
                        }
                        .buttonStyle(WrappedStillButtonStyle())
                        .wrappedZoomSource(entry.year)
                    }
                } footer: {
                    Text("Each Wrapped is kept in Files › nowfrog › Wrapped and backed up. Until December 31 it follows the year; from January 1 it stays as it was.")
                }
            }
            Section {
                Toggle("Your year in pictures", isOn: $photosPage)
            } header: {
                Text("Settings")
            } footer: {
                Text("Counts your photos and videos and shows one per month, with the people you named. It is worked out on this phone and never sent anywhere; the shared card has only the numbers unless you add the photos when you share.")
            }
        }
        .onChange(of: photosPage) { model.refresh(env, force: true) }
        .navigationTitle("Your Wrapped")
        .onAppear { model.refresh(env, force: true) }
        .wrappedPresenter()
    }
}

struct WrappedArchiveRow: View {
    let entry: WrappedArchiveEntry
    let preparing: Bool

    var body: some View {
        HStack(spacing: 14) {
            WrappedPaintingView(painting: entry.cover, moving: false)
                .frame(width: 64, height: 86)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            VStack(alignment: .leading, spacing: 4) {
                Text(String(entry.year))
                    .font(.system(.title2, design: .serif).weight(.semibold))
                Text(entry.themeName)
                    .font(.system(.subheadline, design: .serif).italic())
                    .foregroundStyle(.secondary)
                Text("\(entry.cover.title) · \(entry.cover.artist)")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            // the spinner takes the play button's place at its size: the row's words never move
            ZStack {
                if preparing {
                    ProgressView()
                } else {
                    Image(systemName: "play.circle.fill")
                        .font(.title2)
                        .foregroundStyle(.tint)
                }
            }
            .frame(width: 32, height: 32)
        }
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
        .accessibilityHint(entry.saved ? "Plays your saved Wrapped" : "Makes and plays this year's Wrapped")
    }
}

/// The painterly banner of this year's Wrapped (Life Clock, Today in December): opens it at once.
///
/// Its painting is the zoom's source, and nothing on the banner changes when it is tapped: no press or disabled
/// dimming, and the spinner shows inside the play button's own circle, so the title never re-wraps. (The spinner was
/// narrower than the button: on a tap the title got room enough to jump onto one line, and back onto two just as the
/// zoom took its picture.)
struct WrappedBanner: View {
    let year: Int
    @Environment(AppEnvironment.self) private var env

    var body: some View { banner }

    @ViewBuilder private var banner: some View {
        let theme = WrappedThemes.theme(forYear: year)
        let style = WrappedStyle(theme: theme)
        let preparing = env.wrapped.preparing == year
        Button {
            env.wrapped.open(year, env: env)
        } label: {
            ZStack(alignment: .bottomLeading) {
                // Still (no drift of its own), and the only thing the story zooms out of: zooming the whole
                // banner cross-faded its words into the story's, two titles at once in different places.
                WrappedPaintingView(painting: theme.painting(for: .opening), moving: false)
                    .wrappedZoomSource(year, cornerRadius: 22)
                LinearGradient(colors: [.clear, .black.opacity(0.75)], startPoint: .center, endPoint: .bottom)
                HStack(alignment: .bottom) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("nowfrog Wrapped · \(theme.name)")
                            .font(style.font(12, .semibold))
                            .tracking(1.4)
                            .textCase(.uppercase)
                            .foregroundStyle(style.accent)
                        Text(theme.coverLine(year: year))
                            .font(style.font(26, .semibold))
                            .italic(style.italicHeadlines)
                            .textCase(style.headlineCase)
                            .foregroundStyle(style.ink)
                    }
                    Spacer()
                    ZStack {
                        if preparing {
                            ProgressView().tint(.white)
                        } else {
                            Image(systemName: "play.fill")
                                .font(.system(size: 16, weight: .bold))
                                .foregroundStyle(.white)
                        }
                    }
                    .frame(width: 40, height: 40)
                    .glassEffect(.regular, in: Circle())
                }
                .padding(16)
            }
            .frame(height: 170)
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .contentShape(.rect)
        }
        .buttonStyle(WrappedStillButtonStyle())
        // the cover decoded off the main thread (the cache's spare place), ready for the story's opening page too
        .task(id: year) { WrappedPaintingCache.shared.preload([theme.painting(for: .opening).asset]) }
        .accessibilityLabel("nowfrog Wrapped \(String(year))")
        .accessibilityHint("Plays your year in review")
    }
}

/// The Life Clock's entry: this year's banner in December, else a row to the archive (when there is one).
struct WrappedLifeClockEntry: View {
    @Environment(AppEnvironment.self) private var env

    var body: some View {
        let model = env.wrapped
        VStack(spacing: 10) {
            if let year = model.currentYear {
                WrappedBanner(year: year)
            }
            if !model.entries.isEmpty {
                NavigationLink {
                    WrappedArchiveView()
                } label: {
                    HStack {
                        Label("Your Wrapped", systemImage: "paintpalette")
                            .font(.headline)
                        Spacer()
                        Text(model.entries.count == 1 ? String(model.entries[0].year) : "\(model.entries.count) years")
                            .foregroundStyle(.secondary)
                        Image(systemName: "chevron.right")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .card()
                }
                .buttonStyle(.plain)
            }
        }
        .onAppear { model.refresh(env) }
        .wrappedPresenter()
    }
}

/// The Today card in December.
struct TodayWrappedCard: View {
    @Environment(AppEnvironment.self) private var env

    var body: some View {
        if let year = env.wrapped.currentYear {
            WrappedBanner(year: year)
                .wrappedPresenter()
        }
    }
}

/// Shows the Wrapped the model opened, full screen, and its errors. Put on every screen with an entry.
private struct WrappedPresenter: ViewModifier {
    @Environment(AppEnvironment.self) private var env
    @State private var token = UUID()
    /// The story grows out of the banner or row that opened it and shrinks back into it (no slide up, no fade in).
    @Namespace private var zoom

    func body(content: Content) -> some View {
        let model = env.wrapped
        content
            .environment(\.wrappedZoomNamespace, zoom)
            .fullScreenCover(isPresented: Binding(get: { model.presented != nil && model.presenter == token },
                                                  set: { if !$0 { model.close(env) } })) {
                if let snapshot = model.presented {
                    WrappedStoryView(snapshot: snapshot, music: env.music) { model.close(env) }
                        .navigationTransition(.zoom(sourceID: snapshot.year, in: zoom))
                        // the story's own pull down closes it (the zoom's system drag would fight it)
                        .interactiveDismissDisabled()
                }
            }
            .alert("nowfrog Wrapped", isPresented: Binding(get: { model.errorMessage != nil && model.presenter == token },
                                                         set: { if !$0 { model.errorMessage = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(model.errorMessage ?? "")
            }
            .onAppear { model.claimPresenter(token) }
            .onDisappear { model.releasePresenter(token) }
    }
}

/// A button that draws its label exactly as it is, pressed or not: the Wrapped entries are the zoom's source, and a
/// label fading back from its pressed look as the zoom takes its picture flashes.
struct WrappedStillButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { configuration.label }
}

extension View {
    func wrappedPresenter() -> some View { modifier(WrappedPresenter()) }

    /// Marks the banner or row of a year as where its story zooms from (under a `wrappedPresenter`).
    func wrappedZoomSource(_ year: Int, cornerRadius: CGFloat = 12) -> some View {
        modifier(WrappedZoomSource(year: year, cornerRadius: cornerRadius))
    }
}

private struct WrappedZoomSource: ViewModifier {
    let year: Int
    let cornerRadius: CGFloat
    @Environment(\.wrappedZoomNamespace) private var zoom

    func body(content: Content) -> some View {
        if let zoom {
            content.matchedTransitionSource(id: year, in: zoom) { source in
                source.clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            }
        } else {
            content
        }
    }
}

extension EnvironmentValues {
    @Entry var wrappedZoomNamespace: Namespace.ID? = nil
}
