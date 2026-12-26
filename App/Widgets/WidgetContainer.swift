import Foundation
import NowfrogCore

/// The widgets' corner of the App Group container (compiled into the app and the widget extension):
/// `Widgets/snapshot.json`, `Widgets/sidecar.json`, `Widgets/Images/*.jpg`, the check-off queue `Widgets/Completions/`
/// and the counter taps `Widgets/CounterTaps/`. The app writes the snapshot, the sidecar and the images; the widget
/// reads them and only ever adds check-off and tap files (and its own `wheel.json`).
enum WidgetContainer {
    /// Matches `kind` in the widget extension.
    static let homeKind = "com.nowfrog.widgets.today"
    static let lockKind = "com.nowfrog.widgets.lock"
    /// The "Now playing" widget (`NewKind.nowPlaying` in the extension): the only one a track change reloads.
    static let nowPlayingKind = "com.nowfrog.widgets.nowPlaying"
    /// The Lock Screen's music controls (`MusicKind.lockMusic`): they follow the track like "Now playing".
    static let musicLockKind = "com.nowfrog.widgets.music.lock"
    /// What a track change or a play/pause reloads (the other music widgets follow the library, with everything else).
    static let musicKinds = [nowPlayingKind, musicLockKind]
    /// Control Center's "Play/Pause nowfrog" (it shows whether Music plays).
    static let playPauseControlKind = "com.nowfrog.controls.playPause"

    static func directory() -> URL? {
        ShareContainer.groupURL()?.appendingPathComponent("Widgets", isDirectory: true)
    }

    static func snapshotURL() -> URL? {
        directory()?.appendingPathComponent(WidgetSnapshot.fileName)
    }

    static func imagesDirectory() -> URL? {
        if let imagesDirectoryOverride { return imagesDirectoryOverride }
        return directory()?.appendingPathComponent(WidgetImages.folder, isDirectory: true)
    }

    /// The preview renderer's folder of real picture files (tools/widget-previews), drawn through the same ImageIO
    /// path as on the phone; nil everywhere else.
    nonisolated(unsafe) static var imagesDirectoryOverride: URL?

    static func completions() -> WidgetCompletionQueue? {
        directory().map { WidgetCompletionQueue(directory: $0.appendingPathComponent(WidgetCompletionQueue.folder, isDirectory: true)) }
    }

    /// One read of a widget file: its bytes, missing, or there but unreadable (protected until the first unlock
    /// after a restart, or an I/O error).
    static func read(_ url: URL?) -> WidgetFileRead {
        guard let url else { return .unreadable("no App Group container") }
        do {
            return .data(try Data(contentsOf: url))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return .missing
        } catch let error as NSError where error.domain == NSPOSIXErrorDomain && error.code == Int(ENOENT) {
            return .missing
        } catch {
            let ns = error as NSError
            return .unreadable("\(ns.domain) \(ns.code)")
        }
    }

    /// The widgets' diagnostics log (`WidgetDiagnostics`): the extension appends, Settings › Diagnostics shows it.
    static func diagnosticsURL() -> URL? {
        directory()?.appendingPathComponent(WidgetDiagnostics.fileName)
    }

    static func readSnapshot() -> WidgetSnapshot? {
        guard let url = snapshotURL(), let data = try? Data(contentsOf: url) else { return nil }
        return WidgetSnapshot.decode(data)
    }

    /// `Widgets/sidecar.json`: what the newer widget kinds read besides the snapshot (`WidgetSidecar`).
    static func sidecarURL() -> URL? {
        directory()?.appendingPathComponent(WidgetSidecar.fileName)
    }

    static func readSidecar() -> WidgetSidecar? {
        guard let url = sidecarURL(), let data = try? Data(contentsOf: url) else { return nil }
        return WidgetSidecar.decode(data)
    }

    /// The +1 taps on counters made in a widget, waiting for the app (`WidgetCounterTapQueue`).
    static func counterTaps() -> WidgetCounterTapQueue? {
        directory().map { WidgetCounterTapQueue(directory: $0.appendingPathComponent(WidgetCounterTapQueue.folder, isDirectory: true)) }
    }

    /// The backlog wheel's own state (its seed), written by the widget only.
    static func wheelURL() -> URL? {
        directory()?.appendingPathComponent("wheel.json")
    }

    static func imageURL(_ name: String?) -> URL? {
        guard let name, !name.isEmpty, !name.contains("/") else { return nil }
        return imagesDirectory()?.appendingPathComponent(name)
    }

    /// The default widget theme picked in Settings › Widgets (a `WidgetThemeID` raw value; nil until one is picked).
    /// Widgets set to "App default" draw it.
    static func defaultThemeID() -> String? {
        ShareContainer.defaults().string(forKey: WidgetThemes.defaultsKey)
    }

    static func setDefaultTheme(_ id: WidgetThemeID) {
        ShareContainer.defaults().set(id.rawValue, forKey: WidgetThemes.defaultsKey)
    }
}
