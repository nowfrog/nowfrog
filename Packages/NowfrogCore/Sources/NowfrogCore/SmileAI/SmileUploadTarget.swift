import Foundation

/// Where a photo or video sent to SmileAI from outside the section (share sheet, Saved) goes: the AI Photos page
/// (folder `ai`) or Shorts (folder `tiky`, the same `POST /api/upload?folder=tiky` the PWA uses). Shorts take videos
/// only; for videos the last choice is the next default.
public enum SmileUploadTarget {
    public static let defaultsKey = "smileai.videoUploadTarget"

    public static func title(_ folder: SmileFolder) -> String {
        folder == .tiky ? "Shorts" : "AI Photos"
    }

    public static func options(isVideo: Bool) -> [SmileFolder] {
        isVideo ? [.ai, .tiky] : [.ai]
    }

    /// A photo always goes to AI Photos; a video where it was asked to, else where the last one went, else AI Photos.
    public static func resolve(_ requested: SmileFolder?, isVideo: Bool, remembered: SmileFolder?) -> SmileFolder {
        guard isVideo else { return .ai }
        return requested ?? remembered ?? .ai
    }

    /// The choice the last video of a send went with (what to remember), nil without videos.
    public static func lastVideoChoice(_ picks: [(isVideo: Bool, folder: SmileFolder)]) -> SmileFolder? {
        picks.last { $0.isVideo }?.folder
    }

    public static func remembered(in defaults: UserDefaults) -> SmileFolder? {
        defaults.string(forKey: defaultsKey).flatMap(SmileFolder.init(rawValue:))
    }

    /// Only videos have a choice: a photo never changes the default.
    public static func remember(_ folder: SmileFolder, isVideo: Bool, in defaults: UserDefaults) {
        guard isVideo else { return }
        defaults.set(folder.rawValue, forKey: defaultsKey)
    }
}
