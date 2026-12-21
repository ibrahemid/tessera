import Foundation
import os
import XCTest
import TesseraCore
@testable import Tessera

/// Fails each commit with the error set for it, and records whether each
/// commit's transform ran on the main thread.
private final class CommitScript: Sendable {
    private struct State {
        var failure: CocoaError?
        var transformsOnMain: [Bool] = []
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    var failure: CocoaError? { state.withLock { $0.failure } }
    var transformsOnMain: [Bool] { state.withLock { $0.transformsOnMain } }

    func fail(with error: CocoaError?) { state.withLock { $0.failure = error } }

    func recordTransform(onMain: Bool) { state.withLock { $0.transformsOnMain.append(onMain) } }
}

/// A transaction that waits at `hold` before each commit, then fails it with
/// the script's error or commits through `base`.
private struct ScriptedTransaction: VaultTransaction {
    let base: any VaultTransaction
    let hold: TransactionHold
    let script: CommitScript

    var location: VaultLocation { base.location }

    func read() async throws -> VaultSnapshot { try await base.read() }

    func commit(heldDEK: Data,
                _ transform: @escaping @Sendable (OpenedVault) throws -> VaultCommit) async throws -> CommittedVault {
        await hold.pass(.commit)
        if let failure = script.failure { throw failure }
        let script = script
        return try await base.commit(heldDEK: heldDEK) { opened in
            script.recordTransform(onMain: Thread.isMainThread)
            return try transform(opened)
        }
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
final class ImportCommitModelTests: XCTestCase {
    private struct Setup {
        let rig: ModelRig
        let model: AppModel
        let script: CommitScript
    }

    private static let tooLargeText = "This change would make vault.json larger than Tessera can open, so nothing was "
        + "changed. Import fewer accounts, or empty the Trash."

    private func link(_ issuer: String) -> String {
        "otpauth://totp/\(issuer):me?secret=JBSWY3DPEHPK3PXP&issuer=\(issuer)"
    }

    private func links(_ issuers: String...) -> String { issuers.map(link).joined(separator: "\n") }

    private func importFile(_ text: String) throws -> URL {
        let url = try makeTemporaryDirectory("import-commit").appendingPathComponent("links.txt")
        try Data(text.utf8).write(to: url)
        return url
    }

    /// A model over a vault that holds one account, committing through a
    /// `ScriptedTransaction` that waits at the rig's hold.
    private func makeSetup() async throws -> Setup {
        let rig = try makeModelRig()
        let script = CommitScript()
        let hold = rig.hold
        var dependencies = rig.dependencies
        dependencies.makeTransaction = { ScriptedTransaction(base: VaultTransactions.live($0), hold: hold, script: script) }
        let model = AppModel(dependencies: dependencies)
        await model.open()
        await model.settlePendingCommits()
        XCTAssertFalse(model.isLocked)
        let seeded = VaultFixture.account("seed", issuer: "GitHub", account: "me")
        try model.stage { $0.append(seeded) }
        await model.settlePendingCommits()
        XCTAssertEqual(model.vaultAccounts.map(\.id), ["seed"])
        model.notice = nil
        return Setup(rig: rig, model: model, script: script)
    }

    func testAnImportReportsOnlyAfterItsCommit() async throws {
        let s = try await makeSetup()
        s.rig.hold.hold(.commit)

        let running = Task { await s.model.importReporting(link("Dropbox")) }
        await waitUntil { s.rig.hold.waiting(.commit) == 1 }
        XCTAssertNil(s.model.importReport)
        XCTAssertNil(s.model.notice)
        s.rig.hold.release(.commit)
        let added = await running.value

        XCTAssertTrue(added)
        let report = try XCTUnwrap(s.model.importReport)
        XCTAssertEqual(report.added, 1)
        XCTAssertEqual(s.model.notice, .info(report.line))
        XCTAssertNil(s.model.errorMessage)
        XCTAssertEqual(try s.rig.fileEnvelope().open(dek: XCTUnwrap(s.model.dek)).count, 2)
    }

    func testAFileImportOverTheLimitShowsOneErrorAfterItsCommit() async throws {
        let s = try await makeSetup()
        let bytes = try s.rig.fileBytes()
        lowerVaultSizeLimit(to: bytes.count)
        let file = try importFile(links("Dropbox", "Slack"))
        s.rig.hold.hold(.commit)

        let running = Task { await s.model.importFiles([file]) }
        await waitUntil { s.rig.hold.waiting(.commit) == 1 }
        XCTAssertNotNil(s.model.importProgress)
        XCTAssertNil(s.model.importReport)
        s.rig.hold.release(.commit)
        let result = await running.value

        XCTAssertEqual(result, ImportResult(failed: true))
        XCTAssertNil(s.model.importProgress)
        XCTAssertEqual(s.model.errorMessage, Self.tooLargeText)
        XCTAssertNil(s.model.importReport)
        XCTAssertNil(s.model.notice)
        XCTAssertEqual(s.model.vaultAccounts.map(\.id), ["seed"])
        XCTAssertEqual(try s.rig.fileBytes(), bytes)
    }

    func testAnImportWhoseCommitFailsShowsOnlyThatError() async throws {
        let s = try await makeSetup()
        let bytes = try s.rig.fileBytes()
        let failure = CocoaError(.fileWriteOutOfSpace, userInfo: [NSFilePathErrorKey: s.rig.vaultURL.path])
        s.script.fail(with: failure)
        s.rig.hold.hold(.commit)

        let running = Task { await s.model.importReporting(links("Dropbox", "Slack")) }
        await waitUntil { s.rig.hold.waiting(.commit) == 1 }
        XCTAssertNil(s.model.importReport)
        s.rig.hold.release(.commit)
        let added = await running.value

        XCTAssertFalse(added)
        XCTAssertEqual(s.model.errorMessage?.hasPrefix("Couldn’t save to vault.json"), true)
        XCTAssertEqual(s.model.errorMessage, UserMessage.text(for: failure, context: .add))
        XCTAssertNil(s.model.importReport)
        XCTAssertNil(s.model.notice)
        XCTAssertEqual(s.model.vaultAccounts.map(\.id), ["seed"])
        XCTAssertEqual(try s.rig.fileBytes(), bytes)
    }

    func testAnImportWhoseCommitFailsRevealsAndNamesNothing() async throws {
        let s = try await makeSetup()
        s.model.revealRequest = nil
        s.script.fail(with: CocoaError(.fileWriteOutOfSpace, userInfo: [NSFilePathErrorKey: s.rig.vaultURL.path]))

        let added = await s.model.importReporting(link("Dropbox"))
        await s.model.settlePendingCommits()

        XCTAssertFalse(added)
        XCTAssertNil(s.model.revealRequest)
        XCTAssertNil(s.model.importReport)
        XCTAssertNil(s.model.notice)
    }

    func testAManualAddWhoseCommitFailsRevealsAndNamesNothing() async throws {
        let s = try await makeSetup()
        s.model.revealRequest = nil
        let failure = CocoaError(.fileWriteOutOfSpace, userInfo: [NSFilePathErrorKey: s.rig.vaultURL.path])
        s.script.fail(with: failure)
        s.rig.hold.hold(.commit)

        XCTAssertTrue(s.model.addManual(type: .totp, issuer: "Dropbox", account: "me",
                                        secretBase32: "JBSWY3DPEHPK3PXP", algorithm: "SHA1", digits: 6,
                                        period: 30, counter: 0))
        await waitUntil { s.rig.hold.waiting(.commit) == 1 }
        XCTAssertNil(s.model.revealRequest)
        XCTAssertNil(s.model.notice)
        s.rig.hold.release(.commit)
        await s.model.settlePendingCommits()
        for _ in 0..<5 { await Task.yield() }

        XCTAssertNil(s.model.revealRequest)
        XCTAssertEqual(s.model.notice, .failure(UserMessage.text(for: failure, context: .save)))
        XCTAssertEqual(s.model.vaultAccounts.map(\.id), ["seed"])
    }

    func testAManualAddNamesAndRevealsItsAccountOnlyAfterItsCommit() async throws {
        let s = try await makeSetup()
        s.model.revealRequest = nil
        s.rig.hold.hold(.commit)

        XCTAssertTrue(s.model.addManual(type: .totp, issuer: "Dropbox", account: "me",
                                        secretBase32: "JBSWY3DPEHPK3PXP", algorithm: "SHA1", digits: 6,
                                        period: 30, counter: 0))
        await waitUntil { s.rig.hold.waiting(.commit) == 1 }
        XCTAssertNil(s.model.revealRequest)
        XCTAssertNil(s.model.notice)
        s.rig.hold.release(.commit)
        await waitUntil { s.model.revealRequest != nil }

        let dropbox = try XCTUnwrap(s.model.vaultAccounts.first { $0.issuer == "Dropbox" })
        XCTAssertEqual(s.model.revealRequest?.ids, [dropbox.id])
        XCTAssertEqual(s.model.notice, .info("Added Dropbox (me)"))
    }

    func testAnImportPublishesNothingWhenTheVaultLocksDuringItsCommit() async throws {
        for failure in [nil, CocoaError(.fileWriteOutOfSpace)] {
            let s = try await makeSetup()
            s.script.fail(with: failure)
            let file = try importFile(link("Dropbox"))
            s.rig.hold.hold(.commit)

            let running = Task { await s.model.importFiles([file]) }
            await waitUntil { s.rig.hold.waiting(.commit) == 1 }
            s.model.lock()
            s.rig.hold.release(.commit)
            let result = await running.value
            await s.model.settlePendingCommits()

            XCTAssertEqual(result, ImportResult(), "\(String(describing: failure))")
            XCTAssertTrue(s.model.isLocked)
            XCTAssertNil(s.model.importProgress)
            XCTAssertNil(s.model.importReport)
            XCTAssertNil(s.model.errorMessage)
            XCTAssertNil(s.model.notice)
        }
    }

    func testASecondImportWhileTheFirstCommitsChangesNothing() async throws {
        for fileFirst in [false, true] {
            let s = try await makeSetup()
            let bytes = try s.rig.fileBytes()
            let failure = CocoaError(.fileWriteOutOfSpace, userInfo: [NSFilePathErrorKey: s.rig.vaultURL.path])
            s.script.fail(with: failure)
            let text = links("Dropbox", "Slack")
            let file = try importFile(text)
            s.rig.hold.hold(.commit)

            let first: Task<Bool, Never> = fileFirst
                ? Task { await s.model.importFiles([file]).added > 0 }
                : Task { await s.model.importReporting(text) }
            await waitUntil { s.rig.hold.waiting(.commit) == 1 }
            let progress = s.model.importProgress
            let again = await s.model.importReporting(text)
            let againFromFile = await s.model.importFiles([file])

            XCTAssertFalse(again, "file first: \(fileFirst)")
            XCTAssertEqual(againFromFile, ImportResult(), "file first: \(fileFirst)")
            XCTAssertEqual(s.model.importProgress, progress, "file first: \(fileFirst)")
            XCTAssertNil(s.model.importReport, "file first: \(fileFirst)")
            XCTAssertNil(s.model.errorMessage, "file first: \(fileFirst)")
            XCTAssertEqual(s.rig.hold.waiting(.commit), 1, "file first: \(fileFirst)")
            s.rig.hold.release(.commit)
            let added = await first.value

            XCTAssertFalse(added, "file first: \(fileFirst)")
            XCTAssertFalse(s.model.isImporting, "file first: \(fileFirst)")
            XCTAssertEqual(s.model.errorMessage, UserMessage.text(for: failure, context: .add), "file first: \(fileFirst)")
            XCTAssertNil(s.model.importReport, "file first: \(fileFirst)")
            XCTAssertNil(s.model.notice, "file first: \(fileFirst)")
            XCTAssertEqual(s.model.vaultAccounts.map(\.id), ["seed"], "file first: \(fileFirst)")
            XCTAssertEqual(try s.rig.fileBytes(), bytes, "file first: \(fileFirst)")
        }
    }

    func testAnImportResealsOnlyInItsCommitOffTheMainThread() async throws {
        let s = try await makeSetup()
        let earlier = s.script.transformsOnMain.count
        lowerVaultSizeLimit(to: try s.rig.fileBytes().count)
        s.rig.hold.hold(.commit)

        let running = Task { await s.model.importReporting(link("Dropbox")) }
        await waitUntil { s.rig.hold.waiting(.commit) == 1 }
        XCTAssertEqual(s.script.transformsOnMain.count, earlier)
        s.rig.hold.release(.commit)
        _ = await running.value

        XCTAssertEqual(Array(s.script.transformsOnMain.dropFirst(earlier)), [false])
        XCTAssertEqual(s.model.errorMessage, Self.tooLargeText)
    }
}
