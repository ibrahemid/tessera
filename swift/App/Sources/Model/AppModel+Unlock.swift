import Foundation
import LocalAuthentication
import TesseraArgon2
import TesseraCore

/// What a silent open found, computed off the main actor.
private enum SilentOpen: Sendable {
    case enclave(dek: Data, accounts: [Account], isLegacy: Bool, isRotationPending: Bool, requiresBiometrics: Bool?)
    case appKey(key: Data, dek: Data, salt: String, accounts: [Account])
    /// This attempt failed (a cancel, a finger that didn't read, a locked keychain); a later one can succeed.
    case failed(any Error)
    /// This Mac's key no longer opens its wrap.
    case keyUnusable
    /// The DEK opened but the payload didn't.
    case damaged(any Error)
    /// No key on this Mac opens the vault.
    case noKeyHere
}

private enum AppKeyPreparation: Sendable {
    case present(key: Data, salt: String)
    case add(key: Data, wrap: VaultWrap, created: Bool)
}

extension AppModel {
    nonisolated static let unlockReason = "Unlock your Tessera vault"

    // MARK: Open / unlock

    /// Called once when the window appears: create the vault on first run, or open
    /// the existing one. Silent unless Touch ID or the owner check is required.
    /// While the owner can't see Tessera, the open waits for `autoUnlock` to
    /// start it.
    func openOnLaunch(arguments: [String] = CommandLine.arguments,
                      autoUnlock: AutoUnlockController? = AppSession.shared?.autoUnlock) async {
        guard !isDemo, AppSession.isEnabled(arguments: arguments), runningOpens == 0 else { return }
        if let autoUnlock {
            guard autoUnlock.isOwnerPresent else {
                deferLaunchOpen()
                autoUnlock.presenceChanged()
                return
            }
            autoUnlock.launchOpenStarted()
        }
        await open()
    }

    /// Leaves the launch open to the owner: the window shows the Unlock button.
    func deferLaunchOpen() {
        isOpening = false
    }

    /// Re-open after a lock.
    func unlock() {
        runningOpens += 1
        Task {
            await open()
            runningOpens -= 1
        }
    }

    /// Leave a recovery route and try this Mac's key again. The routing is a
    /// judgement about an opaque error, so it must never be a one-way door.
    func retryUnlock() {
        needsRecovery = false
        needsPassphrase = false
        passphraseIsRecovery = false
        damagedVault = nil
        newerFormatVault = nil
        errorMessage = nil
        isOpening = true
        runningOpens += 1
        Task {
            await open()
            runningOpens -= 1
        }
    }

    /// Opens the vault with this Mac's key. After a manual or idle lock, a key
    /// that asks for no Touch ID opens only once the Mac's owner confirms,
    /// unless `isOwnerConfirmed`.
    func open(reason: String = AppModel.unlockReason, isOwnerConfirmed: Bool = false) async {
        runningOpens += 1
        defer {
            runningOpens -= 1
            showHeldResetProblem()
        }
        guard isLocked, !needsReset, !needsPassphrase, !needsRecovery, !vaultUnreachable else {
            isOpening = false
            return
        }
        let generation = lockGeneration

        switch VaultOpen.preLoad(hasBookmark: store.hasBookmark,
                                 bookmarkResolves: store.isExternal, fileExists: store.exists) {
        case .unreachable:
            vaultUnreachable = true
            isOpening = false
            return
        case .createContainer:
            await runInWriteOrder { await self.createFreshVault(generation: generation) }
            isOpening = false
            return
        case .loadExisting:
            break
        }

        await runInWriteOrder {
            await self.openSilently(reason: reason, isOwnerConfirmed: isOwnerConfirmed, generation: generation)
        }
        isOpening = false
    }

    /// Opens a vault with its passphrase, then moves it to this Mac's current
    /// key: a legacy wrap from this Mac is replaced, a pending change finishes,
    /// a vault with no key here gains one, and an unusable key is replaced.
    func unlockWithPassphrase(_ passphrase: String) async {
        guard !passphrase.isEmpty, isLocked else { return }
        errorMessage = nil
        let generation = lockGeneration
        await runInWriteOrder { await self.openWithPassphrase(passphrase, generation: generation) }
    }

    /// What the damaged-vault view names: the vault, its `.bak` when present
    /// and this vault's rollback copy.
    func damagedVaultInfo() -> DamagedVaultInfo {
        let vault = store.vaultURL
        let backup = VaultSidecar.backupURL(for: DurableFile.resolvedTarget(vault))
        return DamagedVaultInfo(vault: vault,
                                backup: FileManager.default.fileExists(atPath: backup.path) ? backup : nil,
                                rollback: dependencies.rollback.pending(for: vault.path))
    }

    // MARK: Flows (run in write order)

    private func openSilently(reason: String, isOwnerConfirmed: Bool, generation: UInt64) async {
        guard isLocked, lockSignal.isCurrent(generation) else { return }
        let transaction = makeVaultTransaction()
        let snapshot: VaultSnapshot
        do {
            snapshot = try await transaction.read()
        } catch {
            if lockSignal.isCurrent(generation) { routeReadFailure(error) }
            return
        }
        guard lockSignal.isCurrent(generation) else { return }

        let flow = KeyFlowContext(reason: reason)
        defer { flow.invalidate() }
        let found = await Self.findSilentOpen(snapshot.envelope, keyring: dependencies.keyring,
                                              appKeys: dependencies.appKeys, argon2: argon2,
                                              reason: reason, flow: flow)
        guard isLocked, lockSignal.isCurrent(generation) else { return }

        switch found {
        case .failed(let error):
            errorMessage = UserMessage.textUnlessCancelled(for: error, context: .unlock)
        case .damaged:
            damagedVault = damagedVaultInfo()
            errorMessage = nil
        case .keyUnusable:
            errorMessage = nil
            if snapshot.envelope.hasPassphraseWrap {
                needsPassphrase = true
                passphraseIsRecovery = true
            } else {
                needsRecovery = true
                damagedVault = damagedVaultInfo()
            }
        case .noKeyHere:
            errorMessage = nil
            switch VaultOpen.noSilentWrap(hasPassphraseWrap: snapshot.envelope.hasPassphraseWrap,
                                          isExternal: store.isExternal) {
            case .passphrase:
                needsPassphrase = true
            case .unreachable:
                vaultUnreachable = true
                damagedVault = damagedVaultInfo()
            case .reset:
                needsReset = true
                damagedVault = damagedVaultInfo()
            }
        case .appKey(let key, let dek, let salt, let accounts):
            guard await passOwnerCheck(keyAskedForTouchID: false, isOwnerConfirmed: isOwnerConfirmed,
                                       reason: reason, generation: generation),
                  applyUnlock(envelope: snapshot.envelope, modifiedAt: snapshot.modifiedAt, dek: dek,
                              accounts: accounts, isRotationPending: false, requiresBiometrics: nil,
                              appKey: key, appKeyWrapSalt: salt, clearsOwnerCheck: true,
                              generation: generation) else { return }
            let lifecycle = dependencies.lifecycle(transaction: transaction, isCurrent: isCurrentGeneration(generation))
            await lifecycle.reconcile(opened: OpenedVault(snapshot: snapshot, accounts: accounts), dek: dek)
        case .enclave(let dek, let accounts, let isLegacy, let isPending, let requiresBiometrics):
            guard await passOwnerCheck(keyAskedForTouchID: requiresBiometrics == true,
                                       isOwnerConfirmed: isOwnerConfirmed, reason: reason, generation: generation),
                  applyUnlock(envelope: snapshot.envelope, modifiedAt: snapshot.modifiedAt, dek: dek,
                              accounts: accounts, isRotationPending: isPending,
                              requiresBiometrics: requiresBiometrics, appKey: nil, appKeyWrapSalt: nil,
                              clearsOwnerCheck: true, generation: generation) else { return }
            let lifecycle = dependencies.lifecycle(transaction: transaction, isCurrent: isCurrentGeneration(generation))
            let opened = OpenedVault(snapshot: snapshot, accounts: accounts)
            await lifecycle.reconcile(opened: opened, dek: dek)
            guard isLegacy else { return }
            let gated = requireBiometrics
            await runKeyFlow(flow, generation: generation) { context in
                try await lifecycle.migrateLegacy(opened: opened, heldDEK: dek, requireBiometrics: gated,
                                                  context: context)
            }
        }
    }

    private func openWithPassphrase(_ passphrase: String, generation: UInt64) async {
        guard isLocked, lockSignal.isCurrent(generation) else { return }
        let transaction = makeVaultTransaction()
        let snapshot: VaultSnapshot
        let opened: (dek: Data, accounts: [Account])
        do {
            snapshot = try await transaction.read()
        } catch {
            if lockSignal.isCurrent(generation) { routeReadFailure(error) }
            return
        }
        do {
            opened = try await Self.openPayload(snapshot.envelope, passphrase: passphrase, argon2: argon2)
        } catch {
            if lockSignal.isCurrent(generation) {
                errorMessage = UserMessage.textUnlessCancelled(for: error, context: .unlock)
            }
            return
        }

        let keyring = dependencies.keyring
        let local = keyring.isAvailable ? ((try? keyring.localKeys(in: snapshot.envelope)) ?? []) : []
        let isPending = local.contains { $0.item.isRotationPending }
        let keyWasUnusable = passphraseIsRecovery
        guard applyUnlock(envelope: snapshot.envelope, modifiedAt: snapshot.modifiedAt, dek: opened.dek,
                          accounts: opened.accounts, isRotationPending: isPending,
                          requiresBiometrics: local.first?.requiresBiometrics, appKey: nil, appKeyWrapSalt: nil,
                          clearsOwnerCheck: true, generation: generation) else { return }

        let vault = OpenedVault(snapshot: snapshot, accounts: opened.accounts)
        let dek = opened.dek
        let lifecycle = dependencies.lifecycle(transaction: transaction, isCurrent: isCurrentGeneration(generation))
        await lifecycle.reconcile(opened: vault, dek: dek)

        guard keyring.isAvailable else {
            await ensureAppKeyWrap(vault, dek: dek, transaction: transaction, generation: generation)
            return
        }
        let gated = requireBiometrics
        let flow = KeyFlowContext(reason: Self.unlockReason)
        defer { flow.invalidate() }
        if snapshot.envelope.secureEnclaveWraps(.legacy).contains(where: keyring.isLegacyWrapFromThisMac) {
            await runKeyFlow(flow, generation: generation) { context in
                try await lifecycle.migrateLegacy(opened: vault, heldDEK: dek, passphrase: passphrase,
                                                  requireBiometrics: gated, context: context)
            }
        } else if isPending {
            await runKeyFlow(flow, generation: generation) { context in
                try await lifecycle.completePendingRotation(opened: vault, heldDEK: dek, passphrase: passphrase,
                                                            requireBiometrics: gated, context: context)
            }
        } else if local.isEmpty {
            await runKeyFlow(flow, generation: generation) { context in
                try await lifecycle.addSEWrap(opened: vault, heldDEK: dek, requireBiometrics: gated, context: context)
            }
        } else if keyWasUnusable {
            await runKeyFlow(flow, generation: generation) { context in
                try await lifecycle.replaceKey(opened: vault, heldDEK: dek, requireBiometrics: gated, context: context)
            }
        }
    }

    /// First run: a vault whose only wrap is a new key on this Mac, or on a Mac
    /// without a Secure Enclave, a Keychain key behind a passphrase wrap. A
    /// failure leaves no file and no key, and the model where it was. A new
    /// vault opens nothing earlier, so the owner check stays as it is.
    private func createFreshVault(generation: UInt64) async {
        guard isLocked, lockSignal.isCurrent(generation) else { return }
        let transaction = makeVaultTransaction()
        do {
            if dependencies.keyring.isAvailable {
                let lifecycle = dependencies.lifecycle(transaction: transaction,
                                                       isCurrent: isCurrentGeneration(generation))
                let gated = requireBiometrics
                let flow = KeyFlowContext(reason: Self.unlockReason)
                defer { flow.invalidate() }
                let outcome = try await flow.run { context in
                    try await lifecycle.createVault(accounts: [], requireBiometrics: gated, context: context)
                }
                let committed = outcome.committed
                _ = applyUnlock(envelope: committed.envelope, modifiedAt: committed.modifiedAt, dek: committed.dek,
                                accounts: committed.accounts, isRotationPending: false, requiresBiometrics: gated,
                                appKey: nil, appKeyWrapSalt: nil, clearsOwnerCheck: false, generation: generation)
            } else {
                let appKeys = dependencies.appKeys
                let made = try await Self.makeAppKeyVault(appKeys: appKeys, argon2: argon2)
                let committed: CommittedVault
                do {
                    committed = try await transaction.create(made.commit)
                } catch {
                    if await Self.isMissing(transaction) { appKeys.delete() }
                    throw error
                }
                _ = applyUnlock(envelope: committed.envelope, modifiedAt: committed.modifiedAt, dek: committed.dek,
                                accounts: committed.accounts, isRotationPending: false, requiresBiometrics: nil,
                                appKey: made.key, appKeyWrapSalt: made.salt, clearsOwnerCheck: false,
                                generation: generation)
            }
        } catch {
            guard lockSignal.isCurrent(generation), !(error is CancellationError) else { return }
            errorMessage = UserMessage.textUnlessCancelled(for: error, context: .unlock)
            vaultExists = store.exists
        }
    }

    /// On a Mac without a Secure Enclave: puts back the Keychain key's wrap
    /// when the vault lacks it, so the next open is silent again.
    private func ensureAppKeyWrap(_ vault: OpenedVault, dek: Data, transaction: any VaultTransaction,
                                  generation: UInt64) async {
        let appKeys = dependencies.appKeys
        let prepared: AppKeyPreparation
        do {
            prepared = try await Self.prepareAppKeyWrap(vault.snapshot.envelope, dek: dek, appKeys: appKeys,
                                                        argon2: argon2)
        } catch {
            applyKeyFlowFailure(error, generation: generation)
            return
        }
        switch prepared {
        case .present(let key, let salt):
            guard !isLocked, lockSignal.isCurrent(generation) else { return }
            appKey = key
            appKeyWrapSalt = salt
        case .add(let key, let wrap, let created):
            do {
                let committed = try await transaction.commit(heldDEK: dek) { fresh in
                    var next = fresh.snapshot.envelope
                    next.wraps.append(wrap)
                    return VaultCommit(envelope: next, accounts: fresh.accounts, dek: dek, backupPolicy: .copyCurrent)
                }
                guard !isLocked, lockSignal.isCurrent(generation) else { return }
                appKey = key
                appKeyWrapSalt = wrap.salt
                adopt(committed)
            } catch {
                if created { appKeys.delete() }
                applyKeyFlowFailure(error, generation: generation)
            }
        }
    }

    // MARK: Results

    /// After a manual or idle lock, an open whose key asked for no Touch ID
    /// waits for the Mac's owner. False when the owner check failed or was
    /// cancelled.
    private func passOwnerCheck(keyAskedForTouchID: Bool, isOwnerConfirmed: Bool, reason: String,
                                generation: UInt64) async -> Bool {
        guard isOwnerAuthRequired, !keyAskedForTouchID, !isOwnerConfirmed else { return true }
        do {
            try await dependencies.authenticator.authenticate(reason: reason)
            return true
        } catch {
            if lockSignal.isCurrent(generation) {
                errorMessage = UserMessage.textUnlessCancelled(for: error, context: .unlock)
            }
            return false
        }
    }

    /// Puts an opened vault in the model, or drops it when the vault locked
    /// since the flow began. `clearsOwnerCheck` is true only for an open that
    /// passed the owner check or did not need it.
    private func applyUnlock(envelope: Envelope, modifiedAt: Date?, dek: Data, accounts: [Account],
                             isRotationPending: Bool, requiresBiometrics: Bool?, appKey: Data?,
                             appKeyWrapSalt: String?, clearsOwnerCheck: Bool, generation: UInt64) -> Bool {
        guard isLocked, lockSignal.isCurrent(generation) else { return false }
        self.appKeyWrapSalt = appKeyWrapSalt
        self.envelope = envelope
        self.dek = dek
        self.appKey = appKey
        self.vaultAccounts = accounts
        lastVaultModified = modifiedAt
        self.isRotationPending = isRotationPending
        if let requiresBiometrics { recordBiometricsPreference(requiresBiometrics) }
        needsPassphrase = false
        passphraseIsRecovery = false
        needsRecovery = false
        needsReset = false
        vaultUnreachable = false
        damagedVault = nil
        newerFormatVault = nil
        errorMessage = nil
        if clearsOwnerCheck { isOwnerAuthRequired = false }
        vaultExists = true
        isLocked = false
        isOpening = false
        migrateHandles()
        emitSwitchStatusIfPending()
        showHeldKeyChangeReport()
        return true
    }

    /// Runs a key lifecycle flow after an open with `flow`'s context and puts
    /// its result, or its failure, in the model.
    private func runKeyFlow(_ flow: KeyFlowContext, generation: UInt64,
                            _ body: @escaping @Sendable (LAContext) async throws -> MigrationOutcome) async {
        do {
            let outcome = try await flow.run(body)
            applyMigration(outcome, generation: generation, isUnlock: true)
        } catch {
            applyKeyFlowFailure(error, generation: generation)
        }
    }

    func applyMigration(_ outcome: MigrationOutcome, generation: UInt64, isUnlock: Bool = false) {
        guard !isLocked, lockSignal.isCurrent(generation) else { return }
        if let salt = outcome.appKeyWrapSalt { appKeyWrapSalt = salt }
        adopt(outcome.committed)
        isRotationPending = outcome.state == .rotationPending
        let keyring = dependencies.keyring
        if keyring.isAvailable, let key = try? keyring.localKeys(in: outcome.committed.envelope).first {
            recordBiometricsPreference(key.requiresBiometrics)
        }
        guard let text = UserMessage.removedWrapsNotice(outcome.removedWraps) else { return }
        if isUnlock { presentKeyChangeReport(text) } else { present(.info(text)) }
    }

    /// A key change that failed after the vault opened: the vault stays open
    /// on its earlier key, unless the file's key changed under it.
    func applyKeyFlowFailure(_ error: any Error, generation: UInt64) {
        guard lockSignal.isCurrent(generation), !(error is CancellationError) else { return }
        if (error as? VaultWriteError) == .keyChanged {
            lock(reason: .keyChanged)
            return
        }
        if let text = UserMessage.textUnlessCancelled(for: error, context: .save) { present(.failure(text)) }
    }

    /// The Touch ID setting follows the key item that opened the vault.
    func recordBiometricsPreference(_ on: Bool) {
        if requireBiometrics != on { requireBiometrics = on }
        dependencies.defaults.set(on, forKey: AppModel.biometricsPrefKey)
    }

    private func routeReadFailure(_ error: any Error) {
        if case VaultWriteError.newerFormat = error {
            newerFormatVault = store.vaultURL
            damagedVault = damagedVaultInfo()
            errorMessage = nil
            return
        }
        if case VaultWriteError.unparseable = error {
            damagedVault = damagedVaultInfo()
            errorMessage = nil
            if store.isExternal { vaultUnreachable = true }
            return
        }
        if store.isExternal {
            vaultUnreachable = true
            return
        }
        errorMessage = UserMessage.textUnlessCancelled(for: error, context: .unlock)
    }

    /// Emit the "Now using X" status once, after a vault the user switched to has
    /// successfully unlocked.
    private func emitSwitchStatusIfPending() {
        guard let m = pendingSwitchMessage else { return }
        pendingSwitchMessage = nil
        present(.info(m))
    }

    // MARK: Off the main actor

    private nonisolated static func findSilentOpen(_ envelope: Envelope, keyring: SEKeyring,
                                                   appKeys: any AppKeyStoring, argon2: any Argon2idProvider,
                                                   reason: String, flow: KeyFlowContext) async -> SilentOpen {
        do {
            return try await flow.run { context in
                if keyring.isAvailable && envelope.hasSecureEnclaveWrap,
                   let found = enclaveOpen(envelope, keyring: keyring, context: context) {
                    return found
                }
                return appKeyOpen(envelope, appKeys: appKeys, argon2: argon2, reason: reason, context: context)
            }
        } catch {
            return .failed(error)
        }
    }

    /// Nil when no Secure Enclave wrap in the vault is this Mac's.
    private nonisolated static func enclaveOpen(_ envelope: Envelope, keyring: SEKeyring,
                                                context: LAContext) -> SilentOpen? {
        let unwrap: SEUnwrap
        do {
            unwrap = try keyring.unwrap(envelope, context: context)
        } catch {
            if case SEKeyError.noWrap = error { return nil }
            return isRetryable(error) ? .failed(error) : .keyUnusable
        }
        let accounts: [Account]
        do {
            accounts = try envelope.open(dek: unwrap.dek)
        } catch {
            return .damaged(error)
        }
        switch unwrap {
        case .current(let dek, _, let isPending, let requiresBiometrics, _):
            return .enclave(dek: dek, accounts: accounts, isLegacy: false, isRotationPending: isPending,
                            requiresBiometrics: requiresBiometrics)
        case .legacy(let dek, _):
            return .enclave(dek: dek, accounts: accounts, isLegacy: true, isRotationPending: false,
                            requiresBiometrics: nil)
        }
    }

    private nonisolated static func appKeyOpen(_ envelope: Envelope, appKeys: any AppKeyStoring,
                                               argon2: any Argon2idProvider, reason: String,
                                               context: LAContext) -> SilentOpen {
        guard envelope.hasPassphraseWrap, appKeys.exists else { return .noKeyHere }
        let key: Data
        do {
            key = try appKeys.read(reason: reason, context: context)
        } catch {
            if case AppKey.AppKeyError.missing = error { return .noKeyHere }
            return .failed(error)
        }
        let recovered: (dek: Data, salt: String)
        do {
            recovered = try envelope.recoverDEKAndSalt(passphrase: key.base64EncodedString(), argon2: argon2)
        } catch {
            if case VaultError.wrongPassphrase = error { return .noKeyHere }
            return .failed(error)
        }
        do {
            return .appKey(key: key, dek: recovered.dek, salt: recovered.salt,
                           accounts: try envelope.open(dek: recovered.dek))
        } catch {
            return .damaged(error)
        }
    }

    /// A LocalAuthentication or Keychain failure, or a cancel: this attempt
    /// failed and a later one can succeed, so it never counts as a dead key.
    private nonisolated static func isRetryable(_ error: any Error) -> Bool {
        if error is LAError || error is KeyItemError { return true }
        if (error as NSError).domain == LAErrorDomain { return true }
        return UserMessage.isUserCancel(error)
    }

    private nonisolated static func openPayload(_ envelope: Envelope, passphrase: String,
                                                argon2: any Argon2idProvider) async throws -> (dek: Data, accounts: [Account]) {
        let dek = try envelope.recoverDEK(passphrase: passphrase, argon2: argon2)
        return (dek, try envelope.open(dek: dek))
    }

    private nonisolated static func makeAppKeyVault(appKeys: any AppKeyStoring, argon2: any Argon2idProvider)
        async throws -> (key: Data, salt: String, commit: VaultCommit) {
        let key = try appKeys.create(requireBiometrics: false)
        do {
            let passphrase = key.base64EncodedString()
            let envelope = try Envelope.create(accounts: [], passphrase: passphrase, argon2: argon2)
            let recovered = try envelope.recoverDEKAndSalt(passphrase: passphrase, argon2: argon2)
            return (key, recovered.salt, VaultCommit(envelope: envelope, accounts: [], dek: recovered.dek,
                                                     backupPolicy: .keep))
        } catch {
            appKeys.delete()
            throw error
        }
    }

    private nonisolated static func prepareAppKeyWrap(_ envelope: Envelope, dek: Data, appKeys: any AppKeyStoring,
                                                      argon2: any Argon2idProvider) async throws -> AppKeyPreparation {
        var existing: Data?
        if appKeys.exists {
            do {
                existing = try appKeys.read(reason: unlockReason, context: nil)
            } catch {
                guard case AppKey.AppKeyError.missing = error else { throw error }
            }
        }
        if let key = existing {
            let passphrase = key.base64EncodedString()
            do {
                let recovered = try envelope.recoverDEKAndSalt(passphrase: passphrase, argon2: argon2)
                if recovered.dek == dek { return .present(key: key, salt: recovered.salt) }
            } catch {
                guard case VaultError.wrongPassphrase = error else { throw error }
            }
            return .add(key: key, wrap: try makePassphraseWrap(envelope, dek: dek, passphrase: passphrase, argon2: argon2),
                        created: false)
        }
        let key = try appKeys.create(requireBiometrics: false)
        do {
            let wrap = try makePassphraseWrap(envelope, dek: dek, passphrase: key.base64EncodedString(), argon2: argon2)
            return .add(key: key, wrap: wrap, created: true)
        } catch {
            appKeys.delete()
            throw error
        }
    }

    /// A passphrase wrap of `dek`, made against `envelope` so its limits apply.
    nonisolated static func makePassphraseWrap(_ envelope: Envelope, dek: Data, passphrase: String,
                                               argon2: any Argon2idProvider) throws -> VaultWrap {
        var candidate = envelope
        try candidate.addPassphraseWrap(dek: dek, passphrase: passphrase, argon2: argon2)
        guard let wrap = candidate.wraps.last else { throw EnvelopeError.noWraps }
        return wrap
    }

    private nonisolated static func isMissing(_ transaction: any VaultTransaction) async -> Bool {
        do {
            _ = try await transaction.read()
            return false
        } catch {
            if case VaultWriteError.missingFile = error { return true }
            return false
        }
    }
}
