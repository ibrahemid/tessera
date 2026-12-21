import Foundation
import TesseraCore
import XCTest
@testable import Tessera

@MainActor
final class ResetAutomaticBackupTests: XCTestCase {
    private static let p1 = "reset-backup-passphrase-1"
    private static let p2 = "reset-backup-passphrase-2"

    private var today: String { BackupDates.name(Date()) }

    private func settle(_ model: AppModel) async {
        await model.settlePendingCommits()
        await model.settlePendingBackups()
    }

    private func backedUpModel(_ rig: ModelRig, folder: URL) async throws -> AppModel {
        let model = try await rig.openedModel()
        try await rig.saveRecovery(Self.p1, in: model)
        await settle(model)
        XCTAssertTrue(model.chooseBackupFolder(folder))
        await settle(model)
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent(today).path))
        return model
    }

    func testTheResetConfirmationNamesTheNewestAutomaticBackup() async throws {
        let rig = try makeModelRig()
        let folder = try makeScratchDirectory()
        let model = try await backedUpModel(rig, folder: folder)
        let summary = await model.automaticBackupSummary(forVaultAt: model.store.vaultKey)
        let line = try XCTUnwrap(UserMessage.resetBackupLine(summary))

        let confirmation = await model.prepareResetConfirmation()

        XCTAssertTrue(confirmation.message.hasSuffix(line), confirmation.message)
        XCTAssertTrue(confirmation.message.contains(today), confirmation.message)
        XCTAssertFalse(confirmation.removal.contains(line))
        XCTAssertFalse(confirmation.message.contains("No backup of this vault is on record"))
    }

    func testWithoutAutomaticBackupsTheConfirmationSaysNoneIsOnRecord() async throws {
        let rig = try makeModelRig()
        let model = try await rig.openedModel()

        let confirmation = await model.prepareResetConfirmation()

        XCTAssertEqual(confirmation, model.resetConfirmation())
        XCTAssertTrue(confirmation.message.hasSuffix(
            "No backup of this vault is on record. Export one first from Settings > Backup to keep these accounts."))
    }

    func testResetStopsBackingUpTheNewVaultIntoTheOldVaultsFolder() async throws {
        let rig = try makeModelRig()
        let folder = try makeScratchDirectory()
        let model = try await backedUpModel(rig, folder: folder)
        let file = folder.appendingPathComponent(today)
        let before = try Data(contentsOf: file)
        let oldKey = model.store.vaultKey

        await model.resetVault()
        await settle(model)
        XCTAssertFalse(model.isLocked)
        try await rig.saveRecovery(Self.p2, in: model)
        model.addAccount(VaultFixture.account("", issuer: "GitHub", account: "me"))
        await settle(model)

        XCTAssertNil(model.backupSettings.folderPath)
        XCTAssertNil(model.backupSettings.folderPath(forVault: oldKey))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [today])
        XCTAssertEqual(try Data(contentsOf: file), before)
    }

    func testASwitchWhileLockedRebindsTheBackupSettingsToTheVaultNowInUse() async throws {
        let rig = try makeModelRig()
        let folder = try makeScratchDirectory()
        let model = try await backedUpModel(rig, folder: folder)
        let builtIn = model.store.vaultKey
        let path = try XCTUnwrap(model.backupSettings.folderPath)
        model.lock()
        let other = rig.directory.appendingPathComponent("shared.json")
        try rig.writeBytes(try Envelope.create(accounts: [], passphrase: Self.p2, argon2: rig.argon2).encoded(), to: other)
        XCTAssertTrue(model.store.setExternal(other))
        await model.open()
        await model.unlockWithPassphrase(Self.p2)
        XCTAssertFalse(model.isLocked)
        XCTAssertNil(model.backupSettings.folderPath)
        model.lock()

        model.useBuiltInVault()

        XCTAssertTrue(model.isLocked)
        XCTAssertEqual(model.store.vaultKey, builtIn)
        XCTAssertEqual(model.backupSettings.folderPath, path)
        XCTAssertEqual(model.backupSettings.folderURL?.standardizedFileURL.path,
                       folder.standardizedFileURL.path)
    }
}
