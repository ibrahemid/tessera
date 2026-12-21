import Darwin
import Foundation
import XCTest
@testable import Tessera

private final class FakeBookmarks: BackupFolderResolving, @unchecked Sendable {
    private let lock = NSLock()
    private var canBookmarkValue = true
    private var resolutions: [Data: BookmarkResolution] = [:]

    static func data(for url: URL) -> Data { Data("bookmark:\(url.path)".utf8) }

    var canBookmark: Bool {
        get { locked { canBookmarkValue } }
        set { locked { canBookmarkValue = newValue } }
    }

    func set(_ data: Data, _ resolution: BookmarkResolution?) {
        locked { resolutions[data] = resolution }
    }

    func bookmark(for url: URL) -> Data? {
        locked {
            guard canBookmarkValue else { return nil }
            let data = Self.data(for: url)
            if resolutions[data] == nil { resolutions[data] = BookmarkResolution(url: url, isStale: false) }
            return data
        }
    }

    func resolve(_ data: Data) -> BookmarkResolution? {
        locked { resolutions[data] }
    }

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }
}

@MainActor
private final class VaultKeyBox {
    var key: String
    init(_ key: String) { self.key = key }
}

@MainActor
final class BackupSettingsTests: XCTestCase {
    private let vaultA = "/Users/me/Vaults/a.json"
    private let vaultB = "/Users/me/Vaults/b.json"
    private let folderA = URL(fileURLWithPath: "/Users/me/Backups A", isDirectory: true)
    private let folderB = URL(fileURLWithPath: "/Users/me/Backups B", isDirectory: true)
    private let saved = Data("saved".utf8)
    private let at = BackupDates.at(2026, 11, 20, 9)

    private var success: BackupResult { BackupResult(at: at, fileName: "tessera-backup-20261120.json", failure: nil) }
    private var failure: BackupResult {
        BackupResult(at: at, fileName: nil, failure: UserMessage.text(for: AutoBackupError.write(errno: ENOSPC)))
    }

    private func make(_ defaults: UserDefaults, _ resolver: FakeBookmarks, _ box: VaultKeyBox) -> BackupSettings {
        BackupSettings(defaults: defaults, resolver: resolver, vaultKey: { box.key })
    }

    private func stored(_ defaults: UserDefaults, _ key: String) -> [String: Any]? {
        defaults.dictionary(forKey: BackupSettings.storeKey)?[key] as? [String: Any]
    }

    private func seed(_ defaults: UserDefaults, _ key: String, _ values: [String: Any]) {
        var all = defaults.dictionary(forKey: BackupSettings.storeKey) ?? [:]
        all[key] = values
        defaults.set(all, forKey: BackupSettings.storeKey)
    }

    private func makeRecord(undecidedFiles: Int = 0, retired: [String] = []) -> BackupWrapRecord {
        var record = BackupWrapRecord()
        record.backedUp = ["current"]
        record.retired = retired
        record.cleanupOwed = !retired.isEmpty
        record.undecidedFiles = undecidedFiles
        return record
    }

    func testVaultKeyStaysTheSameOnceTheVaultExists() throws {
        let dir = try makeScratchDirectory()
        let real = dir.appendingPathComponent("real", isDirectory: true)
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: false)
        let link = dir.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        let store = VaultStore(defaults: try makeThrowawayDefaults(), environment: [:],
                               containerVaultURL: link.appendingPathComponent("vault.json"))
        let before = store.vaultKey
        XCTAssertTrue(before.hasSuffix("/real/vault.json"), before)

        try Data("{}".utf8).write(to: real.appendingPathComponent("vault.json"))
        XCTAssertEqual(store.vaultKey, before)
        XCTAssertEqual(VaultStore.canonicalPath(link.appendingPathComponent("vault.json")), before)
        XCTAssertEqual(VaultStore.canonicalPath(real.appendingPathComponent("vault.json")), before)
    }

    func testFolderFollowsTheVault() throws {
        let defaults = try makeThrowawayDefaults()
        let resolver = FakeBookmarks()
        let box = VaultKeyBox(vaultA)
        let settings = make(defaults, resolver, box)
        XCTAssertEqual(settings.boundKey, vaultA)
        XCTAssertTrue(settings.chooseFolder(folderA))
        XCTAssertEqual(settings.folder, .available(folderA))
        XCTAssertEqual(settings.folderPath, folderA.path)

        box.key = vaultB
        settings.sync()
        XCTAssertEqual(settings.boundKey, vaultB)
        XCTAssertEqual(settings.folder, .none)
        XCTAssertNil(settings.folderURL)
        XCTAssertNil(settings.folderPath)
        XCTAssertTrue(settings.chooseFolder(folderB))
        XCTAssertEqual(settings.folder(forVault: vaultA), .available(folderA))
        XCTAssertEqual(settings.folder(forVault: vaultB), .available(folderB))

        box.key = vaultA
        settings.sync()
        XCTAssertEqual(settings.folder, .available(folderA))
        XCTAssertEqual(settings.folderURL, folderA)

        let relaunched = make(defaults, resolver, VaultKeyBox(vaultB))
        XCTAssertEqual(relaunched.folder, .available(folderB))
        XCTAssertEqual(relaunched.folderPath(forVault: vaultA), folderA.path)
    }

    func testResultRecordsUnderItsVault() throws {
        let defaults = try makeThrowawayDefaults()
        let resolver = FakeBookmarks()
        let box = VaultKeyBox(vaultB)
        let settings = make(defaults, resolver, box)
        XCTAssertTrue(settings.chooseFolder(folderB))
        box.key = vaultA
        settings.sync()
        XCTAssertTrue(settings.chooseFolder(folderA))

        settings.recordResult(failure, forVault: vaultB, epoch: settings.epoch(forVault: vaultB))
        XCTAssertNil(settings.lastResult)
        settings.recordResult(success, forVault: vaultA, epoch: settings.epoch(forVault: vaultA))
        XCTAssertEqual(settings.lastResult, success)

        let other = "/Users/me/Vaults/c.json"
        settings.recordResult(success, forVault: other, epoch: settings.epoch(forVault: other))
        XCTAssertNil(stored(defaults, other))

        box.key = vaultB
        settings.sync()
        XCTAssertEqual(settings.lastResult, failure)
        XCTAssertEqual(make(defaults, resolver, VaultKeyBox(vaultA)).lastResult, success)
    }

    func testForgetClearsOnlyThatVault() throws {
        let defaults = try makeThrowawayDefaults()
        let resolver = FakeBookmarks()
        let folder = try makeScratchDirectory()
        let file = folder.appendingPathComponent(BackupRotation.fileName(for: at))
        try Data("backup".utf8).write(to: file)
        let box = VaultKeyBox(vaultB)
        let settings = make(defaults, resolver, box)
        XCTAssertTrue(settings.chooseFolder(folderB))
        settings.saveWrapRecord(makeRecord(undecidedFiles: 2), forVault: vaultB, epoch: 0)
        settings.recordResult(success, forVault: vaultB, epoch: 0)
        box.key = vaultA
        settings.sync()
        XCTAssertTrue(settings.chooseFolder(folder))
        settings.saveWrapRecord(makeRecord(undecidedFiles: 1, retired: ["old"]), forVault: vaultA, epoch: 0)
        settings.recordResult(success, forVault: vaultA, epoch: 0)

        settings.forget(vaultAt: vaultA)
        XCTAssertEqual(settings.folder, .none)
        XCTAssertNil(settings.lastResult)
        XCTAssertEqual(settings.undecidedFiles, 0)
        XCTAssertNil(settings.folderPath)
        XCTAssertNil(settings.wrapRecord(forVault: vaultA))
        XCTAssertEqual(settings.folder(forVault: vaultA), .none)
        XCTAssertEqual(settings.epoch(forVault: vaultA), 1)
        XCTAssertEqual(try Data(contentsOf: file), Data("backup".utf8))

        XCTAssertEqual(settings.folder(forVault: vaultB), .available(folderB))
        XCTAssertEqual(settings.folderPath(forVault: vaultB), folderB.path)
        XCTAssertEqual(settings.wrapRecord(forVault: vaultB), makeRecord(undecidedFiles: 2))
        XCTAssertEqual(settings.epoch(forVault: vaultB), 0)

        let relaunched = make(defaults, resolver, VaultKeyBox(vaultA))
        XCTAssertEqual(relaunched.folder, .none)
        XCTAssertNil(relaunched.lastResult)
        XCTAssertEqual(make(defaults, resolver, VaultKeyBox(vaultB)).lastResult, success)
    }

    func testForgetMakesQueuedWritesStale() throws {
        let defaults = try makeThrowawayDefaults()
        let resolver = FakeBookmarks()
        let settings = make(defaults, resolver, VaultKeyBox(vaultA))
        XCTAssertTrue(settings.chooseFolder(folderA))
        let queued = settings.epoch(forVault: vaultA)

        settings.forget(vaultAt: vaultA)
        XCTAssertTrue(settings.chooseFolder(folderB))
        settings.saveWrapRecord(makeRecord(retired: ["old"]), forVault: vaultA, epoch: queued)
        settings.recordResult(success, forVault: vaultA, epoch: queued)
        XCTAssertNil(settings.wrapRecord(forVault: vaultA))
        XCTAssertNil(settings.lastResult)

        let current = settings.epoch(forVault: vaultA)
        XCTAssertEqual(current, queued + 1)
        settings.saveWrapRecord(makeRecord(), forVault: vaultA, epoch: current)
        settings.recordResult(success, forVault: vaultA, epoch: current)
        XCTAssertEqual(settings.wrapRecord(forVault: vaultA), makeRecord())
        XCTAssertEqual(settings.lastResult, success)
        XCTAssertEqual(make(defaults, resolver, VaultKeyBox(vaultA)).epoch(forVault: vaultA), current)
    }

    func testLegacyKeysMigrate() throws {
        let defaults = try makeThrowawayDefaults()
        let resolver = FakeBookmarks()
        resolver.set(saved, BookmarkResolution(url: folderA, isStale: false))
        defaults.set(saved, forKey: BackupSettings.legacyFolderKey)
        defaults.set(try JSONEncoder().encode(success), forKey: BackupSettings.legacyLastKey)
        seed(defaults, vaultA, ["record": try JSONEncoder().encode(makeRecord(undecidedFiles: 4))])

        let box = VaultKeyBox(vaultA)
        let settings = make(defaults, resolver, box)
        XCTAssertEqual(settings.folder, .available(folderA))
        XCTAssertEqual(settings.folderPath, folderA.path)
        XCTAssertEqual(settings.lastResult, success)
        XCTAssertEqual(settings.wrapRecord(forVault: vaultA), makeRecord(undecidedFiles: 4))
        XCTAssertEqual(settings.undecidedFiles, 4)
        XCTAssertNil(defaults.object(forKey: BackupSettings.legacyFolderKey))
        XCTAssertNil(defaults.object(forKey: BackupSettings.legacyLastKey))
        XCTAssertEqual(stored(defaults, vaultA)?["folder"] as? Data, saved)

        box.key = vaultB
        settings.sync()
        XCTAssertEqual(settings.folder, .none)
        XCTAssertNil(settings.lastResult)
        XCTAssertNil(stored(defaults, vaultB))

        let relaunched = make(defaults, resolver, VaultKeyBox(vaultA))
        XCTAssertEqual(relaunched.folder, .available(folderA))
        XCTAssertEqual(relaunched.lastResult, success)
    }

    func testDamagedRecordKeepsFolder() throws {
        let defaults = try makeThrowawayDefaults()
        let resolver = FakeBookmarks()
        let settings = make(defaults, resolver, VaultKeyBox(vaultA))
        XCTAssertTrue(settings.chooseFolder(folderA))
        settings.saveWrapRecord(makeRecord(undecidedFiles: 3, retired: ["old"]), forVault: vaultA, epoch: 0)

        for damage in [Data("{\"retired\":".utf8), "text"] as [Any] {
            var entry = try XCTUnwrap(stored(defaults, vaultA))
            entry["record"] = damage
            seed(defaults, vaultA, entry)
            let relaunched = make(defaults, resolver, VaultKeyBox(vaultA))
            XCTAssertEqual(relaunched.folder, .available(folderA))
            XCTAssertEqual(relaunched.folderPath, folderA.path)
            XCTAssertEqual(relaunched.wrapRecord(forVault: vaultA), BackupWrapRecord())
            XCTAssertEqual(relaunched.undecidedFiles, 0)
        }

        settings.saveWrapRecord(makeRecord(), forVault: vaultA, epoch: 0)
        XCTAssertEqual(settings.wrapRecord(forVault: vaultA), makeRecord())

        defaults.set("damaged", forKey: BackupSettings.storeKey)
        let fresh = make(defaults, resolver, VaultKeyBox(vaultA))
        XCTAssertEqual(fresh.folder, .none)
        XCTAssertNil(fresh.wrapRecord(forVault: vaultA))
        XCTAssertTrue(fresh.chooseFolder(folderA))
        XCTAssertEqual(make(defaults, resolver, VaultKeyBox(vaultA)).folder, .available(folderA))
    }

    func testTurnOffKeepsRecord() throws {
        let defaults = try makeThrowawayDefaults()
        let resolver = FakeBookmarks()
        let settings = make(defaults, resolver, VaultKeyBox(vaultA))
        XCTAssertTrue(settings.chooseFolder(folderA))
        let owed = makeRecord(retired: ["old"])
        settings.saveWrapRecord(owed, forVault: vaultA, epoch: 0)
        settings.recordResult(success, forVault: vaultA, epoch: 0)

        settings.turnOff()
        XCTAssertEqual(settings.folder, .none)
        XCTAssertNil(settings.lastResult)
        XCTAssertNil(settings.folderPath)
        XCTAssertEqual(settings.folder(forVault: vaultA), .none)
        XCTAssertEqual(settings.wrapRecord(forVault: vaultA), owed)
        let entry = try XCTUnwrap(stored(defaults, vaultA))
        XCTAssertNil(entry["folder"])
        XCTAssertNil(entry["path"])
        XCTAssertNil(entry["last"])

        let updated = makeRecord(undecidedFiles: 2, retired: ["old", "older"])
        settings.saveWrapRecord(updated, forVault: vaultA, epoch: 0)
        settings.recordResult(failure, forVault: vaultA, epoch: 0)
        XCTAssertEqual(settings.wrapRecord(forVault: vaultA), updated)
        XCTAssertEqual(settings.undecidedFiles, 2)
        XCTAssertNil(settings.lastResult)

        let relaunched = make(defaults, resolver, VaultKeyBox(vaultA))
        XCTAssertEqual(relaunched.folder, .none)
        XCTAssertNil(relaunched.lastResult)
        XCTAssertEqual(relaunched.wrapRecord(forVault: vaultA), updated)
    }

    func testRecordCreatedOnlyWithAFolder() throws {
        let defaults = try makeThrowawayDefaults()
        let settings = make(defaults, FakeBookmarks(), VaultKeyBox(vaultA))
        settings.saveWrapRecord(makeRecord(), forVault: vaultA, epoch: 0)
        XCTAssertNil(settings.wrapRecord(forVault: vaultA))
        XCTAssertNil(stored(defaults, vaultA))

        XCTAssertTrue(settings.chooseFolder(folderA))
        settings.saveWrapRecord(makeRecord(), forVault: vaultA, epoch: 0)
        XCTAssertEqual(settings.wrapRecord(forVault: vaultA), makeRecord())
    }

    func testStaleBookmarkStillAvailable() throws {
        let defaults = try makeThrowawayDefaults()
        let resolver = FakeBookmarks()
        resolver.canBookmark = false
        resolver.set(saved, BookmarkResolution(url: folderA, isStale: true))
        seed(defaults, vaultA, ["folder": saved, "path": folderA.path])

        let settings = make(defaults, resolver, VaultKeyBox(vaultA))
        XCTAssertEqual(settings.folder, .available(folderA))
        XCTAssertEqual(stored(defaults, vaultA)?["folder"] as? Data, saved)

        resolver.canBookmark = true
        settings.refresh()
        XCTAssertEqual(settings.folder, .available(folderA))
        XCTAssertEqual(stored(defaults, vaultA)?["folder"] as? Data, FakeBookmarks.data(for: folderA))
    }

    func testStaleBookmarkIsRenewedAndStored() throws {
        let defaults = try makeThrowawayDefaults()
        let resolver = FakeBookmarks()
        resolver.set(saved, BookmarkResolution(url: folderB, isStale: true))
        seed(defaults, vaultA, ["folder": saved, "path": folderA.path])

        let settings = make(defaults, resolver, VaultKeyBox(vaultA))
        XCTAssertEqual(settings.folder, .available(folderB))
        XCTAssertEqual(settings.folderPath, folderB.path)
        XCTAssertEqual(stored(defaults, vaultA)?["folder"] as? Data, FakeBookmarks.data(for: folderB))
    }

    func testFolderPathKeptWhenUnavailable() throws {
        let defaults = try makeThrowawayDefaults()
        let resolver = FakeBookmarks()
        let settings = make(defaults, resolver, VaultKeyBox(vaultA))
        XCTAssertTrue(settings.chooseFolder(folderA))

        resolver.set(FakeBookmarks.data(for: folderA), nil)
        XCTAssertEqual(settings.folder(forVault: vaultA), .available(folderA))
        XCTAssertEqual(settings.refresh(forVault: vaultA), .unavailable)
        XCTAssertEqual(settings.folder, .unavailable)
        XCTAssertEqual(settings.folder(forVault: vaultA), .unavailable)
        XCTAssertNil(settings.folderURL)
        XCTAssertEqual(settings.folderPath, folderA.path)
        XCTAssertEqual(stored(defaults, vaultA)?["folder"] as? Data, FakeBookmarks.data(for: folderA))
        XCTAssertEqual(BackupStatus.derive(folder: settings.folder, path: settings.folderPath,
                                           hasPassphraseWrap: true, last: nil),
                       .folderUnavailable(path: folderA.path))

        let relaunched = make(defaults, resolver, VaultKeyBox(vaultA))
        XCTAssertEqual(relaunched.folder, .unavailable)
        XCTAssertEqual(relaunched.folderPath, folderA.path)
    }

    func testUndecidedFilesFollowTheBoundVault() throws {
        let defaults = try makeThrowawayDefaults()
        let resolver = FakeBookmarks()
        let box = VaultKeyBox(vaultB)
        let settings = make(defaults, resolver, box)
        XCTAssertTrue(settings.chooseFolder(folderB))
        box.key = vaultA
        settings.sync()
        XCTAssertTrue(settings.chooseFolder(folderA))

        settings.saveWrapRecord(makeRecord(undecidedFiles: 3), forVault: vaultA, epoch: 0)
        XCTAssertEqual(settings.undecidedFiles, 3)
        settings.saveWrapRecord(makeRecord(undecidedFiles: 5), forVault: vaultB, epoch: 0)
        XCTAssertEqual(settings.undecidedFiles, 3)

        box.key = vaultB
        settings.sync()
        XCTAssertEqual(settings.undecidedFiles, 5)
        settings.saveWrapRecord(makeRecord(), forVault: vaultA, epoch: 0)
        XCTAssertEqual(settings.undecidedFiles, 5)

        box.key = vaultA
        settings.sync()
        XCTAssertEqual(settings.undecidedFiles, 0)
        XCTAssertEqual(make(defaults, resolver, VaultKeyBox(vaultB)).undecidedFiles, 5)
    }

    func testNoBookmarkIsOff() throws {
        let settings = make(try makeThrowawayDefaults(), FakeBookmarks(), VaultKeyBox(vaultA))
        XCTAssertEqual(settings.folder, .none)
        XCTAssertNil(settings.folderURL)
        XCTAssertNil(settings.folderPath)
        XCTAssertNil(settings.wrapRecord(forVault: vaultA))
        XCTAssertEqual(BackupStatus.derive(folder: settings.folder, path: settings.folderPath,
                                           hasPassphraseWrap: true, last: settings.lastResult),
                       .off)
    }

    func testUnresolvableBookmarkIsUnavailable() throws {
        let defaults = try makeThrowawayDefaults()
        seed(defaults, vaultA, ["folder": saved])
        let settings = make(defaults, FakeBookmarks(), VaultKeyBox(vaultA))
        XCTAssertEqual(settings.folder, .unavailable)
        XCTAssertNil(settings.folderURL)
        XCTAssertNil(settings.folderPath)
        XCTAssertEqual(stored(defaults, vaultA)?["folder"] as? Data, saved)
    }

    func testCurrentBookmarkResolvesToItsFolder() throws {
        let defaults = try makeThrowawayDefaults()
        let resolver = FakeBookmarks()
        resolver.set(saved, BookmarkResolution(url: folderA, isStale: false))
        seed(defaults, vaultA, ["folder": saved, "path": folderA.path, "last": try JSONEncoder().encode(success)])
        let settings = make(defaults, resolver, VaultKeyBox(vaultA))
        XCTAssertEqual(settings.folderURL, folderA)
        XCTAssertEqual(settings.lastResult, success)
        XCTAssertEqual(stored(defaults, vaultA)?["folder"] as? Data, saved)
        XCTAssertEqual(BackupStatus.derive(folder: settings.folder, path: settings.folderPath,
                                           hasPassphraseWrap: true, last: settings.lastResult),
                       .ready(last: success))
    }

    func testChoosingAFolderStoresItsBookmarkAndClearsTheLastResult() throws {
        let defaults = try makeThrowawayDefaults()
        let settings = make(defaults, FakeBookmarks(), VaultKeyBox(vaultA))
        XCTAssertTrue(settings.chooseFolder(folderA))
        settings.recordResult(failure, forVault: vaultA, epoch: 0)
        XCTAssertEqual(settings.lastResult, failure)

        XCTAssertTrue(settings.chooseFolder(folderB))
        XCTAssertEqual(settings.folder, .available(folderB))
        XCTAssertEqual(settings.folderPath, folderB.path)
        XCTAssertNil(settings.lastResult)
        let entry = try XCTUnwrap(stored(defaults, vaultA))
        XCTAssertEqual(entry["folder"] as? Data, FakeBookmarks.data(for: folderB))
        XCTAssertEqual(entry["path"] as? String, folderB.path)
        XCTAssertNil(entry["last"])
    }

    func testAFolderWithoutABookmarkIsNotChosen() throws {
        let defaults = try makeThrowawayDefaults()
        let resolver = FakeBookmarks()
        let settings = make(defaults, resolver, VaultKeyBox(vaultA))
        XCTAssertTrue(settings.chooseFolder(folderA))
        settings.recordResult(success, forVault: vaultA, epoch: 0)

        resolver.canBookmark = false
        XCTAssertFalse(settings.chooseFolder(folderB))
        XCTAssertEqual(settings.folder, .available(folderA))
        XCTAssertEqual(settings.lastResult, success)
        XCTAssertEqual(stored(defaults, vaultA)?["folder"] as? Data, FakeBookmarks.data(for: folderA))
    }

    func testRecordedResultSurvivesARelaunch() throws {
        let defaults = try makeThrowawayDefaults()
        let resolver = FakeBookmarks()
        let settings = make(defaults, resolver, VaultKeyBox(vaultA))
        XCTAssertTrue(settings.chooseFolder(folderA))
        settings.recordResult(success, forVault: vaultA, epoch: 0)
        XCTAssertEqual(settings.lastResult, success)
        XCTAssertEqual(make(defaults, resolver, VaultKeyBox(vaultA)).lastResult, success)

        settings.recordResult(failure, forVault: vaultA, epoch: 0)
        XCTAssertEqual(make(defaults, resolver, VaultKeyBox(vaultA)).lastResult, failure)
    }

    func testFailedOutcomesKeepTheirText() {
        let folderName = "~/Backups A"
        XCTAssertEqual(BackupSettings.result(of: .success(success), at: at, folder: folderName), success)
        XCTAssertEqual(BackupSettings.result(of: .failure(.write(errno: ENOSPC)), at: at, folder: folderName),
                       BackupResult(at: at, fileName: nil,
                                    failure: UserMessage.text(for: .write(errno: ENOSPC), folder: folderName)))
        XCTAssertEqual(BackupSettings.result(of: .failure(.prune(failed: ["a", "b"])), at: at, folder: folderName),
                       BackupResult(at: at, fileName: "tessera-backup-20261120.json",
                                    failure: UserMessage.text(for: .prune(failed: ["a", "b"]), folder: folderName)))
        XCTAssertEqual(BackupSettings.result(of: .failure(.needsPassphrase), at: at, folder: folderName),
                       BackupResult(at: at, fileName: nil, failure: UserMessage.backupNeedsPassphrase))
        XCTAssertTrue(try XCTUnwrap(BackupSettings.result(of: .failure(.encode), at: at, folder: folderName).failure)
            .contains(folderName))
        let refused = AutoBackupError.dayFile(name: "tessera-backup-20261120.json", reason: .undecided)
        XCTAssertEqual(BackupSettings.result(of: .failure(refused), at: at, folder: folderName).failure,
                       UserMessage.settingsText(for: refused, folder: folderName))
    }
}
