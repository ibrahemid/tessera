import Combine
import Foundation

enum BackupFolder: Equatable {
    case none, unavailable, available(URL)
}

struct BookmarkResolution: Equatable {
    let url: URL
    let isStale: Bool
}

protocol BackupFolderResolving: Sendable {
    func bookmark(for url: URL) -> Data?
    func resolve(_ data: Data) -> BookmarkResolution?
}

struct SecurityScopedBookmarks: BackupFolderResolving {
    func bookmark(for url: URL) -> Data? {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        return try? url.bookmarkData(options: [.withSecurityScope], includingResourceValuesForKeys: nil,
                                     relativeTo: nil)
    }

    func resolve(_ data: Data) -> BookmarkResolution? {
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: data, options: [.withSecurityScope], relativeTo: nil,
                                 bookmarkDataIsStale: &stale) else { return nil }
        return BookmarkResolution(url: url, isStale: stale)
    }
}

@MainActor
final class BackupSettings: ObservableObject {
    static let storeKey = "tessera.backups"
    static let legacyFolderKey = "tessera.backupFolderBookmark"
    static let legacyLastKey = "tessera.lastAutoBackup"

    private enum Field {
        static let folder = "folder"
        static let path = "path"
        static let last = "last"
        static let record = "record"
        static let epoch = "epoch"
    }

    @Published private(set) var folder: BackupFolder = .none
    @Published private(set) var lastResult: BackupResult?
    @Published private(set) var undecidedFiles = 0
    private(set) var boundKey = ""

    private let defaults: UserDefaults
    private let resolver: any BackupFolderResolving
    private let vaultKey: @MainActor () -> String
    private var resolved: [String: BackupFolder] = [:]
    private var hasSynced = false

    init(defaults: UserDefaults = .standard, resolver: any BackupFolderResolving = SecurityScopedBookmarks(),
         vaultKey: @escaping @MainActor () -> String) {
        self.defaults = defaults
        self.resolver = resolver
        self.vaultKey = vaultKey
        sync()
    }

    func sync() {
        let key = vaultKey()
        if !hasSynced {
            hasSynced = true
            moveLegacyKeys(to: key)
        }
        boundKey = key
        let entry = entry(for: key)
        if lastResult != entry.lastResult { lastResult = entry.lastResult }
        let undecided = entry.record?.undecidedFiles ?? 0
        if undecidedFiles != undecided { undecidedFiles = undecided }
        refresh(forVault: key)
    }

    func refresh() {
        refresh(forVault: boundKey)
    }

    @discardableResult
    func refresh(forVault key: String) -> BackupFolder {
        let value = resolve(key)
        resolved[key] = value
        if key == boundKey, folder != value { folder = value }
        return value
    }

    var folderURL: URL? {
        if case .available(let url) = folder { return url }
        return nil
    }

    var folderPath: String? { folderPath(forVault: boundKey) }

    func chooseFolder(_ url: URL) -> Bool {
        guard let data = resolver.bookmark(for: url), let resolution = resolver.resolve(data) else { return false }
        let key = boundKey
        update(key) {
            $0[Field.folder] = data
            $0[Field.path] = resolution.url.path
            $0.removeValue(forKey: Field.last)
        }
        resolved[key] = .available(resolution.url)
        folder = .available(resolution.url)
        lastResult = nil
        return true
    }

    func turnOff() {
        let key = boundKey
        update(key) {
            $0.removeValue(forKey: Field.folder)
            $0.removeValue(forKey: Field.path)
            $0.removeValue(forKey: Field.last)
        }
        resolved[key] = BackupFolder.none
        folder = .none
        lastResult = nil
    }

    func folder(forVault key: String) -> BackupFolder {
        if let cached = resolved[key] { return cached }
        let value = resolve(key)
        resolved[key] = value
        return value
    }

    func folderPath(forVault key: String) -> String? {
        entry(for: key).path
    }

    func wrapRecord(forVault key: String) -> BackupWrapRecord? {
        entry(for: key).record
    }

    func saveWrapRecord(_ record: BackupWrapRecord, forVault key: String, epoch: Int) {
        let entry = entry(for: key)
        guard epoch == entry.epoch, entry.folderData != nil || entry.hasRecord,
              let data = try? JSONEncoder().encode(record) else { return }
        update(key) { $0[Field.record] = data }
        if key == boundKey, undecidedFiles != record.undecidedFiles { undecidedFiles = record.undecidedFiles }
    }

    func recordResult(_ result: BackupResult, forVault key: String, epoch: Int) {
        let entry = entry(for: key)
        guard epoch == entry.epoch, entry.folderData != nil,
              let data = try? JSONEncoder().encode(result) else { return }
        update(key) { $0[Field.last] = data }
        if key == boundKey { lastResult = result }
    }

    func epoch(forVault key: String) -> Int {
        entry(for: key).epoch
    }

    func forget(vaultAt key: String) {
        let next = entry(for: key).epoch + 1
        update(key) { $0 = [Field.epoch: next] }
        resolved[key] = BackupFolder.none
        guard key == boundKey else { return }
        folder = .none
        lastResult = nil
        undecidedFiles = 0
    }

    static func result(of outcome: Result<BackupResult, AutoBackupError>, at: Date, folder: String) -> BackupResult {
        switch outcome {
        case .success(let result):
            return result
        case .failure(let error):
            let text = UserMessage.settingsText(for: error, folder: folder)
            if case .prune = error {
                return BackupResult(at: at, fileName: BackupRotation.fileName(for: at), failure: text)
            }
            return BackupResult(at: at, fileName: nil, failure: text)
        }
    }

    #if DEBUG
    func preview(folder: BackupFolder, path: String? = nil, lastResult: BackupResult?, undecidedFiles: Int = 0) {
        update(boundKey) {
            if let path { $0[Field.path] = path } else { $0.removeValue(forKey: Field.path) }
        }
        resolved[boundKey] = folder
        self.folder = folder
        self.lastResult = lastResult
        self.undecidedFiles = undecidedFiles
    }
    #endif

    private struct Entry {
        var values: [String: Any]

        var folderData: Data? { values[Field.folder] as? Data }
        var path: String? { values[Field.path] as? String }
        var epoch: Int { values[Field.epoch] as? Int ?? 0 }
        var hasRecord: Bool { values[Field.record] != nil }

        var lastResult: BackupResult? {
            (values[Field.last] as? Data).flatMap { try? JSONDecoder().decode(BackupResult.self, from: $0) }
        }

        var record: BackupWrapRecord? {
            guard hasRecord else { return nil }
            guard let data = values[Field.record] as? Data,
                  let record = try? JSONDecoder().decode(BackupWrapRecord.self, from: data) else {
                return BackupWrapRecord()
            }
            return record
        }
    }

    private func entry(for key: String) -> Entry {
        Entry(values: defaults.dictionary(forKey: Self.storeKey)?[key] as? [String: Any] ?? [:])
    }

    private func update(_ key: String, _ change: (inout [String: Any]) -> Void) {
        var all = defaults.dictionary(forKey: Self.storeKey) ?? [:]
        var values = all[key] as? [String: Any] ?? [:]
        change(&values)
        if values.isEmpty { all.removeValue(forKey: key) } else { all[key] = values }
        defaults.set(all, forKey: Self.storeKey)
    }

    private func resolve(_ key: String) -> BackupFolder {
        let entry = entry(for: key)
        guard let data = entry.folderData else { return .none }
        guard let resolution = resolver.resolve(data) else { return .unavailable }
        let fresh = resolution.isStale ? resolver.bookmark(for: resolution.url) : nil
        let path = resolution.url.path
        if fresh != nil || entry.path != path {
            update(key) {
                if let fresh { $0[Field.folder] = fresh }
                $0[Field.path] = path
            }
        }
        return .available(resolution.url)
    }

    private func moveLegacyKeys(to key: String) {
        let legacyFolder = defaults.data(forKey: Self.legacyFolderKey)
        let legacyLast = defaults.data(forKey: Self.legacyLastKey)
        guard legacyFolder != nil || legacyLast != nil else { return }
        if let legacyFolder {
            update(key) {
                $0[Field.folder] = legacyFolder
                $0.removeValue(forKey: Field.path)
                if let legacyLast { $0[Field.last] = legacyLast } else { $0.removeValue(forKey: Field.last) }
            }
        }
        defaults.removeObject(forKey: Self.legacyFolderKey)
        defaults.removeObject(forKey: Self.legacyLastKey)
    }
}
