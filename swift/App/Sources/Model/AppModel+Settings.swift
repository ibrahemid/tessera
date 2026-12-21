import Foundation
import LocalAuthentication
import TesseraCore

enum TouchIDChangeResult: Equatable {
    case done
    /// Turning Touch ID on with no recovery passphrase: a fingerprint change
    /// would leave nothing that opens the vault.
    case needsRecoveryPassphrase
    /// The owner check or the Touch ID prompt was cancelled; nothing changed.
    case cancelled
    case failed(String)
}

enum RecoveryPassphraseResult: Equatable {
    case saved
    /// The owner check was cancelled; nothing changed.
    case cancelled
    case failed(String)
}

extension AppModel {
    /// Touch ID can gate the vault only on a Mac with both Secure Enclave and a
    /// usable biometric sensor.
    var biometricsAvailable: Bool { dependencies.keyring.isAvailable && dependencies.appKeys.biometricsAvailable }

    /// No passphrase wrap: only this Mac's Secure Enclave or Keychain key opens
    /// the vault, so it can't be opened anywhere else or after that key is lost.
    var opensOnThisMacOnly: Bool { !isLocked && !hasRecoveryPassphrase }

    // MARK: Touch ID

    /// Puts a key made with or without Touch ID in place of this Mac's key.
    /// Turning it off asks for the Mac's owner first; a cancel changes nothing.
    func setRequireBiometrics(_ on: Bool, withoutRecovery: Bool = false) async -> TouchIDChangeResult {
        guard !isLocked, dek != nil else { return .failed(Self.vaultClosedText) }
        guard on != requireBiometrics else { return .done }
        if on && !hasRecoveryPassphrase && !withoutRecovery { return .needsRecoveryPassphrase }
        let generation = lockGeneration
        if !on {
            do {
                try await dependencies.authenticator.authenticate(reason: UserMessage.turnOffTouchIDReason)
            } catch {
                return touchIDResult(keyChangeFailure(error, generation: generation))
            }
        }
        guard dependencies.keyring.isAvailable else { return changeAppKeyGating(on, generation: generation) }
        return await runInWriteOrder { await self.replaceEnclaveKey(requireBiometrics: on, generation: generation) }
    }

    private func replaceEnclaveKey(requireBiometrics on: Bool, generation: UInt64) async -> TouchIDChangeResult {
        guard !isLocked, lockSignal.isCurrent(generation), let dek else { return .failed(Self.vaultClosedText) }
        let transaction = makeVaultTransaction()
        let lifecycle = dependencies.lifecycle(transaction: transaction, isCurrent: isCurrentGeneration(generation))
        let keyring = dependencies.keyring
        let flow = KeyFlowContext(reason: on ? UserMessage.turnOnTouchIDReason : UserMessage.turnOffTouchIDReason)
        defer { flow.invalidate() }
        do {
            let vault = try await Self.readWithHeldKey(transaction, dek: dek)
            let envelope = vault.snapshot.envelope
            let hasLegacy = envelope.secureEnclaveWraps(.legacy).contains(where: keyring.isLegacyWrapFromThisMac)
            let hasLocal = try !keyring.localKeys(in: envelope).isEmpty
            let outcome = try await flow.run { context in
                if hasLegacy {
                    return try await lifecycle.migrateLegacy(opened: vault, heldDEK: dek, requireBiometrics: on,
                                                             context: context)
                }
                if hasLocal {
                    return try await lifecycle.replaceKey(opened: vault, heldDEK: dek, requireBiometrics: on,
                                                          context: context)
                }
                return try await lifecycle.addSEWrap(opened: vault, heldDEK: dek, requireBiometrics: on,
                                                     context: context)
            }
            guard !isLocked, lockSignal.isCurrent(generation) else { return .failed(Self.vaultClosedText) }
            applyMigration(outcome, generation: generation)
            recordBiometricsPreference(on)
            return .done
        } catch {
            return touchIDResult(keyChangeFailure(error, generation: generation))
        }
    }

    /// A Mac without a Secure Enclave: the Keychain key's own access control
    /// carries the setting.
    private func changeAppKeyGating(_ on: Bool, generation: UInt64) -> TouchIDChangeResult {
        guard !isLocked, lockSignal.isCurrent(generation), let key = appKey else {
            return .failed(Self.vaultClosedText)
        }
        let appKeys = dependencies.appKeys
        do {
            try appKeys.store(key, requireBiometrics: on)
        } catch {
            // Put the key back under the previous gating; the toggle must never cost the only unlock path.
            try? appKeys.store(key, requireBiometrics: requireBiometrics)
            return touchIDResult(keyChangeFailure(error, generation: generation))
        }
        recordBiometricsPreference(on)
        return .done
    }

    private func touchIDResult(_ failure: String?) -> TouchIDChangeResult {
        failure.map { .failed($0) } ?? .cancelled
    }

    // MARK: Recovery passphrase

    /// The sentence a passphrase change (or, with `isKeyChange`, a key change)
    /// shows while automatic backups are on. Adding a first passphrase deletes nothing.
    func oldBackupsDeletionLine(isKeyChange: Bool) -> String? {
        guard isKeyChange || hasRecoveryPassphrase || isRotationPending,
              let path = backupSettings.folderPath else { return nil }
        return UserMessage.oldBackupsDeleted(folder: UserMessage.backupFolderName(path), isKeyChange: isKeyChange)
    }

    /// Asks for the Mac's owner first: a recovery passphrase opens the vault
    /// anywhere. The first one adds a wrap. A change, or any save while a key
    /// change is pending, moves the vault to a fresh key with the new
    /// passphrase.
    func saveRecoveryPassphrase(_ passphrase: String) async -> RecoveryPassphraseResult {
        guard !isLocked, dek != nil else { return .failed(Self.vaultClosedText) }
        guard passphrase.count >= PasswordRule.minLength else {
            return .failed(PasswordRule.text(for: .tooShort, noun: "passphrase"))
        }
        let generation = lockGeneration
        let isAdding = !hasRecoveryPassphrase && !isRotationPending
        do {
            try await dependencies.authenticator.authenticate(
                reason: isAdding ? UserMessage.addRecoveryPassphraseReason : UserMessage.changeRecoveryPassphraseReason)
        } catch {
            return recoveryResult(keyChangeFailure(error, generation: generation))
        }
        guard !isAdding else {
            return await runInWriteOrder { await self.addRecoveryPassphrase(passphrase, generation: generation) }
        }
        return await runInWriteOrder { await self.rotateRecoveryPassphrase(passphrase, generation: generation) }
    }

    /// The recovery passphrase sheet's call before it handles
    /// `RecoveryPassphraseResult`: nil once saved, else the reason.
    func setRecoveryPassphrase(_ passphrase: String) async -> String? {
        switch await saveRecoveryPassphrase(passphrase) {
        case .saved: return nil
        case .cancelled: return UserMessage.recoveryPassphraseUnchanged
        case .failed(let text): return text
        }
    }

    /// Finishes a pending key change with the recovery passphrase, which keeps
    /// its value. Nil once done or cancelled, else the reason.
    func finishPendingRotation(passphrase: String) async -> String? {
        guard !isLocked, dek != nil else { return Self.vaultClosedText }
        guard isRotationPending else { return nil }
        let generation = lockGeneration
        return await runInWriteOrder { await self.completeRotation(passphrase, generation: generation) }
    }

    private func addRecoveryPassphrase(_ passphrase: String, generation: UInt64) async -> RecoveryPassphraseResult {
        guard !isLocked, lockSignal.isCurrent(generation), let dek, let envelope else {
            return .failed(Self.vaultClosedText)
        }
        let transaction = makeVaultTransaction()
        do {
            let wrap = try await Self.preparePassphraseWrap(envelope, dek: dek, passphrase: passphrase, argon2: argon2)
            guard !isLocked, lockSignal.isCurrent(generation) else { return .failed(Self.vaultClosedText) }
            let committed = try await transaction.commit(heldDEK: dek) { fresh in
                var next = fresh.snapshot.envelope
                next.wraps.append(wrap)
                return VaultCommit(envelope: next, accounts: fresh.accounts, dek: dek, backupPolicy: .copyCurrent)
            }
            guard !isLocked, lockSignal.isCurrent(generation) else { return .failed(Self.vaultClosedText) }
            adopt(committed)
            return .saved
        } catch {
            return recoveryResult(keyChangeFailure(error, generation: generation))
        }
    }

    private func rotateRecoveryPassphrase(_ passphrase: String, generation: UInt64) async -> RecoveryPassphraseResult {
        guard !isLocked, lockSignal.isCurrent(generation), let dek else { return .failed(Self.vaultClosedText) }
        let transaction = makeVaultTransaction()
        let lifecycle = dependencies.lifecycle(transaction: transaction, isCurrent: isCurrentGeneration(generation))
        let appKeyWrap = heldAppKeyWrap
        let gated = requireBiometrics
        let flow = KeyFlowContext(reason: UserMessage.changeRecoveryPassphraseReason)
        defer { flow.invalidate() }
        do {
            let vault = try await Self.readWithHeldKey(transaction, dek: dek)
            let outcome = try await flow.run { context in
                try await lifecycle.rotate(opened: vault, heldDEK: dek, newPassphrase: passphrase, appKey: appKeyWrap,
                                           requireBiometrics: gated, context: context)
            }
            guard !isLocked, lockSignal.isCurrent(generation) else { return .failed(Self.vaultClosedText) }
            applyMigration(outcome, generation: generation)
            return .saved
        } catch {
            return recoveryResult(keyChangeFailure(error, generation: generation))
        }
    }

    private func completeRotation(_ passphrase: String, generation: UInt64) async -> String? {
        guard !isLocked, lockSignal.isCurrent(generation), let dek else { return Self.vaultClosedText }
        let transaction = makeVaultTransaction()
        let lifecycle = dependencies.lifecycle(transaction: transaction, isCurrent: isCurrentGeneration(generation))
        let appKeyWrap = heldAppKeyWrap
        let gated = requireBiometrics
        let flow = KeyFlowContext(reason: Self.unlockReason)
        defer { flow.invalidate() }
        do {
            let vault = try await Self.readWithHeldKey(transaction, dek: dek)
            let outcome = try await flow.run { context in
                try await lifecycle.completePendingRotation(opened: vault, heldDEK: dek, passphrase: passphrase,
                                                            appKey: appKeyWrap, requireBiometrics: gated,
                                                            context: context)
            }
            guard !isLocked, lockSignal.isCurrent(generation) else { return Self.vaultClosedText }
            applyMigration(outcome, generation: generation)
            return nil
        } catch {
            return keyChangeFailure(error, generation: generation, context: .unlock)
        }
    }

    private func recoveryResult(_ failure: String?) -> RecoveryPassphraseResult {
        failure.map { .failed($0) } ?? .cancelled
    }

    /// The report a key change left in `notice` since `token`, taken out of
    /// it so the report shows next to the control that made the change.
    func takeKeyChangeReport(since token: UUID) -> String? {
        guard noticeToken != token, case .info(let text)? = notice else { return nil }
        clearNotice()
        return text
    }

    // MARK: Shared

    /// The text for a failed settings change, nil for a cancel. A vault whose
    /// key changed underneath locks.
    private func keyChangeFailure(_ error: any Error, generation: UInt64,
                                  context: UserMessage.Context = .settings) -> String? {
        if error is CancellationError || !lockSignal.isCurrent(generation) { return Self.vaultClosedText }
        if (error as? VaultWriteError) == .keyChanged { lock(reason: .keyChanged) }
        return UserMessage.textUnlessCancelled(for: error, context: context)
    }

    private var heldAppKeyWrap: AppKeyWrap? {
        guard let appKey, let appKeyWrapSalt else { return nil }
        return AppKeyWrap(passphrase: appKey.base64EncodedString(), salt: appKeyWrapSalt)
    }

    private static var vaultClosedText: String {
        UserMessage.text(for: VaultEditError.vaultClosed, context: .settings)
    }

    /// The vault as the file holds it now, opened with the key the model holds.
    nonisolated static func readWithHeldKey(_ transaction: any VaultTransaction, dek: Data) async throws -> OpenedVault {
        let snapshot = try await transaction.read()
        do {
            return OpenedVault(snapshot: snapshot, accounts: try snapshot.envelope.open(dek: dek))
        } catch {
            guard case VaultError.wrongPassphrase = error else { throw error }
            throw VaultWriteError.keyChanged
        }
    }

    private nonisolated static func preparePassphraseWrap(_ envelope: Envelope, dek: Data, passphrase: String,
                                                          argon2: any Argon2idProvider) async throws -> VaultWrap {
        try makePassphraseWrap(envelope, dek: dek, passphrase: passphrase, argon2: argon2)
    }
}
