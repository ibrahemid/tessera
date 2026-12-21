import Foundation

/// When an encrypted backup of each vault file was last exported from this Mac,
/// keyed by vault path. Reset reads it to say whether a backup exists.
struct BackupLedger {
    static let defaultsKey = "tessera.backupExports"
    let defaults: UserDefaults

    init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    func lastExport(forVaultAt path: String) -> Date? {
        guard let seconds = entries[path] else { return nil }
        return Date(timeIntervalSince1970: seconds)
    }

    func recordExport(forVaultAt path: String, at date: Date = Date()) {
        var e = entries
        e[path] = date.timeIntervalSince1970
        defaults.set(e, forKey: Self.defaultsKey)
    }

    func forget(vaultAt path: String) {
        var e = entries
        guard e.removeValue(forKey: path) != nil else { return }
        defaults.set(e, forKey: Self.defaultsKey)
    }

    private var entries: [String: Double] {
        defaults.dictionary(forKey: Self.defaultsKey) as? [String: Double] ?? [:]
    }
}

/// Wording for the reset confirmation: what reset removes here and whether a
/// backup exists to restore from afterwards.
struct ResetConfirmation: Equatable {
    let title: String
    let action: String
    let message: String
    /// What the reset removes or stops using, without the backup lines.
    let removal: String

    /// - Parameters:
    ///   - vaultName: the vault as the user sees it: a name for the built-in vault, a path for any other file.
    ///   - accountCount: accounts in the vault, nil while it can't be opened.
    ///   - lastBackup: when a backup was last exported from this vault, if ever.
    ///   - copies: the copies of the built-in vault on disk, which go with it.
    ///   - automaticBackupLine: where this vault's automatic backups stay, nil when none are set up.
    init(isExternal: Bool, vaultName: String, accountCount: Int?, lastBackup: Date?, copies: [VaultCopy],
         automaticBackupLine: String? = nil) {
        title = "Reset Tessera?"
        if isExternal {
            action = "Disconnect Vault"
            message = "Tessera stops using \(vaultName). The file isn’t deleted, and the tess CLI can still open it."
            removal = message
            return
        }
        action = "Delete Vault"
        var parts: [String] = []
        if let n = accountCount {
            parts.append("Moves \(vaultName), with its \(n) account\(n == 1 ? "" : "s"), to the Trash and deletes its key in this Mac’s Keychain.")
        } else {
            parts.append("Moves \(vaultName) to the Trash and deletes its key in this Mac’s Keychain.")
        }
        switch (copies.contains(.backup), copies.contains(.rollback)) {
        case (true, true): parts.append("Its previous version and its copy from before the key change go to the Trash too.")
        case (true, false): parts.append("Its previous version goes to the Trash too.")
        case (false, true): parts.append("Its copy from before the key change goes to the Trash too.")
        case (false, false): break
        }
        removal = parts.joined(separator: " ")
        if let lastBackup {
            parts.append("Last backup exported \(lastBackup.formatted(date: .abbreviated, time: .shortened)). Restore it afterwards from Settings > Backup.")
            if let automaticBackupLine { parts.append(automaticBackupLine) }
        } else if let automaticBackupLine {
            parts.append(automaticBackupLine)
        } else if accountCount != nil {
            parts.append("No backup of this vault is on record. Export one first from Settings > Backup to keep these accounts.")
        } else {
            parts.append("No backup of this vault is on record. Without one, its accounts can’t be recovered.")
        }
        message = parts.joined(separator: " ")
    }
}

extension AppModel {
    static let builtInVaultName = "Tessera’s vault"

    func vaultDisplayName(_ url: URL) -> String {
        url.standardizedFileURL.path == store.containerVaultURL.standardizedFileURL.path
            ? Self.builtInVaultName : homeRelative(url)
    }

    var backupLedger: BackupLedger { BackupLedger(defaults: dependencies.defaults) }

    var lastBackupExport: Date? { backupLedger.lastExport(forVaultAt: store.vaultURL.path) }

    func resetConfirmation(automaticBackupLine: String? = nil) -> ResetConfirmation {
        ResetConfirmation(isExternal: isExternalVault,
                          vaultName: vaultDisplayName(store.vaultURL),
                          accountCount: isLocked ? nil : accounts.count,
                          lastBackup: lastBackupExport,
                          copies: isExternalVault ? [] : damagedVaultInfo().copies,
                          automaticBackupLine: automaticBackupLine)
    }

    /// The reset confirmation once queued saves and automatic backups settle,
    /// so it names the newest automatic backup of this vault.
    func prepareResetConfirmation() async -> ResetConfirmation {
        await settleBeforeReset()
        guard !isExternalVault else { return resetConfirmation() }
        let summary = await automaticBackupSummary(forVaultAt: store.vaultKey)
        return resetConfirmation(automaticBackupLine: UserMessage.resetBackupLine(summary))
    }

    /// Waits, within a bound, for queued saves and automatic backups.
    func settleBeforeReset() async {
        let flush = QuitFlush(clock: ContinuousClock(), bound: .seconds(3))
        guard flush.shouldWait(for: self) else { return }
        _ = await flush.run(self)
    }
}
