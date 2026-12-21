import Foundation
import LocalAuthentication
import TesseraCore
import XCTest
@testable import Tessera

@MainActor
final class TouchIDGateTests: XCTestCase {
    private static let recovery = "recovery-passphrase-1"

    func testTurningOnWithoutARecoveryPassphraseAsksForOneAndChangesNothing() async throws {
        let rig = try makeModelRig()
        let model = try await rig.openedModel()
        let bytes = try rig.fileBytes()

        let result = await model.setRequireBiometrics(true, withoutRecovery: false)

        XCTAssertEqual(result, .needsRecoveryPassphrase)
        XCTAssertFalse(model.requireBiometrics)
        XCTAssertEqual(try rig.fileBytes(), bytes)
        XCTAssertFalse(rig.defaults.bool(forKey: AppModel.biometricsPrefKey))
    }

    func testTurningOnReplacesTheKeyWithAGatedOneWithoutAnOwnerCheck() async throws {
        let rig = try makeModelRig()
        let model = try await rig.openedModel()
        try await rig.saveRecovery(Self.recovery, in: model)
        let dek = try XCTUnwrap(model.dek)
        let old = try rig.thisMacKey(rig.fileEnvelope())

        let result = await model.setRequireBiometrics(true, withoutRecovery: false)

        XCTAssertEqual(result, .done)
        let new = try rig.thisMacKey(rig.fileEnvelope())
        XCTAssertNotEqual(new.id, old.id)
        XCTAssertTrue(new.item.requiresBiometrics)
        XCTAssertFalse(rig.hasItem(old.id))
        XCTAssertEqual(rig.registry.ids(for: rig.vaultPath), [new.id])
        XCTAssertTrue(model.requireBiometrics)
        XCTAssertTrue(rig.defaults.bool(forKey: AppModel.biometricsPrefKey))
        XCTAssertEqual(model.dek, dek)
        XCTAssertEqual(try rig.thisMacDEK(rig.fileEnvelope()), dek)
        XCTAssertEqual(rig.authenticator.reasons, [UserMessage.addRecoveryPassphraseReason])
        XCTAssertNil(model.notice)
    }

    func testTurningOnWithoutRecoveryWhenTheOwnerAccepts() async throws {
        let rig = try makeModelRig()
        let model = try await rig.openedModel()

        let result = await model.setRequireBiometrics(true, withoutRecovery: true)

        XCTAssertEqual(result, .done)
        XCTAssertTrue(try rig.thisMacKey(rig.fileEnvelope()).item.requiresBiometrics)
        XCTAssertTrue(model.requireBiometrics)
    }

    func testTurningOffAsksTheOwnerThenReplacesTheKey() async throws {
        let rig = try makeModelRig()
        let model = try await rig.openedModel()
        try await rig.saveRecovery(Self.recovery, in: model)
        try await rig.setTouchID(true, in: model, withoutRecovery: false)
        let gated = try rig.thisMacKey(rig.fileEnvelope())

        let result = await model.setRequireBiometrics(false, withoutRecovery: false)

        XCTAssertEqual(result, .done)
        XCTAssertEqual(rig.authenticator.reasons,
                       [UserMessage.addRecoveryPassphraseReason, UserMessage.turnOffTouchIDReason])
        let new = try rig.thisMacKey(rig.fileEnvelope())
        XCTAssertNotEqual(new.id, gated.id)
        XCTAssertFalse(new.item.requiresBiometrics)
        XCTAssertFalse(rig.hasItem(gated.id))
        XCTAssertFalse(model.requireBiometrics)
        XCTAssertFalse(rig.defaults.bool(forKey: AppModel.biometricsPrefKey))
    }

    func testCancelledOwnerCheckLeavesTouchIDOnWithoutANotice() async throws {
        let rig = try makeModelRig()
        let model = try await rig.openedModel()
        try await rig.setTouchID(true, in: model)
        let bytes = try rig.fileBytes()
        let gated = try rig.thisMacKey(rig.fileEnvelope())
        rig.authenticator.fail(with: .userCancel)

        let result = await model.setRequireBiometrics(false, withoutRecovery: false)

        XCTAssertEqual(result, .cancelled)
        XCTAssertTrue(model.requireBiometrics)
        XCTAssertTrue(rig.hasItem(gated.id))
        XCTAssertEqual(try rig.fileBytes(), bytes)
        XCTAssertNil(model.notice)
        XCTAssertFalse(model.isLocked)
    }

    func testFailedOwnerCheckLeavesTouchIDOnWithItsReason() async throws {
        let rig = try makeModelRig()
        let model = try await rig.openedModel()
        try await rig.setTouchID(true, in: model)
        let bytes = try rig.fileBytes()
        rig.authenticator.fail(with: .authenticationFailed)

        let result = await model.setRequireBiometrics(false, withoutRecovery: false)

        guard case .failed(let text) = result else { return XCTFail("\(result)") }
        XCTAssertFalse(text.isEmpty)
        XCTAssertTrue(model.requireBiometrics)
        XCTAssertEqual(try rig.fileBytes(), bytes)
    }

    func testPreferenceFollowsTheKeyThatOpened() async throws {
        let rig = try makeModelRig()
        let model = try await rig.openedModel()
        try await rig.setTouchID(true, in: model)
        rig.defaults.set(false, forKey: AppModel.biometricsPrefKey)

        let next = try await rig.openedModel()

        XCTAssertTrue(next.requireBiometrics)
        XCTAssertTrue(rig.defaults.bool(forKey: AppModel.biometricsPrefKey))
    }

    func testLockedModelReportsTheVaultIsClosed() async throws {
        let rig = try makeModelRig()
        let model = try await rig.openedModel()
        model.lock(reason: .screenLocked)

        let result = await model.setRequireBiometrics(true, withoutRecovery: true)

        guard case .failed(let text) = result else { return XCTFail("\(result)") }
        XCTAssertFalse(text.isEmpty)
        XCTAssertTrue(rig.authenticator.reasons.isEmpty)
    }

    func testMacWithoutASecureEnclaveGatesTheKeychainKey() async throws {
        let rig = try makeModelRig(isEnclaveAvailable: false)
        let model = try await rig.openedModel()
        XCTAssertFalse(model.biometricsAvailable)
        let bytes = try rig.fileBytes()

        try await rig.setTouchID(true, in: model)

        XCTAssertTrue(model.requireBiometrics)
        XCTAssertEqual(try rig.fileBytes(), bytes)
        XCTAssertTrue(rig.items.accounts.isEmpty)
    }
}
