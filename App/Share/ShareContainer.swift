import Foundation
import NowfrogCore

/// The folder the app and its share extension share (compiled into both targets).
/// SideStore renames the App Group to `group.com.nowfrog.app.<TEAMID>` and writes the real name under
/// `ALTAppGroups` in each bundle's Info.plist; a build without the entitlement has no shared folder at all.
enum ShareContainer {
    static func groupURL() -> URL? {
        groupID().flatMap { FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: $0) }
    }

    /// The App Group that really exists on this install (nil without the entitlement).
    static func groupID() -> String? {
        let sideloaded = Bundle.main.object(forInfoDictionaryKey: "ALTAppGroups") as? [String]
        return ShareAppGroup.candidates(sideloaded: sideloaded).first {
            FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: $0) != nil
        }
    }

    /// Settings the app and the extension both read (the SmileAI video destination); the app's own without the group.
    static func defaults() -> UserDefaults {
        groupID().flatMap { UserDefaults(suiteName: $0) } ?? .standard
    }

    /// Handed-over items in the shared container; nil without the App Group.
    static func sharedInbox() -> ShareInbox? {
        groupURL().map { ShareInbox(directory: $0.appendingPathComponent("Inbox", isDirectory: true)) }
    }

    /// Where the extension copies files while the sheet is open (moved into the inbox on Send).
    static func staging() -> URL? {
        groupURL()?.appendingPathComponent("Staging", isDirectory: true)
    }
}
