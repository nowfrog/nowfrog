import Foundation

/// Disk space used by the user's folders, for Settings › Data.
public enum FolderUsage {
    public static func bytes(in directory: URL) -> Int {
        guard let e = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey]) else { return 0 }
        var total = 0
        for case let url as URL in e {
            let v = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            if v?.isRegularFile == true { total += v?.fileSize ?? 0 }
        }
        return total
    }

    /// Decimal units, like the Files app.
    public static func format(_ bytes: Int) -> String {
        let b = Double(bytes)
        if b < 1_000_000 { return "\(Int((b / 1_000).rounded())) KB" }
        if b < 1_000_000_000 { return String(format: "%.1f MB", b / 1_000_000) }
        return String(format: "%.1f GB", b / 1_000_000_000)
    }
}
