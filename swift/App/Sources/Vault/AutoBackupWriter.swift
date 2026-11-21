import Darwin
import Foundation
import TesseraCore

enum DayFileRefusal: String, Codable, Sendable {
    case isVault, notRegular, otherName, notThisVault, undecided
}

enum AutoBackupError: Error, Equatable, Sendable, LocalizedError {
    case folderUnavailable, needsPassphrase, encode
    case write(errno: Int32)
    case dayFile(name: String, reason: DayFileRefusal)
    case prune(failed: [String])
    case cleanup(failed: [String])

    var errorDescription: String? { UserMessage.text(for: self) }
}

struct BackupResult: Codable, Equatable, Sendable {
    let at: Date
    let fileName: String?
    let failure: String?
    var notDurable = false
}

extension BackupResult {
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        at = try c.decode(Date.self, forKey: .at)
        fileName = try c.decodeIfPresent(String.self, forKey: .fileName)
        failure = try c.decodeIfPresent(String.self, forKey: .failure)
        notDurable = try c.decodeIfPresent(Bool.self, forKey: .notDurable) ?? false
    }
}

enum KeyTestCandidate: Sendable {
    case file(Envelope), none, unlisted
}

enum NewestBackupFile: Sendable {
    case file(name: String, envelope: Envelope), none, unlisted
}

struct AutoBackupJob: Sendable {
    let vaultKey: String
    let epoch: Int
    let vault: URL
    let folder: URL
    let envelope: Envelope
    let writesDayFile: Bool
    let stripSalt: String?
    let record: BackupWrapRecord
    let at: Date
}

struct AutoBackupOutcome: Sendable, Equatable {
    var written: BackupResult?
    var failures: [AutoBackupError]
    var writtenFingerprints: [String]
    var vaultDigest: String
    var removed: [String]
    var cleaned: [String]
    var cleanupCovered: [String]?
    var undecidedFiles: Int?

    static let empty = AutoBackupOutcome(written: nil, failures: [], writtenFingerprints: [], vaultDigest: "",
                                         removed: [], cleaned: [], cleanupCovered: nil, undecidedFiles: nil)
}

struct AutoBackupWriter: Sendable {
    typealias Remove = @Sendable (String) -> Int32
    typealias Read = @Sendable (URL) -> Envelope?
    typealias SyncDirectory = @Sendable (URL) -> Int32

    static let systemRemove: Remove = { path in unlink(path) == 0 ? 0 : errno }

    static let systemRead: Read = { url in
        guard let data = try? DurableFile.read(url, followingLinks: false) else { return nil }
        return try? Envelope.decode(data)
    }

    private static let passphraseType = "passphrase"

    private let remove: Remove
    private let read: Read
    private let syncDirectory: SyncDirectory

    init(remove: @escaping Remove = AutoBackupWriter.systemRemove, read: @escaping Read = AutoBackupWriter.systemRead,
         syncDirectory: @escaping SyncDirectory = DurableFile.systemSyncDirectory) {
        self.remove = remove
        self.read = read
        self.syncDirectory = syncDirectory
    }

    static func hasEntry(named name: String, in names: [String]) -> Bool {
        names.contains { $0.utf8.elementsEqual(name.utf8) }
    }

    func keyTestCandidate(folder: URL, vault: URL, wraps: [String]) -> KeyTestCandidate {
        switch newestFile(folder: folder, vault: vault, wraps: wraps) {
        case .unlisted: return .unlisted
        case .none: return .none
        case .file(_, let envelope): return .file(envelope)
        }
    }

    func newestFile(folder: URL, vault: URL, wraps: [String]) -> NewestBackupFile {
        let scoped = folder.startAccessingSecurityScopedResource()
        defer { if scoped { folder.stopAccessingSecurityScopedResource() } }
        guard case .success(let names) = Self.list(folder) else { return .unlisted }
        let wanted = Set(wraps)
        guard !wanted.isEmpty else { return .none }
        let vaultID = Self.fileID(vault.path, followingLinks: true)
        for name in BackupRotation.exactNamesNewestFirst(names) {
            let url = folder.appendingPathComponent(name, isDirectory: false)
            guard !Self.isVault(url.path, vaultID), let envelope = read(url) else { continue }
            if envelope.passphraseWrapFingerprints().contains(where: wanted.contains) {
                return .file(name: name, envelope: envelope)
            }
        }
        return .none
    }

    func write(_ job: AutoBackupJob) -> AutoBackupOutcome {
        var outcome = AutoBackupOutcome.empty
        let scoped = job.folder.startAccessingSecurityScopedResource()
        defer { if scoped { job.folder.stopAccessingSecurityScopedResource() } }
        guard Self.isFolder(job.folder) else {
            outcome.failures = [.folderUnavailable]
            return outcome
        }
        DurableFile.sweepStaleBackupTemps(in: job.folder)
        let vault = Self.fileID(job.vault.path, followingLinks: true)
        let current = job.envelope.passphraseWrapFingerprints(excludingSalt: job.stripSalt)
        if job.writesDayFile {
            writeDayFile(job, current: current, vault: vault, into: &outcome)
        }
        if job.record.cleanupOwed || !job.record.undecided.isEmpty {
            sweepOldKeyFiles(job, current: current, vault: vault, into: &outcome)
        }
        return outcome
    }

    private func writeDayFile(_ job: AutoBackupJob, current: [String], vault: FileID?,
                              into outcome: inout AutoBackupOutcome) {
        var stripped = job.envelope
        stripped.wraps = job.envelope.wraps.filter { Self.isKept($0, stripSalt: job.stripSalt) }
        guard !stripped.wraps.isEmpty else {
            outcome.failures.append(.needsPassphrase)
            return
        }
        let data: Data
        let digest: String
        do {
            data = try stripped.encoded()
            digest = try job.envelope.digest
        } catch {
            outcome.failures.append(.encode)
            return
        }
        let name = BackupRotation.fileName(for: job.at)
        switch place(data, named: name, job: job, current: current, vault: vault) {
        case .failure(let error):
            outcome.failures.append(error)
        case .success(let written):
            outcome.written = BackupResult(at: job.at, fileName: name, failure: nil, notDurable: written.notDurable)
            outcome.writtenFingerprints = current
            outcome.vaultDigest = digest
            prune(job, keep: name, current: current, vault: vault, into: &outcome)
        }
    }

    private func place(_ data: Data, named name: String, job: AutoBackupJob, current: [String],
                       vault: FileID?) -> Result<DurableFile.DurableWrite, AutoBackupError> {
        let path = job.folder.appendingPathComponent(name, isDirectory: false).path
        for attempt in 0..<2 {
            let names: [String]
            switch Self.list(job.folder) {
            case .failure(let error): return .failure(.write(errno: error.code.rawValue))
            case .success(let listed): names = listed
            }
            var info = stat()
            guard lstat(path, &info) == 0 else {
                let code = errno
                guard code == ENOENT else { return .failure(.write(errno: code)) }
                switch store(data, named: name, in: job.folder, replacing: false) {
                case .failure(.write(errno: EEXIST)) where attempt == 0: continue
                case let result: return result
                }
            }
            if let refusal = refusal(at: path, info: info, name: name, names: names, job: job, current: current,
                                     vault: vault) {
                return .failure(.dayFile(name: name, reason: refusal))
            }
            return store(data, named: name, in: job.folder, replacing: true)
        }
        return .failure(.write(errno: EEXIST))
    }

    private func refusal(at path: String, info: stat, name: String, names: [String], job: AutoBackupJob,
                         current: [String], vault: FileID?) -> DayFileRefusal? {
        if Self.isVault(path, vault) { return .isVault }
        guard info.st_mode & S_IFMT == S_IFREG else { return .notRegular }
        guard Self.hasEntry(named: name, in: names) else { return .otherName }
        guard let existing = read(URL(fileURLWithPath: path, isDirectory: false)) else { return .notThisVault }
        let wraps = existing.passphraseWrapFingerprints()
        if job.record.belongs(fileWraps: wraps, current: current) { return nil }
        if job.record.isUndecided(fileWraps: wraps, current: current) { return .undecided }
        return .notThisVault
    }

    private func store(_ data: Data, named name: String, in folder: URL,
                       replacing: Bool) -> Result<DurableFile.DurableWrite, AutoBackupError> {
        do throws(VaultWriteError) {
            return .success(try DurableFile.writeBackupFile(data, named: name, in: folder, replacing: replacing,
                                                            syncDirectory: syncDirectory))
        } catch {
            if case .io(_, _, let code) = error { return .failure(.write(errno: code)) }
            return .failure(.write(errno: EIO))
        }
    }

    private func prune(_ job: AutoBackupJob, keep: String, current: [String], vault: FileID?,
                       into outcome: inout AutoBackupOutcome) {
        guard case .success(let names) = Self.list(job.folder) else {
            outcome.failures.append(.prune(failed: []))
            return
        }
        var failed: [String] = []
        for name in BackupRotation.retentionCandidates(names, keep: keep, today: job.at) {
            let url = job.folder.appendingPathComponent(name, isDirectory: false)
            guard Self.isRegularFile(url.path), !Self.isVault(url.path, vault), let envelope = read(url),
                  job.record.belongs(fileWraps: envelope.passphraseWrapFingerprints(), current: current) else {
                continue
            }
            let code = remove(url.path)
            if code == 0 || code == ENOENT { outcome.removed.append(name) } else { failed.append(name) }
        }
        if !failed.isEmpty { outcome.failures.append(.prune(failed: failed)) }
    }

    private func sweepOldKeyFiles(_ job: AutoBackupJob, current: [String], vault: FileID?,
                                  into outcome: inout AutoBackupOutcome) {
        let record = job.record
        let counting = !record.undecided.isEmpty
        guard case .success(let names) = Self.list(job.folder) else {
            if record.cleanupOwed { outcome.failures.append(.cleanup(failed: [])) }
            return
        }
        var failed: [String] = []
        var undecided = 0
        for name in BackupRotation.exactNamesNewestFirst(names) {
            let url = job.folder.appendingPathComponent(name, isDirectory: false)
            guard !Self.isVault(url.path, vault), let envelope = read(url) else { continue }
            let wraps = envelope.passphraseWrapFingerprints()
            if record.cleanupOwed, record.isCleanupTarget(fileWraps: wraps, current: current) {
                let code = remove(url.path)
                if code == 0 || code == ENOENT { outcome.cleaned.append(name) } else { failed.append(name) }
            } else if counting, record.isUndecided(fileWraps: wraps, current: current) {
                undecided += 1
            }
        }
        if counting { outcome.undecidedFiles = undecided }
        guard record.cleanupOwed else { return }
        if failed.isEmpty {
            outcome.cleanupCovered = record.retired
        } else {
            outcome.failures.append(.cleanup(failed: failed))
        }
    }

    private static func isKept(_ wrap: VaultWrap, stripSalt: String?) -> Bool {
        guard wrap.type.utf8.elementsEqual(passphraseType.utf8) else { return false }
        guard let stripSalt, let salt = wrap.salt else { return true }
        return !salt.utf8.elementsEqual(stripSalt.utf8)
    }

    private static func list(_ folder: URL) -> Result<[String], POSIXError> {
        guard let dir = opendir(folder.path) else { return .failure(posixError(errno)) }
        defer { closedir(dir) }
        var names: [String] = []
        while true {
            errno = 0
            guard let entry = readdir(dir) else {
                let code = errno
                return code == 0 ? .success(names) : .failure(posixError(code))
            }
            let length = Int(entry.pointee.d_namlen)
            let bytes = withUnsafeBytes(of: entry.pointee.d_name) { Array($0.prefix(length)) }
            guard bytes != [0x2E], bytes != [0x2E, 0x2E] else { continue }
            let name = String(decoding: bytes, as: UTF8.self)
            if name.utf8.elementsEqual(bytes) { names.append(name) }
        }
    }

    private static func posixError(_ code: Int32) -> POSIXError {
        POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
    }

    private struct FileID: Equatable {
        let device: dev_t
        let inode: ino_t
    }

    private static func fileID(_ path: String, followingLinks: Bool) -> FileID? {
        var info = stat()
        guard (followingLinks ? stat(path, &info) : lstat(path, &info)) == 0 else { return nil }
        return FileID(device: info.st_dev, inode: info.st_ino)
    }

    private static func isVault(_ path: String, _ vault: FileID?) -> Bool {
        guard let vault else { return false }
        return fileID(path, followingLinks: false) == vault || fileID(path, followingLinks: true) == vault
    }

    private static func isRegularFile(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0 && info.st_mode & S_IFMT == S_IFREG
    }

    private static func isFolder(_ url: URL) -> Bool {
        var info = stat()
        return stat(url.path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR
    }
}
