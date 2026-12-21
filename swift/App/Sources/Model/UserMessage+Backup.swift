import Darwin
import Foundation

extension UserMessage {
    static let backupNeedsPassphrase =
        "Automatic backups need a recovery passphrase. Set one in Settings > Security."
    static let backupOff = "Automatic backups are off. Choose a folder to turn them on."
    static let backupReady = "Tessera saves a backup here after each change. It opens with the recovery passphrase."
    static let noAutomaticBackupYet = "No backup yet"
    static let backupFolderNotKept = "Couldn’t keep access to that folder. Choose another one."
    static let unnamedBackupFolder = "the backup folder"

    static func backupFolderName(_ path: String?) -> String {
        guard let path, !path.isEmpty else { return unnamedBackupFolder }
        return RealHome.homeRelative(URL(fileURLWithPath: path, isDirectory: true))
    }

    static func text(for e: AutoBackupError) -> String {
        text(for: e, folder: unnamedBackupFolder)
    }

    static func text(for e: AutoBackupError, folder: String) -> String {
        text(for: e, folder: folder, inSettings: false)
    }

    static func settingsText(for e: AutoBackupError, folder: String) -> String {
        text(for: e, folder: folder, inSettings: true)
    }

    static func oldKeyBackupsDeleted(_ count: Int, folder: String) -> String {
        let files = count == 1 ? "1 older backup" : "\(count) older backups"
        return "Deleted \(files) in \(folder) that opened with the old key."
    }

    private static func text(for e: AutoBackupError, folder: String, inSettings: Bool) -> String {
        switch e {
        case .folderUnavailable:
            return "Couldn’t save the automatic backup: can’t reach \(folder). "
                + "Choose the folder again in Settings > Backup."
        case .needsPassphrase:
            return backupNeedsPassphrase
        case .encode:
            return "Couldn’t save the automatic backup to \(folder). Tessera tries again after the next change."
        case .write(let code):
            return writeFailure(code, folder: folder)
        case .tooLarge:
            return "Couldn’t save the automatic backup to \(folder): it would be larger than Tessera can open. "
                + "Empty the Trash to make the vault smaller."
        case .dayFile(let name, let reason):
            return dayFileRefusal(name, reason: reason, folder: folder, inSettings: inSettings)
        case .dayFileUnreadable(let name, let code):
            let reason = sentenceCase(String(cString: strerror(code)))
            return "Didn’t save today’s backup: couldn’t read \(name) in \(folder) (\(reason)). "
                + "Move or rename it, or make it readable."
        case .prune(let failed):
            if failed.isEmpty {
                return "Saved the automatic backup, but couldn’t read \(folder) to delete older ones. "
                    + "Choose the folder again in Settings > Backup."
            }
            if failed.count == 1 {
                return "Saved the automatic backup, but couldn’t delete \(failed[0]) in \(folder). Delete it in Finder."
            }
            return "Saved the automatic backup, but couldn’t delete \(failed.count) older backups in \(folder). "
                + "Delete them in Finder."
        case .cleanup(let failed, let unread):
            if failed.isEmpty, unread.isEmpty {
                return "Couldn’t read \(folder) to delete backups that open with a passphrase this vault no longer "
                    + "uses. Tessera tries again after the next change."
            }
            guard !unread.isEmpty else { return cleanupDeleteFailure(failed, folder: folder) }
            let unreadText = cleanupReadFailure(unread, folder: folder)
            return failed.isEmpty ? unreadText : cleanupDeleteFailure(failed, folder: folder) + " " + unreadText
        }
    }

    private static func cleanupDeleteFailure(_ failed: [String], folder: String) -> String {
        if failed.count == 1 {
            return "Couldn’t delete \(failed[0]) in \(folder). It opens with a passphrase this vault no longer "
                + "uses. Delete it in Finder."
        }
        return "Couldn’t delete \(failed.count) backups in \(folder). They open with a passphrase this vault no "
            + "longer uses. Delete them in Finder."
    }

    private static func cleanupReadFailure(_ unread: [String], folder: String) -> String {
        if unread.count == 1 {
            return "Couldn’t read \(unread[0]) in \(folder) to check whether it opens with a passphrase this vault no "
                + "longer uses. Make it readable or delete it in Finder. Tessera tries again after the next change."
        }
        return "Couldn’t read \(unread.count) backups in \(folder) to check whether they open with a passphrase this "
            + "vault no longer uses. Make them readable or delete them in Finder. Tessera tries again after the next "
            + "change."
    }

    static func text(for status: BackupStatus) -> String {
        switch status {
        case .off: return backupOff
        case .needsPassphrase: return backupNeedsPassphrase
        case .folderUnavailable(let path):
            guard let path, !path.isEmpty else { return "Can’t reach the backup folder. Choose it again." }
            return "Can’t reach this folder. Connect its disk or choose it again."
        case .ready: return backupReady
        }
    }

    static func lastAutomaticBackup(_ result: BackupResult?) -> String {
        guard let result else { return noAutomaticBackupYet }
        if let failure = result.failure { return failure }
        return result.at.formatted(date: .abbreviated, time: .shortened)
    }

    static func backupNotDurable(folder: String) -> String {
        "The disk didn’t confirm the last backup in \(folder)."
    }

    static func undecidedBackupsNotice(_ count: Int, folder: String) -> String {
        if count == 1 {
            return "1 backup in \(folder) opens with a key this vault doesn’t use. "
                + "Delete or keep it in Settings > Backup."
        }
        return "\(count) backups in \(folder) open with a key this vault doesn’t use. "
            + "Delete or keep them in Settings > Backup."
    }

    static func undecidedBackupsRow(_ count: Int, folder: String) -> String {
        let cause = "The vault’s passphrase or key was changed outside this app, or another vault file was put in "
            + "its place."
        if count == 1 { return "1 backup in \(folder) opens with a key this vault doesn’t use. \(cause)" }
        return "\(count) backups in \(folder) open with a key this vault doesn’t use. \(cause)"
    }

    static func deleteUndecidedButton(_ count: Int) -> String {
        count == 1 ? "Delete Backup…" : "Delete Backups…"
    }

    static func keepUndecidedButton(_ count: Int) -> String {
        count == 1 ? "Keep Backup" : "Keep Backups"
    }

    static func deleteUndecidedTitle(_ count: Int, folder: String) -> String {
        count == 1 ? "Delete 1 backup in \(folder)?" : "Delete \(count) backups in \(folder)?"
    }

    static func deleteUndecidedMessage(_ count: Int) -> String {
        count == 1
            ? "It opens with a key this vault doesn’t use. This can’t be undone."
            : "They open with a key this vault doesn’t use. This can’t be undone."
    }

    static func resetBackupLine(_ summary: AutomaticBackupSummary) -> String? {
        guard let path = summary.folderPath else { return nil }
        let folder = backupFolderName(path)
        guard summary.isFolderReachable else {
            return "Automatic backups of this vault stay in \(folder), which Tessera can’t open now. "
                + "They open with the recovery passphrase."
        }
        guard let newest = summary.newestFileName else {
            return "No automatic backup of this vault is in \(folder)."
        }
        return "Automatic backups of this vault stay in \(folder). "
            + "The newest, \(newest), opens with the recovery passphrase."
    }

    private static func writeFailure(_ code: Int32, folder: String) -> String {
        switch code {
        case ENOSPC:
            return "Couldn’t save the automatic backup: \(folder) is full. "
                + "Free some space or choose another folder in Settings > Backup."
        case EACCES, EPERM:
            return "Couldn’t save the automatic backup: Tessera can’t write to \(folder). "
                + "Choose the folder again in Settings > Backup."
        case EROFS:
            return "Couldn’t save the automatic backup: \(folder) is read-only. "
                + "Choose another folder in Settings > Backup."
        default:
            let reason = sentenceCase(String(cString: strerror(code)))
            return "Couldn’t save the automatic backup to \(folder) (\(reason)). "
                + "Choose another folder in Settings > Backup."
        }
    }

    private static func dayFileRefusal(_ name: String, reason: DayFileRefusal, folder: String,
                                       inSettings: Bool) -> String {
        switch reason {
        case .isVault:
            return "Didn’t save today’s backup: \(name) in \(folder) is the vault Tessera has open. "
                + "Choose another backup folder in Settings > Backup."
        case .notRegular:
            return "Didn’t save today’s backup: \(name) in \(folder) isn’t a file. Move or rename it."
        case .otherName:
            return "Didn’t save today’s backup: a file in \(folder) differs from \(name) only in letter case. "
                + "Move or rename it."
        case .notThisVault:
            return "Didn’t save today’s backup: \(name) in \(folder) is a backup of another vault. Move or rename it."
        case .undecided:
            return "Didn’t save today’s backup: \(name) in \(folder) opens with a key this vault doesn’t use. "
                + "Delete those backups \(inSettings ? "below" : "in Settings > Backup"), or move or rename the file."
        }
    }

    private static func sentenceCase(_ text: String) -> String {
        guard let first = text.first else { return text }
        return first.uppercased() + text.dropFirst()
    }
}
