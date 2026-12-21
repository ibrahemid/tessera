import Darwin
import Foundation
import TesseraCore

struct DamagedVaultRestore: Sendable {
    let location: VaultLocation
    let queue: VaultIOQueue

    init(location: VaultLocation, queue: VaultIOQueue = .shared) {
        self.location = location
        self.queue = queue
    }

    /// What the file a restore replaces is, which names the copy kept of it.
    enum Replaced: Equatable, Sendable {
        /// A file that doesn't read; one kept copy, replaced by the next restore.
        case damaged
        /// A file a newer Tessera saved; every one is kept, none is overwritten.
        case newer
    }

    static func damagedURL(for vault: URL) -> URL {
        URL(fileURLWithPath: vault.path + ".damaged")
    }

    /// The first free name of `vault.json.newer`, `vault.json.newer-2`, and so on.
    static func newerURL(for vault: URL) -> URL {
        let base = vault.path + ".newer"
        var candidate = URL(fileURLWithPath: base)
        var n = 2
        var info = stat()
        while lstat(candidate.path, &info) == 0 {
            candidate = URL(fileURLWithPath: "\(base)-\(n)")
            n += 1
        }
        return candidate
    }

    static func keptURL(for vault: URL, replacing replaced: Replaced) -> URL {
        switch replaced {
        case .damaged: return damagedURL(for: vault)
        case .newer: return newerURL(for: vault)
        }
    }

    func run(from source: URL, replacing replaced: Replaced = .damaged,
             confirm: @MainActor @Sendable () -> Bool) async throws -> Bool {
        let location = location
        guard location.hasDirectoryAccess else {
            throw VaultWriteError.io(operation: "restore", url: location.fileURL, errno: EACCES)
        }
        _ = try await queue.run { try Self.verifiedBytes(at: source) }
        guard await confirm() else { return false }
        try await queue.run {
            let target = DurableFile.resolvedTarget(location.fileURL)
            let lock: VaultFileLock
            do throws(VaultLockError) {
                lock = try VaultFileLock.acquire(for: target)
            } catch {
                throw VaultWriteError.lock(error)
            }
            defer { lock.release() }
            let bytes = try Self.verifiedBytes(at: source)
            if DurableFile.isSymlink(target) { throw VaultWriteError.missingFile(target) }
            if FileManager.default.fileExists(atPath: target.path) {
                try DurableFile.preserve(target, as: Self.keptURL(for: target, replacing: replaced))
            }
            try DurableFile.replace(bytes, at: target, hasDirectoryAccess: true,
                                    fileProtection: location.access == .container)
        }
        return true
    }

    private static func verifiedBytes(at source: URL) throws -> Data {
        let bytes = try DurableFile.read(source)
        guard (try? Envelope.decode(bytes)) != nil else { throw VaultWriteError.unparseable(source) }
        return bytes
    }
}

struct DamagedRestorePlan: Equatable {
    let replaced: DamagedVaultRestore.Replaced
    let title: String
    let body: String
}
