import Combine
import Darwin
import Foundation
import os
import TesseraCore
import XCTest
@testable import Tessera

@MainActor
final class AutoBackupLifecycleTests: XCTestCase {
    private static let p1 = "recovery-passphrase-1"
    private static let p2 = "recovery-passphrase-2"
    private static let p3 = "recovery-passphrase-3"
    private static let p4 = "recovery-passphrase-4"

    // MARK: Helpers

    private func addAccount(_ issuer: String) -> AccountChange {
        let account = VaultChange.stamped(VaultFixture.account("", issuer: issuer, account: "me"))
        return { $0.append(account) }
    }

    private func settle(_ model: AppModel) async {
        await model.settlePendingCommits()
        await model.settlePendingBackups()
    }

    private func backedUpModel(_ rig: ModelRig, folder: URL, recovery: Bool = true) async throws -> AppModel {
        let model = try await rig.openedModel()
        if recovery { try await rig.saveRecovery(Self.p1, in: model) }
        await settle(model)
        XCTAssertTrue(model.chooseBackupFolder(folder))
        await settle(model)
        return model
    }

    private func armedModel(_ rig: ModelRig, folder: URL, atCommit action: @escaping @Sendable () -> Void)
        async throws -> (AppModel, OSAllocatedUnfairLock<Bool>) {
        let armed = OSAllocatedUnfairLock(initialState: false)
        var dependencies = rig.dependencies
        dependencies.checkpoint = CrashingCheckpoint { step in
            guard step == .committed else { return }
            let fires = armed.withLock { value -> Bool in
                defer { value = false }
                return value
            }
            if fires { action() }
        }
        let model = AppModel(dependencies: dependencies)
        await model.open()
        await model.settlePendingCommits()
        guard !model.isLocked else { throw ModelRigError.stillLocked }
        try await rig.saveRecovery(Self.p1, in: model)
        await settle(model)
        XCTAssertTrue(model.chooseBackupFolder(folder))
        await settle(model)
        return (model, armed)
    }

    private func backups(in dir: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [])
            .filter { $0.hasPrefix("tessera-backup-") }.sorted()
    }

    private func issuers(at url: URL, passphrase: String = AutoBackupLifecycleTests.p1) throws -> Set<String> {
        let data = try Data(contentsOf: url)
        return Set(try Envelope.decode(data).open(passphrase: passphrase, argon2: TestArgon2()).map(\.issuer))
    }

    private func opens(_ url: URL, with passphrase: String) -> Bool {
        guard let data = try? Data(contentsOf: url), let envelope = try? Envelope.decode(data) else { return false }
        return (try? envelope.open(passphrase: passphrase, argon2: TestArgon2())) != nil
    }

    private func recordedResults(_ settings: BackupSettings) -> (AnyCancellable, () -> [BackupResult?]) {
        var results: [BackupResult?] = []
        let watch = settings.$lastResult.dropFirst().sink { results.append($0) }
        return (watch, { results })
    }

    private func failureNotices(_ model: AppModel) -> (AnyCancellable, () -> [String]) {
        var texts: [String] = []
        let watch = model.$notice.dropFirst().sink { notice in
            if case .failure(let text) = notice { texts.append(text) }
        }
        return (watch, { texts })
    }

    private func infoNotices(_ model: AppModel) -> (AnyCancellable, () -> [String]) {
        var texts: [String] = []
        let watch = model.$notice.dropFirst().sink { notice in
            if case .info(let text) = notice { texts.append(text) }
        }
        return (watch, { texts })
    }

    private func dayName(_ daysAgo: Int) -> String {
        BackupDates.name(BackupDates.adding(days: -daysAgo, to: Date()))
    }

    private func record(_ model: AppModel) -> BackupWrapRecord {
        model.backupSettings.wrapRecord(forVault: model.store.vaultKey) ?? BackupWrapRecord()
    }

    private func setRecord(_ model: AppModel, _ change: (inout BackupWrapRecord) -> Void) {
        let settings = model.backupSettings
        let key = model.store.vaultKey
        var value = settings.wrapRecord(forVault: key) ?? BackupWrapRecord()
        change(&value)
        settings.saveWrapRecord(value, forVault: key, epoch: settings.epoch(forVault: key))
    }

    private func storedEntry(_ rig: ModelRig, key: String) -> [String: Any]? {
        rig.defaults.dictionary(forKey: BackupSettings.storeKey)?[key] as? [String: Any]
    }

    private func dropField(_ field: String, _ rig: ModelRig, key: String) {
        var all = rig.defaults.dictionary(forKey: BackupSettings.storeKey) ?? [:]
        var values = all[key] as? [String: Any] ?? [:]
        values.removeValue(forKey: field)
        all[key] = values
        rig.defaults.set(all, forKey: BackupSettings.storeKey)
    }

    @discardableResult
    private func plant(_ data: Data, in folder: URL, daysAgo: Int) throws -> String {
        let name = dayName(daysAgo)
        try VaultFiles.write(data, to: folder.appendingPathComponent(name), mode: 0o600)
        return name
    }

    private func ownCopy(_ rig: ModelRig) throws -> Data {
        try rig.fileEnvelope().passphraseWrapsOnly().encoded()
    }

    private func sameKeyCopy(_ model: AppModel, _ rig: ModelRig, passphrase: String) throws -> (Data, String) {
        var envelope = try rig.fileEnvelope()
        envelope.wraps = []
        try envelope.addPassphraseWrap(dek: try XCTUnwrap(model.dek), passphrase: passphrase, argon2: rig.argon2)
        return (try envelope.encoded(), try XCTUnwrap(envelope.passphraseWrapFingerprints().first))
    }

    private func foreignCopy(_ rig: ModelRig, passphrase: String) throws -> (Data, String) {
        let envelope = try Envelope.create(accounts: [], passphrase: passphrase, argon2: rig.argon2)
        return (try envelope.encoded(), try XCTUnwrap(envelope.passphraseWrapFingerprints().first))
    }

    private func swapped(_ envelope: Envelope, dek: Data, to passphrase: String, argon2: TestArgon2) throws
        -> Envelope {
        var out = envelope
        let old = try XCTUnwrap(out.wraps.first { $0.fingerprint != nil })
        try out.addPassphraseWrap(dek: dek, passphrase: passphrase, argon2: argon2)
        try out.removeWrap(old)
        return out
    }

    private func commitWraps(_ model: AppModel, _ wraps: [VaultWrap], isRotation: Bool = false,
                             isFinal: Bool) async throws {
        let dek = try XCTUnwrap(model.dek)
        let transaction = model.makeVaultTransaction()
        let committed = try await transaction.commit(heldDEK: dek) { opened in
            var envelope = opened.snapshot.envelope
            envelope.wraps = wraps
            return VaultCommit(envelope: envelope, accounts: opened.accounts, dek: dek, backupPolicy: .keep,
                               isRotation: isRotation)
        }
        if isFinal { await transaction.committedIsFinal(committed) }
        model.adopt(committed)
    }

    private func lockFolder(_ folder: URL) throws {
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: folder.path)
        addTeardownBlock {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
        }
    }

    private func unlockFolder(_ folder: URL) throws {
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
    }

    // MARK: Commits

    func testACommitWritesOneBackup() async throws {
        let rig = try makeModelRig()
        let folder = try makeScratchDirectory()
        let model = try await backedUpModel(rig, folder: folder)
        let (watch, results) = recordedResults(model.backupSettings)
        defer { watch.cancel() }

        XCTAssertTrue(model.mutate(addAccount("GitHub")))
        await settle(model)

        XCTAssertEqual(results().count, 1)
        let result = try XCTUnwrap(model.backupSettings.lastResult)
        XCTAssertNil(result.failure)
        let name = try XCTUnwrap(result.fileName)
        XCTAssertEqual(backups(in: folder), [name])
        XCTAssertEqual(try issuers(at: folder.appendingPathComponent(name)), ["GitHub"])
        XCTAssertNil(model.notice)
    }

    func testRemovedFolderFailsWhileTheCommitStillAdopts() async throws {
        let rig = try makeModelRig()
        let folder = try makeScratchDirectory()
        let model = try await backedUpModel(rig, folder: folder)
        let shown = UserMessage.backupFolderName(model.backupSettings.folderPath)
        try FileManager.default.removeItem(at: folder)

        XCTAssertTrue(model.mutate(addAccount("GitHub")))
        await settle(model)

        XCTAssertEqual(model.accounts.map(\.issuer), ["GitHub"])
        let saved = try rig.fileEnvelope().open(passphrase: Self.p1, argon2: rig.argon2)
        XCTAssertEqual(saved.map(\.issuer), ["GitHub"])
        let text = UserMessage.text(for: .folderUnavailable, folder: shown)
        XCTAssertEqual(model.backupSettings.lastResult?.failure, text)
        XCTAssertEqual(model.notice, .failure(text))
    }

    func testOnlyTheFirstFailureIsShown() async throws {
        let rig = try makeModelRig()
        let folder = try makeScratchDirectory()
        let model = try await backedUpModel(rig, folder: folder)
        let shown = UserMessage.backupFolderName(model.backupSettings.folderPath)
        try FileManager.default.removeItem(at: folder)
        XCTAssertTrue(model.mutate(addAccount("GitHub")))
        await settle(model)
        model.clearNotice()

        XCTAssertTrue(model.mutate(addAccount("AWS")))
        await settle(model)

        XCTAssertNil(model.notice)
        XCTAssertEqual(model.backupSettings.lastResult?.failure,
                       UserMessage.text(for: .folderUnavailable, folder: shown))
    }

    func testTwoCommitsInOrderLeaveTheLaterEnvelope() async throws {
        let rig = try makeModelRig()
        let folder = try makeScratchDirectory()
        let model = try await backedUpModel(rig, folder: folder)
        let (watch, results) = recordedResults(model.backupSettings)
        defer { watch.cancel() }

        XCTAssertTrue(model.mutate(addAccount("First")))
        XCTAssertTrue(model.mutate(addAccount("Second")))
        await settle(model)

        XCTAssertEqual(results().count, 2)
        let name = try XCTUnwrap(model.backupSettings.lastResult?.fileName)
        XCTAssertEqual(backups(in: folder), [name])
        XCTAssertEqual(try issuers(at: folder.appendingPathComponent(name)), ["First", "Second"])
    }

    func testWithoutARecoveryPassphraseNothingIsWritten() async throws {
        let rig = try makeModelRig()
        let folder = try makeScratchDirectory()
        let model = try await backedUpModel(rig, folder: folder, recovery: false)

        XCTAssertTrue(model.mutate(addAccount("GitHub")))
        await settle(model)

        XCTAssertEqual(model.backupSettings.lastResult?.failure, UserMessage.backupNeedsPassphrase)
        XCTAssertEqual(backups(in: folder), [])
        XCTAssertEqual(model.accounts.map(\.issuer), ["GitHub"])
    }

    func testTurnedOffRecordsNothing() async throws {
        let rig = try makeModelRig()
        let model = try await rig.openedModel()
        try await rig.saveRecovery(Self.p1, in: model)

        XCTAssertTrue(model.mutate(addAccount("GitHub")))
        await settle(model)

        XCTAssertEqual(model.backupSettings.folder, .none)
        XCTAssertNil(model.backupSettings.lastResult)
        XCTAssertNil(model.notice)
    }

    func testCommitAfterLockIsBackedUp() async throws {
        let rig = try makeModelRig()
        let folder = try makeScratchDirectory()
        let model = try await backedUpModel(rig, folder: folder)
        rig.hold.hold(.commit)

        XCTAssertTrue(model.mutate(addAccount("GitHub")))
        await waitUntil { rig.hold.waiting(.commit) == 1 }
        model.lock()
        rig.hold.release(.commit)
        await settle(model)

        XCTAssertTrue(model.isLocked)
        XCTAssertEqual(try issuers(at: folder.appendingPathComponent(dayName(0))), ["GitHub"])
    }

    // MARK: Unlock catch-up

    func testUnlockBacksUpChangedVault() async throws {
        let rig = try makeModelRig()
        let folder = try makeScratchDirectory()
        let model = try await backedUpModel(rig, folder: folder)
        let dek = try XCTUnwrap(model.dek)
        model.lock()
        let changed = try rig.fileEnvelope().reseal(accounts: [VaultFixture.account("c", issuer: "Changed")], dek: dek)
        try rig.writeBytes(try changed.encoded())

        await model.open()
        await settle(model)

        XCTAssertFalse(model.isLocked)
        XCTAssertEqual(try issuers(at: folder.appendingPathComponent(dayName(0))), ["Changed"])
    }

    func testUnlockSkipsUnchangedVault() async throws {
        let rig = try makeModelRig()
        let folder = try makeScratchDirectory()
        let model = try await backedUpModel(rig, folder: folder)
        let (watch, results) = recordedResults(model.backupSettings)
        defer { watch.cancel() }
        model.lock()

        await model.open()
        await settle(model)

        XCTAssertFalse(model.isLocked)
        XCTAssertEqual(results().count, 0)
    }

    func testUnlockCatchUpLeavesAppKeyWrapOut() async throws {
        let rig = try makeModelRig(isEnclaveAvailable: false)
        let folder = try makeScratchDirectory()
        let model = try await backedUpModel(rig, folder: folder)
        let dek = try XCTUnwrap(model.dek)
        let salt = try XCTUnwrap(model.appKeyWrapSalt)
        model.lock()
        let changed = try rig.fileEnvelope().reseal(accounts: [VaultFixture.account("c", issuer: "Changed")], dek: dek)
        try rig.writeBytes(try changed.encoded())

        await model.open()
        await settle(model)

        XCTAssertFalse(model.isLocked)
        let day = folder.appendingPathComponent(dayName(0))
        let written = try Envelope.decode(try Data(contentsOf: day))
        XCTAssertFalse(written.wraps.contains { $0.salt == salt })
        XCTAssertEqual(written.wraps.count, 1)
        XCTAssertEqual(try issuers(at: day), ["Changed"])
    }

    // MARK: Own rotation

    func testRolledBackRotationWritesNoBackup() async throws {
        let rig = try makeModelRig()
        let folder = try makeScratchDirectory()
        let items = rig.items
        let (model, armed) = try await armedModel(rig, folder: folder) {
            items.setFaults { $0.readData = Data("other".utf8) }
        }
        let before = backups(in: folder)
        let (watch, results) = recordedResults(model.backupSettings)
        defer { watch.cancel() }
        armed.withLock { $0 = true }

        let result = await model.saveRecoveryPassphrase(Self.p2)
        items.setFaults { $0 = FaultyKeyItemStore.Faults() }
        await settle(model)

        XCTAssertNotEqual(result, .saved)
        XCTAssertEqual(results().count, 0)
        XCTAssertEqual(backups(in: folder), before)
        XCTAssertTrue(opens(folder.appendingPathComponent(dayName(0)), with: Self.p1))
        XCTAssertEqual(record(model).retired, [])
        XCTAssertFalse(record(model).cleanupOwed)
    }

    func testRotationFinalizedThenBackedUp() async throws {
        let rig = try makeModelRig()
        let folder = try makeScratchDirectory()
        let hold = rig.hold
        let (model, armed) = try await armedModel(rig, folder: folder) { hold.hold(.read) }
        armed.withLock { $0 = true }

        let rotation = Task { await model.saveRecoveryPassphrase(Self.p2) }
        await waitUntil { hold.waiting(.read) == 1 }
        XCTAssertEqual(model.backupEvents.pendingCount, 0)
        XCTAssertEqual(record(model).retired, [])
        hold.release(.read)
        let result = await rotation.value
        await settle(model)

        XCTAssertEqual(result, .saved)
        let day = folder.appendingPathComponent(dayName(0))
        XCTAssertTrue(opens(day, with: Self.p2))
        XCTAssertFalse(opens(day, with: Self.p1))
    }

    func testHeldEventReconciledWhenTransactionEnds() async throws {
        let rig = try makeModelRig()
        let folder = try makeScratchDirectory()
        let model = try await backedUpModel(rig, folder: folder)
        let p1 = try XCTUnwrap(record(model).backedUp.first)
        let target = try swapped(rig.fileEnvelope(), dek: try XCTUnwrap(model.dek), to: Self.p2, argon2: rig.argon2)

        try await commitWraps(model, target.wraps, isFinal: false)
        await settle(model)

        XCTAssertEqual(record(model).superseded, [p1])
        XCTAssertTrue(opens(folder.appendingPathComponent(dayName(0)), with: Self.p2))
    }

    func testOwnRotationDeletesOldKeyFiles() async throws {
        let rig = try makeModelRig()
        let folder = try makeScratchDirectory()
        let model = try await backedUpModel(rig, folder: folder)
        let own = try ownCopy(rig)
        try plant(own, in: folder, daysAgo: 2)
        try plant(own, in: folder, daysAgo: 40)
        let foreign = try plant(foreignCopy(rig, passphrase: Self.p3).0, in: folder, daysAgo: 3)
        let unparsable = try plant(Data("{}".utf8), in: folder, daysAgo: 4)
        let (watch, infos) = infoNotices(model)
        defer { watch.cancel() }

        try await rig.saveRecovery(Self.p2, in: model)
        await settle(model)

        XCTAssertEqual(Set(backups(in: folder)), [foreign, unparsable, dayName(0)])
        XCTAssertTrue(opens(folder.appendingPathComponent(dayName(0)), with: Self.p2))
        XCTAssertFalse(record(model).cleanupOwed)
        let shown = UserMessage.backupFolderName(model.backupSettings.folderPath)
        XCTAssertEqual(infos().filter { $0 == UserMessage.oldKeyBackupsDeleted(2, folder: shown) }.count, 1)
    }

    func testOwnRotationKeepsCleanupOwedForAnUnreadableBackup() async throws {
        let rig = try makeModelRig()
        let folder = try makeScratchDirectory()
        let model = try await backedUpModel(rig, folder: folder)
        let unreadable = try plant(try ownCopy(rig), in: folder, daysAgo: 2)
        let path = folder.appendingPathComponent(unreadable).path
        XCTAssertEqual(chmod(path, 0o000), 0)
        addTeardownBlock { chmod(path, 0o600) }
        let (watch, failures) = failureNotices(model)
        defer { watch.cancel() }

        try await rig.saveRecovery(Self.p2, in: model)
        await settle(model)

        let shown = UserMessage.backupFolderName(model.backupSettings.folderPath)
        let error = AutoBackupError.cleanup(failed: [], unread: [unreadable])
        XCTAssertTrue(record(model).cleanupOwed)
        XCTAssertEqual(Set(backups(in: folder)), [unreadable, dayName(0)])
        XCTAssertEqual(model.backupSettings.lastResult?.failure, UserMessage.settingsText(for: error, folder: shown))
        XCTAssertEqual(failures().filter { $0 == UserMessage.text(for: error, folder: shown) }.count, 1)

        XCTAssertEqual(chmod(path, 0o600), 0)
        XCTAssertTrue(model.mutate(addAccount("GitHub")))
        await settle(model)

        XCTAssertFalse(record(model).cleanupOwed)
        XCTAssertEqual(backups(in: folder), [dayName(0)])
    }

    func testFirstRotationWithoutRecordDeletesOldKeyFiles() async throws {
        let rig = try makeModelRig()
        let folder = try makeScratchDirectory()
        let model = try await backedUpModel(rig, folder: folder)
        try plant(try ownCopy(rig), in: folder, daysAgo: 2)
        let foreign = try plant(foreignCopy(rig, passphrase: Self.p3).0, in: folder, daysAgo: 3)
        dropField("record", rig, key: model.store.vaultKey)
        XCTAssertNil(model.backupSettings.wrapRecord(forVault: model.store.vaultKey))

        try await rig.saveRecovery(Self.p2, in: model)
        await settle(model)

        XCTAssertEqual(Set(backups(in: folder)), [foreign, dayName(0)])
        XCTAssertFalse(record(model).cleanupOwed)
    }

    func testOwnPassphraseRemovalDeletesNothing() async throws {
        let rig = try makeModelRig()
        let folder = try makeScratchDirectory()
        let model = try await backedUpModel(rig, folder: folder)
        let p1 = try XCTUnwrap(record(model).backedUp.first)
        let older = try plant(try ownCopy(rig), in: folder, daysAgo: 2)
        let target = try swapped(rig.fileEnvelope(), dek: try XCTUnwrap(model.dek), to: Self.p2, argon2: rig.argon2)

        try await commitWraps(model, target.wraps, isFinal: true)
        await settle(model)

        XCTAssertTrue(backups(in: folder).contains(older))
        XCTAssertEqual(record(model).superseded, [p1])
        XCTAssertEqual(record(model).retired, [])
        XCTAssertTrue(opens(folder.appendingPathComponent(dayName(0)), with: Self.p2))
    }

    func testHandEditedVaultDeletesNothing() async throws {
        let rig = try makeModelRig()
        let folder = try makeScratchDirectory()
        let model = try await backedUpModel(rig, folder: folder)
        let p1 = try XCTUnwrap(record(model).backedUp.first)
        let older = try plant(try ownCopy(rig), in: folder, daysAgo: 2)
        let dek = try XCTUnwrap(model.dek)
        let (watch, failures) = failureNotices(model)
        defer { watch.cancel() }
        model.lock()
        try rig.writeBytes(try swapped(rig.fileEnvelope(), dek: dek, to: Self.p2, argon2: rig.argon2).encoded())

        await model.open()
        await settle(model)

        XCTAssertFalse(model.isLocked)
        XCTAssertTrue(backups(in: folder).contains(older))
        XCTAssertEqual(record(model).superseded, [p1])
        XCTAssertEqual(record(model).undecided, [])
        XCTAssertTrue(opens(folder.appendingPathComponent(dayName(0)), with: Self.p2))
        XCTAssertEqual(failures(), [])
    }

    func testOwnRotationDeletesSupersededOnlyFiles() async throws {
        let rig = try makeModelRig()
        let folder = try makeScratchDirectory()
        let model = try await backedUpModel(rig, folder: folder)
        let older = try plant(try ownCopy(rig), in: folder, daysAgo: 2)
        let target = try swapped(rig.fileEnvelope(), dek: try XCTUnwrap(model.dek), to: Self.p2, argon2: rig.argon2)
        try await commitWraps(model, target.wraps, isFinal: true)
        await settle(model)
        XCTAssertTrue(backups(in: folder).contains(older))

        try await rig.saveRecovery(Self.p3, in: model)
        await settle(model)

        XCTAssertEqual(backups(in: folder), [dayName(0)])
        XCTAssertTrue(opens(folder.appendingPathComponent(dayName(0)), with: Self.p3))
    }

    func testOwnRotationKeepsUndecidedFiles() async throws {
        let rig = try makeModelRig()
        let folder = try makeScratchDirectory()
        let model = try await backedUpModel(rig, folder: folder)
        let (data, x) = try foreignCopy(rig, passphrase: Self.p3)
        let older = try plant(data, in: folder, daysAgo: 2)
        setRecord(model) { $0.undecided = [x] }

        try await rig.saveRecovery(Self.p2, in: model)
        await settle(model)

        XCTAssertTrue(backups(in: folder).contains(older))
        XCTAssertFalse(record(model).retired.contains(x))
    }

    func testRotationTestRetiresUnverifiedThatOpen() async throws {
        let rig = try makeModelRig()
        let folder = try makeScratchDirectory()
        let model = try await backedUpModel(rig, folder: folder)
        let (data, x) = try sameKeyCopy(model, rig, passphrase: Self.p3)
        let older = try plant(data, in: folder, daysAgo: 2)
        setRecord(model) { $0.unverified = [x] }

        try await rig.saveRecovery(Self.p2, in: model)
        await settle(model)

        XCTAssertFalse(backups(in: folder).contains(older))
        XCTAssertEqual(backups(in: folder), [dayName(0)])
    }

    func testRotationTestDiffersKeepsFiles() async throws {
        let rig = try makeModelRig()
        let folder = try makeScratchDirectory()
        let model = try await backedUpModel(rig, folder: folder)
        let (data, x) = try foreignCopy(rig, passphrase: Self.p3)
        let older = try plant(data, in: folder, daysAgo: 2)
        setRecord(model) { $0.unverified = [x] }

        try await rig.saveRecovery(Self.p2, in: model)
        await settle(model)

        XCTAssertTrue(backups(in: folder).contains(older))
        XCTAssertTrue(record(model).undecided.contains(x))
        XCTAssertGreaterThanOrEqual(record(model).undecidedFiles, 1)
    }

    func testRotationTestUnreadableFolderMakesUndecided() async throws {
        let rig = try makeModelRig()
        let folder = try makeScratchDirectory()
        let model = try await backedUpModel(rig, folder: folder)
        let (unverifiedData, x) = try sameKeyCopy(model, rig, passphrase: Self.p3)
        let (supersededData, s) = try sameKeyCopy(model, rig, passphrase: Self.p4)
        let unverifiedFile = try plant(unverifiedData, in: folder, daysAgo: 2)
        let supersededFile = try plant(supersededData, in: folder, daysAgo: 5)
        setRecord(model) {
            $0.unverified = [x]
            $0.superseded = [s]
        }

        try lockFolder(folder)
        try await rig.saveRecovery(Self.p2, in: model)
        try unlockFolder(folder)
        XCTAssertTrue(model.mutate(addAccount("GitHub")))
        await settle(model)

        let names = backups(in: folder)
        XCTAssertTrue(names.contains(unverifiedFile))
        XCTAssertTrue(names.contains(supersededFile))
        XCTAssertTrue(Set(record(model).undecided).isSuperset(of: [x, s]))
    }

    func testRotationWithoutPreparedTestTreatedUnreadable() async throws {
        let rig = try makeModelRig()
        let folder = try makeScratchDirectory()
        let model = try await backedUpModel(rig, folder: folder)
        let (data, x) = try sameKeyCopy(model, rig, passphrase: Self.p3)
        let older = try plant(data, in: folder, daysAgo: 2)
        setRecord(model) { $0.unverified = [x] }

        try await commitWraps(model, try rig.fileEnvelope().wraps, isRotation: true, isFinal: true)
        await settle(model)

        XCTAssertTrue(record(model).undecided.contains(x))
        XCTAssertTrue(backups(in: folder).contains(older))
    }

    func testBackupsOffAtRotationCleanedWhenTurnedOn() async throws {
        let rig = try makeModelRig()
        let folder = try makeScratchDirectory()
        let model = try await backedUpModel(rig, folder: folder)
        try plant(try ownCopy(rig), in: folder, daysAgo: 2)
        model.backupSettings.turnOff()

        try await rig.saveRecovery(Self.p2, in: model)
        await settle(model)
        XCTAssertTrue(record(model).cleanupOwed)
        XCTAssertTrue(model.chooseBackupFolder(folder))
        await settle(model)

        XCTAssertEqual(backups(in: folder), [dayName(0)])
        XCTAssertTrue(opens(folder.appendingPathComponent(dayName(0)), with: Self.p2))
        XCTAssertFalse(record(model).cleanupOwed)
    }

    func testRotationThenBackupThenCommitKeepsThirty() async throws {
        let rig = try makeModelRig()
        let folder = try makeScratchDirectory()
        let model = try await backedUpModel(rig, folder: folder)
        try await rig.saveRecovery(Self.p2, in: model)
        await settle(model)
        let own = try ownCopy(rig)
        for days in 1...31 { try plant(own, in: folder, daysAgo: days) }

        XCTAssertTrue(model.mutate(addAccount("GitHub")))
        await settle(model)

        let expected = Set((0...29).map(dayName))
        XCTAssertEqual(Set(backups(in: folder)), expected)
    }

    func testFolderUnavailableAtRotationThenRestoredLeavesOnlyNewDayFile() async throws {
        let rig = try makeModelRig()
        let folder = try makeScratchDirectory()
        let model = try await backedUpModel(rig, folder: folder)
        try plant(try ownCopy(rig), in: folder, daysAgo: 2)

        try lockFolder(folder)
        try await rig.saveRecovery(Self.p2, in: model)
        await settle(model)
        XCTAssertTrue(record(model).cleanupOwed)
        try unlockFolder(folder)
        XCTAssertTrue(model.mutate(addAccount("GitHub")))
        await settle(model)

        XCTAssertEqual(backups(in: folder), [dayName(0)])
        XCTAssertTrue(opens(folder.appendingPathComponent(dayName(0)), with: Self.p2))
        XCTAssertFalse(record(model).cleanupOwed)
    }

    func testRecordSurvivesNewInstance() async throws {
        let rig = try makeModelRig()
        let folder = try makeScratchDirectory()
        let model = try await backedUpModel(rig, folder: folder)
        let p1 = try XCTUnwrap(record(model).backedUp.first)
        try lockFolder(folder)
        try await rig.saveRecovery(Self.p2, in: model)
        await settle(model)
        try unlockFolder(folder)

        let fresh = rig.makeModel()
        let kept = try XCTUnwrap(fresh.backupSettings.wrapRecord(forVault: fresh.store.vaultKey))

        XCTAssertEqual(kept, record(model))
        XCTAssertEqual(kept.retired, [p1])
        XCTAssertTrue(kept.cleanupOwed)
    }

    // MARK: Key changed elsewhere

    private func replacedModel(_ rig: ModelRig, folder: URL, replacement: (Envelope) throws -> Envelope)
        async throws -> (AppModel, String) {
        let model = try await backedUpModel(rig, folder: folder)
        let older = try plant(try ownCopy(rig), in: folder, daysAgo: 2)
        model.lock()
        try rig.writeBytes(try replacement(try rig.fileEnvelope()).encoded())
        await model.open()
        XCTAssertTrue(model.needsPassphrase)
        return (model, older)
    }

    private func assertAsksBeforeDeleting(_ model: AppModel, folder: URL, older: String,
                                          failures: () -> [String]) async {
        await model.unlockWithPassphrase(Self.p2)
        await settle(model)

        XCTAssertFalse(model.isLocked)
        let shown = UserMessage.backupFolderName(model.backupSettings.folderPath)
        XCTAssertEqual(record(model).undecidedFiles, 2)
        XCTAssertEqual(model.backupSettings.undecidedFiles, 2)
        XCTAssertEqual(Set(backups(in: folder)), [older, dayName(0)])
        XCTAssertTrue(opens(folder.appendingPathComponent(dayName(0)), with: Self.p1))
        XCTAssertTrue(opens(folder.appendingPathComponent(older), with: Self.p1))
        let notice = UserMessage.undecidedBackupsNotice(2, folder: shown)
        XCTAssertEqual(failures().filter { $0 == notice }.count, 1)
        let refused = AutoBackupError.dayFile(name: dayName(0), reason: .undecided)
        XCTAssertEqual(model.backupSettings.lastResult?.failure, UserMessage.settingsText(for: refused, folder: shown))
        XCTAssertEqual(failures().filter { $0 == UserMessage.text(for: refused, folder: shown) }.count, 1)
    }

    func testReplacedVaultDeletesNothing() async throws {
        let rig = try makeModelRig()
        let folder = try makeScratchDirectory()
        let argon2 = rig.argon2
        let (model, older) = try await replacedModel(rig, folder: folder) { _ in
            try Envelope.create(accounts: [], passphrase: Self.p2, argon2: argon2)
        }
        let (watch, failures) = failureNotices(model)
        defer { watch.cancel() }

        await assertAsksBeforeDeleting(model, folder: folder, older: older, failures: failures)
    }

    func testRotationElsewhereAsksBeforeDeleting() async throws {
        let rig = try makeModelRig()
        let folder = try makeScratchDirectory()
        let argon2 = rig.argon2
        let (model, older) = try await replacedModel(rig, folder: folder) { envelope in
            var rotated = envelope
            try rotated.rotatePassphrase(old: Self.p1, new: Self.p2, argon2: argon2)
            return rotated
        }
        let (watch, failures) = failureNotices(model)
        defer { watch.cancel() }

        await assertAsksBeforeDeleting(model, folder: folder, older: older, failures: failures)
    }

    func testDeleteChoiceDeletesUndecided() async throws {
        let rig = try makeModelRig()
        let folder = try makeScratchDirectory()
        let (model, _) = try await rotatedElsewhere(rig, folder: folder)

        model.deleteOldKeyBackups()
        await settle(model)

        XCTAssertEqual(backups(in: folder), [])
        XCTAssertEqual(model.backupSettings.undecidedFiles, 0)
        XCTAssertTrue(model.mutate(addAccount("GitHub")))
        await settle(model)
        XCTAssertEqual(backups(in: folder), [dayName(0)])
        XCTAssertTrue(opens(folder.appendingPathComponent(dayName(0)), with: Self.p2))
        XCTAssertFalse(record(model).cleanupOwed)
    }

    func testKeepChoiceKeepsFiles() async throws {
        let rig = try makeModelRig()
        let folder = try makeScratchDirectory()
        let (model, older) = try await rotatedElsewhere(rig, folder: folder)

        model.keepOldKeyBackups()
        await settle(model)

        XCTAssertEqual(Set(backups(in: folder)), [older, dayName(0)])
        XCTAssertEqual(record(model).undecidedFiles, 0)
        XCTAssertEqual(record(model).undecided, [])
        XCTAssertEqual(model.backupSettings.undecidedFiles, 0)
    }

    func testUndecidedNoticeShownOnce() async throws {
        let rig = try makeModelRig()
        let folder = try makeScratchDirectory()
        let argon2 = rig.argon2
        let (model, _) = try await replacedModel(rig, folder: folder) { _ in
            try Envelope.create(accounts: [], passphrase: Self.p2, argon2: argon2)
        }
        let (watch, failures) = failureNotices(model)
        defer { watch.cancel() }
        await model.unlockWithPassphrase(Self.p2)
        await settle(model)
        let notice = UserMessage.undecidedBackupsNotice(
            2, folder: UserMessage.backupFolderName(model.backupSettings.folderPath))
        XCTAssertEqual(failures().filter { $0 == notice }.count, 1)

        model.lock()
        await model.open()
        await settle(model)

        XCTAssertFalse(model.isLocked)
        XCTAssertEqual(failures().filter { $0 == notice }.count, 1)
        XCTAssertEqual(record(model).undecidedFiles, 2)
    }

    private func rotatedElsewhere(_ rig: ModelRig, folder: URL) async throws -> (AppModel, String) {
        let argon2 = rig.argon2
        let (model, older) = try await replacedModel(rig, folder: folder) { envelope in
            var rotated = envelope
            try rotated.rotatePassphrase(old: Self.p1, new: Self.p2, argon2: argon2)
            return rotated
        }
        await model.unlockWithPassphrase(Self.p2)
        await settle(model)
        XCTAssertEqual(record(model).undecidedFiles, 2)
        return (model, older)
    }

    // MARK: Key test

    func testKeyTestSkippedWhileLocked() async throws {
        let rig = try makeModelRig()
        let folder = try makeScratchDirectory()
        let model = try await backedUpModel(rig, folder: folder)
        let (data, x) = try sameKeyCopy(model, rig, passphrase: Self.p3)
        try plant(data, in: folder, daysAgo: 2)
        setRecord(model) { $0.unverified = [x] }
        model.lock()

        model.scheduleBackupReconcile()
        await settle(model)

        XCTAssertEqual(record(model).unverified, [x])
    }

    func testKeyTestSkippedAfterOwnRotation() async throws {
        let rig = try makeModelRig()
        let folder = try makeScratchDirectory()
        let model = try await backedUpModel(rig, folder: folder)
        let (data, x) = try sameKeyCopy(model, rig, passphrase: Self.p3)
        try plant(data, in: folder, daysAgo: 2)
        let envelope = try XCTUnwrap(model.envelope)
        let current = envelope.passphraseWrapFingerprints()
        let committed = CommittedVault(envelope: envelope, accounts: model.vaultAccounts, dek: try XCTUnwrap(model.dek),
                                       bytes: try rig.fileBytes(), modifiedAt: nil, isRotation: true)

        model.handleBackupEvent(model.makeBackupContext(),
                                .commit(CommittedEnvelope(committed), prior: current, removed: [], rotationTest: nil))
        setRecord(model) { $0.unverified = [x] }
        await settle(model)

        XCTAssertEqual(record(model).unverified, [x])
    }

    // MARK: Vault and folder changes

    func testQueuedJobRecordsUnderItsVault() async throws {
        let rig = try makeModelRig()
        let folder = try makeScratchDirectory()
        let hold = rig.hold
        var dependencies = rig.dependencies
        dependencies.makeTransaction = { location in
            let live = VaultTransactions.live(location)
            guard location.fileURL.lastPathComponent == "vault.json" else { return live }
            return HeldTransaction(base: live, hold: hold)
        }
        let model = AppModel(dependencies: dependencies)
        await model.open()
        await model.settlePendingCommits()
        XCTAssertFalse(model.isLocked)
        try await rig.saveRecovery(Self.p1, in: model)
        await settle(model)
        XCTAssertTrue(model.chooseBackupFolder(folder))
        await settle(model)
        let first = model.store.vaultKey
        dropField("last", rig, key: first)

        hold.hold(.read)
        model.scheduleBackupReconcile()
        await waitUntil { hold.waiting(.read) == 1 }
        XCTAssertTrue(model.mutate(addAccount("GitHub")))
        await model.settlePendingCommits()
        await waitUntil { model.persistence.queuedBackups == 2 }

        model.lock()
        let other = rig.directory.appendingPathComponent("shared.json")
        try rig.writeBytes(try Envelope.create(accounts: [], passphrase: Self.p3, argon2: rig.argon2).encoded(),
                           to: other)
        XCTAssertTrue(model.store.setExternal(other))
        await model.open()
        await model.unlockWithPassphrase(Self.p3)
        XCTAssertFalse(model.isLocked)
        let second = model.store.vaultKey
        XCTAssertNotEqual(first, second)
        let (watch, failures) = failureNotices(model)
        defer { watch.cancel() }

        hold.release(.read)
        await settle(model)

        let last = try XCTUnwrap(storedEntry(rig, key: first)?["last"] as? Data)
        XCTAssertNil(try JSONDecoder().decode(BackupResult.self, from: last).failure)
        XCTAssertNil(storedEntry(rig, key: second)?["last"])
        XCTAssertNil(model.backupSettings.lastResult)
        XCTAssertEqual(failures(), [])
    }

    func testMovedFolderRetriedOnce() async throws {
        let parent = try makeScratchDirectory()
        let before = parent.appendingPathComponent("a", isDirectory: true)
        let after = parent.appendingPathComponent("b", isDirectory: true)
        try FileManager.default.createDirectory(at: before, withIntermediateDirectories: false)
        let rig = try makeModelRig()
        let model = try await backedUpModel(rig, folder: before)
        let (watch, failures) = failureNotices(model)
        defer { watch.cancel() }
        try FileManager.default.moveItem(at: before, to: after)

        XCTAssertTrue(model.mutate(addAccount("GitHub")))
        await settle(model)

        XCTAssertNil(model.backupSettings.lastResult?.failure)
        XCTAssertEqual(failures(), [])
        XCTAssertEqual(try issuers(at: after.appendingPathComponent(dayName(0))), ["GitHub"])
    }

    func testMergeSourceIsNotBackedUp() async throws {
        let rig = try makeModelRig()
        let folder = try makeScratchDirectory()
        let model = try await backedUpModel(rig, folder: folder)
        let dek = try XCTUnwrap(model.dek)
        let source = rig.directory.appendingPathComponent("other.json")
        let otherAccounts = [VaultFixture.account("o", issuer: "Other")]
        try rig.writeBytes(try rig.fileEnvelope().reseal(accounts: otherAccounts, dek: dek).encoded(), to: source)
        let before = backups(in: folder)
        let (watch, results) = recordedResults(model.backupSettings)
        defer { watch.cancel() }

        guard case .opened(let opened) = await model.prepareMergeSource(source) else {
            return XCTFail("the merge source did not open")
        }
        let outcome = await model.mergeVault(with: opened, direction: .intoOtherFile)
        await settle(model)

        guard case .merged = outcome else { return XCTFail("\(outcome)") }
        XCTAssertEqual(results().count, 0)
        XCTAssertEqual(backups(in: folder), before)
    }

    func testCleanupInOtherFolderKeepsOwed() async throws {
        let rig = try makeModelRig()
        let first = try makeScratchDirectory()
        let second = try makeScratchDirectory()
        let model = try await backedUpModel(rig, folder: first)
        let (_, x) = try foreignCopy(rig, passphrase: Self.p3)
        setRecord(model) {
            $0.retired = [x]
            $0.cleanupOwed = true
        }

        rig.hold.hold(.read)
        model.scheduleBackupReconcile()
        await waitUntil { rig.hold.waiting(.read) == 1 }
        XCTAssertTrue(model.backupSettings.chooseFolder(second))
        rig.hold.release(.read)
        await settle(model)

        XCTAssertTrue(record(model).cleanupOwed)
        XCTAssertEqual(record(model).retired, [x])
    }
}
