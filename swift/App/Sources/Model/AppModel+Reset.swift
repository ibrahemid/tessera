import Foundation
import TesseraCore

extension AppModel {
    // MARK: Reset

    /// Start over. For the built-in vault this deletes the vault file, this
    /// Mac's keys for it, its `.bak` and its rollback copy, and keeps `.lock`.
    /// For an external vault shared with the CLI, it only detaches (drops the
    /// bookmark); the app never deletes a file the CLI owns.
    func resetTessera() {
        pendingSwitchMessage = nil
        Task { await resetVault() }
    }

    func resetVault() async {
        if store.isExternal {
            store.clearExternal()
        } else {
            guard await runInWriteOrder({ await self.removeBuiltInVault() }) else { return }
        }
        lock(reason: .keyChanged)
        needsReset = false
        needsPassphrase = false
        needsRecovery = false
        passphraseIsRecovery = false
        vaultUnreachable = false
        damagedVault = nil
        isOwnerAuthRequired = false
        vaultExists = store.exists
        errorMessage = nil
        isOpening = true
        await open()
    }

    /// Removes the file before the keys, so a failed key delete leaves an
    /// unused key that stays registered, never a vault without its key.
    private func removeBuiltInVault() async -> Bool {
        let vault = store.vaultURL
        let path = vault.path
        let keyring = dependencies.keyring
        let backup = VaultSidecar.backupURL(for: DurableFile.resolvedTarget(vault))
        var ids = Set(dependencies.registry.ids(for: path))
        if let snapshot = try? await makeVaultTransaction().read() {
            ids.formUnion(snapshot.envelope.secureEnclaveKeyIDs)
        }
        if let envelope { ids.formUnion(envelope.secureEnclaveKeyIDs) }
        do {
            try DurableFile.remove(vault)
        } catch {
            let text = UserMessage.text(for: error, context: .settings)
            if isLocked { errorMessage = text } else { notice = .failure(text) }
            return false
        }
        for id in ids { try? keyring.deleteKey(id, for: path) }
        try? DurableFile.remove(backup)
        try? dependencies.rollback.discard(for: path)
        dependencies.appKeys.delete()
        BackupLedger(defaults: dependencies.defaults).forget(vaultAt: path)
        return true
    }
}
