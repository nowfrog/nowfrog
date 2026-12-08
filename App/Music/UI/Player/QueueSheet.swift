import NowfrogCore
import SwiftUI

/// Queue (SF `queue.tsx`, dossier §2.8): always dark; title 28/800; current track (artwork 56, title 17/700);
/// glass Shuffle and Repeat toggles (42 high, accent tint when on); a plain List with "Next" and the autoplay
/// section, rows reordered by dragging within their section and removed with a trailing swipe; its own toast host.
/// The ∞ button next to the title turns autoplay on and off (not in a radio, already endless).
struct QueueSheet: View {
    let ui: MusicUI
    @Environment(\.musicEffects) private var effects
    private var music: MusicService { ui.music }

    var body: some View {
        let q = music.state.queue
        let sections = PlayerProgress.queueSections(q)
        let from = PlayerProgress.sourceTitle(q.playContext, SFText.translator)
        let dark = ColorScheme.dark
        VStack(spacing: 0) {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text(SFText.t("queue.title")).font(.sf(28, weight: .heavy)).tracking(-0.5)
                    .foregroundStyle(SFTheme.text(dark)).accessibilityAddTraits(.isHeader)
                Spacer()
                // ∞ turns autoplay on and off; not in a radio, already endless
                if q.context?.type != .radio {
                    let on = ui.discovery.autoplay
                    Button { ui.discovery.setAutoplay(!on) } label: {
                        Image(systemName: "infinity").font(.system(size: 22, weight: .semibold))
                            .foregroundStyle(on ? SFTheme.accent(dark) : SFTheme.secondaryText(dark))
                            .frame(width: 44, height: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(PressOpacityStyle())
                    .accessibilityLabel(SFText.t("player.autoplay"))
                    .accessibilityHint(SFText.t("queue.autoplayHint"))
                    .accessibilityAddTraits(on ? [.isToggle, .isSelected] : .isToggle)
                }
            }
            if let current = q.current {
                HStack(spacing: 12) {
                    SFArtwork(url: current.artworkUrl, size: 56, radius: 8)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(current.title).font(.sf(17, weight: .bold)).foregroundStyle(SFTheme.text(dark)).lineLimit(1)
                        Text(current.artists.joined(separator: ", ")).font(.sf(14)).foregroundStyle(SFTheme.secondaryText(dark)).lineLimit(1)
                    }
                }
                .accessibilityElement(children: .combine)
            }
            HStack(spacing: 10) {
                toggle("shuffle", SFText.t("common.shuffle"), on: q.shuffle) { Task { await music.player.setShuffle(!q.shuffle) } }
                toggle(q.repeatMode == .one ? "repeat.1" : "repeat", SFText.t(q.repeatMode == .one ? "queue.repeatOne" : "queue.repeat"),
                       on: q.repeatMode != .off) { Task { await music.player.cycleRepeat() } }
            }
            if !sections.next.isEmpty || sections.autoplay.isEmpty {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(SFText.t("queue.next")).font(.sf(20, weight: .bold)).foregroundStyle(SFTheme.text(dark))
                        .accessibilityAddTraits(.isHeader)
                    if let from {
                        Text(SFText.t("queue.from", ["source": .string(from)])).font(.sf(14))
                            .foregroundStyle(SFTheme.secondaryText(dark)).lineLimit(1).frame(maxWidth: .infinity, alignment: .trailing)
                    }
                }
                .padding(.top, 4)
            }
        }
        .padding(.horizontal, SFTheme.contentMargin)
        .padding(.top, 22)
        .frame(maxWidth: .infinity, alignment: .leading)
        Group {
            if sections.next.isEmpty && sections.autoplay.isEmpty {
                ContentUnavailableView(SFText.t("queue.empty.title"), systemImage: "music.note.list", description: Text(SFText.t("queue.empty.message")))
                    .frame(maxHeight: .infinity)
            } else {
                List {
                    ForEach(sections.next, id: \.key) { row($0) }
                        .onMove { move(sections.next, $0, $1) }
                    if !sections.autoplay.isEmpty {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(SFText.t("player.autoplay")).font(.sf(20, weight: .bold)).foregroundStyle(SFTheme.text(dark)).lineLimit(1)
                            Text(SFText.t("queue.autoplaySimilar")).font(.subheadline).foregroundStyle(SFTheme.secondaryText(dark)).lineLimit(1)
                        }
                            .padding(.top, sections.next.isEmpty ? 4 : 18).padding(.bottom, 2)
                            .listRowBackground(Color.clear).listRowSeparator(.hidden)
                            .listRowInsets(EdgeInsets(top: 0, leading: SFTheme.contentMargin, bottom: 0, trailing: SFTheme.contentMargin))
                            .moveDisabled(true)
                        ForEach(sections.autoplay, id: \.key) { row($0) }
                            .onMove { move(sections.autoplay, $0, $1) }
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
            }
        }
        }
        .modifier(QueueChrome(ui: ui))
    }

    private func row(_ r: QueueRow) -> some View {
        HStack(spacing: 12) {
            SFArtwork(url: r.track.artworkUrl, size: 44, radius: 6)
            VStack(alignment: .leading, spacing: 2) {
                Text(r.track.title).font(.body.weight(.medium)).lineLimit(1)
                Text(r.track.artists.joined(separator: ", ")).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .listRowBackground(Color.clear)
        .listRowInsets(EdgeInsets(top: 6, leading: SFTheme.contentMargin, bottom: 6, trailing: SFTheme.contentMargin))
        .swipeActions(edge: .trailing) {
            Button(role: .destructive) { remove(r.key) } label: { Label(SFText.t("common.remove"), systemImage: "trash") }
        }
    }

    /// The row's current index (the queue may have changed since the list was drawn).
    private func remove(_ key: String) {
        let player = music.player
        let keys = PlayerProgress.upcomingKeys(music.state.queue.upcoming)
        guard let i = keys.firstIndex(of: key) else { return }
        Task { await player.removeUpcoming(i) }
    }

    private func move(_ rows: [QueueRow], _ source: IndexSet, _ destination: Int) {
        guard let from = source.first, let m = PlayerProgress.sectionMove(rows, from: from, destination: destination) else { return }
        let player = music.player
        Task { await player.moveUpcoming(from: m.from, to: m.to) }
    }

    private func toggle(_ symbol: String, _ label: String, on: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: symbol).font(.system(size: 16, weight: .semibold))
                Text(label).font(.system(size: 15, weight: .semibold)).lineLimit(1)
            }
            .foregroundStyle(on ? Color.white : SFTheme.text(.dark))
            .frame(maxWidth: .infinity).frame(height: 42)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .musicGlass(tint: on ? SFTheme.darkAccent : nil, in: Capsule())
        .accessibilityLabel(label)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

}

/// Dark sheet with its own toasts (the sheet covers the host's).
private struct QueueChrome: ViewModifier {
    let ui: MusicUI
    func body(content: Content) -> some View {
        content
            .background(SFTheme.background(.dark).ignoresSafeArea())
            .environment(\.colorScheme, .dark)
            .presentationDragIndicator(.visible)
            .toastHost(ui.toast)
    }
}
