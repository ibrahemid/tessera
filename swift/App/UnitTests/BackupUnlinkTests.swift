import Darwin
import Foundation
import XCTest
@testable import Tessera

final class BackupUnlinkTests: XCTestCase {
    private let readAt = timespec(tv_sec: 1_795_000_000, tv_nsec: 0)

    private func plant(_ text: String, at path: String, modified: timespec) throws -> stat {
        try VaultFiles.write(Data(text.utf8), to: URL(fileURLWithPath: path), mode: 0o600)
        var times = [modified, modified]
        XCTAssertEqual(utimensat(AT_FDCWD, path, &times, 0), 0)
        return try lstatOf(path)
    }

    private func lstatOf(_ path: String) throws -> stat {
        var info = stat()
        guard lstat(path, &info) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        return info
    }

    private func later(_ time: timespec) -> timespec { timespec(tv_sec: time.tv_sec + 1, tv_nsec: time.tv_nsec) }

    private func exists(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0
    }

    func testKeepsAFileRewrittenInPlace() throws {
        let path = try makeScratchDirectory().appendingPathComponent("tessera-backup-20261120.json").path
        let read = try plant("before", at: path, modified: readAt)
        let now = try plant("after!", at: path, modified: later(readAt))
        XCTAssertEqual(now.st_ino, read.st_ino)
        XCTAssertEqual(now.st_size, read.st_size)

        XCTAssertEqual(AutoBackupWriter().removeIfUnchanged(path, read: BackupFileStamp(read)), .changed)
        XCTAssertTrue(exists(path))
    }

    func testKeepsAFileThatChangedSizeOnly() throws {
        let path = try makeScratchDirectory().appendingPathComponent("tessera-backup-20261120.json").path
        let read = try plant("before", at: path, modified: readAt)
        let now = try plant("longer than before", at: path, modified: readAt)
        XCTAssertEqual(now.st_ino, read.st_ino)
        XCTAssertNotEqual(now.st_size, read.st_size)

        XCTAssertEqual(AutoBackupWriter().removeIfUnchanged(path, read: BackupFileStamp(read)), .changed)
        XCTAssertTrue(exists(path))
    }

    func testKeepsASameSizeFileSwappedIn() throws {
        let dir = try makeScratchDirectory()
        let path = dir.appendingPathComponent("tessera-backup-20261120.json").path
        let read = try plant("before", at: path, modified: readAt)
        let swap = dir.appendingPathComponent("swap.json").path
        _ = try plant("other!", at: swap, modified: read.st_mtimespec)
        XCTAssertEqual(rename(swap, path), 0)
        let now = try lstatOf(path)
        XCTAssertNotEqual(now.st_ino, read.st_ino)
        XCTAssertEqual(now.st_size, read.st_size)
        XCTAssertEqual(now.st_mtimespec.tv_sec, read.st_mtimespec.tv_sec)
        XCTAssertEqual(now.st_mtimespec.tv_nsec, read.st_mtimespec.tv_nsec)

        XCTAssertEqual(AutoBackupWriter().removeIfUnchanged(path, read: BackupFileStamp(read)), .changed)
        XCTAssertEqual(try String(contentsOfFile: path, encoding: .utf8), "other!")
    }

    func testKeepsANonRegularFile() throws {
        let dir = try makeScratchDirectory()
        let target = dir.appendingPathComponent("target.json").path
        _ = try plant("target", at: target, modified: readAt)
        let path = dir.appendingPathComponent("tessera-backup-20261120.json").path
        XCTAssertEqual(symlink(target, path), 0)
        let read = try lstatOf(path)

        XCTAssertEqual(AutoBackupWriter().removeIfUnchanged(path, read: BackupFileStamp(read)), .changed)
        XCTAssertTrue(exists(path))
        XCTAssertTrue(exists(target))
    }

    func testCountsAVanishedFileAsAbsent() throws {
        let path = try makeScratchDirectory().appendingPathComponent("tessera-backup-20261120.json").path
        let read = try plant("before", at: path, modified: readAt)
        XCTAssertEqual(unlink(path), 0)

        XCTAssertEqual(AutoBackupWriter().removeIfUnchanged(path, read: BackupFileStamp(read)), .absent)
    }

    func testRemovesTheFileRead() throws {
        let path = try makeScratchDirectory().appendingPathComponent("tessera-backup-20261120.json").path
        let read = try plant("before", at: path, modified: readAt)

        XCTAssertEqual(AutoBackupWriter().removeIfUnchanged(path, read: BackupFileStamp(read)), .removed)
        XCTAssertFalse(exists(path))
    }
}
