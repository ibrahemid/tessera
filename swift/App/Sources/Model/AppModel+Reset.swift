import Foundation
import TesseraCore

/// What a reset of the built-in vault couldn't take away, once the fresh
/// vault's cleanup ran.
struct ResetLeftovers: Equatable, Sendable {
    /// Copies of the old vault still on disk.
    var keptCopies: [VaultCopy] = []
    /// Copies that couldn't go to the Trash and that the cleanup deleted.
    var deletedCopies: [VaultCopy] = []
    /// Keys of the old vault still in this Mac's Keychain.
    var keptKeys = 0

    var isEmpty: Bool { keptCopies.isEmpty && deletedCopies.isEmpty && keptKeys == 0 }
}

extension AppModel {
    // MARK: Reset

    /// Resets, then reports whether the reset left an open vault to restore into.
    func resetForRestore() async -> Bool {
        pendingSwitchMessage = nil
        await resetVault()
        return !isLocked
    }

    /// Resets, then puts the accounts of a backup opened beforehand into the
    /// new vault. Nil when the reset didn't leave an open vault.
    func resetAndRestore(_ backup: OpenedBackup) async -> BackupRestoreOutcome? {
        guard lockSignal.isCurrent(backup.generation) else { return .failed(UserMessage.backupClosedByLock) }
        guard await resetForRestore() else { return nil }
        return await restoreAccounts(backup.accounts)
    }

    /// Start over. For the built-in vault this moves the vault file, its
    /// `.bak` and its rollback copy to the Trash, deletes this Mac's keys for
    /// it, and keeps `.lock`.
    /// For an external vault shared with the CLI, it only detaches (drops the
    /// bookmark); the app never deletes a file the CLI owns.
    func resetTessera() {
        pendingSwitchMessage = nil
        Task { await resetVault() }
    }

    var canReset: Bool { newerFormatVault == nil }

    /// After a manual or idle lock, the Mac's owner confirms first; a cancel
    /// changes nothing. The owner check stays as it is: only an open clears it.
    /// A vault a newer Tessera saved is never reset.
    func resetVault() async {
        guard canReset else { return }
        let isOwnerConfirmed = isOwnerAuthRequired
        if isOwnerConfirmed {
            do {
                try await dependencies.authenticator.authenticate(reason: UserMessage.resetReason)
            } catch {
                if let text = UserMessage.textUnlessCancelled(for: error, context: .settings) {
                    showResetProblem(text)
                }
                return
            }
        }
        await settleBeforeReset()
        var removal: BuiltInVaultRemoval?
        if store.isExternal {
            store.clearExternal()
        } else {
            guard let removed = await runInWriteOrder({ await self.removeBuiltInVault() }) else { return }
            removal = removed
        }
        lock(reason: .keyChanged)
        heldKeyChangeReport = nil
        needsReset = false
        needsPassphrase = false
        needsRecovery = false
        passphraseIsRecovery = false
        vaultUnreachable = false
        damagedVault = nil
        newerFormatVault = nil
        vaultExists = store.exists
        errorMessage = nil
        isOpening = true
        await open(isOwnerConfirmed: isOwnerConfirmed)
        guard let removal else { return }
        let leftovers = await runInWriteOrder { await self.cleanUpAfterReset(removal) }
        guard let text = UserMessage.resetLeftovers(leftovers) else { return }
        if isLocked, let opening = errorMessage {
            errorMessage = opening + " " + text
        } else if isLocked {
            errorMessage = text
        } else {
            present(.failureDetail(text, detail: UserMessage.resetLeftoverDetail(leftovers)))
        }
    }

    /// Moves the file before deleting the keys, so a failed key delete leaves
    /// an unused key that stays registered, never a vault without its key.
    /// Nil when the vault file stayed, with nothing changed.
    private func removeBuiltInVault() async -> BuiltInVaultRemoval? {
        let vault = store.vaultURL
        let path = vault.path
        let backupKey = store.vaultKey
        let keyring = dependencies.keyring
        let copies = damagedVaultInfo()
        var ids = Set(dependencies.registry.ids(for: path))
        do {
            let snapshot = try await makeVaultTransaction().read()
            ids.formUnion(snapshot.envelope.secureEnclaveKeyIDs)
        } catch VaultWriteError.newerFormat {
            newerFormatVault = vault
            damagedVault = damagedVaultInfo()
            showResetProblem(UserMessage.resetNeedsUpdate)
            return nil
        } catch {}
        if let envelope { ids.formUnion(envelope.secureEnclaveKeyIDs) }
        do {
            try dependencies.trashFile(vault)
        } catch {
            showResetProblem(UserMessage.vaultNotTrashed(error, fileName: vault.lastPathComponent))
            return nil
        }
        var untrashed: [VaultCopy: URL] = [:]
        for copy in copies.copies {
            guard let url = copies.url(of: copy) else { continue }
            do {
                try dependencies.trashFile(url)
            } catch {
                untrashed[copy] = url
            }
        }
        var keptKeys: Set<SEKeyID> = []
        for id in ids {
            do {
                try keyring.deleteKey(id, for: path)
            } catch {
                dependencies.registry.register(id, for: path)
                keptKeys.insert(id)
            }
        }
        dependencies.appKeys.delete()
        BackupLedger(defaults: dependencies.defaults).forget(vaultAt: path)
        backupSettings.forget(vaultAt: backupKey)
        return BuiltInVaultRemoval(path: path, untrashed: untrashed, keptKeys: keptKeys,
                                   keptAppKey: dependencies.appKeys.exists && keyring.isAvailable)
    }

    /// Runs the open cleanup on the fresh vault, then reports what is left of
    /// the old one.
    private func cleanUpAfterReset(_ removal: BuiltInVaultRemoval) async -> ResetLeftovers {
        if !isLocked, let dek {
            let transaction = makeVaultTransaction()
            if let snapshot = try? await transaction.read() {
                let lifecycle = dependencies.lifecycle(transaction: transaction,
                                                       isCurrent: isCurrentGeneration(lockGeneration))
                await lifecycle.reconcile(opened: OpenedVault(snapshot: snapshot, accounts: vaultAccounts), dek: dek)
            }
        }
        var leftovers = ResetLeftovers()
        for copy in VaultCopy.allCases {
            guard let url = removal.untrashed[copy] else { continue }
            if FileManager.default.fileExists(atPath: url.path) {
                leftovers.keptCopies.append(copy)
            } else {
                leftovers.deletedCopies.append(copy)
            }
        }
        let registered = Set(dependencies.registry.ids(for: removal.path))
        leftovers.keptKeys = removal.keptKeys.intersection(registered).count + (removal.keptAppKey ? 1 : 0)
        return leftovers
    }

    private func showResetProblem(_ text: String) {
        if isLocked {
            errorMessage = text
        } else {
            present(.failure(text))
        }
    }
}

/// What the first half of a built-in reset couldn't take away.
private struct BuiltInVaultRemoval: Sendable {
    let path: String
    let untrashed: [VaultCopy: URL]
    let keptKeys: Set<SEKeyID>
    let keptAppKey: Bool
}
