import XCTest
import TesseraCore
import TesseraArgon2
@testable import Tessera

final class SheetsPasswordRuleTests: XCTestCase {
    func testShortPasswordIsRejected() {
        XCTAssertEqual(PasswordRule.issue(password: "1234567", confirm: "1234567"), .tooShort)
    }

    func testMinimumLengthPasswordIsAccepted() {
        XCTAssertNil(PasswordRule.issue(password: "12345678", confirm: "12345678"))
    }

    func testMismatchIsReportedAfterLength() {
        XCTAssertEqual(PasswordRule.issue(password: "12345678", confirm: "12345679"), .mismatch)
        XCTAssertEqual(PasswordRule.issue(password: "12345678", confirm: ""), .mismatch)
    }

    func testNoVisibleIssueUntilConfirmationIsTyped() {
        XCTAssertNil(PasswordRule.visibleIssue(password: "abc", confirm: ""))
        XCTAssertEqual(PasswordRule.visibleIssue(password: "abc", confirm: "abc"), .tooShort)
    }

    func testIssueText() {
        XCTAssertEqual(PasswordRule.text(for: .tooShort, noun: "password"), "Use at least 8 characters.")
        XCTAssertEqual(PasswordRule.text(for: .mismatch, noun: "passphrase"), "The passphrases don’t match.")
    }
}

final class SheetsDuplicateScanTests: XCTestCase {
    private func account(_ id: String, _ issuer: String, _ name: String, secret: String = "12345678901234567890") -> Account {
        Account(id: id, type: .totp, issuer: issuer, account: name, secret: Data(secret.utf8))
    }

    private func key(_ a: Account) -> String { "\(a.issuer)|\(a.account)|\(a.secret.base64EncodedString())" }

    func testKeepsFirstCopyAndReturnsLaterOnes() {
        let list = [account("1", "GitHub", "a"), account("2", "AWS", "b"),
                    account("3", "GitHub", "a"), account("4", "GitHub", "a")]
        XCTAssertEqual(DuplicateScan.redundant(in: list, key: key).map(\.id), ["3", "4"])
    }

    func testDifferentSecretIsNotADuplicate() {
        let list = [account("1", "GitHub", "a"), account("2", "GitHub", "a", secret: "abcdefghij1234567890")]
        XCTAssertTrue(DuplicateScan.redundant(in: list, key: key).isEmpty)
    }

    func testConfirmationNamesSingleAccount() {
        let c = DuplicateScan.confirmation(for: [account("3", "GitHub", "octocat")])
        XCTAssertEqual(c.title, "Move 1 duplicate account to the Trash?")
        XCTAssertEqual(c.action, "Move to Trash")
        XCTAssertEqual(c.message, "Moves the later copy of GitHub (octocat) to the Trash. The first copy of each stays.")
    }

    func testConfirmationCountsAccountsBeyondTheList() {
        let removed = (1...6).map { account("\($0)", "Issuer\($0)", "") }
        let c = DuplicateScan.confirmation(for: removed)
        XCTAssertEqual(c.title, "Move 6 duplicate accounts to the Trash?")
        XCTAssertEqual(c.action, "Move to Trash")
        XCTAssertTrue(c.message.contains("Issuer4"))
        XCTAssertFalse(c.message.contains("Issuer5"))
        XCTAssertTrue(c.message.contains("2 more"))
    }

    @MainActor
    func testModelPreviewMatchesRemoval() throws {
        let model = AppModel(demo: .empty)
        model.vaultAccounts = [account("1", "GitHub", "a"), account("2", "GitHub", "A")]
        XCTAssertEqual(model.duplicatesToRemove.map(\.id), ["2"])
    }
}

final class SheetsResetConfirmationTests: XCTestCase {
    func testExternalVaultDisconnectsWithoutDeleting() {
        let c = ResetConfirmation(isExternal: true, vaultName: "~/vault.json", accountCount: 3, lastBackup: nil, copies: [])
        XCTAssertEqual(c.action, "Disconnect Vault")
        XCTAssertTrue(c.message.contains("~/vault.json"))
        XCTAssertTrue(c.message.contains("isn’t deleted"))
    }

    func testBuiltInVaultNamesWhatIsDeletedAndMissingBackup() {
        let c = ResetConfirmation(isExternal: false, vaultName: "Tessera’s vault", accountCount: 2, lastBackup: nil, copies: [])
        XCTAssertEqual(c.title, "Reset Tessera?")
        XCTAssertEqual(c.action, "Delete Vault")
        XCTAssertTrue(c.message.hasPrefix("Moves Tessera’s vault, with its 2 accounts, to the Trash and deletes its key in this Mac’s Keychain."))
        XCTAssertTrue(c.message.contains("No backup of this vault is on record. Export one first"))
    }

    func testLockedVaultWithoutBackupSaysAccountsCannotBeRecovered() {
        let c = ResetConfirmation(isExternal: false, vaultName: "v.json", accountCount: nil, lastBackup: nil, copies: [])
        XCTAssertTrue(c.message.hasPrefix("Moves v.json to the Trash"))
        XCTAssertTrue(c.message.hasSuffix("Without one, its accounts can’t be recovered."))
    }

    func testCopiesOfTheBuiltInVaultAreNamed() {
        let both = ResetConfirmation(isExternal: false, vaultName: "v.json", accountCount: 1, lastBackup: nil,
                                     copies: [.backup, .rollback])
        XCTAssertTrue(both.message.contains("Its previous version and its copy from before the key change go to the Trash too."))
        let backup = ResetConfirmation(isExternal: false, vaultName: "v.json", accountCount: 1, lastBackup: nil,
                                       copies: [.backup])
        XCTAssertTrue(backup.message.contains("Its previous version goes to the Trash too."))
        let rollback = ResetConfirmation(isExternal: false, vaultName: "v.json", accountCount: 1, lastBackup: nil,
                                         copies: [.rollback])
        XCTAssertTrue(rollback.message.contains("Its copy from before the key change goes to the Trash too."))
        let external = ResetConfirmation(isExternal: true, vaultName: "v.json", accountCount: 1, lastBackup: nil,
                                         copies: [.backup])
        XCTAssertFalse(external.message.contains("Trash"))
    }

    func testRecordedBackupIsNamed() {
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let c = ResetConfirmation(isExternal: false, vaultName: "v.json", accountCount: 1, lastBackup: date, copies: [])
        XCTAssertTrue(c.message.contains("with its 1 account, to the Trash"))
        XCTAssertTrue(c.message.contains("Last backup exported \(date.formatted(date: .abbreviated, time: .shortened))."))
    }
}

final class SheetsBackupLedgerTests: XCTestCase {
    private var suite = ""
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        suite = "tessera.tests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
        super.tearDown()
    }

    func testRecordsAndForgetsPerVaultPath() {
        let ledger = BackupLedger(defaults: defaults)
        XCTAssertNil(ledger.lastExport(forVaultAt: "/a.json"))
        let when = Date(timeIntervalSince1970: 1_800_000_000)
        ledger.recordExport(forVaultAt: "/a.json", at: when)
        XCTAssertEqual(ledger.lastExport(forVaultAt: "/a.json"), when)
        XCTAssertNil(ledger.lastExport(forVaultAt: "/b.json"))
        ledger.forget(vaultAt: "/a.json")
        XCTAssertNil(ledger.lastExport(forVaultAt: "/a.json"))
    }
}

final class SheetsBackupFileTests: XCTestCase {
    private let sample = Account(id: "1", type: .totp, issuer: "GitHub", account: "a",
                                 secret: Data("12345678901234567890".utf8))

    func testRejectsNonBackupData() {
        XCTAssertEqual(BackupFile.problem(in: Data("{\"accounts\":[]}".utf8)),
                       "That file isn’t a Tessera backup.")
    }

    func testRejectsEnvelopeWithoutPasswordWrap() throws {
        var envelope = try Envelope.createUnwrapped(accounts: [sample]).0
        try envelope.addSecureEnclaveWrap(VaultWrap.secureEnclave(keyID: Data(repeating: 1, count: 16),
                                                                  nonce: Data(repeating: 2, count: XChaCha.nonceSize),
                                                                  ct: Data(repeating: 3, count: 48)))
        let data = try envelope.encoded()
        XCTAssertNotNil(BackupFile.problem(in: data))
    }

    func testAcceptsPasswordWrappedBackup() throws {
        let data = try Envelope.create(accounts: [sample], passphrase: "correct-horse", argon2: Argon2Reference()).encoded()
        XCTAssertNil(BackupFile.problem(in: data))
    }

    func testExportWriteFailureSaysWhatToDo() {
        let url = URL(fileURLWithPath: "/tmp/tessera-backup.json")
        let export = UserMessage.text(for: CocoaError(.fileWriteNoPermission), context: .export, url: url)
        XCTAssertTrue(export.hasPrefix("Couldn’t save to tessera-backup.json:"))
        XCTAssertTrue(export.hasSuffix(" Choose another folder."))
        let save = UserMessage.text(for: CocoaError(.fileWriteNoPermission), context: .save, url: url)
        XCTAssertFalse(save.hasSuffix(" Choose another folder."))
    }

    func testSaveFailureStatesTheReasonOnce() {
        let url = URL(fileURLWithPath: "/tmp/tessera-backup.json")
        let error = CocoaError(.fileWriteNoPermission, userInfo: [NSFilePathErrorKey: url.path])
        let text = UserMessage.text(for: error, context: .save, url: url)
        XCTAssertEqual(text, "Couldn’t save to tessera-backup.json: \((error as NSError).localizedFailureReason ?? "")")
        XCTAssertFalse(text.contains((error as NSError).localizedDescription))
        XCTAssertEqual(text.components(separatedBy: "tessera-backup.json").count, 2)
    }

    func testSaveFailureFallsBackToThePOSIXReason() {
        let url = URL(fileURLWithPath: "/tmp/tessera-backup.json")
        let error = CocoaError(.fileWriteUnknown, userInfo: [NSUnderlyingErrorKey: POSIXError(.ENOSPC)])
        XCTAssertEqual(UserMessage.text(for: error, context: .save, url: url),
                       "Couldn’t save to tessera-backup.json: \(String(cString: strerror(ENOSPC))).")
    }

    func testSaveFailureWithNoReasonNamesTheFileOnly() {
        let url = URL(fileURLWithPath: "/tmp/tessera-backup.json")
        XCTAssertEqual(UserMessage.text(for: CocoaError(.fileWriteUnknown), context: .save, url: url),
                       "Couldn’t save to tessera-backup.json.")
    }

    func testRestoreOutcomeLines() {
        XCTAssertEqual(BackupRestoreOutcome.restored(1).line, "Restored 1 account.")
        XCTAssertEqual(BackupRestoreOutcome.restored(3).line, "Restored 3 accounts.")
        XCTAssertEqual(BackupRestoreOutcome.nothingNew(1).line, "The account in this backup is already in your vault.")
        XCTAssertEqual(BackupRestoreOutcome.nothingNew(4).line, "All 4 accounts in this backup are already in your vault.")
        XCTAssertEqual(BackupRestoreOutcome.nothingNew(0).line, "This backup has no accounts to restore.")
        XCTAssertNil(BackupRestoreOutcome.failed("x").line)
    }

    func testFileOverTheInputLimitIsRefused() throws {
        let url = try makeScratchDirectory().appendingPathComponent("big.json")
        XCTAssertTrue(FileManager.default.createFile(atPath: url.path, contents: nil))
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: UInt64(Importers.maxInputBytes + 1))
        try handle.close()

        XCTAssertEqual(BackupFile.problem(at: url),
                       UserMessage.text(for: InputLimitError(fileName: "big.json", limit: .fileBytes)))
    }

    func testMissingFileNamesTheFile() throws {
        let url = try makeScratchDirectory().appendingPathComponent("gone.json")
        XCTAssertEqual(BackupFile.problem(at: url), "Couldn’t read gone.json.")
    }
}

@MainActor
final class SheetsBackupRestoreTests: XCTestCase {
    private static let password = "backup-password"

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

    func testRestoreAddsLiveAccountsOnly() async throws {
        let rig = try makeModelRig()
        let model = try await rig.openedModel()
        let url = try backupFile([account("GitHub"), account("Old", trashedAt: 1_800_000_000)])

        let outcome = await model.restoreBackup(from: url, password: Self.password)

        XCTAssertEqual(outcome, .restored(1))
        XCTAssertEqual(model.vaultAccounts.map(\.issuer), ["GitHub"])
        XCTAssertTrue(model.trashedAccounts.isEmpty)
    }

    func testRestoreOfOnlyTrashedAccountsAddsNothing() async throws {
        let rig = try makeModelRig()
        let model = try await rig.openedModel()
        let url = try backupFile([account("Old", trashedAt: 1_800_000_000)])

        let outcome = await model.restoreBackup(from: url, password: Self.password)

        XCTAssertEqual(outcome, .nothingNew(0))
        XCTAssertTrue(model.vaultAccounts.isEmpty)
    }

    func testRestoreRefusesAFileOverTheInputLimit() async throws {
        let rig = try makeModelRig()
        let model = try await rig.openedModel()
        let url = try makeScratchDirectory().appendingPathComponent("big.json")
        XCTAssertTrue(FileManager.default.createFile(atPath: url.path, contents: nil))
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: UInt64(Importers.maxInputBytes + 1))
        try handle.close()

        let outcome = await model.restoreBackup(from: url, password: Self.password)

        XCTAssertEqual(outcome, .failed(UserMessage.text(for: InputLimitError(fileName: "big.json", limit: .fileBytes))))
    }

    func testExportKeepsTrashedAccounts() async throws {
        let rig = try makeModelRig()
        let model = try await rig.openedModel()
        let added = [account("GitHub"), account("Old", trashedAt: 1_800_000_000)]
        let trashed = added[1]
        XCTAssertTrue(model.mutate { $0.append(contentsOf: added) })
        await model.settlePendingCommits()
        let url = try makeScratchDirectory().appendingPathComponent("tessera-backup.json")

        let outcome = await model.exportBackup(to: url, password: Self.password)

        XCTAssertEqual(outcome, .saved(url))
        let exported = try Envelope.decode(Data(contentsOf: url)).open(passphrase: Self.password, argon2: TestArgon2())
        XCTAssertEqual(Set(exported.map(\.issuer)), ["GitHub", "Old"])
        XCTAssertEqual(exported.first { $0.issuer == "Old" }?.deletedAt, trashed.deletedAt)
    }

    func testAnExportOverTheVaultSizeLimitSavesNoFileAndSaysSo() async throws {
        let rig = try makeModelRig()
        let model = try await rig.openedModel()
        let added = [account("GitHub"), account("Old", trashedAt: 1_800_000_000)]
        XCTAssertTrue(model.mutate { $0.append(contentsOf: added) })
        await model.settlePendingCommits()
        let dir = try makeScratchDirectory()
        let url = dir.appendingPathComponent("tessera-backup.json")
        lowerVaultSizeLimit(to: 1)

        let outcome = await model.exportBackup(to: url, password: Self.password)

        XCTAssertEqual(outcome, .failed("Couldn’t save tessera-backup.json: it would be larger than Tessera can open. "
            + "Empty the Trash, then export again."))
        XCTAssertEqual(folderNames(dir), [])
        XCTAssertEqual(UserMessage.text(for: VaultWriteError.tooLarge(url, size: 2, limit: 1), context: .save),
                       "This change would make tessera-backup.json larger than Tessera can open, so nothing was "
                        + "changed. Import fewer accounts, or empty the Trash.")
    }
}

final class SheetsSettingsTabHeightTests: XCTestCase {
    func testTabGrowsByEachVisibleResultLine() {
        XCTAssertEqual(SettingsTabHeight.height(base: 380, showing: []), 380)
        XCTAssertEqual(SettingsTabHeight.height(base: 380, showing: [.info("a"), .info("b")]),
                       380 + 2 * SettingsTabHeight.infoLine)
        XCTAssertEqual(SettingsTabHeight.height(base: 380, showing: [.info("a"), .failure("b")]),
                       380 + SettingsTabHeight.infoLine + SettingsTabHeight.failureLine)
    }

    func testFailureLineGetsRoomForWrappedText() {
        XCTAssertGreaterThan(SettingsTabHeight.failureLine, SettingsTabHeight.infoLine)
    }
}

final class SheetsVaultReachTests: XCTestCase {
    @MainActor
    func testVaultWithoutRecoveryPassphraseOpensOnThisMacOnly() {
        XCTAssertTrue(AppModel(demo: .populated).opensOnThisMacOnly)
    }

    @MainActor
    func testLockedVaultMakesNoClaim() {
        XCTAssertFalse(AppModel(demo: .locked).opensOnThisMacOnly)
    }
}
