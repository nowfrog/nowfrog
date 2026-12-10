import Foundation
import NowfrogCore

/// The folder the app and its share extension share (compiled into both targets).
/// SideStore renames the App Group to `group.com.nowfrog.app.<TEAMID>` and writes the real name under
/// `ALTAppGroups` in each bundle's Info.plist; a build without the entitlement has no shared folder at all.
enum ShareContainer {
    static func groupURL() -> URL? {
        let sideloaded = Bundle.main.object(forInfoDictionaryKey: "ALTAppGroups") as? [String]
        for id in ShareAppGroup.candidates(sideloaded: sideloaded) {
            if let url = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: id) { return url }
        }
        return nil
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
