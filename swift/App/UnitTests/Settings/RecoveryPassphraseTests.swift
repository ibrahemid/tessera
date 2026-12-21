import Foundation
import LocalAuthentication
import TesseraCore
import XCTest
@testable import Tessera

@MainActor
final class RecoveryPassphraseTests: XCTestCase {
    private static let first = "recovery-passphrase-1"
    private static let second = "recovery-passphrase-2"

    func testFirstPassphraseAddsAWrapAndKeepsTheKey() async throws {
        let rig = try makeModelRig()
        let model = try await rig.openedModel()
        let dek = try XCTUnwrap(model.dek)
        let key = try rig.thisMacKey(rig.fileEnvelope())
        XCTAssertFalse(model.hasRecoveryPassphrase)

        let result = await model.saveRecoveryPassphrase(Self.first)

        XCTAssertEqual(result, .saved)
        let envelope = try rig.fileEnvelope()
        XCTAssertEqual(try envelope.recoverDEK(passphrase: Self.first, argon2: rig.argon2), dek)
        XCTAssertEqual(try rig.thisMacKey(envelope).id, key.id)
        XCTAssertEqual(model.dek, dek)
        XCTAssertTrue(model.hasRecoveryPassphrase)
        XCTAssertEqual(rig.authenticator.reasons, [UserMessage.addRecoveryPassphraseReason])
    }

    func testCancelledOwnerCheckAddsNoFirstPassphrase() async throws {
        let rig = try makeModelRig()
        let model = try await rig.openedModel()
        let bytes = try rig.fileBytes()
        rig.authenticator.fail(with: .userCancel)

        let result = await model.saveRecoveryPassphrase(Self.first)

        XCTAssertEqual(result, .cancelled)
        XCTAssertEqual(rig.authenticator.reasons, [UserMessage.addRecoveryPassphraseReason])
        XCTAssertEqual(try rig.fileBytes(), bytes)
        XCTAssertFalse(try rig.fileEnvelope().wraps.contains(where: \.isPassphraseWrap))
        XCTAssertFalse(model.hasRecoveryPassphrase)
        XCTAssertNil(model.notice)
    }

    func testFailedOwnerCheckAddsNoFirstPassphraseAndSaysWhy() async throws {
        let rig = try makeModelRig()
        let model = try await rig.openedModel()
        let bytes = try rig.fileBytes()
        rig.authenticator.fail(with: .authenticationFailed)

        let result = await model.saveRecoveryPassphrase(Self.first)

        guard case .failed(let text) = result else { return XCTFail("\(result)") }
        XCTAssertFalse(text.isEmpty)
        XCTAssertEqual(try rig.fileBytes(), bytes)
        XCTAssertFalse(model.hasRecoveryPassphrase)
    }

    func testChangingThePassphraseAsksTheOwnerAndMovesToANewKey() async throws {
        let rig = try makeModelRig()
        let model = try await rig.openedModel()
        try await rig.saveRecovery(Self.first, in: model)
        let oldDEK = try XCTUnwrap(model.dek)
        let oldKey = try rig.thisMacKey(rig.fileEnvelope())

        let result = await model.saveRecoveryPassphrase(Self.second)

        XCTAssertEqual(result, .saved)
        XCTAssertEqual(rig.authenticator.reasons,
                       [UserMessage.addRecoveryPassphraseReason, UserMessage.changeRecoveryPassphraseReason])
        let envelope = try rig.fileEnvelope()
        let dek = try XCTUnwrap(model.dek)
        XCTAssertNotEqual(dek, oldDEK)
        XCTAssertEqual(try envelope.recoverDEK(passphrase: Self.second, argon2: rig.argon2), dek)
        XCTAssertThrowsError(try envelope.recoverDEK(passphrase: Self.first, argon2: rig.argon2))
        XCTAssertEqual(envelope.wraps.filter(\.isPassphraseWrap).count, 1)
        let newKey = try rig.thisMacKey(envelope)
        XCTAssertNotEqual(newKey.id, oldKey.id)
        XCTAssertFalse(rig.hasItem(oldKey.id))
        XCTAssertEqual(try rig.thisMacDEK(envelope), dek)
        XCTAssertNil(model.notice)
    }

    func testCancelledOwnerCheckChangesNothing() async throws {
        let rig = try makeModelRig()
        let model = try await rig.openedModel()
        try await rig.saveRecovery(Self.first, in: model)
        let bytes = try rig.fileBytes()
        rig.authenticator.fail(with: .userCancel)

        let result = await model.saveRecoveryPassphrase(Self.second)

        XCTAssertEqual(result, .cancelled)
        XCTAssertEqual(try rig.fileBytes(), bytes)
        XCTAssertNil(model.notice)
        let text = await model.setRecoveryPassphrase(Self.second)
        XCTAssertEqual(text, UserMessage.recoveryPassphraseUnchanged)
    }

    func testShortPassphraseIsRefusedBeforeAnyChange() async throws {
        let rig = try makeModelRig()
        let model = try await rig.openedModel()
        let bytes = try rig.fileBytes()

        let result = await model.saveRecoveryPassphrase("short")

        guard case .failed(let text) = result else { return XCTFail("\(result)") }
        XCTAssertFalse(text.isEmpty)
        XCTAssertEqual(try rig.fileBytes(), bytes)
        XCTAssertTrue(rig.authenticator.reasons.isEmpty)
    }

    func testSavingWhileAKeyChangeIsPendingCompletesIt() async throws {
        let rig = try makeModelRig()
        let legacyDEK = try await rig.writeLegacyVault(passphrase: Self.first)
        let model = try await rig.openedModel()
        XCTAssertTrue(model.isRotationPending)

        let result = await model.saveRecoveryPassphrase(Self.second)

        XCTAssertEqual(result, .saved)
        XCTAssertEqual(rig.authenticator.reasons, [UserMessage.changeRecoveryPassphraseReason])
        XCTAssertFalse(model.isRotationPending)
        let envelope = try rig.fileEnvelope()
        let dek = try rig.thisMacDEK(envelope)
        XCTAssertNotEqual(dek, legacyDEK)
        XCTAssertEqual(model.dek, dek)
        XCTAssertEqual(try envelope.recoverDEK(passphrase: Self.second, argon2: rig.argon2), dek)
        XCTAssertThrowsError(try envelope.recoverDEK(passphrase: Self.first, argon2: rig.argon2))
        XCTAssertFalse(try rig.thisMacKey(envelope).item.isRotationPending)
        XCTAssertTrue(envelope.secureEnclaveWraps(.legacy).isEmpty)
    }

    func testFinishingAPendingKeyChangeKeepsThePassphrase() async throws {
        let rig = try makeModelRig()
        let legacyDEK = try await rig.writeLegacyVault(passphrase: Self.first)
        let model = try await rig.openedModel()
        let bytes = try rig.fileBytes()

        let wrong = await model.finishPendingRotation(passphrase: Self.second)
        XCTAssertNotNil(wrong)
        XCTAssertTrue(model.isRotationPending)
        XCTAssertEqual(try rig.fileBytes(), bytes)
        XCTAssertFalse(model.isLocked)

        let failure = await model.finishPendingRotation(passphrase: Self.first)

        XCTAssertNil(failure)
        XCTAssertFalse(model.isRotationPending)
        let envelope = try rig.fileEnvelope()
        let dek = try rig.thisMacDEK(envelope)
        XCTAssertNotEqual(dek, legacyDEK)
        XCTAssertEqual(try envelope.recoverDEK(passphrase: Self.first, argon2: rig.argon2), dek)
        XCTAssertTrue(rig.authenticator.reasons.isEmpty)
    }

    func testALockWhileTheFirstPassphraseCommitsReportsItSaved() async throws {
        let rig = try makeModelRig()
        let model = try await rig.openedModel()
        let dek = try XCTUnwrap(model.dek)

        let result = await lockingDuringTheCommit(rig, model) { await model.saveRecoveryPassphrase(Self.first) }

        XCTAssertEqual(result, .saved)
        XCTAssertTrue(model.isLocked)
        XCTAssertEqual(try rig.fileEnvelope().recoverDEK(passphrase: Self.first, argon2: rig.argon2), dek)
    }

    func testALockWhileAChangedPassphraseCommitsReportsItSaved() async throws {
        let rig = try makeModelRig()
        let model = try await rig.openedModel()
        try await rig.saveRecovery(Self.first, in: model)

        let result = await lockingDuringTheCommit(rig, model) { await model.setRecoveryPassphrase(Self.second) }

        XCTAssertNil(result)
        XCTAssertTrue(model.isLocked)
        let envelope = try rig.fileEnvelope()
        XCTAssertEqual(try envelope.recoverDEK(passphrase: Self.second, argon2: rig.argon2), try rig.thisMacDEK(envelope))
        XCTAssertThrowsError(try envelope.recoverDEK(passphrase: Self.first, argon2: rig.argon2))
    }

    func testALockWhileAPendingKeyChangeFinishesReportsItFinished() async throws {
        let rig = try makeModelRig()
        let legacyDEK = try await rig.writeLegacyVault(passphrase: Self.first)
        let model = try await rig.openedModel()
        XCTAssertTrue(model.isRotationPending)

        let failure = await lockingDuringTheCommit(rig, model) {
            await model.finishPendingRotation(passphrase: Self.first)
        }

        XCTAssertNil(failure)
        XCTAssertTrue(model.isLocked)
        let envelope = try rig.fileEnvelope()
        let dek = try rig.thisMacDEK(envelope)
        XCTAssertNotEqual(dek, legacyDEK)
        XCTAssertEqual(try envelope.recoverDEK(passphrase: Self.first, argon2: rig.argon2), dek)
    }

    private func lockingDuringTheCommit<T: Sendable>(_ rig: ModelRig, _ model: AppModel,
                                                     _ change: @escaping @MainActor () async -> T) async -> T {
        rig.hold.hold(.commit)
        let running = Task { await change() }
        await waitUntil { rig.hold.waiting(.commit) == 1 }
        model.lock()
        rig.hold.release(.commit)
        return await running.value
    }

    func testMacWithoutASecureEnclaveKeepsItsKeychainKeyAcrossAChange() async throws {
        let rig = try makeModelRig(isEnclaveAvailable: false)
        let model = try await rig.openedModel()
        XCTAssertFalse(model.hasRecoveryPassphrase)
        try await rig.saveRecovery(Self.first, in: model)
        let oldDEK = try XCTUnwrap(model.dek)

        let result = await model.saveRecoveryPassphrase(Self.second)

        XCTAssertEqual(result, .saved)
        let dek = try XCTUnwrap(model.dek)
        XCTAssertNotEqual(dek, oldDEK)
        let envelope = try rig.fileEnvelope()
        XCTAssertEqual(envelope.wraps.filter(\.isPassphraseWrap).count, 2)
        XCTAssertEqual(try envelope.recoverDEK(passphrase: Self.second, argon2: rig.argon2), dek)
        XCTAssertTrue(rig.items.accounts.isEmpty)

        let next = try await rig.openedModel()
        XCTAssertEqual(next.dek, dek)
        XCTAssertTrue(next.hasRecoveryPassphrase)
        XCTAssertFalse(next.needsPassphrase)
    }
}
