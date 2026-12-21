import Foundation
import TesseraCore
import XCTest
@testable import Tessera

@MainActor
final class AutomaticBackupSummaryTests: XCTestCase {
    private static let p1 = "summary-passphrase-1"
    private static let p2 = "summary-passphrase-2"

    private func dayName(_ daysAgo: Int) -> String {
        BackupDates.name(BackupDates.adding(days: -daysAgo, to: Date()))
    }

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
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent(dayName(0)).path))
        return model
    }

    private func plant(_ data: Data, in folder: URL, daysAgo: Int) throws -> String {
        let name = dayName(daysAgo)
        try VaultFiles.write(data, to: folder.appendingPathComponent(name), mode: 0o600)
        return name
    }

    private func foreignCopy(_ rig: ModelRig) throws -> Data {
        try Envelope.create(accounts: [], passphrase: Self.p2, argon2: rig.argon2).encoded()
    }

    func testWithoutAFolderThereIsNothingToSay() async throws {
        let rig = try makeModelRig()
        let model = try await rig.openedModel()

        let summary = await model.automaticBackupSummary(forVaultAt: model.store.vaultKey)

        XCTAssertEqual(summary, AutomaticBackupSummary(folderPath: nil, isFolderReachable: false, newestFileName: nil))
        XCTAssertNil(UserMessage.resetBackupLine(summary))
    }

    func testNewestBackupOfThisVaultIsNamed() async throws {
        let rig = try makeModelRig()
        let folder = try makeScratchDirectory()
        let model = try await backedUpModel(rig, folder: folder)

        let summary = await model.automaticBackupSummary(forVaultAt: model.store.vaultKey)

        XCTAssertEqual(summary.folderPath, model.backupSettings.folderPath)
        XCTAssertTrue(summary.isFolderReachable)
        XCTAssertEqual(summary.newestFileName, dayName(0))
    }

    func testNewerBackupOfAnotherVaultIsSkipped() async throws {
        let rig = try makeModelRig()
        let folder = try makeScratchDirectory()
        let model = try await backedUpModel(rig, folder: folder)
        let own = try Data(contentsOf: folder.appendingPathComponent(dayName(0)))
        try FileManager.default.removeItem(at: folder.appendingPathComponent(dayName(0)))
        let older = try plant(own, in: folder, daysAgo: 3)
        _ = try plant(try foreignCopy(rig), in: folder, daysAgo: 1)

        let summary = await model.automaticBackupSummary(forVaultAt: model.store.vaultKey)

        XCTAssertEqual(summary.newestFileName, older)
    }

    func testOnlyOtherVaultsBackupsMeansNone() async throws {
        let rig = try makeModelRig()
        let folder = try makeScratchDirectory()
        let model = try await backedUpModel(rig, folder: folder)
        try FileManager.default.removeItem(at: folder.appendingPathComponent(dayName(0)))
        _ = try plant(try foreignCopy(rig), in: folder, daysAgo: 1)

        let summary = await model.automaticBackupSummary(forVaultAt: model.store.vaultKey)

        XCTAssertTrue(summary.isFolderReachable)
        XCTAssertNil(summary.newestFileName)
        XCTAssertEqual(UserMessage.resetBackupLine(summary),
                       "No automatic backup of this vault is in "
                        + "\(UserMessage.backupFolderName(model.backupSettings.folderPath)).")
    }

    func testRemovedFolderIsUnreachable() async throws {
        let rig = try makeModelRig()
        let folder = try makeScratchDirectory()
        let model = try await backedUpModel(rig, folder: folder)
        let path = model.backupSettings.folderPath
        try FileManager.default.removeItem(at: folder)

        let summary = await model.automaticBackupSummary(forVaultAt: model.store.vaultKey)

        XCTAssertEqual(summary.folderPath, path)
        XCTAssertFalse(summary.isFolderReachable)
        XCTAssertNil(summary.newestFileName)
    }

    func testLockedVaultIsReadFromItsFile() async throws {
        let rig = try makeModelRig()
        let folder = try makeScratchDirectory()
        let model = try await backedUpModel(rig, folder: folder)
        model.lock()

        let summary = await model.automaticBackupSummary(forVaultAt: model.store.vaultKey)

        XCTAssertTrue(model.isLocked)
        XCTAssertEqual(summary.newestFileName, dayName(0))
    }

    func testAnotherVaultUsesItsOwnRecord() async throws {
        let rig = try makeModelRig()
        let folder = try makeScratchDirectory()
        let model = try await backedUpModel(rig, folder: folder)
        let first = model.store.vaultKey
        model.lock()
        let other = rig.directory.appendingPathComponent("shared.json")
        try rig.writeBytes(try foreignCopy(rig), to: other)
        XCTAssertTrue(model.store.setExternal(other))
        await model.open()
        await model.unlockWithPassphrase(Self.p2)
        XCTAssertFalse(model.isLocked)
        XCTAssertNotEqual(model.store.vaultKey, first)

        let summary = await model.automaticBackupSummary(forVaultAt: first)
        let current = await model.automaticBackupSummary(forVaultAt: model.store.vaultKey)

        XCTAssertEqual(summary.newestFileName, dayName(0))
        XCTAssertTrue(summary.isFolderReachable)
        XCTAssertNil(current.folderPath)
    }
}
