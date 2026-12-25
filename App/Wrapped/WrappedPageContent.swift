import SwiftUI
import UIKit
import NowfrogCore

/// The words of a page (eyebrow, the counting headline, the sentence), its extras (the months of the busiest month,
/// the summary card at the end) and the painting's credit in small type. Text never takes touches: they go to the
/// story's tap layer underneath. The pages next to the one on screen are drawn ahead, hidden and not `active`: the
/// words come in each time a page becomes active and go back to their start at once when it stops being (by then it
/// is off screen), so nothing on screen ever jumps back to a start state.
struct WrappedPageContent: View {
    let session: WrappedStorySession
    let page: WrappedPage
    let style: WrappedStyle
    var active = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(AppEnvironment.self) private var env
    @State private var shown = false
    /// "Add my photos and people" on the last page: off each time the story opens. The card on screen shows what the
    /// shared image will carry, so the switch is visible before sharing.
    @State private var withPhotos = false
    @State private var sharePhotos = WrappedSharePhotos.none

    private var line: WrappedLine? { session.snapshot.line(page) }
    private var painting: WrappedPainting { session.theme.painting(for: page) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Spacer(minLength: 24)
            switch page {
            case .opening: opening
            case .closing: closing
            default: standard
            }
            credit
                .padding(.top, 18)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onAppear { reveal() }
        .onChange(of: active) { reveal() }
    }

    private func reveal() {
        if active {
            shown = true
        } else {
            var still = Transaction()
            still.disablesAnimations = true
            withTransaction(still) { shown = false }
        }
    }

    // MARK: Pages

    private var standard: some View {
        VStack(alignment: .leading, spacing: 14) {
            // the top titles' covers, laid out the theme's way, come in before the numbers
            let covers = session.snapshot.data.covers(for: page)
            if !covers.isEmpty {
                WrappedCoverStage(covers: covers, snapshot: session.snapshot, style: style, animate: !reduceMotion, active: active)
                    .padding(.bottom, 6)
            }
            eyebrow(line?.eyebrow ?? page.title)
                .reveal(shown, delay: 0, reduceMotion: reduceMotion)
            WrappedHeadline(text: line?.headline ?? page.title, font: style.font(46, .semibold), color: style.ink,
                            animate: !reduceMotion, active: active)
                .italic(style.italicHeadlines && style.lettering != .classic)
                .textCase(style.headlineCase)
                .shadow(color: .black.opacity(0.35), radius: 8, y: 2)
                .reveal(shown, delay: 0.08, reduceMotion: reduceMotion)
            if page == .busiestMonth {
                WrappedMonthStrokes(months: session.snapshot.data.months, accent: style.accent, ink: style.ink, animate: !reduceMotion,
                                    active: active)
                    .frame(height: 64)
                    .padding(.vertical, 4)
                    .reveal(shown, delay: 0.16, reduceMotion: reduceMotion)
            }
            if let detail = line?.detail, !detail.isEmpty {
                Text(detail)
                    .font(style.font(20))
                    .foregroundStyle(style.ink.opacity(0.92))
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .shadow(color: .black.opacity(0.4), radius: 6)
                    .reveal(shown, delay: 0.22, reduceMotion: reduceMotion)
            }
            if page == .photos, let photos = session.snapshot.data.photos {
                WrappedPhotosMosaic(photos: photos, style: style, animate: !reduceMotion, active: active)
                    .reveal(shown, delay: 0.3, reduceMotion: reduceMotion)
            }
        }
        .allowsHitTesting(false)
    }

    private var opening: some View {
        VStack(alignment: .leading, spacing: 16) {
            eyebrow("\(String(session.snapshot.year)) · \(session.theme.name)")
                .reveal(shown, delay: 0, reduceMotion: reduceMotion)
            Text(line?.headline ?? "Your \(String(session.snapshot.year)), painted.")
                .font(style.font(52, .semibold))
                .italic(style.italicHeadlines)
                .textCase(style.headlineCase)
                .foregroundStyle(style.ink)
                .fixedSize(horizontal: false, vertical: true)
                .shadow(color: .black.opacity(0.35), radius: 10, y: 2)
                .reveal(shown, delay: 0.1, reduceMotion: reduceMotion)
            if let detail = line?.detail, !detail.isEmpty {
                Text(detail)
                    .font(style.font(20))
                    .foregroundStyle(style.ink.opacity(0.92))
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .reveal(shown, delay: 0.25, reduceMotion: reduceMotion)
            }
            Text(session.theme.tagline)
                .font(style.font(15).italic())
                .foregroundStyle(style.accent)
                .reveal(shown, delay: 0.4, reduceMotion: reduceMotion)
        }
        .allowsHitTesting(false)
    }

    private var closing: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 10) {
                eyebrow(line?.eyebrow ?? "That was \(String(session.snapshot.year))")
                Text(line?.headline ?? "")
                    .font(style.font(36, .semibold))
                    .italic(style.italicHeadlines)
                    .textCase(style.headlineCase)
                    .foregroundStyle(style.ink)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .allowsHitTesting(false)
            .reveal(shown, delay: 0, reduceMotion: reduceMotion)

            WrappedSummaryCard(snapshot: session.snapshot, theme: session.theme,
                               photoImages: sharePhotos.images, people: sharePhotos.people)
                .frame(maxWidth: 360)
                .allowsHitTesting(false)
                .reveal(shown, delay: 0.15, reduceMotion: reduceMotion)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.25), value: sharePhotos)

            WrappedShareButton(snapshot: session.snapshot, theme: session.theme, style: style,
                               extras: sharePhotos, withPhotos: $withPhotos) { open in
                session.hold(open)
            }
            .reveal(shown, delay: 0.3, reduceMotion: reduceMotion)

            // the card grows with the photos: the closing sentence makes room for them
            if !withPhotos, let detail = line?.detail, !detail.isEmpty {
                Text(detail)
                    .font(style.font(16).italic())
                    .foregroundStyle(style.ink.opacity(0.85))
                    .allowsHitTesting(false)
            }
        }
        .task(id: withPhotos) {
            sharePhotos = withPhotos ? await WrappedSharePhotos.load(session.snapshot, env: env) : .none
        }
    }

    // MARK: Pieces

    private func eyebrow(_ text: String) -> some View {
        Text(text)
            .font(style.font(14, .semibold))
            .tracking(style.eyebrowTracking)
            .textCase(.uppercase)
            .foregroundStyle(style.accent)
            .shadow(color: .black.opacity(0.5), radius: 4)
    }

    private var credit: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(painting.title).italic()
            Text("\(painting.artist), \(painting.year)")
        }
        .font(style.font(12))
        .foregroundStyle(style.muted.opacity(0.9))
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Painting: \(painting.title) by \(painting.artist), \(painting.year)")
    }
}

/// Twelve brush strokes, one per month, the busiest in the accent colour; they grow in when their page becomes
/// `active`.
struct WrappedMonthStrokes: View {
    let months: [Double]
    let accent: Color
    let ink: Color
    let animate: Bool
    var active = true
    @State private var grown = false

    var body: some View {
        let top = max(months.max() ?? 0, 1)
        let best = months.indices.max { months[$0] < months[$1] }
        HStack(alignment: .bottom, spacing: 6) {
            ForEach(0..<12, id: \.self) { i in
                let v = i < months.count ? months[i] : 0
                VStack(spacing: 4) {
                    Capsule()
                        .fill(i == best ? accent : ink.opacity(0.55))
                        .frame(height: max(3, 44 * (grown ? v / top : 0.02)))
                    Text(String(WrappedFormat.month(i + 1).prefix(1)))
                        .font(.system(size: 10, weight: .semibold, design: .serif))
                        .foregroundStyle(ink.opacity(i == best ? 1 : 0.6))
                }
                .frame(maxWidth: .infinity, alignment: .bottom)
            }
        }
        .onAppear { grow() }
        .onChange(of: active) { grow() }
        .accessibilityHidden(true)
    }

    private func grow() {
        if !animate {
            grown = true
        } else if active {
            withAnimation(.spring(duration: 0.9, bounce: 0.25).delay(0.2)) { grown = true }
        } else {
            var still = Transaction()
            still.disablesAnimations = true
            withTransaction(still) { grown = false }
        }
    }
}

private extension View {
    /// Fades and rises in after `delay` (a plain fade with Reduce Motion); back to hidden without animating.
    func reveal(_ on: Bool, delay: Double, reduceMotion: Bool) -> some View {
        self
            .opacity(on ? 1 : 0)
            .offset(y: on || reduceMotion ? 0 : 14)
            .animation(on ? (reduceMotion ? .easeOut(duration: 0.3) : .easeOut(duration: 0.55).delay(delay)) : nil, value: on)
    }
}
