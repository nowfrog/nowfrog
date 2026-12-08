import NowfrogCore
import SwiftUI
import UIKit

/// Appearance settings of the Spotifrog world (SF `state/appearance.ts`): switches and intensity under `appearance.*`,
/// plus Reduce Motion and Low Power Mode watched live. Stores update at once, saves are serialised, unchanged values
/// are skipped, a failed save reverts with a toast; intensity is saved 400 ms after the last change, 2 decimals.
@MainActor
@Observable
final class MusicAppearance {
    private(set) var appearance = Appearance.defaults
    private(set) var env = EffectsEnv(reduceMotion: UIAccessibility.isReduceMotionEnabled,
                                      lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled)
    var effects: Effects { effectiveEffects(appearance, env) }

    @ObservationIgnored private let library: MusicLibrary
    @ObservationIgnored private let toast: ToastCenter
    @ObservationIgnored private var saving: Task<Void, Never>?
    @ObservationIgnored private var intensitySave: Task<Void, Never>?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    static let intensityDebounce: Duration = .milliseconds(400)

    init(library: MusicLibrary, toast: ToastCenter) {
        self.library = library
        self.toast = toast
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: UIAccessibility.reduceMotionStatusDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.env.reduceMotion = UIAccessibility.isReduceMotionEnabled }
        })
        observers.append(center.addObserver(forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.env.lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled }
        })
        Task { await reload() }
    }

    /// Reads the saved values (also after a restore).
    func reload() async {
        var raw: [String: String?] = [:]
        for k in Appearance.keys { raw[k] = try? await library.setting(k) }
        appearance = Appearance.parse(raw)
    }

    func set(_ flag: Appearance.Flag, _ on: Bool) {
        guard appearance[flag] != on else { return }
        appearance[flag] = on
        save(Appearance.key(flag), on ? "1" : "0") { [weak self] in
            guard let self, self.appearance[flag] == on else { return }
            self.appearance[flag] = !on
        }
    }

    func setIntensity(_ value: Double) {
        let v = min(1, max(0, value))
        guard appearance.intensity != v else { return }
        let before = appearance.intensity
        appearance.intensity = v
        intensitySave?.cancel()
        intensitySave = Task { [weak self] in
            try? await Task.sleep(for: Self.intensityDebounce)
            guard !Task.isCancelled, let self else { return }
            self.save(Appearance.intensityKey, Appearance.intensityValue(v)) { [weak self] in
                guard let self, self.appearance.intensity == v else { return }
                self.appearance.intensity = before
            }
        }
    }

    private func save(_ key: String, _ value: String, revert: @escaping @MainActor () -> Void) {
        let previous = saving
        let library = library
        saving = Task { [weak self] in
            await previous?.value
            do {
                if try await library.setting(key) == value { return }
                try await library.setSetting(key, value)
            } catch {
                revert()
                self?.toast.show(SFText.t("toast.saveFailed"), symbol: "exclamationmark.triangle")
            }
        }
    }
}

typealias MusicTransitions = Transitions

private struct MusicEffectsKey: EnvironmentKey {
    static let defaultValue = effectiveEffects(.defaults, EffectsEnv(reduceMotion: false, lowPower: false))
}

extension EnvironmentValues {
    /// Effective appearance effects of the Spotifrog world.
    var musicEffects: Effects {
        get { self[MusicEffectsKey.self] }
        set { self[MusicEffectsKey.self] = newValue }
    }
    /// `full` springs and movement, `fade` opacity only (Reduce Motion, Low Power).
    var musicTransitions: MusicTransitions { musicEffects.transitions }
}

/// Feeds `musicEffects` from the world's appearance store.
struct MusicTransitionsProvider: ViewModifier {
    let appearance: MusicAppearance?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.environment(\.musicEffects, appearance?.effects
            ?? effectiveEffects(.defaults, EffectsEnv(reduceMotion: reduceMotion, lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled)))
    }
}
