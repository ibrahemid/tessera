import SwiftUI
import TesseraCore

#if DEBUG
extension Screenshots {
    static var backupShots: [Shot] {
        let tab = { AnyView(SettingsView(tab: .backup)) }
        let folder = BackupFolder.available(RealHome.url().appendingPathComponent("Documents/Tessera Backups"))
        let at = frozenNow
        let saved = BackupResult(at: at, fileName: BackupRotation.fileName(for: at), failure: nil)
        var unconfirmed = saved
        unconfirmed.notDurable = true
        let shownFolder = "~/Documents/Tessera Backups"
        func failure(_ error: AutoBackupError) -> BackupResult {
            BackupSettings.result(of: .failure(error), at: at, folder: shownFolder)
        }
        let day = BackupRotation.fileName(for: at)
        func backups(_ folder: BackupFolder, _ last: BackupResult?, path: String? = nil,
                     undecided: Int = 0) -> (AppModel) -> Void {
            { $0.backupSettings.preview(folder: folder, path: path, lastResult: last, undecidedFiles: undecided) }
        }
        func shot(_ variant: String, _ apply: @escaping (AppModel) -> Void) -> Shot {
            Shot(screen: "settings", variant: variant, setUp: withRecoveryPassphrase, afterAppear: apply, view: tab)
        }
        return [
            Shot(screen: "settings", variant: "backup-passphrase", afterAppear: backups(folder, nil), view: tab),
            shot("backup-off", backups(.none, nil)),
            shot("backup-unavailable", backups(.unavailable, saved, path: "/Volumes/Backup Disk/Tessera")),
            shot("backup-ready", backups(folder, nil)),
            shot("backup-saved", backups(folder, saved)),
            shot("backup-not-durable", backups(folder, unconfirmed)),
            shot("backup-failed", backups(folder, failure(.write(errno: ENOSPC)))),
            shot("backup-denied", backups(folder, failure(.write(errno: EACCES)))),
            shot("backup-io", backups(folder, failure(.write(errno: EIO)))),
            shot("backup-refused", backups(folder, failure(.dayFile(name: day, reason: .notThisVault)))),
            shot("backup-day-unreadable", backups(folder, failure(.dayFileUnreadable(name: day, errno: EACCES)))),
            shot("backup-prune", backups(folder, failure(.prune(failed: [day])))),
            shot("backup-cleanup", backups(folder, failure(.cleanup(failed: ["a", "b"])))),
            shot("backup-cleanup-unread", backups(folder, failure(.cleanup(failed: [], unread: [day])))),
            shot("backup-undecided", backups(folder, failure(.dayFile(name: day, reason: .undecided)), undecided: 2)),
            Shot(screen: "notice", variant: "backup-old-key-deleted", size: mainSize, chrome: .window,
                 setUp: { $0.present(.info(UserMessage.oldKeyBackupsDeleted(3, folder: shownFolder))) },
                 view: { AnyView(RootView()) }),
        ]
    }

    private static func withRecoveryPassphrase(_ model: AppModel) {
        guard var envelope = try? Envelope.createUnwrapped(accounts: model.vaultAccounts).0 else { return }
        envelope.wraps.append(VaultWrap(type: "passphrase", kdf: "argon2id", params: nil,
                                        salt: Data(repeating: 7, count: 16).base64EncodedString(),
                                        se_key: nil, nonce: "", ct: ""))
        model.envelope = envelope
    }
}
#endif
