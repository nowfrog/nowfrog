import Foundation

/// Where a voice recording lives while it is being made: `Journal/.recording/`, under complete protection
/// (hidden, so it is never backed up nor read as an entry). Saved recordings are copied into the entry's folder;
/// whatever is left here (a crash, a kill mid-recording) is swept at the next launch.
public enum JournalScratch {
    public static let folderName = ".recording"
    public static let prefix = "journal-recording-"

    /// A fresh file name in the scratch folder, which is created and protected first.
    public static func newRecordingURL(in journal: URL, protection: JournalProtection = .complete) throws -> URL {
        let folder = journal.appendingPathComponent(folderName, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try protection.apply(folder)
        return folder.appendingPathComponent("\(prefix)\(UUID().uuidString).m4a")
    }

    /// Deletes leftover recordings: everything in the scratch folder, and `journal-recording-*` files in
    /// `temporary` (where earlier builds recorded). Returns how many files went.
    @discardableResult
    public static func sweep(journal: URL, temporary: URL) -> Int {
        let fm = FileManager.default
        var removed = 0
        let folder = journal.appendingPathComponent(folderName, isDirectory: true)
        for name in (try? fm.contentsOfDirectory(atPath: folder.path)) ?? [] {
            if (try? fm.removeItem(at: folder.appendingPathComponent(name))) != nil { removed += 1 }
        }
        for name in (try? fm.contentsOfDirectory(atPath: temporary.path)) ?? [] where name.hasPrefix(prefix) {
            if (try? fm.removeItem(at: temporary.appendingPathComponent(name))) != nil { removed += 1 }
        }
        return removed
    }
}
