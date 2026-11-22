#if DEBUG
import Darwin
import Foundation

enum ProcessSlotError: Error, Equatable, CustomStringConvertible {
    case allTaken(count: Int, directory: String)
    case lockFile(operation: String, path: String, errno: Int32)

    var description: String {
        switch self {
        case let .allTaken(count, directory):
            return "all \(count) slots in \(directory) are held by running processes; quit one and run again"
        case let .lockFile(operation, path, code):
            return "\(operation) \(path): \(String(cString: strerror(code)))"
        }
    }
}

/// One of a fixed set of numbered slots, held through an exclusive `flock` on its lock file until the
/// last reference goes away or the process exits, so a killed process frees its slot as well.
final class ProcessSlot: Sendable {
    let number: Int
    private let descriptor: Int32

    private init(number: Int, descriptor: Int32) {
        self.number = number
        self.descriptor = descriptor
    }

    deinit { close(descriptor) }

    /// Claims the lowest-numbered slot under `directory` that no open lock file holds.
    static func claim(in directory: URL, count: Int) throws(ProcessSlotError) -> ProcessSlot {
        if mkdir(directory.path, 0o700) != 0 {
            let code = errno
            guard code == EEXIST else { throw .lockFile(operation: "mkdir", path: directory.path, errno: code) }
        }
        for number in 0..<count {
            let path = directory.appendingPathComponent("\(number).lock").path
            let descriptor = open(path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
            guard descriptor >= 0 else {
                let code = errno
                throw .lockFile(operation: "open", path: path, errno: code)
            }
            if flock(descriptor, LOCK_EX | LOCK_NB) == 0 { return ProcessSlot(number: number, descriptor: descriptor) }
            let code = errno
            close(descriptor)
            guard code == EWOULDBLOCK else { throw .lockFile(operation: "flock", path: path, errno: code) }
        }
        throw .allTaken(count: count, directory: directory.path)
    }
}
#endif
