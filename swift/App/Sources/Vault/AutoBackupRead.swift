import Darwin
import Foundation
import TesseraCore

struct BackupFileStamp: Equatable, Sendable {
    let device: dev_t
    let inode: ino_t
    let size: off_t
    let modifiedSeconds: Int
    let modifiedNanoseconds: Int

    init(_ info: stat) {
        device = info.st_dev
        inode = info.st_ino
        size = info.st_size
        modifiedSeconds = info.st_mtimespec.tv_sec
        modifiedNanoseconds = info.st_mtimespec.tv_nsec
    }
}

enum BackupFileRead: Sendable {
    case vault(Envelope, BackupFileStamp)
    case skipped
    case unreadable(errno: Int32)

    var envelope: Envelope? {
        guard case .vault(let envelope, _) = self else { return nil }
        return envelope
    }
}

enum BackupFileRemoval: Equatable, Sendable {
    case removed, absent, changed
    case failed(errno: Int32)
}

extension AutoBackupWriter {
    static func readBackupFile(_ url: URL, limit: Int = DurableFile.vaultSizeLimit) -> BackupFileRead {
        let path = url.path
        let fd = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW)
        guard fd >= 0 else {
            let code = errno
            var info = stat()
            if lstat(path, &info) != 0 { return errno == ENOENT ? .skipped : .unreadable(errno: code) }
            return info.st_mode & S_IFMT == S_IFREG ? .unreadable(errno: code) : .skipped
        }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0 else { return .unreadable(errno: errno) }
        guard info.st_mode & S_IFMT == S_IFREG, info.st_size <= off_t(limit) else { return .skipped }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let count = buffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
            if count < 0 {
                let code = errno
                if code == EINTR { continue }
                return .unreadable(errno: code)
            }
            if count == 0 { break }
            data.append(contentsOf: buffer[0..<count])
            if data.count > limit { return .skipped }
        }
        guard let envelope = try? Envelope.decode(data) else { return .skipped }
        return .vault(envelope, BackupFileStamp(info))
    }
}
