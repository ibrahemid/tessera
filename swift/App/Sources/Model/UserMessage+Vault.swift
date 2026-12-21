import Foundation

extension UserMessage {
    static let notAVault = "That file isn’t a Tessera vault."
    static let couldNotOpenVault = "Couldn’t open that vault."
    static let cancelButton = "Cancel"
    static let vaultSwitchBody =
        "The app will use this file from now on. To copy accounts out of a backup instead, use Restore… in Settings > Backup."
    static let vaultSwitchConfirm = "Use this vault"
    static let vaultFilePanelMessage =
        "Choose the tess vault file. The CLI keeps it at ~/.local/share/tessera/vault.json."
    static let vaultFolderPanelPrompt = "Allow access"
    static let restoreDamagedConfirm = "Restore"

    static func nowUsing(_ path: String) -> String { "Now using \(path)" }

    static func newerFormat(_ name: String) -> String {
        "\(name) was saved by a newer version of Tessera. Update Tessera to open it."
    }

    static let resetNeedsUpdate = "A newer version of Tessera saved this vault. Update Tessera to open or reset it."
    static let openAppStore = "Open App Store"
    static let appStoreURL = URL(string: "macappstore://apps.apple.com/app/id6788814172")!

    /// A reset that stopped before changing anything.
    static func vaultNotTrashed(_ error: Error, fileName: String) -> String {
        let reason = (error as NSError).localizedFailureReason.map { " \($0)" } ?? ""
        return "Couldn’t move \(fileName) to the Trash, so nothing was reset.\(reason)"
    }

    static func vaultSwitchTitle(_ fileName: String) -> String { "Use “\(fileName)” as your vault?" }

    static func vaultFolderPanelMessage(fileName: String, folder: String) -> String {
        "Choose \(folder) to let Tessera save \(fileName) with the same lock and backup files as the tess CLI."
    }

    static func wrongVaultFolder(fileName: String, folder: String) -> String {
        "Choose the folder that holds \(fileName): \(folder)."
    }

    static func folderAccessFailed(folder: String) -> String {
        "Couldn’t keep access to \(folder). Try again."
    }

    static func restoreNeedsFolderAccess(fileName: String, folder: String) -> String {
        "To restore \(fileName), allow access to \(folder)."
    }

    static func restoreDamagedTitle(vaultName: String) -> String { "Restore \(vaultName)?" }

    static let resetAndRestoreTitle = "Reset and Restore Backup"
    static let resetAndRestoreAction = "Reset and Restore"
    static let resetAndRestoreIntro =
        "Choose a Tessera backup and enter its password. Tessera opens it before anything is reset."
    static func backupClosed(by why: ResetInterruption) -> String {
        "Tessera \(interruption(why)) while the backup was open. Enter its password again."
    }

    static func resetInterrupted(by why: ResetInterruption) -> String {
        "Tessera \(interruption(why)) before the reset ran. Nothing was reset."
    }

    private static func interruption(_ why: ResetInterruption) -> String {
        switch why {
        case .locked: "locked"
        case .unlocked: "unlocked"
        case .switchedVault: "switched to another vault"
        }
    }
    static let backupHasNoAccounts = "This backup has no accounts to restore."

    static func resetAndRestoreSummary(fileName: String, accounts n: Int) -> String {
        "\(fileName) holds \(n) account\(n == 1 ? "" : "s")."
    }

    static let resetAndRestoreAfter = "Then Tessera starts a new vault with the accounts from this backup."

    static func backupNotRestored(fileName: String) -> String {
        "The accounts from \(fileName) weren’t added, and the file is unchanged. Once the vault is open, use Restore… in Settings > Backup."
    }

    static let resetAndRestoreIntoBuiltIn =
        "Then Tessera goes back to its own vault and adds the accounts from this backup that aren’t in it yet."

    static func restoreDamagedBody(source: VaultCopy, vaultName: String) -> String {
        let copy = source == .backup ? "the previous version" : "the copy from before the key change"
        return "Tessera replaces it with \(copy) and keeps the damaged file as \(vaultName).damaged."
    }

    static func restoreNewerBody(source: VaultCopy, keptName: String) -> String {
        let copy = source == .backup ? "the previous version" : "the copy from before the key change"
        return "Tessera replaces it with \(copy) and keeps the file the newer version saved as \(keptName)."
    }

    /// What a reset left of the old vault, nil when it left nothing.
    static func resetLeftovers(_ leftovers: ResetLeftovers) -> String? {
        guard !leftovers.isEmpty else { return nil }
        var lines = ["Tessera started over."]
        let files = leftovers.keptCopies.count
        let keys = leftovers.keptKeys
        if files > 0 || keys > 0 {
            let kept: String
            switch (files, keys) {
            case (1, 0): kept = "A file of the old vault"
            case (_, 0): kept = "Some files of the old vault"
            case (0, 1): kept = "A key of the old vault"
            case (0, _): kept = "Some keys of the old vault"
            default: kept = "Some files and keys of the old vault"
            }
            lines.append("\(kept) couldn’t be removed. Tessera tries again each time the vault opens.")
        }
        if leftovers.deletedCopies.count == 1 {
            lines.append("A file of the old vault couldn’t go to the Trash, so Tessera deleted it.")
        } else if leftovers.deletedCopies.count > 1 {
            lines.append("Some files of the old vault couldn’t go to the Trash, so Tessera deleted them.")
        }
        return lines.joined(separator: " ")
    }

    /// One line for each copy and key a reset left behind or deleted.
    static func resetLeftoverDetail(_ leftovers: ResetLeftovers) -> [String] {
        var lines = leftovers.keptCopies.map { "\(copyName($0)) is still on disk." }
        lines += leftovers.deletedCopies.map { "\(copyName($0)) couldn’t go to the Trash and was deleted." }
        switch leftovers.keptKeys {
        case 0: break
        case 1: lines.append("1 key of the old vault is still in this Mac’s Keychain.")
        case let n: lines.append("\(n) keys of the old vault are still in this Mac’s Keychain.")
        }
        return lines
    }

    private static func copyName(_ copy: VaultCopy) -> String {
        copy == .backup ? "The old vault’s previous version" : "The old vault’s copy from before the key change"
    }

    static func text(for e: VaultWriteError) -> String {
        switch e {
        case .keyChanged:
            return "This vault’s key changed in another app. Lock Tessera and unlock it again."
        case .missingFile(let url):
            return "Couldn’t find \(url.lastPathComponent). Choose the vault again in Settings."
        case .alreadyExists(let url):
            return "\(url.lastPathComponent) already exists."
        case .unparseable(let url):
            return "\(url.lastPathComponent) is damaged or from a newer Tessera. Restore from a backup."
        case .newerFormat(let url):
            return UserMessage.newerFormat(url.lastPathComponent)
        case .noWraps:
            return "Couldn’t save a vault with no way to unlock it."
        case .concurrentChange(let url):
            return "\(url.lastPathComponent) changed in another app while saving. Try again."
        case .lock(let lockError):
            return text(for: lockError)
        case .io(_, let url, let code):
            return "Couldn’t access \(url.lastPathComponent): \(reason(code))."
        case .tooLarge(let url, _, _):
            return "This change would make \(url.lastPathComponent) larger than Tessera can open, so nothing was "
                + "changed. Import fewer accounts, or empty the Trash."
        }
    }

    /// An encrypted backup export over the vault size limit; the export holds the Trash too.
    static func backupExportTooLarge(_ fileName: String) -> String {
        "Couldn’t save \(fileName): it would be larger than Tessera can open. Empty the Trash, then export again."
    }

    static func text(for e: VaultEditError) -> String {
        switch e {
        case .vaultClosed: return "The vault is locked, so this change wasn’t saved."
        }
    }

    static func text(for e: VaultLockError) -> String {
        switch e {
        case .timedOut:
            return "Another app is saving this vault. Try again."
        case .symlink(let url):
            return "\(url.lastPathComponent) is a link. Remove it, then try again."
        case .notRegularFile(let url):
            return "\(url.lastPathComponent) isn’t a regular file. Remove it, then try again."
        case .wrongOwner(let url):
            return "\(url.lastPathComponent) belongs to another user. Remove it, then try again."
        case .wrongMode(let url, let mode):
            return "\(url.lastPathComponent) has permissions \(String(mode, radix: 8)) instead of 600. Remove it, then try again."
        case .io(let url, let code):
            return "Couldn’t access \(url.lastPathComponent): \(reason(code))."
        }
    }

    private static func reason(_ code: Int32) -> String {
        String(cString: strerror(code)).lowercased()
    }
}
