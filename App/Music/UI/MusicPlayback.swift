import NowfrogCore
import SwiftUI

/// Playback settings of the Spotifrog world (SF `state/playback.ts`): Transitions mode and Crossfade Duration under
/// `playback.*`. Like the Appearance store: the value changes at once, saves are serialised and skipped when unchanged,
/// a failed save reverts with a toast; the duration is saved 400 ms after the last change. Every change (and the
/// first read) is handed to the player, which re-plans the next transition (SF handleSettings).
@MainActor
@Observable
final class MusicPlayback {
    private(set) var settings = PlaybackSettings.defaults

    @ObservationIgnored private let library: MusicLibrary
    @ObservationIgnored private let toast: ToastCenter
    @ObservationIgnored private let apply: @MainActor (PlaybackSettings) -> Void
    @ObservationIgnored private var saving: Task<Void, Never>?
    @ObservationIgnored private var fadeSave: Task<Void, Never>?
    /// Fields the user touched before the first read: the saved value does not overwrite them.
    @ObservationIgnored private var touched: Set<String> = []

    static let fadeDebounce: Duration = .milliseconds(400)

    init(library: MusicLibrary, toast: ToastCenter, apply: @escaping @MainActor (PlaybackSettings) -> Void) {
        self.library = library
        self.toast = toast
        self.apply = apply
        Task { await load() }
    }

    /// Reads the saved values; what the user touched meanwhile is kept.
    func load() async {
        var raw: [String: String] = [:]
        for k in AutoMixSettings.keys { if let v = try? await library.setting(k) { raw[k] = v } }
        let saved = AutoMixSettings.parse(raw)
        if !touched.contains(AutoMixSettings.settingTransition) { settings.transition = saved.transition }
        if !touched.contains(AutoMixSettings.settingFadeSec) { settings.fadeSec = saved.fadeSec }
        apply(settings)
    }

    /// After a restore: the saved values win even if touched.
    func reload() async {
        fadeSave?.cancel()
        touched.removeAll()
        await load()
    }

    func setTransition(_ mode: TransitionMode) {
        touched.insert(AutoMixSettings.settingTransition)
        guard settings.transition != mode else { return }
        settings.transition = mode
        apply(settings)
        save(AutoMixSettings.settingTransition, mode.rawValue) { [weak self] saved in
            guard let self, self.settings.transition == mode, let back = TransitionMode(rawValue: saved ?? "") else { return }
            self.settings.transition = back
            self.apply(self.settings)
        }
    }

    func setFadeSec(_ value: Double) {
        let v = AutoMixSettings.clampFadeSec(value)
        touched.insert(AutoMixSettings.settingFadeSec)
        guard settings.fadeSec != v else { return }
        settings.fadeSec = v
        apply(settings)
        fadeSave?.cancel()
        fadeSave = Task { [weak self] in
            try? await Task.sleep(for: Self.fadeDebounce)
            guard !Task.isCancelled, let self else { return }
            self.fadeSave = nil
            self.save(AutoMixSettings.settingFadeSec, String(v)) { [weak self] saved in
                // back only if the value has not changed again meanwhile (and no newer save is waiting)
                guard let self, self.settings.fadeSec == v, self.fadeSave == nil else { return }
                self.settings.fadeSec = AutoMixSettings.parse([AutoMixSettings.settingFadeSec: saved ?? ""]).fadeSec
                self.apply(self.settings)
            }
        }
    }

    /// Saves `value` under `key` after the previous saves; a failure reverts to the saved value (nil = never saved).
    private func save(_ key: String, _ value: String, revert: @escaping @MainActor (String?) -> Void) {
        let previous = saving
        let library = library
        saving = Task { [weak self] in
            await previous?.value
            let saved = try? await library.setting(key)
            do {
                if saved == value { return }
                try await library.setSetting(key, value)
            } catch {
                revert(saved)
                self?.toast.show(SFText.t("toast.saveFailed"), symbol: "exclamationmark.triangle")
            }
        }
    }
}
