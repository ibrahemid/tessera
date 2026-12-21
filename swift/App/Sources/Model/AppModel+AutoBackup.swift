import Foundation
import TesseraCore

struct AutomaticBackupSummary: Equatable, Sendable {
    let folderPath: String?
    let isFolderReachable: Bool
    let newestFileName: String?
}

struct BackupJobRequest: Sendable {
    enum Pass: Sendable {
        case commit(Envelope, appKeyWrapSalt: String?, isOwnRotation: Bool)
        case reconcile(mayWrite: Bool)
    }

    let context: BackupContext
    let epoch: Int
    let folder: BackupFolder
    let folderPath: String?
    let at: Date
    let pass: Pass
}

private struct BackupSalt {
    let isKnown: Bool
    let value: String?
}

extension AppModel {
    func makeBackupContext() -> BackupContext {
        BackupContext(vaultKey: store.vaultKey, vault: store.location.fileURL, appKeyWrapSalt: appKeyWrapSalt)
    }

    var hasPendingBackups: Bool { backupEvents.pendingCount > 0 || persistence.queuedBackups > 0 }

    func settlePendingBackups() async {
        while true {
            await backupEvents.waitUntilHandled()
            guard let tail = persistence.backupTail else {
                if backupEvents.pendingCount == 0 { return }
                continue
            }
            await tail.value
            if persistence.backupTail == tail, backupEvents.pendingCount == 0 { return }
        }
    }

    func handleBackupEvent(_ context: BackupContext, _ event: AutoBackupEvent) {
        guard !isDemo else { return }
        let settings = backupSettings
        let key = context.vaultKey
        let epoch = settings.epoch(forVault: key)
        switch event {
        case .reconcile:
            enqueueBackup(context, epoch: epoch, pass: .reconcile(mayWrite: true))
        case .rebaseline:
            guard var record = settings.wrapRecord(forVault: key) else { return }
            record.rebaseline(current: [])
            settings.saveWrapRecord(record, forVault: key, epoch: epoch)
        case .replace(let committed):
            let salt = knownSalt(committed, context)
            let current = committed.envelope.passphraseWrapFingerprints(excludingSalt: salt)
            var record = settings.wrapRecord(forVault: key) ?? BackupWrapRecord()
            record.rebaseline(current: current)
            record.observe(current: current)
            settings.saveWrapRecord(record, forVault: key, epoch: epoch)
            enqueueBackup(context, epoch: epoch,
                          pass: .commit(committed.envelope, appKeyWrapSalt: committed.appKeyWrapSalt
                                            ?? context.appKeyWrapSalt, isOwnRotation: false))
        case .commit(let committed, let prior, let removed, let rotationTest):
            let salt = knownSalt(committed, context)
            let current = committed.envelope.passphraseWrapFingerprints(excludingSalt: salt)
            var record = settings.wrapRecord(forVault: key) ?? BackupWrapRecord()
            record.observe(current: prior)
            if committed.isRotation {
                if let result = rotationTest ?? (record.rotationKeyTestWraps.isEmpty ? nil : .unreadable) {
                    record.keyTested(result)
                }
                record.retire(removed: removed, current: current)
            } else if !removed.isEmpty {
                record.supersede(removed: removed, current: current)
            }
            record.observe(current: current)
            settings.saveWrapRecord(record, forVault: key, epoch: epoch)
            enqueueBackup(context, epoch: epoch,
                          pass: .commit(committed.envelope, appKeyWrapSalt: committed.appKeyWrapSalt
                                            ?? context.appKeyWrapSalt, isOwnRotation: committed.isRotation))
        }
    }

    func scheduleBackupReconcile() {
        guard !isDemo else { return }
        let context = makeBackupContext()
        enqueueBackup(context, epoch: backupSettings.epoch(forVault: context.vaultKey),
                      pass: .reconcile(mayWrite: true))
    }

    func backupLockChanged(wasLocked: Bool) {
        guard !isDemo else { return }
        backupSettings.sync()
        if wasLocked, !isLocked { scheduleBackupReconcile() }
    }

    @discardableResult
    func chooseBackupFolder(_ url: URL) -> Bool {
        guard backupSettings.chooseFolder(url) else { return false }
        scheduleBackupReconcile()
        return true
    }

    func deleteOldKeyBackups() {
        guard !isDemo else { return }
        let settings = backupSettings
        let key = settings.boundKey
        let epoch = settings.epoch(forVault: key)
        guard var record = settings.wrapRecord(forVault: key) else { return }
        record.deleteUndecided()
        settings.saveWrapRecord(record, forVault: key, epoch: epoch)
        guard key == store.vaultKey else { return }
        enqueueBackup(makeBackupContext(), epoch: epoch, pass: .reconcile(mayWrite: false))
    }

    func keepOldKeyBackups() {
        guard !isDemo else { return }
        let settings = backupSettings
        let key = settings.boundKey
        guard var record = settings.wrapRecord(forVault: key) else { return }
        record.keepUndecided()
        settings.saveWrapRecord(record, forVault: key, epoch: settings.epoch(forVault: key))
    }

    func testBeforeRotation(_ context: BackupContext, prior: [String], oldDEK: Data) async -> KeyTestResult? {
        guard !isDemo else { return nil }
        let settings = backupSettings
        guard var record = settings.wrapRecord(forVault: context.vaultKey) else { return nil }
        record.observe(current: prior)
        let wraps = record.rotationKeyTestWraps
        guard !wraps.isEmpty else { return nil }
        var folder = settings.folder(forVault: context.vaultKey)
        if folder == .unavailable { folder = settings.refresh(forVault: context.vaultKey) }
        guard case .available(let url) = folder else { return .unreadable }
        let writer = dependencies.backupWriter
        let vault = context.vault
        return await Task.detached {
            switch writer.keyTestCandidate(folder: url, vault: vault, wraps: wraps) {
            case .unlisted: return KeyTestResult.unreadable
            case .none: return .noFile
            case .file(let envelope): return envelope.payloadOpens(with: oldDEK) ? .opens : .differs
            }
        }.value
    }

    func automaticBackupSummary(forVaultAt key: String) async -> AutomaticBackupSummary {
        let settings = backupSettings
        var folder = settings.folder(forVault: key)
        if folder == .unavailable { folder = settings.refresh(forVault: key) }
        let path = settings.folderPath(forVault: key)
        guard case .available(let url) = folder else {
            return AutomaticBackupSummary(folderPath: folder == .none ? nil : path, isFolderReachable: false,
                                          newestFileName: nil)
        }
        let record = settings.wrapRecord(forVault: key) ?? BackupWrapRecord()
        var wraps = record.backedUp + record.superseded
        var vault = URL(fileURLWithPath: key, isDirectory: false)
        if key == store.vaultKey {
            vault = store.location.fileURL
            if let envelope {
                wraps += envelope.passphraseWrapFingerprints(excludingSalt: appKeyWrapSalt)
            } else if let snapshot = try? await dependencies.makeTransaction(store.location).read() {
                wraps += snapshot.envelope.passphraseWrapFingerprints()
            }
        }
        let writer = dependencies.backupWriter
        let search = wraps
        let found = await Task.detached { writer.newestFile(folder: url, vault: vault, wraps: search) }.value
        let shown = path ?? url.path
        switch found {
        case .unlisted:
            return AutomaticBackupSummary(folderPath: shown, isFolderReachable: false, newestFileName: nil)
        case .none:
            return AutomaticBackupSummary(folderPath: shown, isFolderReachable: true, newestFileName: nil)
        case .file(let name, _):
            return AutomaticBackupSummary(folderPath: shown, isFolderReachable: true, newestFileName: name)
        }
    }

    // MARK: Jobs

    private func knownSalt(_ committed: CommittedEnvelope, _ context: BackupContext) -> String? {
        if let salt = committed.appKeyWrapSalt ?? context.appKeyWrapSalt { return salt }
        return context.vaultKey == store.vaultKey && !isLocked ? appKeyWrapSalt : nil
    }

    private func enqueueBackup(_ context: BackupContext, epoch: Int, pass: BackupJobRequest.Pass) {
        let settings = backupSettings
        let key = context.vaultKey
        let folder = settings.folder(forVault: key)
        guard folder != .none else { return }
        let request = BackupJobRequest(context: context, epoch: epoch, folder: folder,
                                       folderPath: settings.folderPath(forVault: key), at: Date(), pass: pass)
        persistence.queuedBackups += 1
        let previous = persistence.backupTail
        persistence.backupTail = Task { @MainActor [weak self] in
            await previous?.value
            guard let self else { return }
            await self.runBackupJob(request)
            self.persistence.queuedBackups -= 1
        }
    }

    private func runBackupJob(_ job: BackupJobRequest) async {
        let settings = backupSettings
        let key = job.context.vaultKey
        let envelope: Envelope
        let salt: BackupSalt
        let isOwnRotation: Bool
        switch job.pass {
        case .commit(let committed, let carried, let isRotation):
            envelope = committed
            isOwnRotation = isRotation
            if let carried {
                salt = BackupSalt(isKnown: true, value: carried)
            } else {
                await settlePendingCommits()
                salt = resolvedSalt(for: key)
            }
        case .reconcile:
            isOwnRotation = false
            await settlePendingCommits()
            guard settings.epoch(forVault: key) == job.epoch, key == store.vaultKey,
                  let snapshot = try? await dependencies.makeTransaction(store.location).read() else { return }
            envelope = snapshot.envelope
            salt = resolvedSalt(for: key)
            let current = envelope.passphraseWrapFingerprints(excludingSalt: salt.value)
            var record = settings.wrapRecord(forVault: key) ?? BackupWrapRecord()
            record.observe(current: current)
            settings.saveWrapRecord(record, forVault: key, epoch: job.epoch)
        }
        guard settings.epoch(forVault: key) == job.epoch else { return }

        var folder = job.folder
        if folder == .unavailable { folder = settings.refresh(forVault: key) }
        guard case .available(let url) = folder else {
            if folder == .unavailable, settings.folderPath(forVault: key) == job.folderPath {
                recordBackupResult(.failure(.folderUnavailable), job: job, written: nil)
            }
            return
        }

        if !isOwnRotation { await runKeyTest(job, folder: url) }
        guard settings.epoch(forVault: key) == job.epoch else { return }

        let snapshot = settings.wrapRecord(forVault: key) ?? BackupWrapRecord()
        let writesDayFile: Bool
        switch job.pass {
        case .commit:
            writesDayFile = salt.isKnown
        case .reconcile(let mayWrite):
            writesDayFile = mayWrite && salt.isKnown
                && ((try? envelope.digest).map(snapshot.needsBackup(digest:)) ?? true)
        }
        let writer = dependencies.backupWriter
        var target = url
        var request = AutoBackupJob(vaultKey: key, epoch: job.epoch, vault: job.context.vault, folder: url,
                                    envelope: envelope, writesDayFile: writesDayFile, stripSalt: salt.value,
                                    record: snapshot, at: job.at)
        var pass = await Self.writeBackup(request, with: writer)
        if pass.failures == [.folderUnavailable], settings.epoch(forVault: key) == job.epoch,
           case .available(let moved) = settings.refresh(forVault: key) {
            target = moved
            request = AutoBackupJob(vaultKey: key, epoch: job.epoch, vault: job.context.vault, folder: moved,
                                    envelope: envelope, writesDayFile: writesDayFile, stripSalt: salt.value,
                                    record: snapshot, at: job.at)
            pass = await Self.writeBackup(request, with: writer)
        }
        guard settings.epoch(forVault: key) == job.epoch, isConfiguredFolder(target, forVault: key) else { return }

        if var fresh = settings.wrapRecord(forVault: key) {
            if pass.written != nil, fresh == snapshot {
                fresh.backed(written: pass.writtenFingerprints, digest: pass.vaultDigest)
            }
            if let covered = pass.cleanupCovered { fresh.cleaned(covering: covered) }
            if let count = pass.undecidedFiles, fresh.undecided == snapshot.undecided {
                fresh.counted(undecidedFiles: count)
            }
            let reports = fresh.needsReport && key == settings.boundKey && !isLocked
            if reports { fresh.markReported() }
            settings.saveWrapRecord(fresh, forVault: key, epoch: job.epoch)
            let deleted = pass.cleaned.count + pass.removedRetired.count
            if isOwnRotation, deleted > 0, key == settings.boundKey {
                let shown = UserMessage.backupFolderName(settings.folderPath(forVault: key) ?? target.path)
                present(.info(UserMessage.oldKeyBackupsDeleted(deleted, folder: shown)), source: .background)
            }
            if let failure = pass.failures.first {
                recordBackupResult(.failure(failure), job: job, written: pass.written)
            } else if let written = pass.written {
                recordBackupResult(.success(written), job: job, written: written)
            }
            if reports {
                let shown = UserMessage.backupFolderName(settings.folderPath(forVault: key) ?? target.path)
                present(.failure(UserMessage.undecidedBackupsNotice(fresh.undecidedFiles, folder: shown)),
                        source: .background)
            }
        } else if let failure = pass.failures.first {
            recordBackupResult(.failure(failure), job: job, written: pass.written)
        } else if let written = pass.written {
            recordBackupResult(.success(written), job: job, written: written)
        }
    }

    private func runKeyTest(_ job: BackupJobRequest, folder: URL) async {
        let settings = backupSettings
        let key = job.context.vaultKey
        guard canTestKey(key), let record = settings.wrapRecord(forVault: key), !record.keyTestWraps.isEmpty else {
            return
        }
        let wraps = record.keyTestWraps
        let writer = dependencies.backupWriter
        let vault = job.context.vault
        let candidate = await Task.detached {
            writer.keyTestCandidate(folder: folder, vault: vault, wraps: wraps)
        }.value
        let result: KeyTestResult
        switch candidate {
        case .unlisted:
            return
        case .none:
            result = .noFile
        case .file(let file):
            guard canTestKey(key), let held = dek else { return }
            let opens = await Task.detached { file.payloadOpens(with: held) }.value
            result = opens ? .opens : .differs
        }
        guard settings.epoch(forVault: key) == job.epoch, var fresh = settings.wrapRecord(forVault: key),
              Set(fresh.keyTestWraps) == Set(wraps) else { return }
        fresh.keyTested(result)
        settings.saveWrapRecord(fresh, forVault: key, epoch: job.epoch)
    }

    private func canTestKey(_ key: String) -> Bool {
        !isLocked && backupSettings.boundKey == key && store.vaultKey == key
    }

    private func resolvedSalt(for key: String) -> BackupSalt {
        if key == store.vaultKey, !isLocked { return BackupSalt(isKnown: true, value: appKeyWrapSalt) }
        if dependencies.keyring.isAvailable { return BackupSalt(isKnown: true, value: nil) }
        return BackupSalt(isKnown: false, value: nil)
    }

    private func isConfiguredFolder(_ url: URL, forVault key: String) -> Bool {
        let settings = backupSettings
        switch settings.folder(forVault: key) {
        case .available(let configured):
            return configured.standardizedFileURL.path == url.standardizedFileURL.path
        case .unavailable:
            return settings.folderPath(forVault: key) == url.path
        case .none:
            return false
        }
    }

    private func recordBackupResult(_ outcome: Result<BackupResult, AutoBackupError>, job: BackupJobRequest,
                                    written: BackupResult?) {
        let settings = backupSettings
        let key = job.context.vaultKey
        let isBound = key == settings.boundKey
        let previous = isBound ? settings.lastResult : nil
        let folder = UserMessage.backupFolderName(settings.folderPath(forVault: key) ?? job.folderPath)
        var result = BackupSettings.result(of: outcome, at: job.at, folder: folder)
        if let written, written.notDurable { result.notDurable = true }
        settings.recordResult(result, forVault: key, epoch: job.epoch)
        guard isBound, settings.lastResult == result, BackupStatus.isFirstFailure(result, after: previous),
              case .failure(let error) = outcome else { return }
        present(.failure(UserMessage.text(for: error, folder: folder)), source: .background)
    }

    private nonisolated static func writeBackup(_ job: AutoBackupJob,
                                                with writer: AutoBackupWriter) async -> AutoBackupOutcome {
        await Task.detached { writer.write(job) }.value
    }
}
