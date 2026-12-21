import Foundation
import LocalAuthentication
import TesseraCore
import XCTest
@testable import Tessera

@MainActor
final class OwnerCheckTests: XCTestCase {
    private static let sharedPassphrase = "cli-passphrase-1"

    // MARK: Decided by the key that opens

    func testKeyWithoutTouchIDAsksTheOwnerWhenThePreferenceSaysOn() async throws {
        let rig = try makeModelRig()
        try await rig.openedModel().lock()
        rig.defaults.set(true, forKey: AppModel.biometricsPrefKey)
        let model = rig.makeModel()
        XCTAssertTrue(model.requireBiometrics)

        await model.open()

        XCTAssertFalse(model.isLocked)
        XCTAssertEqual(rig.authenticator.reasons, [AppModel.unlockReason])
        XCTAssertFalse(model.isOwnerAuthRequired)
    }

    func testCancelledOwnerCheckKeepsAKeyWithoutTouchIDClosedWhenThePreferenceSaysOn() async throws {
        let rig = try makeModelRig()
        try await rig.openedModel().lock()
        rig.defaults.set(true, forKey: AppModel.biometricsPrefKey)
        rig.authenticator.fail(with: .userCancel)
        let model = rig.makeModel()

        await model.open()

        XCTAssertTrue(model.isLocked)
        XCTAssertNil(model.dek)
        XCTAssertTrue(model.accounts.isEmpty)
        XCTAssertNil(model.errorMessage)
        XCTAssertTrue(model.isOwnerAuthRequired)
        XCTAssertEqual(rig.authenticator.reasons, [AppModel.unlockReason])
    }

    func testKeyWithTouchIDSkipsTheOwnerCheckWhenThePreferenceSaysOff() async throws {
        let rig = try makeModelRig()
        rig.defaults.set(true, forKey: AppModel.biometricsPrefKey)
        try await rig.openedModel().lock()
        rig.defaults.set(false, forKey: AppModel.biometricsPrefKey)
        let model = rig.makeModel()

        await model.open()

        XCTAssertFalse(model.isLocked)
        XCTAssertTrue(rig.authenticator.reasons.isEmpty)
        XCTAssertFalse(model.isOwnerAuthRequired)
    }

    func testSharedVaultWithoutTouchIDAsksTheOwnerWhileTheBuiltInVaultUsesTouchID() async throws {
        let rig = try makeModelRig()
        let shared = try writeSharedVault(in: rig)
        let first = rig.makeModel()
        XCTAssertTrue(first.store.setExternal(shared))
        XCTAssertTrue(first.store.setFolder(shared.deletingLastPathComponent(), fileName: shared.lastPathComponent))
        await first.open()
        XCTAssertTrue(first.needsPassphrase)
        await first.unlockWithPassphrase(Self.sharedPassphrase)
        await first.settlePendingCommits()
        XCTAssertFalse(first.isLocked)
        let sharedKey = try rig.thisMacKey(try Envelope.decode(try Data(contentsOf: shared)))
        XCTAssertFalse(sharedKey.item.requiresBiometrics)

        first.store.clearExternal()
        rig.defaults.set(true, forKey: AppModel.biometricsPrefKey)
        let model = try await rig.openedModel()
        XCTAssertTrue(try rig.thisMacKey(rig.fileEnvelope()).item.requiresBiometrics)
        XCTAssertTrue(model.requireBiometrics)

        model.lock()
        XCTAssertTrue(model.store.setExternal(shared))
        await model.open()

        XCTAssertFalse(model.isLocked)
        XCTAssertEqual(rig.authenticator.reasons, [AppModel.unlockReason])
    }

    func testMacWithoutASecureEnclaveAsksTheOwnerForItsKeychainKey() async throws {
        let rig = try makeModelRig(isEnclaveAvailable: false)
        let model = try await rig.openedModel()
        XCTAssertNotNil(model.appKey)

        model.lock()
        await model.open()

        XCTAssertFalse(model.isLocked)
        XCTAssertEqual(rig.authenticator.reasons, [AppModel.unlockReason])
    }

    func testPassphraseUnlockAfterAManualLockClearsTheCheckWithoutAPrompt() async throws {
        let rig = try makeModelRig()
        try await rig.write(try Envelope.create(accounts: KeyFixture.accounts, passphrase: Self.sharedPassphrase,
                                                argon2: rig.argon2))
        let model = rig.makeModel()
        model.lock()

        await model.open()
        XCTAssertTrue(model.needsPassphrase)
        await model.unlockWithPassphrase(Self.sharedPassphrase)

        XCTAssertFalse(model.isLocked)
        XCTAssertTrue(rig.authenticator.reasons.isEmpty)
        XCTAssertFalse(model.isOwnerAuthRequired)
    }

    // MARK: Lock generation

    func testLockDuringTheOwnerCheckDropsTheOpenedVault() async throws {
        let rig = try makeModelRig()
        let model = try await rig.openedModel()
        model.lock()

        rig.hold.hold(.ownerCheck)
        let opening = Task { await model.open() }
        await waitUntil { rig.hold.waiting(.ownerCheck) == 1 }
        model.lock(reason: .screenLocked)
        rig.hold.release(.ownerCheck)
        await opening.value
        await model.settlePendingCommits()

        XCTAssertTrue(model.isLocked)
        XCTAssertNil(model.dek)
        XCTAssertNil(model.envelope)
        XCTAssertTrue(model.accounts.isEmpty)
        XCTAssertTrue(model.isOwnerAuthRequired)
        XCTAssertEqual(rig.authenticator.reasons, [AppModel.unlockReason])
    }

    func testLockWhileTheKeyIsReadDropsTheOpenedVault() async throws {
        let rig = try makeModelRig()
        _ = try await rig.openedModel()
        let model = rig.makeModel()

        rig.items.readGate.hold()
        let opening = Task { await model.open() }
        await waitUntil { rig.items.readGate.waiting >= 1 }
        model.lock(reason: .screenLocked)
        rig.items.readGate.release()
        await opening.value
        await model.settlePendingCommits()

        XCTAssertTrue(model.isLocked)
        XCTAssertNil(model.dek)
        XCTAssertNil(model.envelope)
        XCTAssertTrue(model.accounts.isEmpty)
        XCTAssertNil(model.errorMessage)
        XCTAssertTrue(rig.authenticator.reasons.isEmpty)
    }

    // MARK: Switching vaults

    func testSwitchingToTheBuiltInVaultDropsTheOpenVaultAsALockDoes() async throws {
        let rig = try makeModelRig()
        let model = try await rig.openedModel()
        model.present(.info("Copied"))
        let start = model.lockGeneration
        let posted = XCTNSNotificationExpectation(name: .tesseraVaultDidLock, object: model)
        posted.handler = { $0.userInfo?["reason"] as? String == LockReason.keyChanged.rawValue }

        rig.hold.hold(.read)
        model.useBuiltInVault()

        XCTAssertEqual(model.lockGeneration, start + 1)
        XCTAssertTrue(model.isLocked)
        XCTAssertNil(model.dek)
        XCTAssertNil(model.envelope)
        XCTAssertTrue(model.accounts.isEmpty)
        XCTAssertNil(model.notice)
        XCTAssertTrue(model.codeCache.isEmpty)
        XCTAssertFalse(model.isOwnerAuthRequired)
        await fulfillment(of: [posted], timeout: 1)

        rig.hold.release(.read)
        await waitUntil { !model.isLocked }
        XCTAssertTrue(rig.authenticator.reasons.isEmpty)
    }

    func testSwitchingWhileLockedPostsNoLock() async throws {
        let rig = try makeModelRig()
        _ = try await rig.openedModel()
        let model = rig.makeModel()
        let start = model.lockGeneration
        let posted = XCTNSNotificationExpectation(name: .tesseraVaultDidLock, object: model)
        posted.isInverted = true

        rig.hold.hold(.read)
        model.useBuiltInVault()

        XCTAssertEqual(model.lockGeneration, start + 1)
        await fulfillment(of: [posted], timeout: 0.2)
        rig.hold.release(.read)
        await waitUntil { !model.isLocked }
    }

    private func writeSharedVault(in rig: ModelRig) throws -> URL {
        let folder = rig.directory.appendingPathComponent("shared", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("vault.json")
        let envelope = try Envelope.create(accounts: KeyFixture.accounts, passphrase: Self.sharedPassphrase,
                                           argon2: rig.argon2)
        try rig.writeBytes(try envelope.encoded(), to: url)
        return url
    }
}
