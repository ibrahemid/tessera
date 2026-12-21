import Foundation
import TesseraCore
import XCTest
@testable import Tessera

@MainActor
final class ExportFailureMessageTests: XCTestCase {
    private let url = URL(fileURLWithPath: "/tmp/tessera-backup.json")

    private func export(_ error: Error) -> String {
        UserMessage.text(for: error, context: .export, url: url)
    }

    func testAFullDiskSaysToFreeSpace() {
        let expected = "Couldn’t save to tessera-backup.json: the disk is full. Free some space or choose another folder."
        XCTAssertEqual(export(VaultWriteError.io(operation: "write", url: url, errno: ENOSPC)), expected)
        XCTAssertEqual(export(CocoaError(.fileWriteOutOfSpace)), expected)
        XCTAssertEqual(export(POSIXError(.EDQUOT)), expected)
    }

    func testAFolderWithoutWriteAccessSaysToChooseAnother() {
        let expected = "Couldn’t save to tessera-backup.json: Tessera can’t write to that folder. Choose another folder."
        XCTAssertEqual(export(VaultWriteError.io(operation: "rename", url: url, errno: EACCES)), expected)
        XCTAssertEqual(export(VaultWriteError.lock(.io(url, errno: EPERM))), expected)
        XCTAssertEqual(export(VaultLockError.io(url, errno: EACCES)), expected)
        XCTAssertEqual(export(CocoaError(.fileWriteNoPermission)), expected)
    }

    func testAReadOnlyDiskSaysSo() {
        let expected = "Couldn’t save to tessera-backup.json: that disk is read-only. Choose another folder."
        XCTAssertEqual(export(VaultWriteError.io(operation: "open", url: url, errno: EROFS)), expected)
        XCTAssertEqual(export(CocoaError(.fileWriteVolumeReadOnly)), expected)
    }

    func testAnyOtherFailureNamesTheFileWithoutSystemText() {
        let errors: [Error] = [
            VaultWriteError.io(operation: "fsync", url: url, errno: EIO),
            POSIXError(.EIO),
            CocoaError(.fileWriteUnknown),
            NSError(domain: "SomeDomain", code: 7, userInfo: [NSLocalizedDescriptionKey: "the operation couldn’t be completed"]),
        ]
        for error in errors {
            XCTAssertEqual(export(error), "Couldn’t save to tessera-backup.json. Choose another folder.", "\(error)")
        }
    }

    func testTheNamedFileWinsOverTheTemporaryOne() {
        let temporary = URL(fileURLWithPath: "/tmp/.tessera-backup.json.tmp-1")
        XCTAssertEqual(export(VaultWriteError.io(operation: "write", url: temporary, errno: EIO)),
                       "Couldn’t save to tessera-backup.json. Choose another folder.")
        XCTAssertEqual(UserMessage.text(for: VaultWriteError.io(operation: "write", url: temporary, errno: EIO),
                                        context: .export, url: nil),
                       "Couldn’t save to .tessera-backup.json.tmp-1. Choose another folder.")
    }

    func testATooLargeExportKeepsItsOwnSentence() {
        let error = VaultWriteError.tooLarge(url, size: 70 << 20, limit: 64 << 20)
        XCTAssertEqual(export(error), UserMessage.backupExportTooLarge("tessera-backup.json"))
    }

    func testOtherContextsKeepTheirWording() {
        let error = VaultWriteError.io(operation: "write", url: url, errno: ENOSPC)
        XCTAssertEqual(UserMessage.text(for: error, context: .save, url: url),
                       UserMessage.text(for: error))
    }
}

@MainActor
final class ResetMessageTests: XCTestCase {
    func testLeftoverDetailHasALinePerCopyAndTheKeyCount() {
        XCTAssertEqual(UserMessage.resetLeftoverDetail(ResetLeftovers()), [])
        XCTAssertEqual(UserMessage.resetLeftoverDetail(ResetLeftovers(keptCopies: [.backup], deletedCopies: [.rollback],
                                                                      keptKeys: 1)), [
            "The old vault’s previous version is still on disk.",
            "The old vault’s copy from before the key change couldn’t go to the Trash and was deleted.",
            "1 key of the old vault is still in this Mac’s Keychain.",
        ])
        XCTAssertEqual(UserMessage.resetLeftoverDetail(ResetLeftovers(keptKeys: 2)),
                       ["2 keys of the old vault are still in this Mac’s Keychain."])
    }

    func testTheAutomaticBackupLineTakesThePlaceOfNoBackupOnRecord() {
        let line = "Automatic backups of this vault stay in Backups."
        let confirmation = ResetConfirmation(isExternal: false, vaultName: "Tessera’s vault", accountCount: 2,
                                             lastBackup: nil, copies: [.backup], automaticBackupLine: line)
        XCTAssertEqual(confirmation.removal, "Moves Tessera’s vault, with its 2 accounts, to the Trash and deletes its "
                        + "key in this Mac’s Keychain. Its previous version goes to the Trash too.")
        XCTAssertEqual(confirmation.message, confirmation.removal + " " + line)
    }

    func testTheAutomaticBackupLineFollowsTheLastExport() {
        let line = "Automatic backups of this vault stay in Backups."
        let confirmation = ResetConfirmation(isExternal: false, vaultName: "Tessera’s vault", accountCount: nil,
                                             lastBackup: Date(timeIntervalSince1970: 1_800_000_000), copies: [],
                                             automaticBackupLine: line)
        XCTAssertTrue(confirmation.message.contains("Restore it afterwards from Settings > Backup. " + line))
        XCTAssertEqual(confirmation.removal, "Moves Tessera’s vault to the Trash and deletes its key in this Mac’s Keychain.")
    }

    func testADisconnectRemovesOnlyTheLink() {
        let confirmation = ResetConfirmation(isExternal: true, vaultName: "~/vault.json", accountCount: 1,
                                             lastBackup: nil, copies: [], automaticBackupLine: "Backups stay.")
        XCTAssertEqual(confirmation.removal, confirmation.message)
        XCTAssertFalse(confirmation.message.contains("Backups stay."))
    }
}

@MainActor
final class OldBackupsDeletionLineTests: XCTestCase {
    private static let p1 = "deletion-line-passphrase-1"

    func testWithoutAutomaticBackupsNothingIsSaid() async throws {
        let rig = try makeModelRig()
        let model = try await rig.openedModel()
        try await rig.saveRecovery(Self.p1, in: model)

        XCTAssertNil(model.oldBackupsDeletionLine(isKeyChange: false))
        XCTAssertNil(model.oldBackupsDeletionLine(isKeyChange: true))
    }

    func testAFirstPassphraseDeletesNothing() async throws {
        let rig = try makeModelRig()
        let model = try await rig.openedModel()
        XCTAssertTrue(model.chooseBackupFolder(try makeScratchDirectory()))

        XCTAssertNil(model.oldBackupsDeletionLine(isKeyChange: false))
    }

    func testAChangeNamesTheFolderAndWhatGoes() async throws {
        let rig = try makeModelRig()
        let model = try await rig.openedModel()
        try await rig.saveRecovery(Self.p1, in: model)
        await model.settlePendingCommits()
        XCTAssertTrue(model.chooseBackupFolder(try makeScratchDirectory()))
        let folder = UserMessage.backupFolderName(model.backupSettings.folderPath)

        XCTAssertEqual(model.oldBackupsDeletionLine(isKeyChange: false),
                       "Automatic backups in \(folder) that open with the old passphrase are deleted.")
        XCTAssertEqual(model.oldBackupsDeletionLine(isKeyChange: true),
                       "Automatic backups in \(folder) made with the old key are deleted.")
    }
}
