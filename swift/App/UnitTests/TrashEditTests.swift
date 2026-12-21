import XCTest
import TesseraCore
@testable import Tessera

enum TrashFixture {
    static let acmeTrashedAt: Int64 = 1_700_000_000
    static let dropboxTrashedAt: Int64 = 1_750_000_000

    static func trashed(_ a: Account, at stamp: Int64) -> Account {
        var a = a
        a.deletedAt = stamp
        a.updatedAt = stamp
        return a
    }

    static func vault() -> [Account] {
        [VaultFixture.account("a", issuer: "GitHub", account: "me", handle: "gi", updatedAt: 1),
         trashed(VaultFixture.account("b", issuer: "Acme", account: "ops", handle: "ac"), at: acmeTrashedAt),
         trashed(VaultFixture.account("c", issuer: "Dropbox", account: "me", handle: "dr"), at: dropboxTrashedAt)]
    }

    static func byID(_ accounts: [Account]) -> [String: Account] {
        Dictionary(uniqueKeysWithValues: accounts.map { ($0.id, $0) })
    }
}

final class TrashEditTests: XCTestCase {
    private let now: Int64 = 1_800_000_000

    func testTrashStampsBothTimestampsAndKeepsTheAccount() {
        var accounts = [VaultFixture.account("a", issuer: "GitHub", account: "me", handle: "gi", updatedAt: 1)]
        XCTAssertEqual(VaultEdit.trash(["a"], at: now, in: &accounts), 1)
        XCTAssertEqual(accounts.count, 1)
        XCTAssertEqual(accounts[0].deletedAt, now)
        XCTAssertEqual(accounts[0].updatedAt, now)
        XCTAssertEqual(accounts[0].handle, "gi")
        XCTAssertTrue(accounts[0].isTrashed)
    }

    func testTrashSkipsTrashedAndUnknownAccounts() {
        var accounts = TrashFixture.vault()
        XCTAssertEqual(VaultEdit.trash(["b", "zz"], at: now, in: &accounts), 0)
        XCTAssertEqual(accounts, TrashFixture.vault())
    }

    func testTrashWithoutAPositiveStampChangesNothing() {
        var accounts = TrashFixture.vault()
        XCTAssertEqual(VaultEdit.trash(["a"], at: 0, in: &accounts), 0)
        XCTAssertEqual(VaultEdit.trash(["a"], at: -1, in: &accounts), 0)
        XCTAssertEqual(accounts, TrashFixture.vault())
    }

    func testRestoreBringsAnAccountBack() {
        var accounts = TrashFixture.vault()
        XCTAssertEqual(VaultEdit.restore(["c"], at: now, in: &accounts), 1)
        let c = TrashFixture.byID(accounts)["c"]
        XCTAssertEqual(c?.deletedAt, 0)
        XCTAssertEqual(c?.updatedAt, now)
        XCTAssertEqual(c?.handle, "dr")
    }

    func testRestoreMatchesTrashedAccountsOnly() {
        var accounts = TrashFixture.vault()
        XCTAssertEqual(VaultEdit.restore(["a"], at: now, in: &accounts), 0)
        XCTAssertEqual(accounts, TrashFixture.vault())
    }

    func testSeveralTargetsApplyToEveryAccount() {
        var accounts = TrashFixture.vault()
        XCTAssertEqual(VaultEdit.restore(["c", "b"], at: now, in: &accounts), 2)
        XCTAssertTrue(Account.trashed(accounts).isEmpty)
        XCTAssertEqual(VaultEdit.trash(["a", "c"], at: now, in: &accounts), 2)
        XCTAssertEqual(VaultFixture.ids(Account.live(accounts)), ["b"])
    }

    func testHandlesStayUniqueAcrossTheTrash() throws {
        var accounts = TrashFixture.vault()
        accounts.append(VaultFixture.account("d", issuer: "Dropbox", account: "work"))
        Handles.assign(&accounts)
        XCTAssertEqual(TrashFixture.byID(accounts)["d"]?.handle, "dr2")
        VaultEdit.restore(["c"], at: now, in: &accounts)
        XCTAssertNoThrow(try Handles.checkUniqueness(accounts))
    }

    func testUndoRestoresAccountsStillCarryingItsStamp() {
        var accounts = TrashFixture.vault()
        VaultEdit.trash(["a"], at: now, in: &accounts)
        XCTAssertEqual(VaultEdit.restoreIfStamped(["a": now], at: now + 3, in: &accounts), 1)
        let a = TrashFixture.byID(accounts)["a"]
        XCTAssertEqual(a?.deletedAt, 0)
        XCTAssertEqual(a?.updatedAt, now + 3)
    }

    func testUndoSkipsAccountsWhoseDeletedAtChanged() {
        var accounts = TrashFixture.vault()
        VaultEdit.trash(["a"], at: now, in: &accounts)
        VaultEdit.restore(["a"], at: now + 1, in: &accounts)
        VaultEdit.trash(["a"], at: now + 2, in: &accounts)
        let before = accounts
        XCTAssertEqual(VaultEdit.restoreIfStamped(["a": now, "c": now], at: now + 3, in: &accounts), 0)
        XCTAssertEqual(accounts, before)
    }

    func testUndoSkipsAccountsAlreadyRestored() {
        var accounts = TrashFixture.vault()
        VaultEdit.trash(["a"], at: now, in: &accounts)
        VaultEdit.restore(["a"], at: now + 1, in: &accounts)
        XCTAssertEqual(VaultEdit.restoreIfStamped(["a": now], at: now + 3, in: &accounts), 0)
        XCTAssertEqual(TrashFixture.byID(accounts)["a"]?.updatedAt, now + 1)
    }

    func testEmptyTrashDeletesOnlyTheTrash() {
        var accounts = TrashFixture.vault()
        let result = VaultEdit.purge(unchangedSince: TrashOrder.newestFirst(accounts), in: &accounts)
        XCTAssertEqual(result.removed, 2)
        XCTAssertEqual(result.changed, 0)
        XCTAssertEqual(VaultFixture.ids(accounts), ["a"])
        let again = VaultEdit.purge(unchangedSince: TrashOrder.newestFirst(accounts), in: &accounts)
        XCTAssertEqual(again.removed, 0)
        XCTAssertEqual(again.changed, 0)
        XCTAssertEqual(VaultFixture.ids(accounts), ["a"])
    }

    func testPurgeReachesTheTrashAndLiveAccounts() {
        var accounts = TrashFixture.vault()
        let byID = TrashFixture.byID(accounts)
        let snapshot = [byID["c"], byID["a"]].compactMap { $0 }
        let result = VaultEdit.purge(unchangedSince: snapshot, in: &accounts)
        XCTAssertEqual(result.removed, 2)
        XCTAssertEqual(VaultFixture.ids(accounts), ["b"])
    }

    func testARestoreSinceTheSnapshotCancelsThePurge() {
        for (snapshotIDs, restored) in [(["c"], "c"), (["c", "b"], "b")] {
            var accounts = TrashFixture.vault()
            let byID = TrashFixture.byID(accounts)
            let snapshot = snapshotIDs.compactMap { byID[$0] }
            VaultEdit.restore([restored], at: now, in: &accounts)
            let result = VaultEdit.purge(unchangedSince: snapshot, in: &accounts)
            XCTAssertEqual(result.removed, 0, restored)
            XCTAssertEqual(result.changed, 1, restored)
            XCTAssertEqual(accounts.count, 3, restored)
        }
    }

    func testPurgeCountsAccountsThatAreGoneOrEdited() {
        var accounts = TrashFixture.vault()
        let snapshot = TrashOrder.newestFirst(accounts)
        accounts.removeAll { $0.id == "c" }
        accounts[accounts.firstIndex { $0.id == "b" }!].note = "kept"
        let before = accounts
        let result = VaultEdit.purge(unchangedSince: snapshot, in: &accounts)
        XCTAssertEqual(result.removed, 0)
        XCTAssertEqual(result.changed, 2)
        XCTAssertEqual(accounts, before)
    }

    func testARestoreInTheSameSecondStillCountsAsAChange() {
        var accounts = TrashFixture.vault()
        let snapshot = [TrashFixture.byID(accounts)["c"]].compactMap { $0 }
        VaultEdit.restore(["c"], at: TrashFixture.dropboxTrashedAt, in: &accounts)
        XCTAssertEqual(TrashFixture.byID(accounts)["c"]?.updatedAt, snapshot.first?.updatedAt)
        let result = VaultEdit.purge(unchangedSince: snapshot, in: &accounts)
        XCTAssertEqual(result.removed, 0)
        XCTAssertEqual(result.changed, 1)
        XCTAssertEqual(accounts.count, 3)
    }
}

@MainActor
final class TrashModelTests: XCTestCase {
    private func seeded(_ rig: ModelRig, _ accounts: [Account] = TrashFixture.vault()) async throws -> AppModel {
        let model = try await rig.openedModel()
        let seeded = accounts
        try model.stage { $0 = seeded }
        await model.settlePendingCommits()
        return model
    }

    private func grouped(_ undo: UndoManager, _ body: () throws -> Void) rethrows {
        undo.beginUndoGrouping()
        defer { undo.endUndoGrouping() }
        try body()
    }

    private func manualUndo() -> UndoManager {
        let undo = UndoManager()
        undo.groupsByEvent = false
        return undo
    }

    private func undoAction(_ model: AppModel) -> NoticeAction? {
        if case .undoable(_, let action)? = model.notice { return action }
        return nil
    }

    private func figma() -> Account {
        VaultFixture.account("d", issuer: "Figma", account: "me", handle: "fi", updatedAt: 1)
    }

    func testTrashMovesEveryLiveTargetAndRegistersUndo() async throws {
        let rig = try makeModelRig()
        let model = try await seeded(rig, TrashFixture.vault() + [figma()])
        let undo = manualUndo()
        grouped(undo) { model.trash(["a", "d", "b"], undoManager: undo) }
        await model.settlePendingCommits()
        XCTAssertTrue(model.accounts.isEmpty)
        XCTAssertEqual(TrashFixture.byID(model.vaultAccounts)["b"]?.deletedAt, TrashFixture.acmeTrashedAt)
        guard case .undoable(let text, let action)? = model.notice else { return XCTFail("no undoable notice") }
        XCTAssertEqual(text, "Moved 2 accounts to the Trash")
        XCTAssertEqual(action.title, "Undo")
        XCTAssertTrue(undo.canUndo)
        XCTAssertEqual(undo.undoActionName, "Move to Trash")
        let reopened = try await rig.openedModel()
        XCTAssertEqual(Set(VaultFixture.ids(reopened.trashedAccounts)), ["a", "b", "c", "d"])
    }

    func testUndoFromTheNoticeRestoresAndSpendsTheUndoManagerEntry() async throws {
        let rig = try makeModelRig()
        let model = try await seeded(rig)
        let undo = manualUndo()
        grouped(undo) { model.trash(["a"], undoManager: undo) }
        await model.settlePendingCommits()
        undoAction(model)?.perform()
        await model.settlePendingCommits()
        XCTAssertEqual(VaultFixture.ids(model.accounts), ["a"])
        XCTAssertEqual(model.notice, .info("Restored GitHub"))
        XCTAssertFalse(undo.canUndo)
        let reopened = try await rig.openedModel()
        XCTAssertEqual(VaultFixture.ids(reopened.accounts), ["a"])
    }

    func testUndoFromTheUndoManagerRestoresOnce() async throws {
        let rig = try makeModelRig()
        let model = try await seeded(rig)
        let undo = manualUndo()
        grouped(undo) { model.trash(["a"], undoManager: undo) }
        await model.settlePendingCommits()
        let action = undoAction(model)
        undo.undo()
        await model.settlePendingCommits()
        XCTAssertEqual(VaultFixture.ids(model.accounts), ["a"])
        model.clearNotice()
        action?.perform()
        XCTAssertNil(model.notice)
        XCTAssertEqual(VaultFixture.ids(model.accounts), ["a"])
    }

    func testUndoLeavesAnAccountTrashedAgainByAnotherWriter() async throws {
        let rig = try makeModelRig()
        let model = try await seeded(rig)
        model.trash(["a"])
        await model.settlePendingCommits()
        let other = try await rig.openedModel()
        try other.stage { accounts in
            VaultEdit.restore(["a"], at: 5, in: &accounts)
            VaultEdit.trash(["a"], at: 42, in: &accounts)
        }
        await other.settlePendingCommits()
        undoAction(model)?.perform()
        await model.settlePendingCommits()
        await HostedKeys.waitUntil("the stale undo to be reported") {
            model.notice == .failure("Couldn’t restore GitHub: it changed after it moved to the Trash.")
        }
        XCTAssertEqual(TrashFixture.byID(model.vaultAccounts)["a"]?.deletedAt, 42)
    }

    func testRestoreBringsTrashedTargetsBack() async throws {
        let rig = try makeModelRig()
        let model = try await seeded(rig)
        model.restore(["b", "c", "a"])
        await model.settlePendingCommits()
        XCTAssertEqual(Set(VaultFixture.ids(model.accounts)), ["a", "b", "c"])
        XCTAssertEqual(model.notice, .info("Restored 2 accounts"))
    }

    func testDeletePermanentlyRemovesOnlyTheSnapshot() async throws {
        let rig = try makeModelRig()
        let model = try await seeded(rig)
        let snapshot = model.trashedAccounts.filter { $0.id == "b" }
        model.deletePermanently(snapshot)
        await model.settlePendingCommits()
        XCTAssertEqual(VaultFixture.ids(model.vaultAccounts), ["a", "c"])
        XCTAssertEqual(model.notice, .info("Deleted Acme permanently"))
        let reopened = try await rig.openedModel()
        XCTAssertEqual(VaultFixture.ids(reopened.vaultAccounts), ["a", "c"])
    }

    func testEmptyTrashDeletesNothingWhenAnAccountChangedElsewhere() async throws {
        let rig = try makeModelRig()
        let model = try await seeded(rig)
        let snapshot = model.trashedAccounts
        let other = try await rig.openedModel()
        try other.stage { VaultEdit.restore(["c"], at: 7, in: &$0) }
        await other.settlePendingCommits()
        model.emptyTrash(snapshot)
        await model.settlePendingCommits()
        await HostedKeys.waitUntil("the changed account to be reported") {
            model.notice == .failure("Nothing was deleted: 1 account changed after you confirmed.")
        }
        XCTAssertEqual(Set(VaultFixture.ids(model.vaultAccounts)), ["a", "b", "c"])
        XCTAssertEqual(Set(VaultFixture.ids(model.accounts)), ["a", "c"])
    }

    func testEmptyTrashDeletesEveryTrashedAccount() async throws {
        let rig = try makeModelRig()
        let model = try await seeded(rig)
        model.emptyTrash(model.trashedAccounts)
        await model.settlePendingCommits()
        XCTAssertEqual(VaultFixture.ids(model.vaultAccounts), ["a"])
        XCTAssertEqual(model.notice, .info("Emptied the Trash"))
    }

    func testRemoveDuplicatesMovesLiveLaterCopiesOnly() async throws {
        let rig = try makeModelRig()
        let dropbox = VaultFixture.account("e", issuer: "Dropbox", account: "me", handle: "dr2", updatedAt: 1)
        let github = VaultFixture.account("f", issuer: "GitHub", account: "me", handle: "gi2", updatedAt: 1)
        let model = try await seeded(rig, TrashFixture.vault() + [dropbox, github])
        let undo = manualUndo()
        var moved = 0
        try grouped(undo) { moved = try model.removeDuplicates(undoManager: undo) }
        await model.settlePendingCommits()
        XCTAssertEqual(moved, 1)
        XCTAssertEqual(VaultFixture.ids(model.accounts), ["a", "e"])
        XCTAssertTrue(TrashFixture.byID(model.vaultAccounts)["f"]?.isTrashed == true)
        XCTAssertEqual(model.notice.map(text), "Moved 1 duplicate to the Trash")
        undo.undo()
        await model.settlePendingCommits()
        XCTAssertEqual(VaultFixture.ids(model.accounts), ["a", "e", "f"])
    }

    func testRemoveFolderOffersUndoThatPutsTheFolderBack() async throws {
        let rig = try makeModelRig()
        var accounts = TrashFixture.vault() + [figma()]
        accounts[0].folder = "Work"
        accounts[3].folder = "Work"
        let model = try await seeded(rig, accounts)
        model.removeFolder("Work")
        await model.settlePendingCommits()
        XCTAssertTrue(model.folders.isEmpty)
        XCTAssertEqual(model.notice.map(text), "Removed the Work folder")
        undoAction(model)?.perform()
        await model.settlePendingCommits()
        XCTAssertEqual(model.folders, ["Work"])
        XCTAssertEqual(model.notice, .info("Restored the Work folder"))
    }

    func testFolderUndoReportsMembersChangedElsewhere() async throws {
        let rig = try makeModelRig()
        var accounts = TrashFixture.vault()
        accounts[0].folder = "Work"
        let model = try await seeded(rig, accounts)
        model.removeFolder("Work")
        await model.settlePendingCommits()
        let other = try await rig.openedModel()
        try other.stage { VaultEdit.setPinned(true, ids: ["a"], in: &$0, at: 9) }
        await other.settlePendingCommits()
        undoAction(model)?.perform()
        await model.settlePendingCommits()
        await HostedKeys.waitUntil("the stale folder undo to be reported") {
            model.notice == .failure("Couldn’t restore the Work folder: its accounts changed after the removal.")
        }
        XCTAssertTrue(model.folders.isEmpty)
    }

    private func taggedVault() -> [Account] {
        var accounts = TrashFixture.vault() + [figma()]
        accounts[0].tags = ["dev"]
        accounts[1].tags = ["dev"]
        accounts[3].tags = ["dev", "ops"]
        return accounts
    }

    private func tagsByID(_ model: AppModel) -> [String: [String]] {
        Dictionary(uniqueKeysWithValues: model.vaultAccounts.map { ($0.id, $0.tags) })
    }

    func testRenameTagIsOneUndoableWrite() async throws {
        let rig = try makeModelRig()
        let model = try await seeded(rig, taggedVault())
        let undo = manualUndo()
        var renamed: String?
        grouped(undo) { renamed = model.renameTag("dev", to: "#build", undoManager: undo) }
        await model.settlePendingCommits()
        XCTAssertEqual(renamed, "build")
        XCTAssertEqual(tagsByID(model), ["a": ["build"], "b": ["build"], "c": [], "d": ["build", "ops"]])
        XCTAssertEqual(model.notice.map(text), "Renamed #dev to #build")
        XCTAssertEqual(undo.undoActionName, "Rename Tag")
        let reopened = try await rig.openedModel()
        XCTAssertEqual(tagsByID(reopened)["d"], ["build", "ops"])
        undo.undo()
        await model.settlePendingCommits()
        XCTAssertEqual(tagsByID(model), ["a": ["dev"], "b": ["dev"], "c": [], "d": ["dev", "ops"]])
        XCTAssertEqual(model.notice, .info("Restored #dev"))
    }

    func testRenameTagOntoAnExistingTagMergesAndUndoSplitsThemAgain() async throws {
        let rig = try makeModelRig()
        let model = try await seeded(rig, taggedVault())
        XCTAssertEqual(model.renameTag("dev", to: "ops"), "ops")
        await model.settlePendingCommits()
        XCTAssertEqual(tagsByID(model)["d"], ["ops"])
        XCTAssertEqual(tagsByID(model)["a"], ["ops"])
        XCTAssertEqual(model.notice.map(text), "Merged #dev into #ops")
        undoAction(model)?.perform()
        await model.settlePendingCommits()
        XCTAssertEqual(tagsByID(model)["d"], ["dev", "ops"])
        XCTAssertEqual(tagsByID(model)["a"], ["dev"])
    }

    func testRenameTagToItsOwnNameWritesNothing() async throws {
        let rig = try makeModelRig()
        let model = try await seeded(rig, taggedVault())
        let before = model.vaultAccounts
        XCTAssertNil(model.renameTag("dev", to: " #dev"))
        XCTAssertNil(model.renameTag("dev", to: "#"))
        XCTAssertEqual(model.vaultAccounts, before)
        XCTAssertNil(model.notice)
    }

    func testRemoveTagEverywhereIsOneUndoableWrite() async throws {
        let rig = try makeModelRig()
        let model = try await seeded(rig, taggedVault())
        let undo = manualUndo()
        grouped(undo) { model.removeTagEverywhere("dev", undoManager: undo) }
        await model.settlePendingCommits()
        XCTAssertEqual(tagsByID(model), ["a": [], "b": [], "c": [], "d": ["ops"]])
        XCTAssertEqual(model.allTags, ["ops"])
        XCTAssertEqual(model.notice.map(text), "Removed #dev from every account")
        XCTAssertEqual(undo.undoActionName, "Remove Tag")
        undoAction(model)?.perform()
        await model.settlePendingCommits()
        XCTAssertEqual(tagsByID(model), ["a": ["dev"], "b": ["dev"], "c": [], "d": ["dev", "ops"]])
        XCTAssertFalse(undo.canUndo)
        let reopened = try await rig.openedModel()
        XCTAssertEqual(tagsByID(reopened)["d"], ["dev", "ops"])
    }

    func testTagUndoReportsAccountsChangedElsewhere() async throws {
        let rig = try makeModelRig()
        let model = try await seeded(rig, taggedVault())
        model.removeTagEverywhere("dev")
        await model.settlePendingCommits()
        let other = try await rig.openedModel()
        try other.stage { VaultEdit.setPinned(true, ids: ["a", "b", "d"], in: &$0, at: 9) }
        await other.settlePendingCommits()
        undoAction(model)?.perform()
        await model.settlePendingCommits()
        await HostedKeys.waitUntil("the stale tag undo to be reported") {
            model.notice == .failure("Couldn’t restore #dev: its accounts changed since.")
        }
        XCTAssertTrue(model.allTags.allSatisfy { $0 != "dev" })
    }

    private func text(_ notice: AppModel.Notice) -> String {
        switch notice {
        case .info(let t), .failure(let t), .failureDetail(let t, _), .undoable(let t, _): return t
        }
    }
}

@MainActor
final class TrashMessageTests: XCTestCase {
    func testConfirmationsNameTheCount() {
        XCTAssertEqual(UserMessage.deletePermanentlyConfirmation(["GitHub"]).title, "Delete GitHub permanently?")
        XCTAssertEqual(UserMessage.emptyTrashConfirmation(["GitHub", "Acme", "Dropbox"]).message,
                       "Deletes 3 accounts permanently. You can’t undo this.")
    }
}
