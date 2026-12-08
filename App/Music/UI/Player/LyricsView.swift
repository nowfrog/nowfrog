import NowfrogCore
import SwiftUI

/// Lyrics view of Now Playing (SF `ui/LyricsView.tsx`, mockup Lyrics.dc.html) for the current track. Synced: big lines
/// scrolling by themselves, the current one full and the others fading with distance; tapping a line seeks there; a
/// manual scroll pauses the automatic one for 4 s. Plain: scrolling text. Otherwise a message. Use `.id(track.id)`:
/// every track starts from the top.
struct LyricsView: View {
    let ui: MusicUI
    let track: Track

    var body: some View {
        let music = ui.music
        Group {
            switch ui.lyrics.state(track.id) {
            case .loading:
                ProgressView().tint(.white).accessibilityLabel(SFText.t("player.lyrics.loading"))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .error:
                LyricsMessage(symbol: "wifi.slash", title: SFText.t("player.lyrics.offline"))
            case .ready(let lyrics):
                switch lyrics {
                case .synced(let raw):
                    let lines = LyricsDisplay.prepare(raw)
                    if lines.isEmpty {
                        LyricsMessage(symbol: "quote.bubble", title: SFText.t("player.lyrics.unavailable"))
                    } else {
                        SyncedLyrics(music: music, lines: lines)
                    }
                case .plain(let text):
                    ScrollView {
                        Text(text.trimmingCharacters(in: .whitespacesAndNewlines))
                            .font(.system(size: 30, weight: .heavy)).tracking(-0.6)
                            .foregroundStyle(.white.opacity(0.85))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.top, 17).padding(.bottom, 40)
                    }
                    .scrollIndicators(.hidden)
                case .instrumental:
                    LyricsMessage(symbol: "pianokeys", title: SFText.t("player.lyrics.instrumental"))
                case .none:
                    LyricsMessage(symbol: "quote.bubble", title: SFText.t("player.lyrics.unavailable"))
                }
            }
        }
        .onAppear { ui.lyrics.ensure(track, playerDuration: music.duration) }
    }
}

/// SF EmptyState on the dark player: 44 pt symbol, title 20/700.
private struct LyricsMessage: View {
    let symbol: String
    let title: String
    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: symbol).font(.system(size: 44)).foregroundStyle(.white.opacity(0.72))
            Text(title).font(.system(size: 20, weight: .bold)).tracking(-0.2).foregroundStyle(.white).multilineTextAlignment(.center)
        }
        .padding(.horizontal, 32).padding(.vertical, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
    }
}

/// The current line follows the player's position, estimated between ticks (every 200 ms while playing), lit 150 ms
/// early so the scroll ends while it is sung; anchored at 22 % of the view's height. Reduce Motion: no scale, no
/// animated scroll, only opacity changes.
private struct SyncedLyrics: View {
    let music: MusicService
    let lines: [LyricLine]

    static let leadMs = 150
    static let pollMs = 200
    static let resumeAfterMs = 4000
    static let resumeAfterMomentumMs = 8000
    static let anchor = 0.22
    static let lineAnimation = Animation.timingCurve(0.215, 0.61, 0.355, 1, duration: 0.35)   // ease-out cubic
    static let pauseText = "• • •"

    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var index = -1
    @State private var positionAt = Date()
    @State private var scroll = ScrollPosition()
    @State private var viewport: CGFloat = 0
    @State private var lineY: [Int: CGFloat] = [:]
    @State private var positioned = false
    @State private var browsing = false
    @State private var resume: Task<Void, Never>?

    private func current(at now: Date) -> Int {
        let since = now.timeIntervalSince(positionAt) * 1000
        let pos = LyricsDisplay.estimatePositionMs(music.position, sinceMs: since, playing: music.state.status == .playing)
        return Lrc.activeLineIndex(lines, pos + Self.leadMs)
    }

    var body: some View {
        GeometryReader { g in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(lines.enumerated()), id: \.offset) { i, line in
                        lineView(i, line, width: g.size.width)
                    }
                }
                .padding(.top, 6)
                .padding(.bottom, g.size.height * (1 - Self.anchor))
                .coordinateSpace(.named("lyrics"))
            }
            .scrollIndicators(.hidden)
            .scrollPosition($scroll)
            .onScrollPhaseChange { old, new in phaseChanged(old, new) }
            .onAppear { viewport = g.size.height; positionInitially() }
            .onChange(of: g.size.height) { _, h in viewport = h; positionInitially() }
        }
        // a new tick (or seek, pause): recompute at once, then every 200 ms while playing
        .onChange(of: music.position, initial: true) { _, _ in positionAt = Date(); setIndex(current(at: positionAt)) }
        .task(id: music.state.status == .playing) {
            guard music.state.status == .playing else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(Self.pollMs))
                setIndex(current(at: Date()))
            }
        }
        .onDisappear { resume?.cancel() }
    }

    private func lineView(_ i: Int, _ line: LyricLine, width: CGFloat) -> some View {
        let look = LyricsDisplay.appearance(i - index)
        let pause = line.text.isEmpty
        return Button { tapped(i, line) } label: {
            Text(pause ? Self.pauseText : line.text)
                .font(.system(size: 30, weight: .heavy))
                .tracking(pause ? 2 : -0.6)
                .foregroundStyle(.white)
                .multilineTextAlignment(.leading)
                // wraps in 1/scale of the width: scaled from the leading edge it reaches the right edge exactly
                .frame(width: width * LyricsDisplay.lineWidthFraction, alignment: .leading)
                .scaleEffect(reduced ? 1 : look.scale, anchor: .leading)
                .opacity(look.opacity)
                .animation(Self.lineAnimation, value: index)
                .padding(.vertical, 11)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named("lyrics")).minY } action: { y in
            lineY[i] = y
            positionInitially()
        }
        .accessibilityLabel(pause ? SFText.t("player.pause") : line.text)
        .accessibilityHint(SFText.t("player.lyrics.seekHint"))
    }

    private func setIndex(_ i: Int) {
        guard i != index else { return }
        index = i
        if positioned, !browsing { scrollTo(i, animated: !reduced) }
    }

    @discardableResult
    private func scrollTo(_ i: Int, animated: Bool) -> Bool {
        guard let y = lineY[max(0, i)], viewport > 0 else { return false }
        let target = max(0, y - viewport * Self.anchor)
        if animated { withAnimation(.easeInOut(duration: 0.4)) { scroll.scrollTo(y: target) } } else { scroll.scrollTo(y: target) }
        return true
    }

    /// First position (view opened mid-track): without animation, once the line and the view are measured.
    private func positionInitially() {
        if !positioned { positioned = scrollTo(index, animated: false) }
    }

    private func stopResume() { resume?.cancel(); resume = nil }

    private func scheduleResume(_ ms: Int = Self.resumeAfterMs) {
        guard browsing else { return }
        stopResume()
        resume = Task {
            try? await Task.sleep(for: .milliseconds(ms))
            guard !Task.isCancelled else { return }
            browsing = false
            scrollTo(index, animated: !reduced)
        }
    }

    /// Manual scroll: drag → browsing; release → resume in 4 s; momentum → 8 s (moved later, not cancelled: the end of
    /// momentum may never come if a touch stops it), its end → 4 s.
    private func phaseChanged(_ old: ScrollPhase, _ new: ScrollPhase) {
        switch (old, new) {
        case (_, .interacting): stopResume(); browsing = true
        case (.interacting, .decelerating): scheduleResume(Self.resumeAfterMomentumMs)
        case (.interacting, .idle), (.decelerating, .idle): scheduleResume()
        default: break
        }
    }

    /// Tapping a line seeks there and the automatic scroll resumes at once from it.
    private func tapped(_ i: Int, _ line: LyricLine) {
        stopResume()
        browsing = false
        scrollTo(i, animated: !reduced)
        music.seek(to: Double(line.timeMs) / 1000)
    }
}
