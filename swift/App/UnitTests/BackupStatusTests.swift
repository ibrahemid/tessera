import Darwin
import Foundation
import XCTest
@testable import Tessera

@MainActor
final class BackupStatusTests: XCTestCase {
    private let folder = URL(fileURLWithPath: "/Users/me/Backups", isDirectory: true)
    private let at = BackupDates.at(2026, 11, 20, 9)

    private var success: BackupResult { BackupResult(at: at, fileName: "tessera-backup-20261120.json", failure: nil) }
    private var failure: BackupResult {
        BackupResult(at: at, fileName: nil, failure: UserMessage.text(for: AutoBackupError.write(errno: ENOSPC)))
    }

    func testStatusFollowsTheFolderThenThePassphrase() {
        let path = folder.path
        XCTAssertEqual(BackupStatus.derive(folder: .none, path: nil, hasPassphraseWrap: true, last: success), .off)
        XCTAssertEqual(BackupStatus.derive(folder: .none, path: nil, hasPassphraseWrap: false, last: nil), .off)
        XCTAssertEqual(BackupStatus.derive(folder: .unavailable, path: path, hasPassphraseWrap: true, last: success),
                       .folderUnavailable(path: path))
        XCTAssertEqual(BackupStatus.derive(folder: .available(folder), path: path, hasPassphraseWrap: false,
                                           last: success), .needsPassphrase)
        XCTAssertEqual(BackupStatus.derive(folder: .available(folder), path: path, hasPassphraseWrap: true,
                                           last: nil), .ready(last: nil))
        XCTAssertEqual(BackupStatus.derive(folder: .available(folder), path: path, hasPassphraseWrap: true,
                                           last: success), .ready(last: success))
        XCTAssertEqual(BackupStatus.derive(folder: .available(folder), path: path, hasPassphraseWrap: true,
                                           last: failure), .ready(last: failure))
    }

    func testOnlyTheFirstFailureAfterASuccessCounts() {
        XCTAssertTrue(BackupStatus.isFirstFailure(failure, after: nil))
        XCTAssertTrue(BackupStatus.isFirstFailure(failure, after: success))
        XCTAssertFalse(BackupStatus.isFirstFailure(failure, after: failure))
        XCTAssertFalse(BackupStatus.isFirstFailure(success, after: failure))
        XCTAssertFalse(BackupStatus.isFirstFailure(success, after: nil))
    }

    func testEveryErrorHasItsOwnText() {
        let errors: [AutoBackupError] = [.folderUnavailable, .needsPassphrase, .write(errno: ENOSPC),
                                         .write(errno: EACCES), .tooLarge(size: 2, limit: 1),
                                         .prune(failed: []), .prune(failed: ["a"]),
                                         .prune(failed: ["a", "b", "c"])]
        let texts = errors.map { UserMessage.text(for: $0) }
        XCTAssertEqual(Set(texts).count, errors.count)
        for (error, text) in zip(errors, texts) {
            XCTAssertEqual(UserMessage.text(for: error as Error, context: .settings), text)
            XCTAssertEqual(error.localizedDescription, text)
            XCTAssertFalse(text.contains("operation couldn"), text)
            XCTAssertFalse(text.contains("AutoBackupError"), text)
            XCTAssertTrue(text.hasSuffix("."), text)
        }
        XCTAssertTrue(UserMessage.text(for: AutoBackupError.prune(failed: ["a", "b", "c"])).contains("3"))
    }

    func testUnavailableStatusPointsAtTheShownFolder() {
        XCTAssertEqual(UserMessage.text(for: BackupStatus.folderUnavailable(path: "/Volumes/Disk/Backups")),
                       "Can’t reach this folder. Connect its disk or choose it again.")
        XCTAssertEqual(UserMessage.text(for: BackupStatus.folderUnavailable(path: nil)),
                       "Can’t reach the backup folder. Choose it again.")
        XCTAssertEqual(UserMessage.text(for: BackupStatus.folderUnavailable(path: "")),
                       "Can’t reach the backup folder. Choose it again.")
    }

    func testOffStatusSaysHowToTurnBackupsOn() {
        let text = UserMessage.text(for: BackupStatus.off)
        XCTAssertTrue(text.hasPrefix("Automatic backups are off."), text)
        XCTAssertTrue(text.contains("Choose a folder"), text)
    }

    func testEveryStatusHasItsOwnText() {
        let statuses: [BackupStatus] = [.off, .needsPassphrase, .folderUnavailable(path: folder.path),
                                        .ready(last: nil)]
        let texts = statuses.map { UserMessage.text(for: $0) }
        XCTAssertEqual(Set(texts).count, statuses.count)
        XCTAssertFalse(texts.contains(""))
        XCTAssertEqual(UserMessage.text(for: BackupStatus.ready(last: failure)),
                       UserMessage.text(for: BackupStatus.ready(last: nil)))
    }

    func testLastBackupLineShowsTheTimeOrTheFailure() {
        XCTAssertEqual(UserMessage.lastAutomaticBackup(nil), UserMessage.noAutomaticBackupYet)
        XCTAssertEqual(UserMessage.lastAutomaticBackup(success), at.formatted(date: .abbreviated, time: .shortened))
        XCTAssertEqual(UserMessage.lastAutomaticBackup(failure), failure.failure)
    }
}
