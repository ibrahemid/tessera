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

/// The vault and lock state a reset was asked for.
struct ResetTarget: Equatable, Sendable {
    let generation: UInt64
    let isLocked: Bool
    let vaultKey: String
    let isExternal: Bool
}

/// What changed between asking for a reset and running it.
enum ResetInterruption: Equatable, Sendable {
    case locked, unlocked, switchedVault
}

extension AppModel {
    // MARK: Reset

    var resetTarget: ResetTarget {
        ResetTarget(generation: lockGeneration, isLocked: isLocked, vaultKey: store.vaultKey,
                    isExternal: store.isExternal)
    }

    /// Nil while the vault in use and its lock state are still those of `target`.
    func resetInterruption(since target: ResetTarget) -> ResetInterruption? {
        if store.vaultKey != target.vaultKey || store.isExternal != target.isExternal { return .switchedVault }
        if !lockSignal.isCurrent(target.generation) || (isLocked && !target.isLocked) { return .locked }
        if !isLocked && target.isLocked { return .unlocked }
        return nil
    }

    /// Where the accounts of a backup restored with a reset end up: the
    /// built-in vault when the reset stops using another file and it exists.
    var resetAndRestoreAfter: String {
        guard store.isExternal, FileManager.default.fileExists(atPath: store.containerVaultURL.path) else {
            return UserMessage.resetAndRestoreAfter
        }
        return UserMessage.resetAndRestoreIntoBuiltIn
    }

    /// Resets, then reports whether the reset left an open vault to restore into.
    func resetForRestore() async -> Bool {
        pendingSwitchMessage = nil
        await resetVault()
        return !isLocked
    }

    /// Resets the vault the backup was opened for, then puts its accounts into
    /// the vault that opens next. Nil when the reset didn't leave an open vault;
    /// a reset that ran says on the locked screen that the backup wasn't added.
    func resetAndRestore(_ backup: OpenedBackup) async -> BackupRestoreOutcome? {
        pendingSwitchMessage = nil
        switch await runReset(for: backup.target) {
        case .interrupted(let why): return .closed(UserMessage.backupClosed(by: why))
        case .stopped: return nil
        case .finished:
            guard isLocked else { return await restoreAccounts(backup.accounts) }
            let notRestored = UserMessage.backupNotRestored(fileName: backup.file.lastPathComponent)
            errorMessage = [errorMessage, notRestored].compactMap { $0 }.joined(separator: " ")
            return nil
        }
    }

    /// Start over. For the built-in vault this moves the vault file, its
    /// `.bak` and its rollback copy to the Trash, deletes this Mac's keys for
    /// it, and keeps `.lock`.
    /// For an external vault shared with the CLI, it only detaches (drops the
    /// bookmark); the app never deletes a file the CLI owns.
    func resetTessera() {
        pendingSwitchMessage = nil
        runningResets += 1
        Task {
            await resetVault()
            runningResets -= 1
        }
    }

    var canReset: Bool { newerFormatVault == nil }

    /// A reset is confirmed and not yet finished or refused, or its
    /// confirmation or the restore-before-reset sheet is on screen.
    var isResetPending: Bool { runningResets > 0 || !shownResetPrompts.isEmpty }

    /// Records whether the reset confirmation or restore-before-reset sheet
    /// `id` is on screen.
    func markResetPrompt(_ id: UUID, isShown: Bool) {
        if isShown {
            shownResetPrompts.insert(id)
        } else {
            shownResetPrompts.remove(id)
        }
    }

    /// Shows what a reset stopped during an open held back.
    func showHeldResetProblem() {
        guard let text = heldResetProblem else { return }
        heldResetProblem = nil
        showResetProblem(text)
    }

    /// After a manual or idle lock, the Mac's owner confirms first; a cancel
    /// changes nothing. The owner check stays as it is: only an open clears it.
    /// A vault a newer Tessera saved is never reset. A lock, an unlock or a
    /// vault switch before the reset acts stops it with nothing changed.
    func resetVault() async {
        if case .interrupted(let why) = await runReset(for: resetTarget) {
            showResetInterrupted(why)
        }
    }

    /// An open clears the unlock screen's message, so during one the message
    /// waits for it to finish.
    private func showResetInterrupted(_ why: ResetInterruption) {
        let text = UserMessage.resetInterrupted(by: why)
        guard runningOpens > 0 else { return showResetProblem(text) }
        heldResetProblem = text
    }

    private func runReset(for target: ResetTarget) async -> ResetRun {
        runningResets += 1
        defer { runningResets -= 1 }
        if let why = resetInterruption(since: target) { return .interrupted(why) }
        guard canReset else { return .stopped }
        let isOwnerConfirmed = isOwnerAuthRequired
        if isOwnerConfirmed {
            do {
                try await dependencies.authenticator.authenticate(reason: UserMessage.resetReason)
            } catch {
                if let why = resetInterruption(since: target) { return .interrupted(why) }
                if let text = UserMessage.textUnlessCancelled(for: error, context: .settings) {
                    showResetProblem(text)
                }
                return .stopped
            }
        }
        await settleBeforeReset()
        if let why = resetInterruption(since: target) { return .interrupted(why) }
        var removal: BuiltInVaultRemoval?
        if store.isExternal {
            store.clearExternal()
        } else {
            switch await runInWriteOrder({ await self.removeBuiltInVault(for: target) }) {
            case .removed(let removed): removal = removed
            case .kept: return .stopped
            case .interrupted(let why): return .interrupted(why)
            }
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
        guard let removal else { return .finished }
        let leftovers = await runInWriteOrder { await self.cleanUpAfterReset(removal) }
        guard let text = UserMessage.resetLeftovers(leftovers) else { return .finished }
        if isLocked, let opening = errorMessage {
            errorMessage = opening + " " + text
        } else if isLocked {
            errorMessage = text
        } else {
            present(.failureDetail(text, detail: UserMessage.resetLeftoverDetail(leftovers)))
        }
        return .finished
    }

    /// Moves the file before deleting the keys, so a failed key delete leaves
    /// an unused key that stays registered, never a vault without its key.
    private func removeBuiltInVault(for target: ResetTarget) async -> BuiltInVaultRemovalResult {
        let vault = store.vaultURL
        let path = vault.path
        let backupKey = store.vaultKey
        let keyring = dependencies.keyring
        let copies = damagedVaultInfo()
        var ids = Set(dependencies.registry.ids(for: path))
        let read: Result<VaultSnapshot, any Error>
        do {
            read = .success(try await makeVaultTransaction().read())
        } catch {
            read = .failure(error)
        }
        if let why = resetInterruption(since: target) { return .interrupted(why) }
        switch read {
        case .success(let snapshot):
            ids.formUnion(snapshot.envelope.secureEnclaveKeyIDs)
        case .failure(VaultWriteError.newerFormat):
            newerFormatVault = vault
            damagedVault = damagedVaultInfo()
            showResetProblem(UserMessage.resetNeedsUpdate)
            return .kept
        case .failure:
            break
        }
        if let envelope { ids.formUnion(envelope.secureEnclaveKeyIDs) }
        do {
            try dependencies.trashFile(vault)
        } catch {
            showResetProblem(UserMessage.vaultNotTrashed(error, fileName: vault.lastPathComponent))
            return .kept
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
        return .removed(BuiltInVaultRemoval(path: path, untrashed: untrashed, keptKeys: keptKeys,
                                             keptAppKey: dependencies.appKeys.exists && keyring.isAvailable))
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

private enum BuiltInVaultRemovalResult: Sendable {
    case removed(BuiltInVaultRemoval)
    /// The vault file stayed, with nothing changed.
    case kept
    case interrupted(ResetInterruption)
}

private enum ResetRun {
    case finished, stopped
    case interrupted(ResetInterruption)
}
