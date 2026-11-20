import SwiftUI
import TesseraCore

#if DEBUG
extension Screenshots {
    static var backupShots: [Shot] {
        let tab = { AnyView(SettingsView(tab: .backup)) }
        let folder = BackupFolder.available(RealHome.url().appendingPathComponent("Documents/Tessera Backups"))
        let at = frozenNow
        let saved = BackupResult(at: at, fileName: BackupRotation.fileName(for: at), failure: nil)
        let failed = BackupSettings.result(of: .failure(.write(errno: ENOSPC)), at: at)
        func backups(_ folder: BackupFolder, _ last: BackupResult?) -> (AppModel) -> Void {
            { $0.backupSettings.preview(folder: folder, lastResult: last) }
        }
        return [
            Shot(screen: "settings", variant: "backup-passphrase", afterAppear: backups(folder, nil), view: tab),
            Shot(screen: "settings", variant: "backup-unavailable", setUp: withRecoveryPassphrase,
                 afterAppear: backups(.unavailable, saved), view: tab),
            Shot(screen: "settings", variant: "backup-ready", setUp: withRecoveryPassphrase,
                 afterAppear: backups(folder, nil), view: tab),
            Shot(screen: "settings", variant: "backup-saved", setUp: withRecoveryPassphrase,
                 afterAppear: backups(folder, saved), view: tab),
            Shot(screen: "settings", variant: "backup-failed", setUp: withRecoveryPassphrase,
                 afterAppear: backups(folder, failed), view: tab),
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
