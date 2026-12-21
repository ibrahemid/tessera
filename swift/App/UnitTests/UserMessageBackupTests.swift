import Darwin
import Foundation
import XCTest
@testable import Tessera

final class UserMessageBackupTests: XCTestCase {
    private let folder = "~/Backups"
    private let nextSteps = ["Settings > Backup", "Finder", "Move or rename it", "tries again"]

    private var failures: [AutoBackupError] {
        [.folderUnavailable, .encode, .write(errno: ENOSPC), .write(errno: EACCES), .write(errno: EROFS),
         .write(errno: EIO),
         .dayFile(name: "tessera-backup-20261120.json", reason: .isVault),
         .dayFile(name: "tessera-backup-20261120.json", reason: .notRegular),
         .dayFile(name: "tessera-backup-20261120.json", reason: .otherName),
         .dayFile(name: "tessera-backup-20261120.json", reason: .notThisVault),
         .dayFile(name: "tessera-backup-20261120.json", reason: .undecided),
         .dayFileUnreadable(name: "tessera-backup-20261120.json", errno: EACCES),
         .prune(failed: []), .prune(failed: ["a"]), .prune(failed: ["a", "b"]),
         .cleanup(failed: []), .cleanup(failed: ["a"]), .cleanup(failed: ["a", "b"]),
         .cleanup(failed: [], unread: ["a"]), .cleanup(failed: [], unread: ["a", "b"]),
         .cleanup(failed: ["a"], unread: ["b"])]
    }

    func testEveryFailureNamesTheFolderAndANextStep() {
        let texts = failures.map { UserMessage.text(for: $0, folder: folder) }
        XCTAssertEqual(Set(texts).count, texts.count)
        for text in texts {
            XCTAssertTrue(text.contains(folder), text)
            XCTAssertTrue(nextSteps.contains { text.contains($0) }, text)
            XCTAssertTrue(text.hasSuffix("."), text)
            XCTAssertFalse(text.contains("\u{2014}"), text)
            XCTAssertFalse(text.contains("!"), text)
        }
        XCTAssertEqual(UserMessage.text(for: .write(errno: EPERM), folder: folder),
                       UserMessage.text(for: .write(errno: EACCES), folder: folder))
    }

    func testSettingsTextPointsBelowForUndecidedBackups() {
        let refused = AutoBackupError.dayFile(name: "tessera-backup-20261120.json", reason: .undecided)
        XCTAssertEqual(UserMessage.settingsText(for: refused, folder: folder),
                       "Didn’t save today’s backup: tessera-backup-20261120.json in ~/Backups opens with a key this "
                        + "vault doesn’t use. Delete those backups below, or move or rename the file.")
        XCTAssertTrue(UserMessage.text(for: refused, folder: folder)
            .hasSuffix("Delete those backups in Settings > Backup, or move or rename the file."))
        for failure in failures where failure != refused {
            XCTAssertEqual(UserMessage.settingsText(for: failure, folder: folder),
                           UserMessage.text(for: failure, folder: folder))
        }
    }

    func testCleanupTextNamesUnreadBackups() {
        XCTAssertEqual(UserMessage.text(for: .cleanup(failed: [], unread: ["tessera-backup-20261119.json"]),
                                        folder: folder),
                       "Couldn’t read tessera-backup-20261119.json in ~/Backups to check whether it opens with a "
                        + "passphrase this vault no longer uses. Make it readable or delete it in Finder. Tessera "
                        + "tries again after the next change.")
        let both = UserMessage.text(for: .cleanup(failed: ["a"], unread: ["b", "c"]), folder: folder)
        XCTAssertTrue(both.hasPrefix("Couldn’t delete a in ~/Backups."), both)
        XCTAssertTrue(both.contains(" Couldn’t read 2 backups in ~/Backups"), both)
    }

    func testOldKeyDeletionCountsTheFiles() {
        XCTAssertEqual(UserMessage.oldKeyBackupsDeleted(1, folder: folder),
                       "Deleted 1 older backup in ~/Backups that opened with the old key.")
        XCTAssertEqual(UserMessage.oldKeyBackupsDeleted(3, folder: folder),
                       "Deleted 3 older backups in ~/Backups that opened with the old key.")
    }

    func testWithoutAFolderNameTheTextSaysTheBackupFolder() {
        XCTAssertTrue(UserMessage.text(for: .folderUnavailable).contains(UserMessage.unnamedBackupFolder))
        XCTAssertEqual(UserMessage.backupFolderName(nil), UserMessage.unnamedBackupFolder)
        XCTAssertEqual(UserMessage.backupFolderName(""), UserMessage.unnamedBackupFolder)
        let inHome = RealHome.url().appendingPathComponent("Backups/Tessera", isDirectory: true).path
        XCTAssertEqual(UserMessage.backupFolderName(inHome), "~/Backups/Tessera")
        XCTAssertEqual(UserMessage.backupFolderName("/Volumes/Disk/Backups"), "/Volumes/Disk/Backups")
    }

    func testSystemErrorTextStartsWithACapital() {
        let text = UserMessage.text(for: .write(errno: EIO), folder: folder)
        XCTAssertTrue(text.contains("(Input/output error)"), text)
        XCTAssertNil(text.range(of: #"\([a-z]"#, options: .regularExpression), text)
    }

    func testUndecidedTextsCountTheFiles() {
        XCTAssertEqual(UserMessage.undecidedBackupsNotice(1, folder: folder),
                       "1 backup in ~/Backups opens with a key this vault doesn’t use. "
                        + "Delete or keep it in Settings > Backup.")
        XCTAssertEqual(UserMessage.undecidedBackupsNotice(3, folder: folder),
                       "3 backups in ~/Backups open with a key this vault doesn’t use. "
                        + "Delete or keep them in Settings > Backup.")
        XCTAssertTrue(UserMessage.undecidedBackupsRow(1, folder: folder).hasPrefix("1 backup in ~/Backups opens"))
        XCTAssertTrue(UserMessage.undecidedBackupsRow(2, folder: folder).hasPrefix("2 backups in ~/Backups open"))
        XCTAssertEqual(UserMessage.deleteUndecidedButton(1), "Delete Backup…")
        XCTAssertEqual(UserMessage.deleteUndecidedButton(2), "Delete Backups…")
        XCTAssertEqual(UserMessage.keepUndecidedButton(1), "Keep Backup")
        XCTAssertEqual(UserMessage.keepUndecidedButton(2), "Keep Backups")
        XCTAssertEqual(UserMessage.deleteUndecidedTitle(1, folder: folder), "Delete 1 backup in ~/Backups?")
        XCTAssertEqual(UserMessage.deleteUndecidedTitle(2, folder: folder), "Delete 2 backups in ~/Backups?")
        XCTAssertTrue(UserMessage.deleteUndecidedMessage(1).hasPrefix("It opens"))
        XCTAssertTrue(UserMessage.deleteUndecidedMessage(2).hasPrefix("They open"))
    }

    func testNotDurableNamesTheFolder() {
        XCTAssertEqual(UserMessage.backupNotDurable(folder: folder),
                       "The disk didn’t confirm the last backup in ~/Backups.")
    }

    func testResetLineFollowsTheSummary() {
        let path = "/Volumes/Disk/Backups"
        XCTAssertNil(UserMessage.resetBackupLine(
            AutomaticBackupSummary(folderPath: nil, isFolderReachable: false, newestFileName: nil)))
        XCTAssertEqual(UserMessage.resetBackupLine(
            AutomaticBackupSummary(folderPath: path, isFolderReachable: false, newestFileName: nil)),
            "Automatic backups of this vault stay in /Volumes/Disk/Backups, which Tessera can’t open now. "
                + "They open with the recovery passphrase.")
        XCTAssertEqual(UserMessage.resetBackupLine(
            AutomaticBackupSummary(folderPath: path, isFolderReachable: true, newestFileName: nil)),
            "No automatic backup of this vault is in /Volumes/Disk/Backups.")
        XCTAssertEqual(UserMessage.resetBackupLine(
            AutomaticBackupSummary(folderPath: path, isFolderReachable: true,
                                   newestFileName: "tessera-backup-20261120.json")),
            "Automatic backups of this vault stay in /Volumes/Disk/Backups. "
                + "The newest, tessera-backup-20261120.json, opens with the recovery passphrase.")
    }
}
