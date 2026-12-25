import Foundation
import NowfrogCore

/// The widgets' corner of the App Group container (compiled into the app and the widget extension):
/// `Widgets/snapshot.json`, `Widgets/Images/*.jpg` and the check-off queue `Widgets/Completions/`.
/// The app writes the snapshot and the images; the widget reads them and only ever adds check-off files.
enum WidgetContainer {
    /// Matches `kind` in the widget extension.
    static let homeKind = "com.nowfrog.widgets.today"
    static let lockKind = "com.nowfrog.widgets.lock"

    static func directory() -> URL? {
        ShareContainer.groupURL()?.appendingPathComponent("Widgets", isDirectory: true)
    }

    static func snapshotURL() -> URL? {
        directory()?.appendingPathComponent(WidgetSnapshot.fileName)
    }

    static func imagesDirectory() -> URL? {
        directory()?.appendingPathComponent(WidgetImages.folder, isDirectory: true)
    }

    static func completions() -> WidgetCompletionQueue? {
        directory().map { WidgetCompletionQueue(directory: $0.appendingPathComponent(WidgetCompletionQueue.folder, isDirectory: true)) }
    }

    static func readSnapshot() -> WidgetSnapshot? {
        guard let url = snapshotURL(), let data = try? Data(contentsOf: url) else { return nil }
        return WidgetSnapshot.decode(data)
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
