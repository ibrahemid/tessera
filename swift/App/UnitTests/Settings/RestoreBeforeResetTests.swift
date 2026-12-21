import XCTest
import TesseraCore
@testable import Tessera

@MainActor
final class RestoreBeforeResetTests: XCTestCase {
    private static let password = "backup-password"

    private struct Untouched: Equatable {
        let vault: Data
        let keyAccounts: [String]
        let keyData: Data
        let registered: [SEKeyID]
        let needsRecovery: Bool
        let isLocked: Bool
        let errorMessage: String?
        let trashed: [URL]
    }

    private func recoveringModel(_ rig: ModelRig) async throws -> (AppModel, SEKeyID) {
        _ = try await rig.openedModel()
        let id = try rig.thisMacKey(rig.fileEnvelope()).id
        try rig.damageItem(id)
        let model = rig.makeModel()
        await model.open()
        XCTAssertTrue(model.needsRecovery)
        return (model, id)
    }

    private func untouched(_ rig: ModelRig, _ model: AppModel, key id: SEKeyID) throws -> Untouched {
        Untouched(vault: try rig.fileBytes(), keyAccounts: rig.items.accounts.sorted(),
                  keyData: try rig.items.base.read(account: id.account).data,
                  registered: rig.registry.ids(for: rig.vaultPath), needsRecovery: model.needsRecovery,
                  isLocked: model.isLocked, errorMessage: model.errorMessage, trashed: rig.trash.moved)
    }

    private func account(_ issuer: String, trashedAt: Int64 = 0) -> Account {
        var a = VaultChange.stamped(VaultFixture.account("", issuer: issuer, account: "me"))
        a.deletedAt = trashedAt
        return a
    }

    private func backupFile(_ accounts: [Account]) throws -> URL {
        let url = try makeScratchDirectory().appendingPathComponent("tessera-backup.json")
        try BackupExport.write(accounts, password: Self.password, argon2: TestArgon2(), to: url)
        return url
    }

    func testAWrongBackupPasswordChangesNothing() async throws {
        let rig = try makeModelRig()
        let (model, id) = try await recoveringModel(rig)
        let before = try untouched(rig, model, key: id)
        let url = try backupFile([account("GitHub")])

        let outcome = await model.openBackup(at: url, password: "not-the-password")

        guard case .failed = outcome else { return XCTFail("\(outcome)") }
        XCTAssertEqual(try untouched(rig, model, key: id), before)
    }

    func testADamagedBackupChangesNothing() async throws {
        let rig = try makeModelRig()
        let (model, id) = try await recoveringModel(rig)
        let before = try untouched(rig, model, key: id)
        let url = try makeScratchDirectory().appendingPathComponent("tessera-backup.json")
        try Data("{\"version\":1,\"kdf\":".utf8).write(to: url)

        let outcome = await model.openBackup(at: url, password: Self.password)

        guard case .failed = outcome else { return XCTFail("\(outcome)") }
        XCTAssertEqual(try untouched(rig, model, key: id), before)
    }

    func testAnOpenedBackupCountsItsAccountsAndChangesNothingUntilConfirmed() async throws {
        let rig = try makeModelRig()
        let (model, id) = try await recoveringModel(rig)
        let before = try untouched(rig, model, key: id)
        let url = try backupFile([account("GitHub"), account("GitLab"), account("Old", trashedAt: 1_800_000_000)])

        let outcome = await model.openBackup(at: url, password: Self.password)

        guard case .opened(let backup) = outcome else { return XCTFail("\(outcome)") }
        XCTAssertEqual(backup.file, url)
        XCTAssertEqual(backup.accounts.map(\.issuer).sorted(), ["GitHub", "GitLab"])
        XCTAssertEqual(UserMessage.resetAndRestoreSummary(fileName: url.lastPathComponent, accounts: 2),
                       "tessera-backup.json holds 2 accounts.")
        XCTAssertEqual(try untouched(rig, model, key: id), before)
    }

    func testAConfirmedRestoreTrashesTheOldVaultAndPutsTheAccountsInTheNewOne() async throws {
        let rig = try makeModelRig()
        let (model, _) = try await recoveringModel(rig)
        let url = try backupFile([account("GitHub"), account("GitLab")])
        guard case .opened(let backup) = await model.openBackup(at: url, password: Self.password) else {
            return XCTFail("backup didn't open")
        }

        let outcome = await model.resetAndRestore(backup)
        await model.settlePendingCommits()

        XCTAssertEqual(outcome, .restored(2))
        XCTAssertEqual(rig.trash.moved.first?.lastPathComponent, "0-vault.json")
        XCTAssertFalse(model.needsRecovery)
        XCTAssertFalse(model.isLocked)
        XCTAssertEqual(model.vaultAccounts.map(\.issuer).sorted(), ["GitHub", "GitLab"])
        let reopened = try await rig.openedModel()
        XCTAssertEqual(reopened.vaultAccounts.map(\.issuer).sorted(), ["GitHub", "GitLab"])
    }

    func testALockAfterTheBackupOpensDiscardsItAndResetsNothing() async throws {
        let rig = try makeModelRig()
        let model = try await rig.openedModel()
        let before = try rig.fileBytes()
        let url = try backupFile([account("GitHub")])
        guard case .opened(let backup) = await model.openBackup(at: url, password: Self.password) else {
            return XCTFail("backup didn't open")
        }
        model.lock()

        let outcome = await model.resetAndRestore(backup)

        XCTAssertEqual(outcome, .failed(UserMessage.backupClosedByLock))
        XCTAssertTrue(rig.trash.moved.isEmpty)
        XCTAssertEqual(try rig.fileBytes(), before)
    }

    func testACancelledOwnerCheckRestoresNothing() async throws {
        let rig = try makeModelRig()
        let model = try await rig.openedModel()
        let before = try rig.fileBytes()
        let url = try backupFile([account("GitHub")])
        model.lock()
        guard case .opened(let backup) = await model.openBackup(at: url, password: Self.password) else {
            return XCTFail("backup didn't open")
        }
        rig.authenticator.fail(with: .userCancel)

        let outcome = await model.resetAndRestore(backup)

        XCTAssertNil(outcome)
        XCTAssertTrue(rig.trash.moved.isEmpty)
        XCTAssertEqual(try rig.fileBytes(), before)
    }
}
