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

        XCTAssertEqual(outcome, .closed(UserMessage.backupClosed(by: .locked)))
        XCTAssertTrue(rig.authenticator.reasons.isEmpty)
        XCTAssertTrue(rig.trash.moved.isEmpty)
        XCTAssertEqual(try rig.fileBytes(), before)
    }

    func testAnUnlockAfterTheBackupOpensDiscardsItAndResetsNothing() async throws {
        let rig = try makeModelRig()
        let model = try await rig.openedModel()
        let before = try rig.fileBytes()
        let key = try rig.thisMacKey(rig.fileEnvelope())
        let url = try backupFile([account("GitHub")])
        model.lock()
        guard case .opened(let backup) = await model.openBackup(at: url, password: Self.password) else {
            return XCTFail("backup didn't open")
        }
        await model.open()
        XCTAssertFalse(model.isLocked)

        let outcome = await model.resetAndRestore(backup)

        XCTAssertEqual(outcome, .closed(UserMessage.backupClosed(by: .unlocked)))
        XCTAssertTrue(rig.trash.moved.isEmpty)
        XCTAssertEqual(try rig.fileBytes(), before)
        XCTAssertTrue(rig.hasItem(key.id))
    }

    func testALockWhileTheResetReadsTheVaultResetsNothing() async throws {
        let rig = try makeModelRig()
        let model = try await rig.openedModel()
        let before = try rig.fileBytes()
        let key = try rig.thisMacKey(rig.fileEnvelope())
        let url = try backupFile([account("GitHub")])
        guard case .opened(let backup) = await model.openBackup(at: url, password: Self.password) else {
            return XCTFail("backup didn't open")
        }
        rig.hold.hold(.read)

        let reset = Task { await model.resetAndRestore(backup) }
        await waitUntil { rig.hold.waiting(.read) == 1 }
        model.lock()
        rig.hold.release(.read)
        let outcome = await reset.value

        XCTAssertEqual(outcome, .closed(UserMessage.backupClosed(by: .locked)))
        XCTAssertTrue(rig.trash.moved.isEmpty)
        XCTAssertEqual(try rig.fileBytes(), before)
        XCTAssertTrue(rig.hasItem(key.id))
        XCTAssertEqual(rig.registry.ids(for: rig.vaultPath), [key.id])
    }

    func testSwitchingToTheBuiltInVaultDuringTheOwnerCheckResetsNeitherVault() async throws {
        let rig = try makeModelRig()
        let builtIn = try await rig.openedModel()
        builtIn.lock()
        let builtInBytes = try rig.fileBytes()
        let key = try rig.thisMacKey(rig.fileEnvelope())
        let external = try sharedVault(rig)
        let externalBytes = try Data(contentsOf: external)
        let model = rig.makeModel()
        XCTAssertTrue(model.store.setExternal(external))
        model.lock()
        let url = try backupFile([account("GitHub")])
        guard case .opened(let backup) = await model.openBackup(at: url, password: Self.password) else {
            return XCTFail("backup didn't open")
        }
        rig.hold.hold(.ownerCheck)

        let reset = Task { await model.resetAndRestore(backup) }
        await waitUntil { rig.hold.waiting(.ownerCheck) == 1 }
        model.useBuiltInVault()
        rig.hold.release(.ownerCheck)
        let outcome = await reset.value
        await model.settlePendingCommits()

        XCTAssertEqual(outcome, .closed(UserMessage.backupClosed(by: .switchedVault)))
        XCTAssertTrue(rig.trash.moved.isEmpty)
        XCTAssertEqual(try rig.fileBytes(), builtInBytes)
        XCTAssertEqual(try Data(contentsOf: external), externalBytes)
        XCTAssertTrue(rig.hasItem(key.id))
    }

    func testRestoringWithAResetOfASharedVaultAddsTheAccountsToTheBuiltInVault() async throws {
        let rig = try makeModelRig()
        let builtIn = try await rig.openedModel()
        builtIn.addAccount(VaultFixture.account("", issuer: "Keep", account: "me"))
        await builtIn.settlePendingCommits()
        builtIn.lock()
        let external = try sharedVault(rig)
        let externalBytes = try Data(contentsOf: external)
        let model = rig.makeModel()
        XCTAssertTrue(model.store.setExternal(external))
        let url = try backupFile([account("GitHub"), account("GitLab")])
        guard case .opened(let backup) = await model.openBackup(at: url, password: Self.password) else {
            return XCTFail("backup didn't open")
        }
        XCTAssertEqual(model.resetAndRestoreAfter, UserMessage.resetAndRestoreIntoBuiltIn)

        let outcome = await model.resetAndRestore(backup)
        await model.settlePendingCommits()

        XCTAssertEqual(outcome, .restored(2))
        XCTAssertFalse(model.store.isExternal)
        XCTAssertTrue(rig.trash.moved.isEmpty)
        XCTAssertEqual(try Data(contentsOf: external), externalBytes)
        XCTAssertEqual(model.vaultAccounts.map(\.issuer).sorted(), ["GitHub", "GitLab", "Keep"])
    }

    func testRestoringWithAResetOfASharedVaultWithoutABuiltInVaultStartsOne() throws {
        let rig = try makeModelRig()
        let model = rig.makeModel()
        XCTAssertTrue(model.store.setExternal(try sharedVault(rig)))

        XCTAssertEqual(model.resetAndRestoreAfter, UserMessage.resetAndRestoreAfter)
    }

    func testRestoringWithAResetOfTheBuiltInVaultStartsANewOne() async throws {
        let rig = try makeModelRig()
        let model = try await rig.openedModel()

        XCTAssertEqual(model.resetAndRestoreAfter, UserMessage.resetAndRestoreAfter)
    }

    func testAResetOfASharedVaultIntoALockedBuiltInVaultSaysTheBackupWasNotAdded() async throws {
        let rig = try makeModelRig()
        let builtIn = try Envelope.create(accounts: KeyFixture.accounts, passphrase: "built-in-passphrase-1",
                                          argon2: rig.argon2)
        try rig.writeBytes(try builtIn.encoded(), to: rig.vaultURL)
        let builtInBytes = try rig.fileBytes()
        let model = rig.makeModel()
        XCTAssertTrue(model.store.setExternal(try sharedVault(rig)))
        let url = try backupFile([account("GitHub")])
        let backupBytes = try Data(contentsOf: url)
        guard case .opened(let backup) = await model.openBackup(at: url, password: Self.password) else {
            return XCTFail("backup didn't open")
        }

        let outcome = await model.resetAndRestore(backup)
        await model.settlePendingCommits()

        XCTAssertNil(outcome)
        XCTAssertFalse(model.store.isExternal)
        XCTAssertTrue(model.isLocked)
        XCTAssertTrue(model.needsPassphrase)
        XCTAssertEqual(model.errorMessage, UserMessage.backupNotRestored(fileName: "tessera-backup.json"))
        XCTAssertEqual(try Data(contentsOf: url), backupBytes)
        XCTAssertEqual(try rig.fileBytes(), builtInBytes)
    }

    func testAResetOfTheBuiltInVaultThatEndsLockedSaysTheBackupWasNotAdded() async throws {
        let rig = try makeModelRig()
        let (model, _) = try await recoveringModel(rig)
        let url = try backupFile([account("GitHub")])
        let backupBytes = try Data(contentsOf: url)
        guard case .opened(let backup) = await model.openBackup(at: url, password: Self.password) else {
            return XCTFail("backup didn't open")
        }
        rig.hold.hold(.read)

        let reset = Task { await model.resetAndRestore(backup) }
        await lockWhileTheNewVaultOpens(rig, model)
        let outcome = await reset.value
        await model.settlePendingCommits()

        XCTAssertNil(outcome)
        XCTAssertTrue(model.isLocked)
        XCTAssertFalse(rig.trash.moved.isEmpty)
        XCTAssertEqual(model.errorMessage, UserMessage.backupNotRestored(fileName: "tessera-backup.json"))
        XCTAssertEqual(try Data(contentsOf: url), backupBytes)
    }

    func testAResetWithoutABackupThatEndsLockedAddsNoBackupMessage() async throws {
        let rig = try makeModelRig()
        let (model, _) = try await recoveringModel(rig)
        rig.hold.hold(.read)

        let reset = Task { await model.resetVault() }
        await lockWhileTheNewVaultOpens(rig, model)
        await reset.value
        await model.settlePendingCommits()

        XCTAssertTrue(model.isLocked)
        XCTAssertFalse(rig.trash.moved.isEmpty)
        XCTAssertNil(model.errorMessage)
    }

    private func lockWhileTheNewVaultOpens(_ rig: ModelRig, _ model: AppModel) async {
        await waitUntil { rig.hold.waiting(.read) == 1 }
        rig.hold.release(.read)
        rig.hold.hold(.read)
        await waitUntil { rig.hold.waiting(.read) == 1 }
        model.lock()
        rig.hold.release(.read)
    }

    private func sharedVault(_ rig: ModelRig) throws -> URL {
        let external = rig.directory.appendingPathComponent("shared.json")
        let envelope = try Envelope.create(accounts: KeyFixture.accounts, passphrase: "cli-passphrase-1",
                                           argon2: rig.argon2)
        try rig.writeBytes(try envelope.encoded(), to: external)
        return external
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
