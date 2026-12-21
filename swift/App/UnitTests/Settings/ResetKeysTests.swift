import Foundation
import TesseraCore
import XCTest
@testable import Tessera

@MainActor
final class ResetKeysTests: XCTestCase {
    func testResetTrashesTheVaultBackupAndRollbackCopyDeletesTheKeysAndKeepsTheLockFile() async throws {
        let rig = try makeModelRig()
        let model = try await rig.openedModel()
        let oldDEK = try XCTUnwrap(model.dek)
        let old = try rig.thisMacKey(rig.fileEnvelope())
        let vaultBytes = try rig.fileBytes()
        try rig.writeBytes(Data("backup".utf8), to: rig.backupURL)
        try rig.rollback.save(Data("rollback".utf8), for: rig.vaultPath)
        let rollbackName = try XCTUnwrap(rig.rollback.pending(for: rig.vaultPath)).lastPathComponent
        if !FileManager.default.fileExists(atPath: rig.lockURL.path) { try rig.writeBytes(Data(), to: rig.lockURL) }

        await model.resetVault()
        await model.settlePendingCommits()

        let trashed = rig.trash.moved
        XCTAssertEqual(trashed.map(\.lastPathComponent),
                       ["0-vault.json", "1-\(rig.backupURL.lastPathComponent)", "2-\(rollbackName)"])
        XCTAssertEqual(try trashed.map { try Data(contentsOf: $0) },
                       [vaultBytes, Data("backup".utf8), Data("rollback".utf8)])
        XCTAssertNil(model.notice)
        XCTAssertFalse(rig.hasItem(old.id))
        XCTAssertFalse(rig.registry.ids(for: rig.vaultPath).contains(old.id))
        XCTAssertFalse(FileManager.default.fileExists(atPath: rig.backupURL.path))
        XCTAssertNil(rig.rollback.pending(for: rig.vaultPath))
        XCTAssertTrue(FileManager.default.fileExists(atPath: rig.lockURL.path))

        XCTAssertFalse(model.isLocked)
        let envelope = try rig.fileEnvelope()
        let new = try rig.thisMacKey(envelope)
        XCTAssertNotEqual(new.id, old.id)
        XCTAssertEqual(rig.registry.ids(for: rig.vaultPath), [new.id])
        XCTAssertNotEqual(model.dek, oldDEK)
        XCTAssertEqual(try rig.thisMacDEK(envelope), model.dek)
        XCTAssertTrue(model.accounts.isEmpty)
    }

    func testResetFromADamagedVaultStartsOver() async throws {
        let rig = try makeModelRig()
        _ = try await rig.openedModel()
        let old = try rig.thisMacKey(rig.fileEnvelope())
        try rig.writeBytes(Data("not a vault".utf8))
        let model = rig.makeModel()
        await model.open()
        XCTAssertNotNil(model.damagedVault)

        await model.resetVault()
        await model.settlePendingCommits()

        XCTAssertFalse(model.isLocked)
        XCTAssertNil(model.damagedVault)
        XCTAssertNil(model.errorMessage)
        XCTAssertFalse(rig.hasItem(old.id))
        let envelope = try rig.fileEnvelope()
        XCTAssertNotEqual(try rig.thisMacKey(envelope).id, old.id)
        XCTAssertEqual(try rig.thisMacDEK(envelope), model.dek)
    }

    func testResetOfAVaultANewerTesseraSavedIsRefusedAndChangesNothing() async throws {
        let rig = try makeModelRig()
        _ = try await rig.openedModel()
        let old = try rig.thisMacKey(rig.fileEnvelope())
        let text = String(decoding: try rig.fileBytes(), as: UTF8.self)
        let newer = Data(text.replacingOccurrences(of: #""version":\s*[0-9]+"#, with: #""version":3"#,
                                                   options: .regularExpression).utf8)
        try rig.writeBytes(newer)
        try rig.writeBytes(Data("backup".utf8), to: rig.backupURL)
        let model = rig.makeModel()
        await model.open()
        XCTAssertNotNil(model.newerFormatVault)
        XCTAssertFalse(model.canReset)
        model.lock()

        await model.resetVault()
        await model.settlePendingCommits()

        XCTAssertTrue(rig.trash.moved.isEmpty)
        XCTAssertEqual(try rig.fileBytes(), newer)
        XCTAssertEqual(try Data(contentsOf: rig.backupURL), Data("backup".utf8))
        XCTAssertTrue(rig.hasItem(old.id))
        XCTAssertEqual(rig.registry.ids(for: rig.vaultPath), [old.id])
        XCTAssertTrue(model.isLocked)
        XCTAssertNotNil(model.newerFormatVault)
        XCTAssertNil(model.errorMessage)
        XCTAssertTrue(rig.authenticator.reasons.isEmpty)
    }

    func testResetRereadsTheFileAndRefusesAVaultANewerTesseraSavedSinceItOpened() async throws {
        let rig = try makeModelRig()
        let model = try await rig.openedModel()
        let old = try rig.thisMacKey(rig.fileEnvelope())
        let text = String(decoding: try rig.fileBytes(), as: UTF8.self)
        let newer = Data(text.replacingOccurrences(of: #""version":\s*[0-9]+"#, with: #""version":3"#,
                                                   options: .regularExpression).utf8)
        try rig.writeBytes(newer)
        model.lock()

        await model.resetVault()
        await model.settlePendingCommits()

        XCTAssertTrue(rig.trash.moved.isEmpty)
        XCTAssertEqual(try rig.fileBytes(), newer)
        XCTAssertTrue(rig.hasItem(old.id))
        XCTAssertEqual(rig.registry.ids(for: rig.vaultPath), [old.id])
        XCTAssertNotNil(model.newerFormatVault)
        XCTAssertFalse(model.canReset)
        XCTAssertEqual(model.errorMessage, UserMessage.resetNeedsUpdate)
    }

    func testResetOfAnExternalVaultOnlyForgetsItsLocation() async throws {
        let rig = try makeModelRig()
        let external = rig.directory.appendingPathComponent("shared.json")
        let argon2 = rig.argon2
        let envelope = try Envelope.create(accounts: KeyFixture.accounts, passphrase: "cli-passphrase-1", argon2: argon2)
        try rig.writeBytes(try envelope.encoded(), to: external)
        let bytes = try Data(contentsOf: external)
        let model = rig.makeModel()
        XCTAssertTrue(model.store.setExternal(external))
        XCTAssertTrue(model.store.isExternal)

        await model.resetVault()
        await model.settlePendingCommits()

        XCTAssertFalse(model.store.isExternal)
        XCTAssertNil(rig.defaults.data(forKey: VaultStore.bookmarkKey))
        XCTAssertEqual(try Data(contentsOf: external), bytes)
        XCTAssertEqual(model.store.vaultURL, rig.vaultURL)
    }

    #if DEBUG
    func testResetOfTheDebugEnvironmentVaultOnlyForgetsIt() async throws {
        let rig = try makeModelRig()
        let cli = rig.directory.appendingPathComponent("cli/vault.json")
        try FileManager.default.createDirectory(at: cli.deletingLastPathComponent(), withIntermediateDirectories: true)
        var dependencies = rig.dependencies
        dependencies.environment = [VaultStore.environmentKey: cli.path]
        let model = AppModel(dependencies: dependencies)
        await model.open()
        await model.settlePendingCommits()
        XCTAssertFalse(model.isLocked)
        XCTAssertTrue(model.store.isExternal)
        XCTAssertEqual(model.resetConfirmation().action, "Disconnect Vault")
        let bytes = try Data(contentsOf: cli)
        let key = try rig.thisMacKey(Envelope.decode(bytes))

        await model.resetVault()
        await model.settlePendingCommits()

        XCTAssertTrue(rig.trash.moved.isEmpty)
        XCTAssertEqual(try Data(contentsOf: cli), bytes)
        XCTAssertTrue(rig.hasItem(key.id))
        XCTAssertEqual(rig.registry.ids(for: SEKeyRegistry.normalizedPath(cli.path)), [key.id])
    }
    #endif

    func testResetMovesTheVaultFileToTheTrash() async throws {
        let rig = try makeModelRig()
        let model = try await rig.openedModel()
        let bytes = try rig.fileBytes()

        await model.resetVault()
        await model.settlePendingCommits()

        XCTAssertEqual(rig.trash.moved.count, 1)
        XCTAssertEqual(try Data(contentsOf: try XCTUnwrap(rig.trash.moved.first)), bytes)
        XCTAssertNotEqual(try rig.fileBytes(), bytes)
    }

    func testResetThatCannotMoveTheFileChangesNothingAndSaysSo() async throws {
        let rig = try makeModelRig()
        let model = try await rig.openedModel()
        let bytes = try rig.fileBytes()
        let old = try rig.thisMacKey(rig.fileEnvelope())
        let failure = CocoaError(.fileWriteNoPermission)
        rig.trash.fail(with: failure)

        await model.resetVault()
        await model.settlePendingCommits()

        XCTAssertEqual(model.notice, .failure("Couldn’t move vault.json to the Trash, so nothing was reset. "
                                              + ((failure as NSError).localizedFailureReason ?? "")))
        XCTAssertFalse(model.isLocked)
        XCTAssertEqual(try rig.fileBytes(), bytes)
        XCTAssertTrue(rig.hasItem(old.id))
        XCTAssertEqual(rig.registry.ids(for: rig.vaultPath), [old.id])
        XCTAssertTrue(rig.trash.moved.isEmpty)
    }

    func testResetOfALockedVaultThatCannotMoveTheFileShowsTheReasonOnTheLockScreen() async throws {
        let rig = try makeModelRig()
        _ = try await rig.openedModel()
        try rig.writeBytes(Data("not a vault".utf8))
        let model = rig.makeModel()
        await model.open()
        rig.trash.fail(with: CocoaError(.fileWriteVolumeReadOnly))

        await model.resetVault()

        XCTAssertEqual(model.errorMessage,
                       UserMessage.vaultNotTrashed(CocoaError(.fileWriteVolumeReadOnly), fileName: "vault.json"))
        XCTAssertNotNil(model.damagedVault)
        XCTAssertEqual(try rig.fileBytes(), Data("not a vault".utf8))
    }

    func testCopyThatCannotGoToTheTrashIsDeletedByTheCleanupAndReported() async throws {
        let rig = try makeModelRig()
        let model = try await rig.openedModel()
        try rig.writeBytes(try rig.fileBytes(), to: rig.backupURL)
        rig.trash.fail(with: CocoaError(.fileWriteNoPermission), named: rig.backupURL.lastPathComponent)

        await model.resetVault()
        await model.settlePendingCommits()

        XCTAssertFalse(model.isLocked)
        XCTAssertEqual(rig.trash.moved.map(\.lastPathComponent), ["0-vault.json"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: rig.backupURL.path))
        XCTAssertEqual(model.notice, try leftoversNotice(ResetLeftovers(deletedCopies: [.backup])))
    }

    func testCopyThatStaysIsReported() async throws {
        let rig = try makeModelRig()
        let model = try await rig.openedModel()
        try rig.writeBytes(Data("backup".utf8), to: rig.backupURL)
        rig.trash.fail(with: CocoaError(.fileWriteNoPermission), named: rig.backupURL.lastPathComponent)

        await model.resetVault()
        await model.settlePendingCommits()

        XCTAssertFalse(model.isLocked)
        XCTAssertEqual(try Data(contentsOf: rig.backupURL), Data("backup".utf8))
        XCTAssertEqual(model.notice, try leftoversNotice(ResetLeftovers(keptCopies: [.backup])))
    }

    // MARK: Reset and restore

    func testResetForRestoreLeavesAnOpenEmptyVault() async throws {
        let rig = try makeModelRig()
        _ = try await rig.openedModel()
        try rig.damageItem(try rig.thisMacKey(rig.fileEnvelope()).id)
        let model = rig.makeModel()
        await model.open()
        XCTAssertTrue(model.needsRecovery)

        let opened = await model.resetForRestore()
        await model.settlePendingCommits()

        XCTAssertTrue(opened)
        XCTAssertFalse(model.isLocked)
        XCTAssertFalse(model.needsRecovery)
        XCTAssertTrue(model.accounts.isEmpty)
    }

    func testResetForRestoreReportsACancelledOwnerCheck() async throws {
        let rig = try makeModelRig()
        let model = try await rig.openedModel()
        model.lock()
        rig.authenticator.fail(with: .userCancel)

        let opened = await model.resetForRestore()

        XCTAssertFalse(opened)
        XCTAssertTrue(model.isLocked)
        XCTAssertTrue(rig.trash.moved.isEmpty)
    }

    func testRecoveryLeadsWithResetAndRestoreThenOffersTouchIDAgain() {
        XCTAssertEqual(RecoveryView.actions, [.resetAndRestore, .retryTouchID, .openAnother, .reset])
        XCTAssertEqual(RecoveryView.actions.map(\.title),
                       ["Reset and Restore Backup…", "Try Touch ID Again", "Open Another Vault File…", "Reset Tessera…"])
        XCTAssertTrue(RecoveryView.detail.hasPrefix("This Mac’s Touch ID key didn’t open the vault"), RecoveryView.detail)
    }

    func testTheRecoveryPassphraseScreenOffersTouchIDAgain() {
        XCTAssertEqual(PassphraseUnlockView.actions(isRecovery: true), [.retryTouchID, .reset])
        XCTAssertEqual(PassphraseUnlockView.actions(isRecovery: false), [.reset])
        XCTAssertEqual(UserMessage.tryTouchIDAgain, "Try Touch ID Again")
    }

    func testThePassphraseScreenNamesWhichPassphraseItWants() {
        XCTAssertEqual(PassphraseUnlockView.fieldLabel(isRecovery: true), "Recovery passphrase")
        XCTAssertEqual(PassphraseUnlockView.fieldLabel(isRecovery: false), "Vault passphrase")
    }

    func testTheRecoveryPassphraseScreenExplainsTheKeyLikeTheRecoveryScreen() {
        let detail = PassphraseUnlockView.detail(isRecovery: true)
        XCTAssertTrue(detail.hasPrefix("This Mac’s Touch ID key didn’t open the vault."), detail)
        XCTAssertTrue(detail.contains("The key stops working when this Mac’s fingerprints change."), detail)
        XCTAssertTrue(RecoveryView.detail.contains("The key stops working when this Mac’s fingerprints change."))
        XCTAssertTrue(detail.hasSuffix("Enter the recovery passphrase to open it and set Touch ID up again."), detail)
        XCTAssertFalse(PassphraseUnlockView.detail(isRecovery: false).contains("Touch ID"))
    }

    // MARK: Touch ID retry

    func testRetryLeavesRecoveryAndOpensWithAKeyThatWorksAgain() async throws {
        let rig = try makeModelRig()
        _ = try await rig.openedModel()
        rig.items.setFaults { $0.readData = Data(repeating: 0, count: 8) }
        let model = rig.makeModel()
        await model.open()
        XCTAssertTrue(model.needsRecovery)

        rig.items.setFaults { $0.readData = nil }
        model.retryUnlock()

        XCTAssertFalse(model.needsRecovery)
        await waitUntil { !model.isLocked }
        XCTAssertFalse(model.needsRecovery)
        XCTAssertNil(model.damagedVault)
        XCTAssertNil(model.errorMessage)
    }

    func testRetryLeavesTheRecoveryPassphraseAndOpensWithAKeyThatWorksAgain() async throws {
        let rig = try makeModelRig()
        let first = try await rig.openedModel()
        try await rig.saveRecovery("recovery-passphrase-1", in: first)
        rig.items.setFaults { $0.readData = Data(repeating: 0, count: 8) }
        let model = rig.makeModel()
        await model.open()
        XCTAssertTrue(model.needsPassphrase)
        XCTAssertTrue(model.passphraseIsRecovery)

        rig.items.setFaults { $0.readData = nil }
        model.retryUnlock()

        XCTAssertFalse(model.needsPassphrase)
        await waitUntil { !model.isLocked }
        XCTAssertFalse(model.passphraseIsRecovery)
        XCTAssertNil(model.errorMessage)
    }

    // MARK: Owner check

    func testCancelledOwnerCheckAfterAManualLockChangesNothingAndTheNextOpenStillAsks() async throws {
        let rig = try makeModelRig()
        let model = try await rig.openedModel()
        let bytes = try rig.fileBytes()
        let key = try rig.thisMacKey(rig.fileEnvelope())
        model.lock()
        rig.authenticator.fail(with: .userCancel)

        await model.resetVault()
        await model.settlePendingCommits()

        XCTAssertEqual(rig.authenticator.reasons, [UserMessage.resetReason])
        XCTAssertTrue(model.isLocked)
        XCTAssertNil(model.errorMessage)
        XCTAssertTrue(model.isOwnerAuthRequired)
        XCTAssertEqual(try rig.fileBytes(), bytes)
        XCTAssertTrue(rig.hasItem(key.id))
        XCTAssertTrue(rig.trash.moved.isEmpty)

        model.lock(reason: .screenLocked)
        await model.open()

        XCTAssertTrue(model.isLocked)
        XCTAssertNil(model.dek)
        XCTAssertEqual(rig.authenticator.reasons, [UserMessage.resetReason, AppModel.unlockReason])
    }

    func testCancelledOwnerCheckKeepsTheSharedVault() async throws {
        let rig = try makeModelRig()
        let external = rig.directory.appendingPathComponent("shared.json")
        let envelope = try Envelope.create(accounts: KeyFixture.accounts, passphrase: "cli-passphrase-1",
                                           argon2: rig.argon2)
        try rig.writeBytes(try envelope.encoded(), to: external)
        let model = rig.makeModel()
        XCTAssertTrue(model.store.setExternal(external))
        model.lock()
        rig.authenticator.fail(with: .userCancel)

        await model.resetVault()

        XCTAssertTrue(model.store.isExternal)
        XCTAssertTrue(model.isOwnerAuthRequired)
        XCTAssertEqual(rig.authenticator.reasons, [UserMessage.resetReason])
    }

    func testALockDuringTheOwnerCheckKeepsTheSharedVault() async throws {
        let rig = try makeModelRig()
        let external = rig.directory.appendingPathComponent("shared.json")
        let envelope = try Envelope.create(accounts: KeyFixture.accounts, passphrase: "cli-passphrase-1",
                                           argon2: rig.argon2)
        try rig.writeBytes(try envelope.encoded(), to: external)
        let model = rig.makeModel()
        XCTAssertTrue(model.store.setExternal(external))
        model.lock()
        rig.hold.hold(.ownerCheck)

        let reset = Task { await model.resetVault() }
        await waitUntil { rig.hold.waiting(.ownerCheck) == 1 }
        model.lock()
        rig.hold.release(.ownerCheck)
        await reset.value

        XCTAssertTrue(model.store.isExternal)
        XCTAssertNotNil(rig.defaults.data(forKey: VaultStore.bookmarkKey))
        XCTAssertEqual(model.errorMessage, UserMessage.resetInterrupted(by: .locked))
        XCTAssertEqual(UserMessage.resetInterrupted(by: .locked), "Tessera locked before the reset ran. Nothing was reset.")
    }

    func testSwitchingVaultsDuringTheOwnerCheckKeepsTheBuiltInVault() async throws {
        let rig = try makeModelRig()
        let builtIn = try await rig.openedModel()
        builtIn.lock()
        let bytes = try rig.fileBytes()
        let key = try rig.thisMacKey(rig.fileEnvelope())
        let external = rig.directory.appendingPathComponent("shared.json")
        let envelope = try Envelope.create(accounts: KeyFixture.accounts, passphrase: "cli-passphrase-1",
                                           argon2: rig.argon2)
        try rig.writeBytes(try envelope.encoded(), to: external)
        let model = rig.makeModel()
        XCTAssertTrue(model.store.setExternal(external))
        model.lock()
        rig.hold.hold(.ownerCheck)

        let reset = Task { await model.resetVault() }
        await waitUntil { rig.hold.waiting(.ownerCheck) == 1 }
        model.useBuiltInVault()
        rig.hold.release(.ownerCheck)
        await reset.value
        await model.settlePendingCommits()

        XCTAssertTrue(rig.trash.moved.isEmpty)
        XCTAssertEqual(try rig.fileBytes(), bytes)
        XCTAssertTrue(rig.hasItem(key.id))
        XCTAssertEqual(rig.registry.ids(for: rig.vaultPath), [key.id])
    }

    private func shownResetProblem(_ model: AppModel) -> String? {
        if model.isLocked { return model.errorMessage }
        guard case .failure(let text)? = model.notice else { return nil }
        return text
    }

    func testALockThatCancelsTheOwnerCheckSaysTheResetStopped() async throws {
        let rig = try makeModelRig()
        let model = try await rig.openedModel()
        let bytes = try rig.fileBytes()
        rig.authenticator.fail(with: .systemCancel)
        rig.hold.hold(.ownerCheck)
        model.lock()

        let reset = Task { await model.resetVault() }
        await waitUntil { rig.hold.waiting(.ownerCheck) == 1 }
        model.lock(reason: .screenLocked)
        rig.hold.release(.ownerCheck)
        await reset.value

        XCTAssertEqual(model.errorMessage, UserMessage.resetInterrupted(by: .locked))
        XCTAssertTrue(rig.trash.moved.isEmpty)
        XCTAssertEqual(try rig.fileBytes(), bytes)
    }

    func testASwitchDuringTheOwnerCheckSaysTheResetStoppedAfterTheSwitchedVaultOpens() async throws {
        let rig = try makeModelRig()
        let builtIn = try await rig.openedModel()
        builtIn.lock()
        let external = rig.directory.appendingPathComponent("shared.json")
        let envelope = try Envelope.create(accounts: KeyFixture.accounts, passphrase: "cli-passphrase-1",
                                           argon2: rig.argon2)
        try rig.writeBytes(try envelope.encoded(), to: external)
        let model = rig.makeModel()
        XCTAssertTrue(model.store.setExternal(external))
        model.lock()
        rig.hold.hold(.ownerCheck)
        rig.hold.hold(.read)

        let reset = Task { await model.resetVault() }
        await waitUntil { rig.hold.waiting(.ownerCheck) == 1 }
        model.useBuiltInVault()
        await waitUntil { rig.hold.waiting(.read) == 1 }
        rig.hold.release(.ownerCheck)
        await reset.value
        rig.hold.release(.read)
        await waitUntil { model.runningOpens == 0 }
        await model.settlePendingCommits()

        XCTAssertFalse(model.isLocked)
        XCTAssertEqual(shownResetProblem(model), UserMessage.resetInterrupted(by: .switchedVault))
        XCTAssertTrue(rig.trash.moved.isEmpty)
    }

    func testResetAfterAManualLockAsksOnceAndTheFreshVaultKeepsTheCheck() async throws {
        let rig = try makeModelRig()
        let model = try await rig.openedModel()
        model.lock()

        await model.resetVault()
        await model.settlePendingCommits()

        XCTAssertFalse(model.isLocked)
        XCTAssertEqual(rig.authenticator.reasons, [UserMessage.resetReason])
        XCTAssertTrue(model.isOwnerAuthRequired)

        model.lock(reason: .screenLocked)
        await model.open()

        XCTAssertFalse(model.isLocked)
        XCTAssertEqual(rig.authenticator.reasons, [UserMessage.resetReason, AppModel.unlockReason])
        XCTAssertFalse(model.isOwnerAuthRequired)
    }

    func testResetAfterAScreenLockAsksNoOne() async throws {
        let rig = try makeModelRig()
        let model = try await rig.openedModel()
        model.lock(reason: .screenLocked)

        await model.resetVault()
        await model.settlePendingCommits()

        XCTAssertFalse(model.isLocked)
        XCTAssertTrue(rig.authenticator.reasons.isEmpty)
        XCTAssertFalse(model.isOwnerAuthRequired)
    }

    func testKeyThatCannotBeDeletedStaysRegisteredAndIsReported() async throws {
        let rig = try makeModelRig()
        let model = try await rig.openedModel()
        let old = try rig.thisMacKey(rig.fileEnvelope())
        rig.items.setFaults { $0.delete = .interactionNotAllowed }

        await model.resetVault()
        await model.settlePendingCommits()

        XCTAssertTrue(rig.hasItem(old.id))
        XCTAssertTrue(rig.registry.ids(for: rig.vaultPath).contains(old.id))
        XCTAssertEqual(model.notice, try leftoversNotice(ResetLeftovers(keptKeys: 1)))
    }

    func testUnregisteredKeyThatCannotBeDeletedIsRegisteredAgainAndReported() async throws {
        let rig = try makeModelRig()
        let model = try await rig.openedModel()
        let old = try rig.thisMacKey(rig.fileEnvelope())
        rig.registry.unregister(old.id, for: rig.vaultPath)
        XCTAssertFalse(rig.registry.ids(for: rig.vaultPath).contains(old.id))
        rig.items.setFaults { $0.delete = .interactionNotAllowed }

        await model.resetVault()
        await model.settlePendingCommits()

        XCTAssertTrue(rig.hasItem(old.id))
        XCTAssertTrue(rig.registry.ids(for: rig.vaultPath).contains(old.id))
        XCTAssertEqual(model.notice, try leftoversNotice(ResetLeftovers(keptKeys: 1)))
    }

    func testBackupLedgerUsesTheModelDefaults() async throws {
        let rig = try makeModelRig()
        let model = rig.makeModel()
        let when = Date(timeIntervalSince1970: 1_800_000_000)

        model.backupLedger.recordExport(forVaultAt: model.store.vaultURL.path, at: when)

        XCTAssertEqual(BackupLedger(defaults: rig.defaults).lastExport(forVaultAt: model.store.vaultURL.path), when)
        XCTAssertEqual(model.lastBackupExport, when)
    }

    func testQuickAccessSettingsUseTheModelDefaults() throws {
        let rig = try makeModelRig()
        rig.defaults.set(false, forKey: QuickAccessSettings.menuBarKey)
        let model = rig.makeModel()

        XCTAssertFalse(model.quickAccess.showsInMenuBar)
        model.quickAccess.setShowsInMenuBar(true)
        XCTAssertEqual(rig.defaults.object(forKey: QuickAccessSettings.menuBarKey) as? Bool, true)
    }

    private func leftoversNotice(_ leftovers: ResetLeftovers) throws -> AppModel.Notice {
        .failureDetail(try XCTUnwrap(UserMessage.resetLeftovers(leftovers)),
                       detail: UserMessage.resetLeftoverDetail(leftovers))
    }
}
