import Foundation
import TesseraCore

struct VaultLocation: Sendable, Equatable {
    enum Access: Sendable, Equatable { case container, folder, fileOnly }
    let fileURL: URL
    let access: Access
    var hasDirectoryAccess: Bool { access != .fileOnly }
}

enum VaultSidecar {
    static func backupURL(for vault: URL) -> URL { URL(fileURLWithPath: vault.path + ".bak") }
    static func lockURL(for vault: URL) -> URL { URL(fileURLWithPath: vault.path + ".lock") }
    static let tempPrefix = ".tess-"
    static let tempSuffix = ".tmp"
}

struct VaultSnapshot: Sendable {
    let bytes: Data
    let envelope: Envelope
    let modifiedAt: Date?
}

struct OpenedVault: Sendable {
    let snapshot: VaultSnapshot
    let accounts: [Account]
}

enum BackupPolicy: Sendable { case copyCurrent, keep }

struct VaultCommit: Sendable {
    let envelope: Envelope
    let accounts: [Account]
    let dek: Data
    let backupPolicy: BackupPolicy
    var isRotation: Bool = false
    var appKeyWrapSalt: String? = nil
}

struct CommittedVault: Sendable {
    let envelope: Envelope
    let accounts: [Account]
    let dek: Data
    let bytes: Data
    let modifiedAt: Date?
    var isRotation: Bool = false
    var appKeyWrapSalt: String? = nil
}

struct DamagedVaultInfo: Sendable, Equatable {
    let vault: URL
    let backup: URL?
    let rollback: URL?
}

/// What a compare-and-restore found when it checked the file.
enum RestoreOutcome: Sendable, Equatable {
    /// The file held the committed bytes and is back to its state before that commit.
    case restored
    /// The file no longer held the committed bytes, or was gone; it was left as it is.
    case changedSince
}

protocol VaultTransaction: Sendable {
    var location: VaultLocation { get }
    func read() async throws -> VaultSnapshot
    func commit(heldDEK: Data, _ transform: @escaping @Sendable (OpenedVault) throws -> VaultCommit) async throws -> CommittedVault
    func create(_ commit: VaultCommit) async throws -> CommittedVault
    /// Writes `bytes` over the file only while it still holds exactly `committed`.
    func restore(verbatim bytes: Data, ifStill committed: Data) async throws -> RestoreOutcome
    /// Removes the file only while it still holds exactly `committed`; a link
    /// at the vault's path is a file that changed since.
    func removeCreated(ifStill committed: Data) async throws -> RestoreOutcome
    func readBackup() async throws -> VaultSnapshot?
    func deleteBackup() async throws
    func committedIsFinal(_ committed: CommittedVault) async
    func prepareRotation(opened: OpenedVault, heldDEK: Data) async
}

extension VaultTransaction {
    func committedIsFinal(_ committed: CommittedVault) async {}
    func prepareRotation(opened: OpenedVault, heldDEK: Data) async {}
}

enum VaultLockError: Error, Equatable {
    case timedOut(URL), symlink(URL), notRegularFile(URL), wrongOwner(URL), wrongMode(URL, mode: UInt16), io(URL, errno: Int32)
}

enum VaultWriteError: Error, Equatable {
    case keyChanged, missingFile(URL), alreadyExists(URL), unparseable(URL), newerFormat(URL), noWraps
    case concurrentChange(URL), lock(VaultLockError), io(operation: String, url: URL, errno: Int32)
    case tooLarge(URL, size: Int, limit: Int)
}
