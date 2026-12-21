import AppKit
import Foundation
import TesseraCore
import UniformTypeIdentifiers

extension AppModel {
    /// The vault file to merge with, from an open panel that shows hidden files.
    func chooseMergeFile() -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        panel.allowedContentTypes = [.json]
        panel.prompt = "Choose"
        panel.message = "Choose a Tessera vault file to merge with."
        return panel.runModal() == .OK ? panel.url : nil
    }

    /// Reads `url` and opens it with the held key when it shares this vault's
    /// key; otherwise asks for its passphrase. The open vault's own file is refused.
    func prepareMergeSource(_ url: URL) async -> MergeOpening {
        guard !isLocked, let dek else { return .failed(Self.mergeClosedText) }
        let vaultURL = store.vaultURL
        let read = await Task.detached(priority: .userInitiated) { Self.readMergeFile(url, vaultURL: vaultURL) }.value
        guard !isLocked else { return .failed(Self.mergeClosedText) }
        switch read {
        case .failure(let failure):
            return .failed(failure.text)
        case .success(let envelope):
            let candidate = MergeCandidate(url: url, envelope: envelope)
            if (try? envelope.open(dek: dek)) != nil { return .opened(MergeSource(candidate: candidate, dek: dek)) }
            guard envelope.hasPassphraseWrap else { return .failed(UserMessage.text(for: MergeError.noPassphraseWrap)) }
            return .needsPassphrase(candidate)
        }
    }

    /// Opens the chosen file with its passphrase.
    func unlockMergeSource(_ candidate: MergeCandidate, passphrase: String) async -> MergeOpening {
        guard !isLocked else { return .failed(Self.mergeClosedText) }
        let argon2 = argon2
        let opened = await Task.detached(priority: .userInitiated) {
            Self.recoverMergeKey(candidate, passphrase: passphrase, argon2: argon2)
        }.value
        guard !isLocked else { return .failed(Self.mergeClosedText) }
        switch opened {
        case .success(let dek): return .opened(MergeSource(candidate: candidate, dek: dek))
        case .failure(let failure): return .failed(failure.text)
        }
    }

    /// Merges in `direction`: this vault first, then the other file, whose
    /// half takes this vault as it was before the merge. Writing the other
    /// file asks for the Mac's owner first.
    func mergeVault(with source: MergeSource, direction: MergeDirection) async -> MergeRunResult {
        guard !isLocked, dek != nil else { return .failed(Self.mergeClosedText, partial: MergeReport()) }
        if direction.writesHere, blocksAccountChanges {
            return .failed(UserMessage.unknownTypeBlocksChanges, partial: MergeReport())
        }
        if direction.writesThere, let there = try? source.candidate.envelope.open(dek: source.dek),
           UnknownTypeGuard.blocksChanges(there) {
            return .failed(UserMessage.unknownTypeInOtherVault, partial: MergeReport())
        }
        if direction.writesThere {
            switch await confirmOwner(to: .twoWayMerge) {
            case .passed: break
            case .cancelled: return .cancelled
            case .failed(let text): return .failed(text, partial: MergeReport())
            }
        }
        let generation = lockGeneration
        return await runInWriteOrder { await self.runMerge(source, direction: direction, generation: generation) }
    }

    private func runMerge(_ source: MergeSource, direction: MergeDirection, generation: UInt64) async -> MergeRunResult {
        var report = MergeReport()
        guard !isLocked, lockSignal.isCurrent(generation), let dek else {
            return .failed(Self.mergeClosedText, partial: report)
        }
        let sourceTransaction = dependencies.makeTransaction(VaultLocation(fileURL: source.url, access: .fileOnly))
        let localTransaction = makeVaultTransaction()
        let there: (snapshot: VaultSnapshot, accounts: [Account])
        do {
            there = try await Self.opened(sourceTransaction, dek: source.dek)
        } catch {
            return .failed(Self.sourceFailureText(error, url: source.url), partial: report)
        }
        let incoming = there.accounts
        guard !isLocked, lockSignal.isCurrent(generation) else { return .failed(Self.mergeClosedText, partial: report) }

        if direction.writesThere {
            var local: [Account]
            do {
                local = try await Self.openedAccounts(localTransaction, dek: dek)
            } catch {
                return .failed(localFailureText(error, generation: generation), partial: report)
            }
            Handles.assign(&local)
            let envelope = there.snapshot.envelope, sourceDEK = source.dek, url = source.url, pushed = local
            let checked = await Task.detached(priority: .userInitiated) {
                Result { try Self.checkMergedSize(envelope, accounts: incoming, dek: sourceDEK, pushing: pushed, at: url) }
            }.value
            if case .failure(let error) = checked {
                return .failed(Self.sourceFailureText(error, url: source.url), partial: report)
            }
            guard !isLocked, lockSignal.isCurrent(generation) else {
                return .failed(Self.mergeClosedText, partial: report)
            }
        }

        var localBefore: [Account]
        if direction.writesHere {
            let record = MergeRecord()
            do {
                let committed = try await localTransaction.commit(heldDEK: dek) { fresh in
                    var local = fresh.accounts
                    Handles.assign(&local)
                    let merged = try MergeStep.apply(destination: local, incoming: incoming)
                    record.set(before: local, counts: merged.counts)
                    guard merged.counts.changed else { throw MergeUnchanged() }
                    return VaultCommit(envelope: try fresh.snapshot.envelope.reseal(accounts: merged.accounts, dek: dek),
                                       accounts: merged.accounts, dek: dek, backupPolicy: .copyCurrent)
                }
                guard !isLocked, lockSignal.isCurrent(generation) else {
                    return .failed(Self.mergeClosedText, partial: report)
                }
                adopt(committed)
            } catch is MergeUnchanged {
            } catch {
                return .failed(localFailureText(error, generation: generation), partial: report)
            }
            guard let counts = record.counts, let before = record.before else {
                return .failed(Self.mergeClosedText, partial: report)
            }
            report.here = MergeSideReport(counts)
            localBefore = before
        } else {
            do {
                localBefore = try await Self.openedAccounts(localTransaction, dek: dek)
                Handles.assign(&localBefore)
            } catch {
                return .failed(localFailureText(error, generation: generation), partial: report)
            }
        }

        guard direction.writesThere else { return .merged(report) }
        guard !isLocked, lockSignal.isCurrent(generation) else { return .failed(Self.mergeClosedText, partial: report) }
        let pushed = localBefore
        let sourceDEK = source.dek
        let record = MergeRecord()
        do {
            _ = try await sourceTransaction.commit(heldDEK: sourceDEK) { fresh in
                let merged = try MergeStep.apply(destination: fresh.accounts, incoming: pushed)
                record.set(before: fresh.accounts, counts: merged.counts)
                guard merged.counts.changed else { throw MergeUnchanged() }
                return VaultCommit(envelope: try fresh.snapshot.envelope.reseal(accounts: merged.accounts, dek: sourceDEK),
                                   accounts: merged.accounts, dek: sourceDEK, backupPolicy: .keep)
            }
        } catch is MergeUnchanged {
        } catch {
            return .failed(Self.sourceFailureText(error, url: source.url), partial: report)
        }
        guard let counts = record.counts else { return .failed(Self.mergeClosedText, partial: report) }
        report.there = MergeSideReport(counts)
        return .merged(report)
    }

    nonisolated static func readMergeFile(_ url: URL, vaultURL: URL) -> Result<Envelope, MergeReadFailure> {
        if MergeFiles.isSameFile(url, vaultURL) { return .failure(.merge(.sameFile)) }
        let data: Data
        do {
            data = try InputFile.read(url, limit: .fileBytes)
        } catch let limit as InputLimitError {
            return .failure(.limit(limit))
        } catch {
            return .failure(.merge(.unreadable(url)))
        }
        guard let envelope = try? Envelope.decode(data) else {
            return .failure(.merge(Envelope.isNewerFormat(data) ? .newerFormat(url) : .unreadable(url)))
        }
        return .success(envelope)
    }

    nonisolated static func recoverMergeKey(_ candidate: MergeCandidate, passphrase: String,
                                            argon2: any Argon2idProvider) -> Result<Data, MergeReadFailure> {
        do {
            let dek = try candidate.envelope.recoverDEK(passphrase: passphrase, argon2: argon2)
            _ = try candidate.envelope.open(dek: dek)
            return .success(dek)
        } catch let error as VaultError {
            if case .wrongPassphrase = error { return .failure(.merge(.wrongPassphrase)) }
            return .failure(.merge(.unreadable(candidate.url)))
        } catch {
            return .failure(.merge(.unreadable(candidate.url)))
        }
    }

    private static func openedAccounts(_ transaction: any VaultTransaction, dek: Data) async throws -> [Account] {
        try await opened(transaction, dek: dek).accounts
    }

    private static func opened(_ transaction: any VaultTransaction,
                               dek: Data) async throws -> (snapshot: VaultSnapshot, accounts: [Account]) {
        let snapshot = try await transaction.read()
        do {
            return (snapshot, try snapshot.envelope.open(dek: dek))
        } catch VaultError.wrongPassphrase {
            throw VaultWriteError.keyChanged
        }
    }

    /// Refuses a merge before either file is written when the other file,
    /// holding `accounts`, would be over the size limit with `pushed` merged in.
    nonisolated private static func checkMergedSize(_ envelope: Envelope, accounts: [Account], dek: Data,
                                                    pushing pushed: [Account], at url: URL) throws {
        let merged = try MergeStep.apply(destination: accounts, incoming: pushed)
        guard merged.counts.changed else { return }
        try DurableFile.checkVaultSize(try envelope.reseal(accounts: merged.accounts, dek: dek).encoded(), at: url)
    }

    private func localFailureText(_ error: any Error, generation: UInt64) -> String {
        if error is CancellationError || !lockSignal.isCurrent(generation) { return Self.mergeClosedText }
        if (error as? VaultWriteError) == .keyChanged { lock(reason: .keyChanged) }
        return UserMessage.textUnlessCancelled(for: error, context: .save) ?? Self.mergeClosedText
    }

    private static func sourceFailureText(_ error: any Error, url: URL) -> String {
        switch error as? VaultWriteError {
        case .keyChanged?, .concurrentChange?:
            return UserMessage.text(for: MergeError.sourceChanged)
        case .missingFile?, .unparseable?:
            return UserMessage.text(for: MergeError.unreadable(url))
        case .newerFormat?:
            return UserMessage.text(for: MergeError.newerFormat(url))
        default:
            if UserMessage.isInvalidTypeError(error) { return UserMessage.unknownTypeInOtherVault }
            return UserMessage.text(for: error, context: .save, url: url)
        }
    }

    private static var mergeClosedText: String {
        UserMessage.text(for: VaultEditError.vaultClosed, context: .save)
    }
}

/// Why a chosen file can't be merged, carried out of the task that read it.
enum MergeReadFailure: Error, Equatable {
    case merge(MergeError)
    case limit(InputLimitError)

    var text: String {
        switch self {
        case .merge(let e): return UserMessage.text(for: e)
        case .limit(let e): return UserMessage.text(for: e)
        }
    }
}
