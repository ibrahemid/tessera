import Foundation
import TesseraCore
import XCTest
@testable import Tessera

@MainActor
final class ResetKeysTests: XCTestCase {
    func testResetDeletesTheKeysBackupAndRollbackCopyAndKeepsTheLockFile() async throws {
        let rig = try makeModelRig()
        let model = try await rig.openedModel()
        let oldDEK = try XCTUnwrap(model.dek)
        let old = try rig.thisMacKey(rig.fileEnvelope())
        try rig.writeBytes(Data("backup".utf8), to: rig.backupURL)
        try rig.rollback.save(try rig.fileBytes(), for: rig.vaultPath)
        if !FileManager.default.fileExists(atPath: rig.lockURL.path) { try rig.writeBytes(Data(), to: rig.lockURL) }

        await model.resetVault()
        await model.settlePendingCommits()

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
}
