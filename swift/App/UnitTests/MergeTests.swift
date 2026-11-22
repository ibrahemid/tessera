import Darwin
import LocalAuthentication
import os
import XCTest
import TesseraCore
@testable import Tessera

final class MergeVectorTests: XCTestCase {
    func testEachSideMatchesTheVectors() throws {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "testvectors", withExtension: "json"))
        let root = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let cases = try XCTUnwrap((root["merge"] as? [String: Any])?["cases"] as? [[String: Any]])
        XCTAssertEqual(cases.count, 14)
        for vector in cases {
            let name = try XCTUnwrap(vector["name"] as? String)
            let localIn = Data(try XCTUnwrap(vector["local"] as? String, name).utf8)
            let sourceIn = Data(try XCTUnwrap(vector["source"] as? String, name).utf8)
            var local = try CanonicalJSON.decode(localIn)
            Handles.assign(&local)
            let source = try CanonicalJSON.decode(sourceIn)
            try check("local", try MergeStep.apply(destination: local, incoming: source), input: localIn, vector, name)
            try check("source", try MergeStep.apply(destination: source, incoming: local), input: sourceIn, vector, name)
        }
    }

    private func check(_ side: String, _ merged: (accounts: [Account], counts: Merge.Counts), input: Data,
                       _ vector: [String: Any], _ name: String) throws {
        let label = "\(name) \(side)"
        let counts = try XCTUnwrap(vector["\(side)_counts"] as? [String: Int], label)
        let want = MergeSideReport(added: counts["added"] ?? -1, updated: counts["updated"] ?? -1,
                                   trashed: counts["trashed"] ?? -1, unchanged: counts["unchanged"] ?? -1,
                                   duplicate: counts["duplicate"] ?? -1, invalid: counts["invalid"] ?? -1)
        XCTAssertEqual(MergeSideReport(merged.counts), want, label)
        XCTAssertEqual(merged.counts.changed, try XCTUnwrap(vector["\(side)_written"] as? Bool, label), label)
        let after = merged.counts.changed ? CanonicalJSON.encode(merged.accounts) : input
        XCTAssertEqual(String(decoding: after, as: UTF8.self), vector["\(side)_after"] as? String, label)
    }
}

@MainActor
final class MergeReportTests: XCTestCase {
    func testThePhraseListsTheNonZeroCounts() {
        XCTAssertEqual(MergeSideReport(added: 2, trashed: 1, duplicate: 3).phrase,
                       "2 added, 1 moved to the Trash, 3 already present")
        XCTAssertEqual(MergeSideReport(updated: 1, unchanged: 4, invalid: 1).phrase, "1 updated, 4 unchanged, 1 invalid")
        XCTAssertEqual(MergeSideReport().phrase, "")
        XCTAssertEqual(MergeVaultView.phrase(MergeSideReport()), "no accounts to merge")
    }

    func testEachDirectionWritesItsSides() {
        XCTAssertEqual(MergeDirection.allCases.map(\.writesHere), [true, false, true])
        XCTAssertEqual(MergeDirection.allCases.map(\.writesThere), [false, true, true])
    }

    func testOnlyAVersion1FileIsFlagged() throws {
        var (envelope, _) = try VaultFiles.makeEnvelope()
        let url = URL(fileURLWithPath: "/tmp/other.json")
        envelope.version = 1
        XCTAssertTrue(MergeCandidate(url: url, envelope: envelope).isVersion1)
        envelope.version = 2
        XCTAssertFalse(MergeCandidate(url: url, envelope: envelope).isVersion1)
    }

    func testOnlyTheLastTransformRunIsKept() {
        let record = MergeRecord()
        record.set(before: [VaultFixture.account("a")], counts: Merge.Counts(added: 1))
        record.set(before: [VaultFixture.account("b")], counts: Merge.Counts(updated: 1))
        XCTAssertEqual(record.before.map(VaultFixture.ids), ["b"])
        XCTAssertEqual(record.counts, Merge.Counts(updated: 1))
    }
}

/// Successful commits, by side, in the order they finished.
final class CommitLog: Sendable {
    private let state = OSAllocatedUnfairLock<[String]>(initialState: [])

    func append(_ side: String) { state.withLock { $0.append(side) } }
    func removeAll() { state.withLock { $0.removeAll() } }
    var sides: [String] { state.withLock { $0 } }
}

struct LoggedTransaction: VaultTransaction {
    let base: any VaultTransaction
    let side: String
    let log: CommitLog
    var beforeCommit: @Sendable () -> Void = {}

    var location: VaultLocation { base.location }

    func read() async throws -> VaultSnapshot { try await base.read() }

    func commit(heldDEK: Data,
                _ transform: @escaping @Sendable (OpenedVault) throws -> VaultCommit) async throws -> CommittedVault {
        beforeCommit()
        let committed = try await base.commit(heldDEK: heldDEK, transform)
        log.append(side)
        return committed
    }

    func create(_ commit: VaultCommit) async throws -> CommittedVault { try await base.create(commit) }

    func restore(verbatim bytes: Data, ifStill committed: Data) async throws -> RestoreOutcome {
        try await base.restore(verbatim: bytes, ifStill: committed)
    }

    func removeCreated(ifStill committed: Data) async throws -> RestoreOutcome {
        try await base.removeCreated(ifStill: committed)
    }

    func readBackup() async throws -> VaultSnapshot? { try await base.readBackup() }

    func deleteBackup() async throws { try await base.deleteBackup() }
}

@MainActor
final class MergeModelTests: XCTestCase {
    @MainActor
    private struct Setup {
        let rig: ModelRig
        let model: AppModel
        let sourceURL: URL
        let log: CommitLog

        var dek: Data { model.dek ?? Data() }

        /// Writes the other file as a copy of this vault holding `accounts`.
        @discardableResult
        func writeSource(_ accounts: [Account]) throws -> Data {
            let bytes = try rig.fileEnvelope().reseal(accounts: accounts, dek: dek).encoded()
            try rig.writeBytes(bytes, to: sourceURL)
            return bytes
        }

        func sourceAccounts(dek key: Data? = nil) throws -> [Account] {
            try Envelope.decode(Data(contentsOf: sourceURL)).open(dek: key ?? dek)
        }

        func sealedUnchecked(_ accounts: [Account]) throws -> Data {
            var envelope = try rig.fileEnvelope()
            let nonce = Data((0..<XChaCha.nonceSize).map { _ in UInt8.random(in: .min ... .max) })
            let ct = try XChaCha.seal(CanonicalJSON.encode(accounts), key: dek, nonce: nonce)
            envelope.payload = VaultBox(nonce: nonce.base64EncodedString(), ct: ct.base64EncodedString())
            return try envelope.encoded()
        }
    }

    private let github = VaultFixture.account("local-1", issuer: "GitHub", account: "me", updatedAt: 1_700_000_000)
    private let dropbox = VaultFixture.account("source-1", issuer: "Dropbox", account: "me", updatedAt: 1_700_000_000)

    private var closedText: String { UserMessage.text(for: VaultEditError.vaultClosed, context: .save) }

    private func makeSetup(local: [Account], sourceDisk: FakeVaultDisk? = nil,
                           beforeSourceCommit: @escaping @Sendable (URL) -> Void = { _ in }) async throws -> Setup {
        let rig = try makeModelRig()
        let sourceURL = rig.directory.appendingPathComponent("other-vault.json")
        let log = CommitLog()
        var dependencies = rig.dependencies
        let base = dependencies.makeTransaction
        dependencies.makeTransaction = { location in
            guard location.fileURL.path == sourceURL.path else {
                return LoggedTransaction(base: base(location), side: "local", log: log)
            }
            let inner: any VaultTransaction = sourceDisk.map { FakeVaultFile(location: location, disk: $0) } ?? base(location)
            return LoggedTransaction(base: inner, side: "source", log: log) { beforeSourceCommit(sourceURL) }
        }
        let model = AppModel(dependencies: dependencies)
        await model.open()
        await model.settlePendingCommits()
        XCTAssertFalse(model.isLocked)
        let seeded = local
        try model.stage { $0 = seeded }
        await model.settlePendingCommits()
        XCTAssertEqual(VaultFixture.ids(model.accounts), VaultFixture.ids(local))
        log.removeAll()
        return Setup(rig: rig, model: model, sourceURL: sourceURL, log: log)
    }

    private func opened(_ setup: Setup, file: StaticString = #filePath, line: UInt = #line) async throws -> MergeSource {
        switch await setup.model.prepareMergeSource(setup.sourceURL) {
        case .opened(let source): return source
        case .needsPassphrase: XCTFail("asked for a passphrase", file: file, line: line)
        case .failed(let text): XCTFail(text, file: file, line: line)
        }
        throw NotOpened()
    }

    private struct NotOpened: Error {}

    private func failure(_ opening: MergeOpening) -> String? {
        if case .failed(let text) = opening { return text }
        return nil
    }

    private func refusal(_ setup: Setup, _ url: URL) async -> String? {
        failure(await setup.model.prepareMergeSource(url))
    }

    func testTheHeldKeyOpensACopyOfThisVault() async throws {
        let setup = try await makeSetup(local: [github])
        try setup.writeSource([dropbox])
        let source = try await opened(setup)
        XCTAssertEqual(source.dek, setup.dek)
        XCTAssertEqual(source.url, setup.sourceURL)
    }

    func testBothWaysWritesThisVaultThenTheOtherFileFromThePreRunCopy() async throws {
        let setup = try await makeSetup(local: [github])
        try setup.writeSource([dropbox])
        let result = await setup.model.mergeVault(with: try await opened(setup), direction: .both)
        XCTAssertEqual(result, .merged(MergeReport(here: MergeSideReport(added: 1), there: MergeSideReport(added: 1))))
        XCTAssertEqual(setup.log.sides, ["local", "source"])
        XCTAssertEqual(VaultFixture.ids(setup.model.accounts).sorted(), ["local-1", "source-1"])
        XCTAssertEqual(VaultFixture.ids(try setup.sourceAccounts()).sorted(), ["local-1", "source-1"])
        XCTAssertEqual(VaultFixture.ids(try setup.rig.fileEnvelope().open(dek: setup.dek)).sorted(), ["local-1", "source-1"])
        XCTAssertFalse(VaultFiles.exists(VaultSidecar.backupURL(for: setup.sourceURL)))
    }

    func testIntoThisVaultLeavesTheOtherFileAlone() async throws {
        let setup = try await makeSetup(local: [github])
        let before = try setup.writeSource([dropbox])
        let result = await setup.model.mergeVault(with: try await opened(setup), direction: .intoThisVault)
        XCTAssertEqual(result, .merged(MergeReport(here: MergeSideReport(added: 1))))
        XCTAssertEqual(setup.log.sides, ["local"])
        XCTAssertEqual(try Data(contentsOf: setup.sourceURL), before)
    }

    func testIntoTheOtherFileLeavesThisVaultAlone() async throws {
        let setup = try await makeSetup(local: [github])
        try setup.writeSource([dropbox])
        let localBefore = try setup.rig.fileBytes()
        let result = await setup.model.mergeVault(with: try await opened(setup), direction: .intoOtherFile)
        XCTAssertEqual(result, .merged(MergeReport(there: MergeSideReport(added: 1))))
        XCTAssertEqual(setup.log.sides, ["source"])
        XCTAssertEqual(try setup.rig.fileBytes(), localBefore)
        XCTAssertEqual(VaultFixture.ids(setup.model.accounts), ["local-1"])
        XCTAssertEqual(VaultFixture.ids(try setup.sourceAccounts()).sorted(), ["local-1", "source-1"])
    }

    func testWritingTheOtherFileAsksTheOwnerFirst() async throws {
        for direction in [MergeDirection.both, .intoOtherFile] {
            let setup = try await makeSetup(local: [github])
            try setup.writeSource([dropbox])
            let before = setup.rig.authenticator.reasons.count
            let result = await setup.model.mergeVault(with: try await opened(setup), direction: direction)
            guard case .merged = result else { return XCTFail("\(direction): \(result)") }
            XCTAssertEqual(Array(setup.rig.authenticator.reasons.dropFirst(before)), [SecretRelease.twoWayMerge.reason])
        }
    }

    func testMergingIntoThisVaultDoesNotAskTheOwner() async throws {
        let setup = try await makeSetup(local: [github])
        try setup.writeSource([dropbox])
        let before = setup.rig.authenticator.reasons.count
        _ = await setup.model.mergeVault(with: try await opened(setup), direction: .intoThisVault)
        XCTAssertEqual(setup.rig.authenticator.reasons.count, before)
    }

    func testAFailedOrCancelledOwnerCheckWritesNeitherFile() async throws {
        let failed = UserMessage.text(for: LAError(.authenticationFailed), context: .export)
        let cases: [(LAError.Code, MergeRunResult)] = [(.authenticationFailed, .failed(failed, partial: MergeReport())),
                                                       (.userCancel, .cancelled)]
        for (code, expected) in cases {
            for direction in [MergeDirection.both, .intoOtherFile] {
                let setup = try await makeSetup(local: [github])
                let sourceBefore = try setup.writeSource([dropbox])
                let localBefore = try setup.rig.fileBytes()
                let source = try await opened(setup)
                setup.rig.authenticator.fail(with: code)
                let result = await setup.model.mergeVault(with: source, direction: direction)
                XCTAssertEqual(result, expected, "\(code) \(direction)")
                XCTAssertEqual(setup.log.sides, [])
                XCTAssertEqual(try Data(contentsOf: setup.sourceURL), sourceBefore)
                XCTAssertEqual(try setup.rig.fileBytes(), localBefore)
                XCTAssertEqual(VaultFixture.ids(setup.model.accounts), ["local-1"])
            }
        }
    }

    func testAMergeThatWritesThisVaultIsRefusedWhileItHoldsAnUnknownType() async throws {
        for direction in [MergeDirection.intoThisVault, .both] {
            let setup = try await makeSetup(local: [github])
            let sourceBefore = try setup.writeSource([dropbox])
            let source = try await opened(setup)
            setup.model.vaultAccounts.append(UnknownTypeFixture.unknown)
            let asked = setup.rig.authenticator.reasons.count
            let result = await setup.model.mergeVault(with: source, direction: direction)
            XCTAssertEqual(result, .failed(UserMessage.unknownTypeBlocksChanges, partial: MergeReport()), "\(direction)")
            XCTAssertEqual(setup.rig.authenticator.reasons.count, asked, "\(direction)")
            XCTAssertEqual(setup.log.sides, [], "\(direction)")
            XCTAssertEqual(try Data(contentsOf: setup.sourceURL), sourceBefore, "\(direction)")
        }
    }

    func testIntoTheOtherFileLeavesOutThisVaultsUnknownType() async throws {
        let setup = try await makeSetup(local: [github])
        try setup.rig.writeBytes(try setup.sealedUnchecked([github, UnknownTypeFixture.unknown]))
        setup.model.vaultAccounts.append(UnknownTypeFixture.unknown)
        try setup.writeSource([dropbox])
        let result = await setup.model.mergeVault(with: try await opened(setup), direction: .intoOtherFile)
        XCTAssertEqual(result, .merged(MergeReport(there: MergeSideReport(added: 1, invalid: 1))))
        XCTAssertEqual(VaultFixture.ids(try setup.sourceAccounts()).sorted(), ["local-1", "source-1"])
    }

    func testAMergeThatWritesAnOtherFileHoldingAnUnknownTypeIsRefusedBeforeTheOwnerCheck() async throws {
        for direction in [MergeDirection.intoOtherFile, .both] {
            let setup = try await makeSetup(local: [github])
            let sourceBefore = try setup.sealedUnchecked([dropbox, UnknownTypeFixture.unknown])
            try setup.rig.writeBytes(sourceBefore, to: setup.sourceURL)
            let localBefore = try setup.rig.fileBytes()
            let asked = setup.rig.authenticator.reasons.count
            let result = await setup.model.mergeVault(with: try await opened(setup), direction: direction)
            XCTAssertEqual(result, .failed(UserMessage.unknownTypeInOtherVault, partial: MergeReport()), "\(direction)")
            XCTAssertEqual(setup.rig.authenticator.reasons.count, asked, "\(direction)")
            XCTAssertEqual(setup.log.sides, [], "\(direction)")
            XCTAssertEqual(try Data(contentsOf: setup.sourceURL), sourceBefore, "\(direction)")
            XCTAssertEqual(try setup.rig.fileBytes(), localBefore, "\(direction)")
        }
        let setup = try await makeSetup(local: [github])
        try setup.rig.writeBytes(try setup.sealedUnchecked([dropbox, UnknownTypeFixture.unknown]), to: setup.sourceURL)
        let result = await setup.model.mergeVault(with: try await opened(setup), direction: .intoThisVault)
        XCTAssertEqual(result, .merged(MergeReport(here: MergeSideReport(added: 1, invalid: 1))))
    }

    func testAnUnknownTypeThatReachesTheOtherFileMidMergeIsNamedAsTheOtherFiles() async throws {
        let setup = try await makeSetup(local: [github])
        try setup.writeSource([dropbox])
        let source = try await opened(setup)
        let changed = try setup.sealedUnchecked([dropbox, UnknownTypeFixture.unknown])
        try setup.rig.writeBytes(changed, to: setup.sourceURL)
        let result = await setup.model.mergeVault(with: source, direction: .intoOtherFile)
        XCTAssertEqual(result, .failed(UserMessage.unknownTypeInOtherVault, partial: MergeReport()))
        XCTAssertEqual(try Data(contentsOf: setup.sourceURL), changed)
    }

    func testNothingNewWritesNothing() async throws {
        let setup = try await makeSetup(local: [github])
        let before = try setup.writeSource(setup.model.vaultAccounts)
        let localBefore = try setup.rig.fileBytes()
        let result = await setup.model.mergeVault(with: try await opened(setup), direction: .both)
        XCTAssertEqual(result, .merged(MergeReport(here: MergeSideReport(unchanged: 1), there: MergeSideReport(unchanged: 1))))
        XCTAssertEqual(setup.log.sides, [])
        XCTAssertEqual(try Data(contentsOf: setup.sourceURL), before)
        XCTAssertEqual(try setup.rig.fileBytes(), localBefore)
    }

    func testTheOpenVaultIsRefusedByAnyName() async throws {
        let setup = try await makeSetup(local: [github])
        let sameFile = UserMessage.text(for: MergeError.sameFile)
        let hardLink = setup.rig.directory.appendingPathComponent("hard-link.json")
        XCTAssertEqual(link(setup.rig.vaultURL.path, hardLink.path), 0)
        let softLink = setup.rig.directory.appendingPathComponent("soft-link.json")
        try VaultFiles.symlink(softLink, to: setup.rig.vaultURL)
        for url in [setup.rig.vaultURL, hardLink, softLink] {
            let refused = await refusal(setup, url)
            XCTAssertEqual(refused, sameFile, url.lastPathComponent)
        }
    }

    func testAFileWithAnotherKeyOpensWithItsPassphrase() async throws {
        let setup = try await makeSetup(local: [github])
        let other = try Envelope.create(accounts: [dropbox], passphrase: "other-passphrase", argon2: setup.rig.argon2)
        try setup.rig.writeBytes(try other.encoded(), to: setup.sourceURL)
        guard case .needsPassphrase(let candidate) = await setup.model.prepareMergeSource(setup.sourceURL) else {
            return XCTFail("did not ask for a passphrase")
        }
        let wrong = await setup.model.unlockMergeSource(candidate, passphrase: "wrong-passphrase")
        XCTAssertEqual(failure(wrong), UserMessage.text(for: MergeError.wrongPassphrase))
        guard case .opened(let source) = await setup.model.unlockMergeSource(candidate, passphrase: "other-passphrase") else {
            return XCTFail("did not open")
        }
        XCTAssertNotEqual(source.dek, setup.dek)
        let result = await setup.model.mergeVault(with: source, direction: .both)
        XCTAssertEqual(result, .merged(MergeReport(here: MergeSideReport(added: 1), there: MergeSideReport(added: 1))))
        XCTAssertEqual(VaultFixture.ids(try setup.sourceAccounts(dek: source.dek)).sorted(), ["local-1", "source-1"])
        XCTAssertTrue(try Envelope.decode(Data(contentsOf: setup.sourceURL)).hasPassphraseWrap)
    }

    func testAFileWithoutAPassphraseWrapIsRefused() async throws {
        let setup = try await makeSetup(local: [github])
        let (other, _) = try VaultFiles.makeEnvelope(accounts: [dropbox])
        try setup.rig.writeBytes(try other.encoded(), to: setup.sourceURL)
        let refused = await refusal(setup, setup.sourceURL)
        XCTAssertEqual(refused, UserMessage.text(for: MergeError.noPassphraseWrap))
    }

    func testAFileThatIsNotAVaultIsRefused() async throws {
        let setup = try await makeSetup(local: [github])
        try setup.rig.writeBytes(Data("{}".utf8), to: setup.sourceURL)
        let refused = await refusal(setup, setup.sourceURL)
        XCTAssertEqual(refused, UserMessage.text(for: MergeError.unreadable(setup.sourceURL)))
    }

    func testAFileFromANewerTesseraIsRefusedWithAnUpdate() async throws {
        let setup = try await makeSetup(local: [github])
        try setup.rig.writeBytes(try VaultFiles.newerFormat(), to: setup.sourceURL)
        let refused = await refusal(setup, setup.sourceURL)
        XCTAssertEqual(refused, "other-vault.json was saved by a newer version of Tessera. Update Tessera to merge with it.")
    }

    func testAFileThatANewerTesseraSavedDuringTheMergeSaysToUpdate() async throws {
        let setup = try await makeSetup(local: [github])
        try setup.writeSource([dropbox])
        let source = try await opened(setup)
        try setup.rig.writeBytes(try VaultFiles.newerFormat(), to: setup.sourceURL)
        let result = await setup.model.mergeVault(with: source, direction: .intoThisVault)
        XCTAssertEqual(result, .failed(UserMessage.text(for: MergeError.newerFormat(setup.sourceURL)),
                                       partial: MergeReport()))
        XCTAssertEqual(VaultFixture.ids(setup.model.accounts), ["local-1"])
    }

    func testRepeatedTransformRunsReportOneApplication() async throws {
        let disk = FakeVaultDisk()
        disk.setTransformRuns(3)
        let setup = try await makeSetup(local: [github], sourceDisk: disk)
        disk.setVault(try setup.writeSource([dropbox]))
        let result = await setup.model.mergeVault(with: try await opened(setup), direction: .intoOtherFile)
        XCTAssertEqual(result, .merged(MergeReport(there: MergeSideReport(added: 1))))
        XCTAssertEqual(disk.commits, 1)
        let written = try Envelope.decode(try XCTUnwrap(disk.vault)).open(dek: setup.dek)
        XCTAssertEqual(VaultFixture.ids(written).sorted(), ["local-1", "source-1"])
    }

    func testAKeyChangeInTheOtherFileKeepsThisVaultsHalf() async throws {
        let (replacement, _) = try VaultFiles.makeEnvelope(accounts: [dropbox])
        let replaced = try replacement.encoded()
        let setup = try await makeSetup(local: [github]) { url in
            _ = FileManager.default.createFile(atPath: url.path, contents: replaced, attributes: [.posixPermissions: 0o600])
        }
        try setup.writeSource([dropbox])
        let result = await setup.model.mergeVault(with: try await opened(setup), direction: .both)
        XCTAssertEqual(result, .failed(UserMessage.text(for: MergeError.sourceChanged),
                                       partial: MergeReport(here: MergeSideReport(added: 1))))
        XCTAssertEqual(setup.log.sides, ["local"])
        XCTAssertEqual(VaultFixture.ids(setup.model.accounts).sorted(), ["local-1", "source-1"])
        XCTAssertFalse(setup.model.isLocked)
    }

    func testALockedVaultMergesNothing() async throws {
        let setup = try await makeSetup(local: [github])
        try setup.writeSource([dropbox])
        let source = try await opened(setup)
        setup.model.lock()
        let result = await setup.model.mergeVault(with: source, direction: .both)
        XCTAssertEqual(result, .failed(closedText, partial: MergeReport()))
        XCTAssertEqual(setup.log.sides, [])
        let refused = await refusal(setup, setup.sourceURL)
        XCTAssertEqual(refused, closedText)
    }

    private func tooLargeText(_ name: String) -> String {
        "This change would make \(name) larger than Tessera can open, so nothing was changed. "
            + "Import fewer accounts, or empty the Trash."
    }

    /// The encoded sizes of this vault and the other file after a merge of both ways.
    private func mergedSizes(_ setup: Setup) throws -> (here: Int, there: Int) {
        var local = try setup.rig.fileEnvelope().open(dek: setup.dek)
        Handles.assign(&local)
        let incoming = try setup.sourceAccounts()
        let here = try MergeStep.apply(destination: local, incoming: incoming).accounts
        let there = try MergeStep.apply(destination: incoming, incoming: local).accounts
        let sourceEnvelope = try Envelope.decode(Data(contentsOf: setup.sourceURL))
        return (try setup.rig.fileEnvelope().reseal(accounts: here, dek: setup.dek).encoded().count,
                try sourceEnvelope.reseal(accounts: there, dek: setup.dek).encoded().count)
    }

    func testAMergeThatWouldMakeTheOtherFileTooLargeWritesNeitherFile() async throws {
        for direction in [MergeDirection.both, .intoOtherFile] {
            let setup = try await makeSetup(local: [github])
            var envelope = try setup.rig.fileEnvelope().reseal(accounts: [dropbox], dek: setup.dek)
            for i in 1...3 {
                envelope.wraps.append(try VaultWrap.secureEnclave(keyID: Data(repeating: UInt8(i), count: 16),
                                                                  nonce: Data(repeating: 2, count: XChaCha.nonceSize),
                                                                  ct: Data(repeating: 3, count: 48)))
            }
            try setup.rig.writeBytes(try envelope.encoded(), to: setup.sourceURL)
            let source = try await opened(setup)
            let sizes = try mergedSizes(setup)
            XCTAssertLessThan(sizes.here, sizes.there - 1)
            let localBefore = try setup.rig.fileBytes()
            let backupBefore = try? Data(contentsOf: setup.rig.backupURL)
            let sourceBefore = try Data(contentsOf: setup.sourceURL)
            lowerVaultSizeLimit(to: sizes.there - 1)

            let result = await setup.model.mergeVault(with: source, direction: direction)

            XCTAssertEqual(result, .failed(tooLargeText("other-vault.json"), partial: MergeReport()), "\(direction)")
            XCTAssertEqual(setup.log.sides, [], "\(direction)")
            XCTAssertEqual(try setup.rig.fileBytes(), localBefore, "\(direction)")
            XCTAssertEqual(try? Data(contentsOf: setup.rig.backupURL), backupBefore, "\(direction)")
            XCTAssertEqual(try Data(contentsOf: setup.sourceURL), sourceBefore, "\(direction)")
            XCTAssertEqual(VaultFixture.ids(setup.model.accounts), ["local-1"], "\(direction)")
        }
    }

    func testAMergeThatWouldMakeThisVaultTooLargeWritesNeitherFile() async throws {
        let setup = try await makeSetup(local: [github])
        let sourceBefore = try setup.writeSource([dropbox])
        let source = try await opened(setup)
        let localBefore = try setup.rig.fileBytes()
        let backupBefore = try? Data(contentsOf: setup.rig.backupURL)
        lowerVaultSizeLimit(to: try mergedSizes(setup).here - 1)

        let result = await setup.model.mergeVault(with: source, direction: .intoThisVault)

        XCTAssertEqual(result, .failed(tooLargeText("vault.json"), partial: MergeReport()))
        XCTAssertEqual(setup.log.sides, [])
        XCTAssertEqual(try setup.rig.fileBytes(), localBefore)
        XCTAssertEqual(try? Data(contentsOf: setup.rig.backupURL), backupBefore)
        XCTAssertEqual(try Data(contentsOf: setup.sourceURL), sourceBefore)
        XCTAssertEqual(VaultFixture.ids(setup.model.accounts), ["local-1"])
    }

    func testAMergeThatEndsAtTheLimitWritesBothFiles() async throws {
        let setup = try await makeSetup(local: [github])
        try setup.writeSource([dropbox])
        let source = try await opened(setup)
        let sizes = try mergedSizes(setup)
        lowerVaultSizeLimit(to: max(sizes.here, sizes.there))

        let result = await setup.model.mergeVault(with: source, direction: .both)

        XCTAssertEqual(result, .merged(MergeReport(here: MergeSideReport(added: 1), there: MergeSideReport(added: 1))))
        XCTAssertEqual(setup.log.sides, ["local", "source"])
    }
}
