import NowfrogCore
import PhotosUI
import SwiftUI
import UIKit

// Spotifrog Profile (SF `profile.tsx`), opened from the profile circle next to the large titles, inside the tab:
// header with the photo (or initial) in the ring of the month's colours (tap = action sheet to choose or remove it),
// the name (tap = edit alert; empty = «You») and under it personality, streak and since when one listens; the
// milestone-notifications offer (first time only); the Stats preview (minutes, top artist, last 7 days; tap = Stats);
// the year-in-review card (only in its window); the track on repeat, the month's artists, the milestone board; Settings.
// Follows the phone's appearance like the other tab pages.

private enum ProfileLayout {
    /// Big photo (or initial) in the header.
    static let avatar: CGFloat = 88
    /// Colour ring around the photo and the background band between the two.
    static let ringWidth: CGFloat = 3.5
    static let ringGap: CGFloat = 3
    /// Avatar with the ring: fixed, so the ring arriving with the data moves nothing.
    static let avatarOuter: CGFloat = avatar + (ringWidth + ringGap) * 2
    /// Camera badge at the bottom right of the photo.
    static let photoBadge: CGFloat = 30
    /// Height of the last-7-days mini bars.
    static let miniBarsHeight: CGFloat = 36
    /// Empty skeleton bars while the preview is read.
    static let skeletonBars: [StatsBar] = (0..<7).map { StatsBar(key: "skeleton:\($0)", label: " ", minutes: 0) }
    /// Cover of the track on repeat and its round ▶ button.
    static let loopArt: CGFloat = 64
    static let loopPlay: CGFloat = 40
    /// Photos of the month's artists.
    static let artistCircle: CGFloat = 76
    /// Board medals: circle, lock of the ones to reach, progress bar.
    static let medal: CGFloat = 64
    static let medalLock: CGFloat = 22
    static let medalBar: CGFloat = 4
    /// Cards: radius and padding.
    static let cardRadius: CGFloat = 20
    static let cardPadding: CGFloat = 16
}

/// Data of the page: the Stats preview and the profile extras, read again after a library change while the page is
/// on screen (covered pages do not reread; coming back rereads once, only if something changed). A failed read keeps
/// what is shown.
@MainActor
@Observable
final class ProfilePageModel {
    private(set) var preview: ProfilePreview?
    private(set) var extras: ProfileExtras?
    @ObservationIgnored private var loadedVersion: Int?

    func load(_ library: MusicLibrary, version: Int) async {
        guard version != loadedVersion else { return }
        let now = Date()
        let translator = SFText.translator
        async let previewResult = Self.readPreview(library, now, translator)
        async let extrasResult = Self.readExtras(library, now)
        let p = await previewResult
        if let p { preview = p }
        let e = await extrasResult
        if let e {
            if extras == nil {
                withAnimation(.easeOut(duration: 0.25)) { extras = e }
            } else {
                extras = e
            }
        }
        // a read cut short (page covered) or failed is tried again next time
        if p != nil, e != nil, !Task.isCancelled { loadedVersion = version }
    }

    nonisolated private static func readPreview(_ library: MusicLibrary, _ now: Date, _ translator: SFTranslator) async -> ProfilePreview? {
        try? await StatsPage.loadProfilePreview(library.stats, now: now, translator: translator)
    }

    nonisolated private static func readExtras(_ library: MusicLibrary, _ now: Date) async -> ProfileExtras? {
        try? await ProfileExtrasLoader.loadProfileExtras(library.stats, library: library, now: now)
    }
}

/// Reload trigger: the library version, only while the page is visible.
private struct ProfileLoadKey: Equatable {
    let version: Int
    let visible: Bool
}

struct ProfileScreen: View {
    let ui: MusicUI
    @Environment(AppEnvironment.self) private var env
    @Environment(\.colorScheme) private var scheme
    @Environment(\.scenePhase) private var scenePhase
    @State private var model = ProfilePageModel()
    /// On screen (not covered by another page): the ring turns and the data rereads only then.
    @State private var visible = false
    @State private var editingName = false
    @State private var draftName = ""
    @State private var photoSheet = false
    @State private var pickingPhoto = false
    @State private var pickedPhoto: PhotosPickerItem?

    var body: some View {
        let profile = ui.profile
        let focused = visible && ui.wrapped == nil
        ScrollView {
            VStack(spacing: 22) {
                ProfilePageHeader(name: profile.loaded ? profile.displayName : "",
                                  initial: profile.initial,
                                  photo: MusicProfilePhoto.shown(env, profile),
                                  extras: model.extras,
                                  paused: !focused,
                                  onEdit: startEditingName,
                                  onEditPhoto: { photoSheet = true })
                if ui.milestoneNotifications.offer {
                    ProfileNotificationsCard { allow in
                        let notifications = ui.milestoneNotifications
                        Task { await notifications.answer(allow: allow) }
                    }
                }
                ProfileStatsCard(preview: model.preview) { ui.open(.stats) }
                ProfileWrappedCard { ui.wrapped = WrappedLaunch(preview: false) }
                if let extras = model.extras {
                    VStack(spacing: 22) {
                        if let loop = extras.loop { ProfileLoopCard(ui: ui, loop: loop) }
                        if !extras.artists.isEmpty { ProfileArtistsCard(ui: ui, artists: extras.artists) }
                        ProfileMilestonesCard(medals: extras.medals) { ui.open(.milestones) }
                    }
                    .transition(.opacity)
                }
                ProfileSettingsGroup { ui.showSettings = true }
            }
            .padding(.horizontal, SFTheme.contentMargin)
            .padding(.top, 8)
            .padding(.bottom, 32)
        }
        .background(SFTheme.background(scheme))
        .navigationTitle(SFText.t("profile.title"))
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { visible = true }
        .onDisappear { visible = false }
        .task(id: ProfileLoadKey(version: ui.version, visible: visible)) {
            guard visible else { return }
            await model.load(ui.music.library, version: ui.version)
        }
        .task(id: visible) {
            guard visible else { return }
            await ui.milestoneNotifications.refresh()
        }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active, visible else { return }
            let notifications = ui.milestoneNotifications
            Task { await notifications.refresh() }
        }
        .alert(SFText.t("profile.name.title"), isPresented: $editingName) {
            TextField("", text: $draftName)
            Button(SFText.t("common.cancel"), role: .cancel) {}
            Button(SFText.t("common.save")) { saveName() }
                .keyboardShortcut(.defaultAction)
        } message: {
            Text(SFText.t("profile.name.message"))
        }
        .confirmationDialog(SFText.t("profile.photo.label"), isPresented: $photoSheet, titleVisibility: .hidden) {
            photoActions(hasPhoto: profile.photo != nil)
        }
        .photosPicker(isPresented: $pickingPhoto, selection: $pickedPhoto, matching: .images)
        .onChange(of: pickedPhoto) { _, item in
            guard let item else { return }
            pickedPhoto = nil
            choosePhoto(item)
        }
    }

    // MARK: name and photo

    private func startEditingName() {
        draftName = ui.profile.name ?? ""
        editingName = true
    }

    private func saveName() {
        let value = draftName
        let profile = ui.profile
        let toast = ui.toast
        Task {
            do {
                try await profile.save(name: value)
            } catch {
                toast.show(SFText.t("profile.name.failed"), symbol: "exclamationmark.triangle")
            }
        }
    }

    /// iOS action sheet like the playlist cover: «Remove Photo» (destructive) only with a Spotifrog photo.
    @ViewBuilder private func photoActions(hasPhoto: Bool) -> some View {
        Button(SFText.t("profile.photo.choose")) { pickingPhoto = true }
        if hasPhoto {
            Button(SFText.t("profile.photo.remove"), role: .destructive) { removePhoto() }
        }
        Button(SFText.t("common.cancel"), role: .cancel) {}
    }

    private func choosePhoto(_ item: PhotosPickerItem) {
        let profile = ui.profile
        let toast = ui.toast
        Task {
            do {
                try await profile.choose(item)
            } catch {
                toast.show(SFText.t("profile.photo.failed"), symbol: "exclamationmark.triangle")
            }
        }
    }

    private func removePhoto() {
        let profile = ui.profile
        let toast = ui.toast
        Task {
            do {
                try await profile.removePhoto()
            } catch {
                toast.show(SFText.t("profile.photo.failed"), symbol: "exclamationmark.triangle")
            }
        }
    }
}

// MARK: - header

/// Photo (or initial) in the ring of the month's colours, slowly turning, with the camera badge (tap = action sheet);
/// tappable name with the pencil (tap = edit); under it personality and streak («Night Owl 🦉 · 5 days in a row 🐾») and
/// since when one listens, each hidden if missing. While the data is read invisible lines of the same height hold
/// the place (the cards below do not jump).
private struct ProfilePageHeader: View {
    let name: String
    let initial: String
    let photo: UIImage?
    let extras: ProfileExtras?
    /// Page covered (another screen on top): the ring stops.
    let paused: Bool
    let onEdit: () -> Void
    let onEditPhoto: () -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(spacing: 12) {
            photoButton
            VStack(spacing: 6) {
                nameButton
                lines
            }
            .frame(maxWidth: .infinity)
        }
        .padding(.top, 8)
    }

    private var photoButton: some View {
        let bg = SFTheme.background(scheme)
        return Button(action: onEditPhoto) {
            ZStack(alignment: .bottomTrailing) {
                ProfileAvatar(size: ProfileLayout.avatar, initial: initial, photo: photo,
                              ringColors: extras?.ringColors, paused: paused,
                              ringWidth: ProfileLayout.ringWidth, gapColor: bg, gapWidth: ProfileLayout.ringGap)
                    .frame(width: ProfileLayout.avatarOuter, height: ProfileLayout.avatarOuter)
                Image(systemName: "camera.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.white)
                    .frame(width: ProfileLayout.photoBadge, height: ProfileLayout.photoBadge)
                    .background(SFTheme.accent(scheme), in: Circle())
                    .overlay(Circle().strokeBorder(bg, lineWidth: 3))
            }
            .frame(width: ProfileLayout.avatarOuter, height: ProfileLayout.avatarOuter)
            .contentShape(Circle())
        }
        .buttonStyle(PressOpacityStyle())
        .accessibilityLabel(SFText.t("profile.photo.label"))
        .accessibilityHint(SFText.t("profile.photo.hint"))
    }

    private var nameButton: some View {
        Button(action: onEdit) {
            HStack(spacing: 8) {
                Text(name)
                    .font(.sf(26, weight: .heavy))
                    .tracking(-0.4)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .foregroundStyle(SFTheme.text(scheme))
                Image(systemName: "pencil")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(SFTheme.secondaryText(scheme))
            }
            .padding(8)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressOpacityStyle())
        .padding(-8)
        .accessibilityLabel(name)
        .accessibilityHint(SFText.t("profile.editName"))
    }

    @ViewBuilder private var lines: some View {
        if let extras {
            let mood = ProfileExtrasLoader.profileMoodLine(personality: extras.personality, streak: extras.streak,
                                                           translator: SFText.translator)
            let moodLabel = ProfileExtrasLoader.profileMoodLabel(personality: extras.personality, streak: extras.streak,
                                                                 translator: SFText.translator)
            let since = ProfileExtrasLoader.profileSinceLine(extras.since, translator: SFText.translator)
            if mood != nil || since != nil {
                VStack(spacing: 2) {
                    if let mood {
                        Text(mood)
                            .font(.sf(15, weight: .semibold))
                            .foregroundStyle(SFTheme.softText(scheme))
                            .multilineTextAlignment(.center)
                            .lineLimit(2)
                            .accessibilityLabel(moodLabel ?? mood)
                    }
                    if let since {
                        Text(since)
                            .font(.sf(13))
                            .foregroundStyle(SFTheme.secondaryText(scheme))
                            .multilineTextAlignment(.center)
                            .lineLimit(2)
                    }
                }
                .transition(.opacity)
            }
        } else {
            VStack(spacing: 2) {
                Text(" ").font(.sf(15, weight: .semibold))
                Text(" ").font(.sf(13))
            }
            .hidden()
            .accessibilityHidden(true)
        }
    }
}

// MARK: - cards

/// Card background: the theme fill, radius 20 continuous, padding 16.
private struct ProfileCardStyle: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    func body(content: Content) -> some View {
        content
            .padding(ProfileLayout.cardPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(SFTheme.fill(scheme), in: RoundedRectangle(cornerRadius: ProfileLayout.cardRadius, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: ProfileLayout.cardRadius, style: .continuous))
    }
}

private extension View {
    func profileCard() -> some View { modifier(ProfileCardStyle()) }
}

/// Card title: 17/700, tracking −0.2.
private struct ProfileCardTitle: View {
    let text: String
    var lines: Int? = 1
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        Text(text)
            .font(.sf(17, weight: .bold))
            .tracking(-0.2)
            .lineLimit(lines)
            .foregroundStyle(SFTheme.text(scheme))
    }
}

/// The milestone-notifications offer («I'll let you know when you reach a milestone»): «Turn On» asks iOS for the
/// permission, «Not Now» closes it. Either way it does not come back.
private struct ProfileNotificationsCard: View {
    let answer: (Bool) -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "bell.badge.fill")
                    .font(.system(size: 22))
                    .foregroundStyle(SFTheme.accent(scheme))
                    .frame(width: 22, height: 22)
                VStack(alignment: .leading, spacing: 2) {
                    ProfileCardTitle(text: SFText.t("profile.notifications.title"), lines: nil)
                        .accessibilityAddTraits(.isHeader)
                    Text(SFText.t("profile.notifications.body"))
                        .font(.sf(14))
                        .foregroundStyle(SFTheme.secondaryText(scheme))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack(spacing: 10) {
                button(SFText.t("profile.notifications.later"), background: SFTheme.background(scheme),
                       color: SFTheme.text(scheme)) { answer(false) }
                button(SFText.t("profile.notifications.allow"), background: SFTheme.accent(scheme),
                       color: Color.white) { answer(true) }
            }
        }
        .profileCard()
    }

    private func button(_ title: String, background: Color, color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.sf(15, weight: .semibold))
                .foregroundStyle(color)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, minHeight: 40)
                .background(background, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(PressOpacityStyle())
    }
}

/// Year-in-review card (mockup Stats.dc.html): «Your 2026», «Your year in review is ready». Only in the recap window
/// (December – 15 January, `Wrapped.wrappedYear`); outside it is not there. Fixed mockup colours, the same in light
/// and dark.
private struct ProfileWrappedCard: View {
    let onPress: () -> Void

    var body: some View {
        if let year = Wrapped.wrappedYear(Date()) {
            let yearText = Wrapped.yearText(year, translator: SFText.translator)
            let title = SFText.t("profile.wrapped.title", ["year": .string(yearText)])
            let subtitle = SFText.t("profile.wrapped.subtitle")
            Button(action: onPress) {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title)
                            .font(.sf(18, weight: .heavy))
                            .lineLimit(1)
                            .foregroundStyle(Color.white)
                        Text(subtitle)
                            .font(.sf(13))
                            .foregroundStyle(Color(hex: 0xF0E6F5))
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(Color.white)
                }
                .padding(.vertical, 14)
                .padding(.horizontal, 16)
                .background { ProfileWrappedBackground() }
                .clipShape(RoundedRectangle(cornerRadius: ProfileLayout.cardRadius, style: .continuous))
                .contentShape(RoundedRectangle(cornerRadius: ProfileLayout.cardRadius, style: .continuous))
            }
            .buttonStyle(PressOpacityStyle())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(joinParts([title, subtitle], ", "))
            .accessibilityAddTraits(.isButton)
        }
    }
}

/// The mockup's two blobs (.c1) on #1B1030: radial gradients (circle, farthest corner) of #FF8A5B at 30 % / 30 % fading
/// out at 60 % and of #7B2FF7 at 75 % / 70 % fading out at 65 %; the orange one on top.
private struct ProfileWrappedBackground: View {
    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            ZStack {
                Color(hex: 0x1B1030)
                blob(0x7B2FF7, x: 0.75, y: 0.70, stop: 0.65, w: w, h: h)
                blob(0xFF8A5B, x: 0.30, y: 0.30, stop: 0.60, w: w, h: h)
            }
        }
    }

    private func blob(_ hex: UInt32, x: CGFloat, y: CGFloat, stop: CGFloat, w: CGFloat, h: CGFloat) -> some View {
        let dx = max(x, 1 - x) * w
        let dy = max(y, 1 - y) * h
        let radius = (dx * dx + dy * dy).squareRoot()
        let color = Color(hex: hex)
        let gradient = Gradient(stops: [.init(color: color, location: 0), .init(color: color.opacity(0), location: stop)])
        return RadialGradient(gradient: gradient, center: UnitPoint(x: x, y: y), startRadius: 0, endRadius: max(radius, 1))
    }
}

/// «On Repeat This Week»: the most played track of the last 7 days, with cover, title, artist and plays. The whole
/// card (with the ▶ button on the right) plays it, in the card's context.
private struct ProfileLoopCard: View {
    let ui: MusicUI
    let loop: RankedTrack
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let track = loop.track
        let title = SFText.t("profile.loop.title")
        let artists = track.artists.joined(separator: ", ")
        let playsText = SFText.t("stats.plays", ["count": .number(Double(loop.plays))])
        Button {
            ui.music.play([track], at: 0, context: PlayContext(type: .stats, title: title))
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                ProfileCardTitle(text: title)
                    .padding(.bottom, 6)
                HStack(spacing: 12) {
                    SFArtwork(url: track.artworkUrl, size: ProfileLayout.loopArt, radius: 10)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(track.title)
                            .font(.sf(16, weight: .semibold))
                            .lineLimit(1)
                            .foregroundStyle(SFTheme.text(scheme))
                        if !artists.isEmpty {
                            Text(artists)
                                .font(.sf(14))
                                .lineLimit(1)
                                .foregroundStyle(SFTheme.secondaryText(scheme))
                        }
                        Text(playsText)
                            .font(.sf(13))
                            .monospacedDigit()
                            .lineLimit(1)
                            .foregroundStyle(SFTheme.secondaryText(scheme))
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    // the play triangle leans left: two points on the left centre it to the eye
                    Image(systemName: "play.fill")
                        .font(.system(size: 17))
                        .foregroundStyle(Color.white)
                        .padding(.leading, 2)
                        .frame(width: ProfileLayout.loopPlay, height: ProfileLayout.loopPlay)
                        .background(SFTheme.accent(scheme), in: Circle())
                }
            }
            .profileCard()
        }
        .buttonStyle(PressOpacityStyle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(joinParts([title, track.title, artists, playsText], ", "))
        .accessibilityHint(SFText.t("trackRow.playHint"))
        .accessibilityAddTraits(.isButton)
    }
}

/// «Your Top Artists This Month»: the first 3 by minutes, as circles with the name. A tap opens the artist page (the
/// shared tap guard of `MusicUI.open`); an artist without id is not tappable.
private struct ProfileArtistsCard: View {
    let ui: MusicUI
    let artists: [RankedArtist]

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ProfileCardTitle(text: SFText.t("profile.artists.title"))
                .accessibilityAddTraits(.isHeader)
                .padding(.bottom, 6)
            HStack(alignment: .top, spacing: 18) {
                ForEach(artists, id: \.key) { a in
                    circle(a)
                }
            }
        }
        .profileCard()
    }

    @ViewBuilder private func circle(_ a: RankedArtist) -> some View {
        let summary = ArtistSummary(id: a.artistId ?? a.key, name: a.name, artworkUrl: a.artworkUrl)
        if let id = a.artistId {
            Button {
                ui.open(.artist(id: id, seed: summary))
            } label: {
                ArtistCircle(artist: summary, size: ProfileLayout.artistCircle)
            }
            .buttonStyle(PressScaleStyle())
            .accessibilityHint(SFText.t("player.openArtistHint"))
        } else {
            ArtistCircle(artist: summary, size: ProfileLayout.artistCircle)
        }
    }
}

/// «Milestones», always shown: one medal per kind in a three-column grid, with how many are reached at the top right
/// («4 of 11»). Reached first, from the most important; then the others, grey with the lock and the first step.
/// nowfrog: the whole card opens the Milestones page (history and what is next).
private struct ProfileMilestonesCard: View {
    let medals: [BoardMedal]
    let open: () -> Void
    @Environment(\.colorScheme) private var scheme

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 0, alignment: .top), count: 3)

    var body: some View {
        let title = SFText.t("profile.medals.title")
        let reached = medals.filter { $0.top != nil }.count
        let counts: [String: SFParam] = ["count": .number(Double(reached)), "total": .number(Double(medals.count))]
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 12) {
                ProfileCardTitle(text: title)
                Spacer(minLength: 0)
                Text(SFText.t("profile.medals.count", counts))
                    .font(.sf(15, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(SFTheme.secondaryText(scheme))
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(SFTheme.secondaryText(scheme))
            }
            .padding(.bottom, 10)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(joinParts([title, SFText.t("profile.medals.countLabel", counts)], ", "))
            .accessibilityAddTraits(.isHeader)
            LazyVGrid(columns: columns, alignment: .center, spacing: 20) {
                ForEach(medals, id: \.kind) { m in
                    ProfileMedalCell(medal: m)
                        .padding(.horizontal, 4)
                }
            }
            .padding(.horizontal, -4)
            .padding(.top, 6)
        }
        .profileCard()
        .onTapGesture(perform: open)
        .accessibilityAction(named: SFText.t("milestones.all"), open)
    }
}

/// One board medal. Reached: the kind's gradient face with a white symbol. To reach: grey circle, grey symbol and the
/// lock. Under it: the step («100 hours»), the progress bar to the next step (in colour if reached) and what is
/// missing, or «Complete» with every step.
private struct ProfileMedalCell: View {
    let medal: BoardMedal
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        if let shown = medal.top ?? medal.next?.milestone {
            VStack(spacing: 0) {
                face
                    .frame(width: ProfileLayout.medal, height: ProfileLayout.medal)
                    .padding(.bottom, 8)
                Text(Milestones.milestoneMedalText(shown, translator: SFText.translator))
                    .font(.sf(13, weight: .semibold))
                    .tracking(-0.1)
                    .multilineTextAlignment(.center)
                    .lineLimit(3)
                    .foregroundStyle(medal.top != nil ? SFTheme.text(scheme) : SFTheme.secondaryText(scheme))
                if medal.next != nil { bar.padding(.top, 7) }
                Text(missingText)
                    .font(.sf(11))
                    .monospacedDigit()
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .foregroundStyle(SFTheme.secondaryText(scheme))
                    .padding(.top, 5)
            }
            .frame(maxWidth: .infinity)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Self.label(medal))
        }
    }

    private var missingText: String {
        guard let next = medal.next else { return SFText.t("profile.medals.complete") }
        return ProfileExtrasLoader.milestoneMissingText(next, translator: SFText.translator)
    }

    @ViewBuilder private var face: some View {
        let symbol = MilestoneMedal.symbol(medal.kind)
        if medal.top != nil {
            ZStack {
                MedalFace(kind: medal.kind, glow: 14)
                Image(systemName: symbol)
                    .font(.system(size: 28, weight: .semibold))
                    .foregroundStyle(Color.white)
            }
        } else {
            let bg = SFTheme.background(scheme)
            let secondary = SFTheme.secondaryText(scheme)
            Circle()
                .fill(SFTheme.fill(scheme))
                .overlay {
                    Image(systemName: symbol)
                        .font(.system(size: 28))
                        .foregroundStyle(secondary)
                }
                .overlay(alignment: .bottomTrailing) {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(bg)
                        .frame(width: ProfileLayout.medalLock, height: ProfileLayout.medalLock)
                        .background(secondary, in: Circle())
                        .overlay(Circle().strokeBorder(bg, lineWidth: 2))
                        .offset(x: 3, y: 3)
                }
        }
    }

    private var bar: some View {
        let width = ProfileLayout.medal - 8
        let progress = (medal.progress * 100).rounded() / 100
        let color = medal.top != nil ? MilestoneMedal.colors(medal.kind).from : SFTheme.secondaryText(scheme)
        return ZStack(alignment: .leading) {
            Capsule().fill(SFTheme.fill(scheme))
            Capsule().fill(color).frame(width: width * min(1, max(0, progress)))
        }
        .frame(width: width, height: ProfileLayout.medalBar)
        .clipShape(Capsule())
    }

    /// VoiceOver: «Milestone: 100 hours of music. Next: 250 hours of music, 150 hours to go»; every step reached
    /// «Milestone: 5000 hours of music. All levels reached»; to reach «Up next: 10 hours of music, 3 hours to go».
    static func label(_ medal: BoardMedal) -> String {
        let tr = SFText.translator
        let missing = medal.next.map { ProfileExtrasLoader.milestoneMissingText($0, translator: tr) } ?? ""
        let topName = medal.top.map { Milestones.milestoneName($0, translator: tr) }
        let nextName = medal.next.map { Milestones.milestoneName($0.milestone, translator: tr) }
        if let topName, let nextName {
            let params: [String: SFParam] = ["milestone": .string(topName), "next": .string(nextName), "missing": .string(missing)]
            return SFText.t("profile.medals.reachedNext", params)
        }
        if let topName {
            return SFText.t("profile.medals.reached", ["milestone": .string(topName)])
        }
        guard let nextName else { return "" }
        let params: [String: SFParam] = ["milestone": .string(nextName), "missing": .string(missing)]
        return SFText.t("profile.medals.next", params)
    }
}

/// Stats preview: the month's minutes, top artist and 7 mini bars (last days, today included). The whole card opens
/// Stats. Without plays in the month a kind sentence instead of the numbers. While reading, an invisible skeleton with
/// the same rows holds the full card's height (Dynamic Type too): nothing jumps when the data arrives.
private struct ProfileStatsCard: View {
    let preview: ProfilePreview?
    let onPress: () -> Void
    @Environment(\.colorScheme) private var scheme

    private var minutes: Int {
        guard let preview else { return 0 }
        return Int(preview.minutes.rounded())
    }

    /// Read, but no plays in the month.
    private var empty: Bool { preview != nil && minutes == 0 && preview?.topArtist == nil }

    /// Bars shown: only with data and plays.
    private var bars: [StatsBar]? {
        guard let preview, !empty else { return nil }
        return preview.bars
    }

    private var minutesText: String? {
        guard preview != nil, !empty else { return nil }
        return SFText.t("profile.stats.minutes", ["count": .number(Double(minutes))])
    }

    private var artistText: String? {
        guard let artist = preview?.topArtist else { return nil }
        return SFText.t("profile.stats.topArtist", ["name": .string(artist.name)])
    }

    private var emptyText: String? { empty ? SFText.t("profile.stats.empty") : nil }

    var body: some View {
        let minutesText = minutesText
        let artistText = artistText
        let emptyText = emptyText
        let bars = bars
        let barsText: String? = bars.map { Self.barsLabel($0) }
        let label = joinParts([SFText.t("stats.title"), minutesText, artistText, emptyText, barsText], ", ")
        Button(action: onPress) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 12) {
                    ProfileCardTitle(text: SFText.t("stats.title"))
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(SFTheme.secondaryText(scheme))
                }
                .padding(.bottom, 4)
                if let minutesText {
                    Text(minutesText)
                        .font(.sf(22, weight: .heavy))
                        .tracking(-0.4)
                        .monospacedDigit()
                        .foregroundStyle(SFTheme.text(scheme))
                }
                if let artistText {
                    Text(artistText)
                        .font(.sf(14))
                        .lineLimit(1)
                        .foregroundStyle(SFTheme.secondaryText(scheme))
                }
                if let emptyText {
                    Text(emptyText)
                        .font(.sf(14))
                        .foregroundStyle(SFTheme.secondaryText(scheme))
                }
                if let bars {
                    ProfileMiniBars(bars: bars).padding(.top, 10)
                }
                if preview == nil { skeleton }
            }
            .profileCard()
        }
        .buttonStyle(PressOpacityStyle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityHint(SFText.t("profile.stats.hint"))
        .accessibilityAddTraits(.isButton)
    }

    private var skeleton: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(SFText.t("profile.stats.minutes", ["count": .number(0)]))
                .font(.sf(22, weight: .heavy))
                .tracking(-0.4)
            Text(SFText.t("profile.stats.bars"))
                .font(.sf(14))
                .lineLimit(1)
            ProfileMiniBars(bars: ProfileLayout.skeletonBars).padding(.top, 10)
        }
        .hidden()
        .accessibilityHidden(true)
    }

    /// The last 7 days for VoiceOver: «Last 7 days: Monday 16 November 32 min, …».
    static func barsLabel(_ bars: [StatsBar]) -> String {
        let items = bars.map { b -> String in
            let parts = b.key.split(separator: ":")
            let day = parts.count > 1 ? Int64(parts[1]) : nil
            let label = day.map { SFText.formats.longDate(StatsTime.dayToDate($0)) } ?? b.label
            let value = SFText.t("duration.shortMinutes", ["minutes": .number(b.minutes.rounded())])
            return SFText.t("stats.chart.item", ["label": .string(label), "value": .string(value)])
        }
        return SFText.t("stats.chart.list", ["title": .string(SFText.t("profile.stats.bars")),
                                             "items": .string(items.joined(separator: ", "))])
    }
}

/// Seven still bars (the card is a preview: the animated charts are in Stats), today at full colour. VoiceOver reads
/// them from the card's label.
private struct ProfileMiniBars: View {
    let bars: [StatsBar]
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let scales = ChartGeometry.barScales(bars.map(\.minutes))
        let accent = SFTheme.accent(scheme)
        HStack(alignment: .top, spacing: 6) {
            ForEach(Array(bars.enumerated()), id: \.element.key) { i, b in
                let scale = i < scales.count ? scales[i] : 0
                let height = max(2, CGFloat(scale) * ProfileLayout.miniBarsHeight)
                VStack(spacing: 4) {
                    UnevenRoundedRectangle(topLeadingRadius: 3, topTrailingRadius: 3)
                        .fill(accent)
                        .opacity(i == bars.count - 1 ? 1 : 0.55)
                        .frame(maxWidth: 18)
                        .frame(height: height)
                        .frame(maxWidth: .infinity, maxHeight: ProfileLayout.miniBarsHeight, alignment: .bottom)
                        .frame(height: ProfileLayout.miniBarsHeight)
                    Text(b.label)
                        .font(.sf(11, weight: .semibold))
                        .foregroundStyle(SFTheme.secondaryText(scheme))
                        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                }
                .frame(maxWidth: .infinity)
            }
        }
        .accessibilityHidden(true)
    }
}

/// Settings row in an iOS grouped card (SF `Group` + `ActionRow` with chevron): opens the Settings sheet.
private struct ProfileSettingsGroup: View {
    let onPress: () -> Void
    @Environment(\.colorScheme) private var scheme
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let dark = scheme == .dark
        let background = dark ? Color(hex: 0x17171B) : Color.white
        let border = dark ? Color.white.opacity(0.12) : Color(hex: 0x111114).opacity(0.08)
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        Button(action: onPress) {
            HStack(spacing: 12) {
                Image(systemName: "gearshape")
                    .font(.system(size: 18))
                    .foregroundStyle(SFTheme.accent(scheme))
                Text(SFText.t("nav.settings"))
                    .font(.sf(16, weight: .semibold))
                    .lineLimit(2)
                    .foregroundStyle(SFTheme.text(scheme))
                    .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.right")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(SFTheme.secondaryText(scheme))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .frame(minHeight: 48)
            .contentShape(Rectangle())
        }
        .buttonStyle(ProfileRowStyle())
        .background(background)
        .clipShape(shape)
        .overlay(shape.strokeBorder(border, lineWidth: 1 / max(displayScale, 1)))
    }
}

/// Grouped-row press feedback: the row gets the theme fill.
private struct ProfileRowStyle: ButtonStyle {
    @Environment(\.colorScheme) private var scheme
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(configuration.isPressed ? SFTheme.fill(scheme) : Color.clear)
    }
}
