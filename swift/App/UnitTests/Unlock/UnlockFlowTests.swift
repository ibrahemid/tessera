import Foundation
import LocalAuthentication
import TesseraCore
import XCTest
@testable import Tessera

@MainActor
final class UnlockFlowTests: XCTestCase {
    private static let recovery = "recovery-passphrase-1"

    // MARK: First run

    func testFirstOpenCreatesAVaultOnThisMacsKey() async throws {
        let rig = try makeModelRig()
        let model = try await rig.openedModel()

        let envelope = try rig.fileEnvelope()
        let key = try rig.thisMacKey(envelope)
        XCTAssertEqual(try rig.thisMacDEK(envelope), model.dek)
        XCTAssertEqual(rig.registry.ids(for: rig.vaultPath), [key.id])
        XCTAssertFalse(key.item.requiresBiometrics)
        XCTAssertFalse(model.requireBiometrics)
        XCTAssertTrue(model.vaultExists)
        XCTAssertTrue(rig.authenticator.reasons.isEmpty)
    }

    func testCreateFailureStaysLockedWithAMessageAndLeavesNothingBehind() async throws {
        let rig = try makeModelRig()
        rig.items.setFaults { $0.add = .interactionNotAllowed }
        let model = rig.makeModel()

        await model.open()

        XCTAssertTrue(model.isLocked)
        XCTAssertFalse(model.isOpening)
        XCTAssertEqual(model.errorMessage, UserMessage.text(for: KeyItemError.interactionNotAllowed, context: .unlock))
        XCTAssertFalse(model.vaultExists)
        XCTAssertFalse(FileManager.default.fileExists(atPath: rig.vaultURL.path))
        XCTAssertTrue(rig.items.accounts.isEmpty)
        XCTAssertTrue(rig.registry.ids(for: rig.vaultPath).isEmpty)

        rig.items.setFaults { $0.add = nil }
        model.retryUnlock()
        await waitUntil { !model.isLocked }
        XCTAssertNil(model.errorMessage)
        XCTAssertEqual(try rig.thisMacDEK(rig.fileEnvelope()), model.dek)
    }

    // MARK: Lock generation

    func testLockDuringAnOpenLeavesTheModelLockedWithoutTheKey() async throws {
        let rig = try makeModelRig()
        _ = try await rig.openedModel()
        let model = rig.makeModel()

        rig.hold.hold(.read)
        let opening = Task { await model.open() }
        await waitUntil { rig.hold.waiting(.read) == 1 }
        model.lock(reason: .screenLocked)
        rig.hold.release(.read)
        await opening.value
        await model.settlePendingCommits()

        XCTAssertTrue(model.isLocked)
        XCTAssertNil(model.dek)
        XCTAssertNil(model.envelope)
        XCTAssertTrue(model.accounts.isEmpty)
    }

    func testLockDuringAMigrationDropsItsResultAndTheNextOpenUsesTheNewKey() async throws {
        let rig = try makeModelRig()
        let legacyDEK = try await rig.writeLegacyVault()
        let model = rig.makeModel()

        rig.hold.hold(.commit)
        let opening = Task { await model.open() }
        await waitUntil { rig.hold.waiting(.commit) == 1 }
        XCTAssertFalse(model.isLocked)
        model.lock(reason: .screenLocked)
        rig.hold.release(.commit)
        await opening.value
        await model.settlePendingCommits()

        XCTAssertTrue(model.isLocked)
        XCTAssertNil(model.dek)
        XCTAssertTrue(model.accounts.isEmpty)

        await model.open()
        XCTAssertFalse(model.isLocked)
        let envelope = try rig.fileEnvelope()
        XCTAssertTrue(envelope.secureEnclaveWraps(.legacy).isEmpty)
        XCTAssertEqual(try rig.thisMacDEK(envelope), model.dek)
        XCTAssertNotEqual(model.dek, legacyDEK)
    }

    func testEditStagedDuringAKeyRotationLandsUnderTheNewKey() async throws {
        let rig = try makeModelRig()
        let legacyDEK = try await rig.writeLegacyVault()
        let model = rig.makeModel()
        let added = VaultFixture.account("n", issuer: "New", account: "added")

        rig.hold.hold(.commit)
        let opening = Task { await model.open() }
        await waitUntil { rig.hold.waiting(.commit) == 1 }
        XCTAssertFalse(model.isLocked)
        model.addAccount(added)
        rig.hold.release(.commit)
        await opening.value
        await model.settlePendingCommits()

        XCTAssertFalse(model.isLocked)
        XCTAssertNil(model.notice)
        let envelope = try rig.fileEnvelope()
        let dek = try rig.thisMacDEK(envelope)
        XCTAssertNotEqual(dek, legacyDEK)
        XCTAssertEqual(model.dek, dek)
        XCTAssertTrue(try envelope.open(dek: dek).contains { $0.issuer == "New" })
        XCTAssertTrue(model.accounts.contains { $0.issuer == "New" })
        XCTAssertThrowsError(try envelope.open(dek: legacyDEK))
    }

    // MARK: Owner check after a manual lock

    func testOpenAfterAManualLockAsksTheOwnerAndClearsTheFlag() async throws {
        let rig = try makeModelRig()
        let model = try await rig.openedModel()

        model.lock()
        XCTAssertTrue(model.isOwnerAuthRequired)
        await model.open()

        XCTAssertFalse(model.isLocked)
        XCTAssertEqual(rig.authenticator.reasons, [AppModel.unlockReason])
        XCTAssertFalse(model.isOwnerAuthRequired)
    }

    func testCancelledOwnerCheckStaysLockedWithoutAMessage() async throws {
        let rig = try makeModelRig()
        let model = try await rig.openedModel()
        rig.authenticator.fail(with: .userCancel)

        model.lock()
        await model.open()

        XCTAssertTrue(model.isLocked)
        XCTAssertNil(model.errorMessage)
        XCTAssertTrue(model.isOwnerAuthRequired)
        XCTAssertEqual(rig.authenticator.reasons.count, 1)
    }

    func testFailedOwnerCheckStaysLockedWithAMessage() async throws {
        let rig = try makeModelRig()
        let model = try await rig.openedModel()
        rig.authenticator.fail(with: .authenticationFailed)

        model.lock(reason: .idle)
        await model.open()

        XCTAssertTrue(model.isLocked)
        XCTAssertNotNil(model.errorMessage)
        XCTAssertTrue(model.isOwnerAuthRequired)
    }

    func testOwnerCheckFlagSurvivesANewModel() async throws {
        let rig = try makeModelRig()
        try await rig.openedModel().lock()

        let next = rig.makeModel()
        XCTAssertTrue(next.isOwnerAuthRequired)
        await next.open()

        XCTAssertFalse(next.isLocked)
        XCTAssertEqual(rig.authenticator.reasons, [AppModel.unlockReason])
    }

    func testScreenLockDoesNotAskTheOwner() async throws {
        let rig = try makeModelRig()
        let model = try await rig.openedModel()

        model.lock(reason: .screenLocked)
        await model.open()

        XCTAssertFalse(model.isLocked)
        XCTAssertTrue(rig.authenticator.reasons.isEmpty)
    }

    func testTouchIDOnSkipsTheOwnerCheck() async throws {
        let rig = try makeModelRig()
        rig.defaults.set(true, forKey: AppModel.biometricsPrefKey)
        let model = try await rig.openedModel()
        XCTAssertTrue(try rig.thisMacKey(rig.fileEnvelope()).item.requiresBiometrics)

        model.lock()
        await model.open()

        XCTAssertFalse(model.isLocked)
        XCTAssertTrue(rig.authenticator.reasons.isEmpty)
    }

    func testASelfTestLaunchNeverOpensOrCreatesTheVault() async throws {
        let rig = try makeModelRig()
        let model = rig.makeModel()

        await model.openOnLaunch(arguments: ["Tessera", "--selftest-se"])
        await model.openOnLaunch(arguments: ["Tessera", "--selftest"])
        XCTAssertTrue(model.isLocked)
        XCTAssertFalse(FileManager.default.fileExists(atPath: rig.vaultURL.path))
        XCTAssertTrue(rig.authenticator.reasons.isEmpty)

        await model.openOnLaunch(arguments: ["Tessera"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: rig.vaultURL.path))
    }

    // MARK: Damaged and unopenable vaults

    func testUnparseableFileNamesTheVaultAndItsBackupAndChangesNothing() async throws {
        let rig = try makeModelRig()
        let garbage = Data("not a vault".utf8)
        try rig.writeBytes(garbage)
        try rig.writeBytes(Data("backup".utf8), to: rig.backupURL)
        let model = rig.makeModel()

        await model.open()

        XCTAssertTrue(model.isLocked)
        XCTAssertNil(model.errorMessage, "the damaged vault screen states the cause once")
        XCTAssertEqual(QuickAccessLockState(model), .needsWindow)
        XCTAssertEqual(model.damagedVault?.vault, rig.vaultURL)
        XCTAssertEqual(model.damagedVault?.backup?.path, rig.backupURL.path)
        XCTAssertNil(model.damagedVault?.rollback)
        XCTAssertEqual(try rig.fileBytes(), garbage)
        XCTAssertEqual(try Data(contentsOf: rig.backupURL), Data("backup".utf8))
    }

    func testAVaultFromANewerTesseraOffersItsKeptCopiesAndChangesNothing() async throws {
        let rig = try makeModelRig()
        let newer = try VaultFiles.newerFormat()
        try rig.writeBytes(newer)
        try rig.writeBytes(Data("backup".utf8), to: rig.backupURL)
        let model = rig.makeModel()

        await model.open()

        XCTAssertTrue(model.isLocked)
        XCTAssertEqual(model.newerFormatVault, rig.vaultURL)
        XCTAssertEqual(model.damagedVault?.backup, rig.backupURL)
        XCTAssertNil(model.errorMessage)
        XCTAssertFalse(model.needsReset)
        XCTAssertFalse(model.vaultUnreachable)
        XCTAssertEqual(QuickAccessLockState(model), .needsWindow)
        XCTAssertEqual(try rig.fileBytes(), newer)
        XCTAssertEqual(try Data(contentsOf: rig.backupURL), Data("backup".utf8))
        XCTAssertTrue(rig.authenticator.reasons.isEmpty)
    }

    func testARestoreOverANewerVaultKeepsItUnderTheNewerName() async throws {
        let rig = try makeModelRig()
        try rig.writeBytes(try VaultFiles.newerFormat())
        try rig.writeBytes(Data("backup".utf8), to: rig.backupURL)
        let model = rig.makeModel()
        await model.open()

        let newer = model.damagedRestorePlan(.backup)
        model.newerFormatVault = nil
        let damaged = model.damagedRestorePlan(.backup)

        XCTAssertEqual(newer.replaced, .newer)
        XCTAssertEqual(newer.body, UserMessage.restoreNewerBody(source: .backup, keptName: "vault.json.newer"))
        XCTAssertEqual(damaged.replaced, .damaged)
        XCTAssertEqual(damaged.body, UserMessage.restoreDamagedBody(source: .backup, vaultName: "vault.json"))
    }

    func testANewerExternalVaultIsNotReportedAsUnreachable() async throws {
        let rig = try makeModelRig()
        let external = rig.directory.appendingPathComponent("shared.json")
        let newer = try VaultFiles.newerFormat()
        try rig.writeBytes(newer, to: external)
        let model = rig.makeModel()
        XCTAssertTrue(model.store.setExternal(external))

        await model.open()

        XCTAssertTrue(model.isLocked)
        XCTAssertEqual(model.newerFormatVault?.lastPathComponent, "shared.json")
        XCTAssertFalse(model.vaultUnreachable)
        XCTAssertEqual(model.damagedVault?.vault.lastPathComponent, "shared.json")
        XCTAssertEqual(try Data(contentsOf: external), newer)
    }

    func testAnUnknownAEADAtAKnownVersionIsADamagedVaultThatOffersItsBackup() async throws {
        let rig = try makeModelRig()
        _ = try await rig.openedModel()
        let good = try rig.fileBytes()
        try rig.writeBytes(good, to: rig.backupURL)
        let text = String(decoding: good, as: UTF8.self)
        try rig.writeBytes(Data(text.replacingOccurrences(of: "\"xchacha20poly1305\"",
                                                          with: "\"xchacha20poly1304\"").utf8))
        let model = rig.makeModel()

        await model.open()

        XCTAssertTrue(model.isLocked)
        XCTAssertNil(model.newerFormatVault)
        XCTAssertEqual(model.damagedVault?.backup, rig.backupURL)
        XCTAssertEqual(CannotOpenView.info(for: .damaged, model: model).backup, rig.backupURL)
    }

    func testANewerVersionThatIsNoWholeNumberIsADamagedVault() async throws {
        let rig = try makeModelRig()
        _ = try await rig.openedModel()
        let text = String(decoding: try rig.fileBytes(), as: UTF8.self)
        for version in ["3.0", "99999999999999999999"] {
            try rig.writeBytes(Data(text.replacingOccurrences(of: #""version"\s*:\s*[0-9]+"#,
                                                              with: "\"version\":\(version)",
                                                              options: .regularExpression).utf8))
            let model = rig.makeModel()

            await model.open()

            XCTAssertNil(model.newerFormatVault, version)
            XCTAssertNotNil(model.damagedVault, version)
        }
    }

    func testTryingAgainLeavesTheNewerVaultScreenOnlyForAVaultThatReads() async throws {
        let rig = try makeModelRig()
        let model = try await rig.openedModel()
        let current = try rig.fileBytes()
        try rig.writeBytes(try VaultFiles.newerFormat())
        model.lock(reason: .screenLocked)
        await model.open()
        XCTAssertNotNil(model.newerFormatVault)

        try rig.writeBytes(current)
        await model.open()

        XCTAssertFalse(model.isLocked)
        XCTAssertNil(model.newerFormatVault)
    }

    func testVaultWithNoKeyHereAndNoPassphraseNeedsReset() async throws {
        let rig = try makeModelRig()
        var envelope = try Envelope.createUnwrapped(accounts: KeyFixture.accounts).0
        try envelope.addSecureEnclaveWrap(try KeyFixture.foreignCurrentWrap())
        try await rig.write(envelope)
        let bytes = try rig.fileBytes()
        let model = rig.makeModel()

        await model.open()

        XCTAssertTrue(model.isLocked)
        XCTAssertTrue(model.needsReset)
        XCTAssertEqual(model.damagedVault?.vault, rig.vaultURL)
        XCTAssertNil(model.damagedVault?.backup)
        XCTAssertEqual(try rig.fileBytes(), bytes)
    }

    func testVaultWithNoKeyHereOpensWithItsPassphraseAndGainsAKey() async throws {
        let rig = try makeModelRig()
        let envelope = try Envelope.create(accounts: KeyFixture.accounts, passphrase: Self.recovery, argon2: rig.argon2)
        let dek = try envelope.recoverDEK(passphrase: Self.recovery, argon2: rig.argon2)
        try await rig.write(envelope)
        let model = rig.makeModel()

        await model.open()
        XCTAssertTrue(model.needsPassphrase)
        XCTAssertFalse(model.passphraseIsRecovery)
        XCTAssertNil(model.damagedVault)

        await model.unlockWithPassphrase(Self.recovery)
        XCTAssertFalse(model.isLocked)
        XCTAssertEqual(model.dek, dek)
        XCTAssertEqual(try rig.thisMacDEK(rig.fileEnvelope()), dek)
    }

    func testUnusableKeyRoutesToTheRecoveryPassphraseThenReplacesTheKey() async throws {
        let rig = try makeModelRig()
        let model = try await rig.openedModel()
        try await rig.saveRecovery(Self.recovery, in: model)
        let dek = try XCTUnwrap(model.dek)
        let old = try rig.thisMacKey(rig.fileEnvelope())
        try rig.damageItem(old.id)

        model.lock(reason: .screenLocked)
        await model.open()
        XCTAssertTrue(model.isLocked)
        XCTAssertTrue(model.needsPassphrase)
        XCTAssertTrue(model.passphraseIsRecovery)
        XCTAssertNil(model.errorMessage)

        await model.unlockWithPassphrase(Self.recovery)
        XCTAssertFalse(model.isLocked)
        let replaced = try rig.thisMacKey(rig.fileEnvelope())
        XCTAssertNotEqual(replaced.id, old.id)
        XCTAssertFalse(rig.hasItem(old.id))
        XCTAssertEqual(model.dek, dek)

        model.lock(reason: .screenLocked)
        await model.open()
        XCTAssertFalse(model.isLocked)
        XCTAssertEqual(model.dek, dek)
    }

    func testPayloadThatDoesNotOpenShowsTheDamagedVaultOnce() async throws {
        let rig = try makeModelRig()
        let model = try await rig.openedModel()
        var envelope = try rig.fileEnvelope()
        var ct = try XCTUnwrap(Data(base64Encoded: envelope.payload.ct))
        ct[ct.startIndex] ^= 0xFF
        envelope.payload.ct = ct.base64EncodedString()
        try rig.writeBytes(try envelope.encoded())

        model.lock(reason: .screenLocked)
        await model.open()

        XCTAssertTrue(model.isLocked)
        XCTAssertNil(model.errorMessage, "the damaged vault screen states the cause once")
        XCTAssertEqual(model.damagedVault?.vault, rig.vaultURL)
        XCTAssertEqual(QuickAccessLockState(model), .needsWindow)
    }

    func testUnusableKeyWithoutAPassphraseNeedsRecovery() async throws {
        let rig = try makeModelRig()
        let model = try await rig.openedModel()
        try rig.damageItem(try rig.thisMacKey(rig.fileEnvelope()).id)

        model.lock(reason: .screenLocked)
        await model.open()

        XCTAssertTrue(model.isLocked)
        XCTAssertTrue(model.needsRecovery)
        XCTAssertFalse(model.needsPassphrase)
        XCTAssertEqual(model.damagedVault?.vault, rig.vaultURL)
    }

    // MARK: Legacy vaults

    func testLegacyOnlyVaultMovesToANewKeyAndDEK() async throws {
        let rig = try makeModelRig()
        let legacyDEK = try await rig.writeLegacyVault()

        let model = try await rig.openedModel()

        let envelope = try rig.fileEnvelope()
        XCTAssertTrue(envelope.secureEnclaveWraps(.legacy).isEmpty)
        let dek = try rig.thisMacDEK(envelope)
        XCTAssertNotEqual(dek, legacyDEK)
        XCTAssertEqual(model.dek, dek)
        XCTAssertFalse(model.isRotationPending)
        XCTAssertNil(model.notice)
        XCTAssertEqual(model.accounts.map(\.id).sorted(), KeyFixture.storedAccounts.map(\.id))
    }

    func testLegacyVaultWithAPassphraseStaysPendingUntilThePassphraseUnlock() async throws {
        let rig = try makeModelRig()
        let legacyDEK = try await rig.writeLegacyVault(passphrase: Self.recovery)

        let model = try await rig.openedModel()
        XCTAssertTrue(model.isRotationPending)
        XCTAssertEqual(model.dek, legacyDEK)
        XCTAssertTrue(try rig.thisMacKey(rig.fileEnvelope()).item.isRotationPending)

        model.lock(reason: .screenLocked)
        await model.unlockWithPassphrase(Self.recovery)

        XCTAssertFalse(model.isLocked)
        XCTAssertFalse(model.isRotationPending)
        let envelope = try rig.fileEnvelope()
        let dek = try rig.thisMacDEK(envelope)
        XCTAssertNotEqual(dek, legacyDEK)
        XCTAssertEqual(model.dek, dek)
        XCTAssertEqual(try envelope.recoverDEK(passphrase: Self.recovery, argon2: rig.argon2), dek)
        XCTAssertFalse(try rig.thisMacKey(envelope).item.isRotationPending)
    }

    func testRotationThatDropsMethodsPostsOneNoticeNamingThem() async throws {
        let rig = try makeModelRig()
        try await rig.writeLegacyVault(passphrase: Self.recovery,
                                       extraWraps: [try KeyFixture.foreignCurrentWrap(), KeyFixture.unknownWrap()])
        let model = try await rig.openedModel()
        XCTAssertTrue(model.isRotationPending)
        XCTAssertNil(model.notice)

        let failure = await model.finishPendingRotation(passphrase: Self.recovery)

        XCTAssertNil(failure)
        XCTAssertEqual(model.notice, .info(try XCTUnwrap(UserMessage.removedWrapsNotice([.secureEnclave, .unknown("")]))))
        XCTAssertEqual(try rig.fileEnvelope().wraps.count, 2)
    }

    func testAnUnlockAwayFromTheMainWindowKeepsTheReportUntilTheWindowIsKey() async throws {
        let rig = try makeModelRig()
        try await rig.writeLegacyVault(passphrase: Self.recovery,
                                       extraWraps: [try KeyFixture.foreignCurrentWrap(), KeyFixture.unknownWrap()])
        let model = try await rig.openedModel()
        let report = try XCTUnwrap(UserMessage.removedWrapsNotice([.secureEnclave, .unknown("")]))
        model.mainWindowKeyChanged(false)
        model.lock(reason: .screenLocked)

        await model.unlockWithPassphrase(Self.recovery)

        XCTAssertFalse(model.isLocked)
        XCTAssertFalse(model.isRotationPending)
        XCTAssertNil(model.notice)
        XCTAssertEqual(model.heldKeyChangeReport?.text, report)

        model.mainWindowKeyChanged(true)

        XCTAssertEqual(model.notice, .info(report))
        XCTAssertNil(model.heldKeyChangeReport)
    }

    func testAKeptReportWaitsForTheNextUnlockWhenTheWindowShowsLocked() async throws {
        let rig = try makeModelRig()
        try await rig.writeLegacyVault(passphrase: Self.recovery,
                                       extraWraps: [try KeyFixture.foreignCurrentWrap(), KeyFixture.unknownWrap()])
        let model = try await rig.openedModel()
        let report = try XCTUnwrap(UserMessage.removedWrapsNotice([.secureEnclave, .unknown("")]))
        model.mainWindowKeyChanged(false)
        model.lock(reason: .screenLocked)
        await model.unlockWithPassphrase(Self.recovery)
        model.lock(reason: .screenLocked)

        model.mainWindowKeyChanged(true)

        XCTAssertNil(model.notice)
        XCTAssertEqual(model.heldKeyChangeReport?.text, report)
        await model.open()
        XCTAssertFalse(model.isLocked)
        XCTAssertEqual(model.notice, .info(report))
        XCTAssertNil(model.heldKeyChangeReport)
    }

    func testAnUnlockAtTheMainWindowShowsTheReportAtOnce() async throws {
        let rig = try makeModelRig()
        try await rig.writeLegacyVault(passphrase: Self.recovery,
                                       extraWraps: [try KeyFixture.foreignCurrentWrap(), KeyFixture.unknownWrap()])
        let model = try await rig.openedModel()
        model.lock(reason: .screenLocked)

        await model.unlockWithPassphrase(Self.recovery)

        XCTAssertEqual(model.notice, .info(try XCTUnwrap(UserMessage.removedWrapsNotice([.secureEnclave, .unknown("")]))))
        XCTAssertNil(model.heldKeyChangeReport)
    }

    // MARK: Dependencies

    func testUITestArgumentSelectsTheInMemoryStores() {
        addTeardownBlock {
            UserDefaults().removePersistentDomain(forName: AppDependencies.uiTestSuiteName)
        }
        let fake = AppDependencies.select(arguments: ["Tessera", AppDependencies.uiTestArgument])
        XCTAssertTrue(fake.keyItems is InMemoryKeyItemStore)
        XCTAssertTrue(fake.enclave is SoftwareEnclaveKeyFactory)
        XCTAssertTrue(fake.authenticator is UITestOwnerAuthenticator)
        XCTAssertTrue(fake.appKeys is InMemoryAppKeyStore)
        XCTAssertNotIdentical(fake.defaults, UserDefaults.standard)
    }

    func testWithoutTheUITestArgumentTheLiveStoresAreSelected() {
        let live = AppDependencies.select(arguments: ["Tessera"])
        XCTAssertTrue(live.keyItems is DataProtectionKeychain)
        XCTAssertTrue(live.enclave is SecureEnclaveKeyFactory)
        XCTAssertTrue(live.authenticator is LAOwnerAuthenticator)
        XCTAssertTrue(live.appKeys is KeychainAppKeyStore)
    }
}
