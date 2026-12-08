import Foundation

/// Texts of the Settings screen (SF `core/settings/labels.ts`; formatStorage is `StorageLabels`).
public enum SettingsLabels {
    private static func formatter(_ tr: SFTranslator, template: String? = nil, timeStyle: DateFormatter.Style? = nil) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: tr.locale)
        f.timeZone = .current
        if let timeStyle {
            f.dateStyle = .none
            f.timeStyle = timeStyle
        } else if let template {
            f.setLocalizedDateFormatFromTemplate(template)
        }
        return f
    }

    /// The last backup relative to `now` (local time), in the active language: "oggi alle 14:32", "ieri", "12 nov",
    /// "3 ago 2025" (another year). A date in the future (clock changed) shows as day and month.
    public static func lastBackup(_ ms: Int64, now: Int64, _ tr: SFTranslator) -> String {
        let cal = Calendar.current
        let d = Date(timeIntervalSince1970: Double(ms) / 1000)
        let today = Date(timeIntervalSince1970: Double(now) / 1000)
        let day = cal.startOfDay(for: d)
        let todayStart = cal.startOfDay(for: today)
        if day == todayStart {
            return tr.t("settings.backup.todayAt", ["time": .string(formatter(tr, timeStyle: .short).string(from: d))])
        }
        if let yesterday = cal.date(byAdding: .day, value: -1, to: todayStart), day == yesterday {
            return tr.t("settings.backup.yesterday")
        }
        let otherYear = cal.component(.year, from: d) != cal.component(.year, from: today)
        let text = formatter(tr, template: otherYear ? "dMMMy" : "dMMM").string(from: d)
        // Italian short months come with a dot on some platforms ("nov."): Spotifrog shows "nov"
        return text.replacingOccurrences(of: ".", with: "")
    }

    /// Toast after "Back Up Now": with a folder chosen but not active the backup only wrote the copy on the phone.
    public static func backupDone(folderName: String?, folderConfirmed: Bool, _ tr: SFTranslator) -> String {
        if folderName != nil && !folderConfirmed { return tr.t("settings.backup.savedOnPhone") }
        return tr.t("settings.backup.done")
    }

    public static func backupDone(status: MusicBackupStatus?, _ tr: SFTranslator) -> String {
        guard let status else { return tr.t("settings.backup.done") }
        return backupDone(folderName: status.folderName, folderConfirmed: status.folderConfirmed, tr)
    }
}
