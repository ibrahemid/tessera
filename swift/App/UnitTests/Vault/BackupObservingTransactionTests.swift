import Foundation
import TesseraCore
import XCTest
@testable import Tessera

private struct RemovableFile: VaultTransaction {
    let base: InMemoryVaultFile
    let removal: RestoreOutcome

    var location: VaultLocation { base.location }

    func read() async throws -> VaultSnapshot { try await base.read() }

    func commit(heldDEK: Data,
                _ transform: @escaping @Sendable (OpenedVault) throws -> VaultCommit) async throws -> CommittedVault {
        try await base.commit(heldDEK: heldDEK, transform)
    }

    func create(_ commit: VaultCommit) async throws -> CommittedVault { try await base.create(commit) }

    func restore(verbatim bytes: Data, ifStill committed: Data) async throws -> RestoreOutcome {
        try await base.restore(verbatim: bytes, ifStill: committed)
    }

    func removeCreated(ifStill committed: Data) async throws -> RestoreOutcome { removal }

    func readBackup() async throws -> VaultSnapshot? { nil }

    func deleteBackup() async throws {}
}

private enum SentEvent: Equatable {
    case commit(removed: [String], rotationTest: KeyTestResult?, isRotation: Bool)
    case replace
    case rebaseline
    case reconcile

    init(_ event: AutoBackupEvent) {
        switch event {
        case .commit(let committed, _, let removed, let rotationTest):
            self = .commit(removed: removed, rotationTest: rotationTest, isRotation: committed.isRotation)
        case .replace: self = .replace
        case .rebaseline: self = .rebaseline
        case .reconcile: self = .reconcile
        }
    }
}

private final class EventLog {
    private let sink: BackupEventSink
    private var iterator: AsyncStream<(BackupContext, AutoBackupEvent)>.Iterator
    private(set) var raw: [AutoBackupEvent] = []

    init(_ sink: BackupEventSink) {
        self.sink = sink
        iterator = sink.events.makeAsyncIterator()
    }

    func take() async -> [SentEvent] {
        var taken: [SentEvent] = []
        for _ in 0..<sink.pendingCount {
            guard let (_, event) = await iterator.next() else { break }
            raw.append(event)
            taken.append(SentEvent(event))
            sink.markHandled()
        }
        return taken
    }
}

final class BackupObservingTransactionTests: XCTestCase {
    private static let p1 = "observer-passphrase-1"
    private static let p2 = "observer-passphrase-2"
    private static let p3 = "observer-passphrase-3"

    private struct Fixture {
        let file: InMemoryVaultFile
        let dek: Data
        let context: BackupContext
        let sink = BackupEventSink()
        let p1: String
    }

    private func makeFixture(appKeyPassphrase: String? = nil) throws -> Fixture {
        let argon2 = TestArgon2()
        var envelope = try Envelope.create(accounts: [VaultFixture.account("a", issuer: "Alpha")],
                                           passphrase: Self.p1, argon2: argon2)
        let dek = try envelope.recoverDEK(passphrase: Self.p1, argon2: argon2)
        let p1 = try XCTUnwrap(envelope.passphraseWrapFingerprints().first)
        var salt: String?
        if let appKeyPassphrase {
            try envelope.addPassphraseWrap(dek: dek, passphrase: appKeyPassphrase, argon2: argon2)
            salt = envelope.wraps.last?.salt
        }
        let file = InMemoryVaultFile(envelope: envelope)
        let context = BackupContext(vaultKey: "vault", vault: file.location.fileURL, appKeyWrapSalt: salt)
        return Fixture(file: file, dek: dek, context: context, p1: p1)
    }

    private func observing(_ fixture: Fixture, base: (any VaultTransaction)? = nil,
                           tester: @escaping RotationTester = { _, _, _ in nil }) -> BackupObservingTransaction {
        BackupObservingTransaction(base: base ?? fixture.file, context: fixture.context, sink: fixture.sink,
                                   testRotation: tester)
    }

    private static func swappingPassphrase(dek: Data, to passphrase: String, isRotation: Bool = false)
        -> @Sendable (OpenedVault) throws -> VaultCommit {
        { opened in
            var envelope = opened.snapshot.envelope
            let old = envelope.wraps.first { $0.fingerprint != nil }
            try envelope.addPassphraseWrap(dek: dek, passphrase: passphrase, argon2: TestArgon2())
            if let old { try envelope.removeWrap(old) }
            return VaultCommit(envelope: envelope, accounts: opened.accounts, dek: dek, backupPolicy: .keep,
                               isRotation: isRotation)
        }
    }

    private static func addingAccount(dek: Data, isRotation: Bool = false)
        -> @Sendable (OpenedVault) throws -> VaultCommit {
        { opened in
            let accounts = opened.accounts + [VaultFixture.account("b", issuer: "Beta")]
            let envelope = try opened.snapshot.envelope.reseal(accounts: accounts, dek: dek)
            return VaultCommit(envelope: envelope, accounts: accounts, dek: dek, backupPolicy: .keep,
                               isRotation: isRotation)
        }
    }

    func testCommitWithoutRemovalIsSentAtOnce() async throws {
        let fixture = try makeFixture()
        let log = EventLog(fixture.sink)
        let transaction = observing(fixture)

        _ = try await transaction.commit(heldDEK: fixture.dek, Self.addingAccount(dek: fixture.dek))

        XCTAssertNil(transaction.heldEvent)
        let events = await log.take()
        XCTAssertEqual(events, [.commit(removed: [], rotationTest: nil, isRotation: false)])
    }

    func testRemovalIsHeldUntilFinal() async throws {
        let fixture = try makeFixture()
        let log = EventLog(fixture.sink)
        let transaction = observing(fixture)

        let committed = try await transaction.commit(heldDEK: fixture.dek,
                                                     Self.swappingPassphrase(dek: fixture.dek, to: Self.p2))
        XCTAssertEqual(fixture.sink.pendingCount, 0)
        XCTAssertNotNil(transaction.heldEvent)
        await transaction.committedIsFinal(committed)

        let events = await log.take()
        XCTAssertEqual(events, [.commit(removed: [fixture.p1], rotationTest: nil, isRotation: false)])
        XCTAssertNil(transaction.heldEvent)
    }

    func testRotationIsHeldUntilFinal() async throws {
        let fixture = try makeFixture()
        let log = EventLog(fixture.sink)
        let transaction = observing(fixture)

        let committed = try await transaction.commit(heldDEK: fixture.dek,
                                                     Self.addingAccount(dek: fixture.dek, isRotation: true))
        XCTAssertEqual(fixture.sink.pendingCount, 0)
        await transaction.committedIsFinal(committed)

        let events = await log.take()
        XCTAssertEqual(events, [.commit(removed: [], rotationTest: nil, isRotation: true)])
    }

    func testDisplacedHeldEventSendsReconcile() async throws {
        let fixture = try makeFixture()
        let log = EventLog(fixture.sink)
        let transaction = observing(fixture)

        _ = try await transaction.commit(heldDEK: fixture.dek, Self.swappingPassphrase(dek: fixture.dek, to: Self.p2))
        let p2 = fixture.file.envelope.passphraseWrapFingerprints()
        let second = try await transaction.commit(heldDEK: fixture.dek,
                                                  Self.swappingPassphrase(dek: fixture.dek, to: Self.p3))
        let displaced = await log.take()
        await transaction.committedIsFinal(second)
        let final = await log.take()

        XCTAssertEqual(displaced, [.reconcile])
        XCTAssertEqual(p2.count, 1)
        XCTAssertEqual(final, [.commit(removed: p2, rotationTest: nil, isRotation: false)])
    }

    func testHeldEventAtEndOfTransactionSendsReconcile() async throws {
        let fixture = try makeFixture()
        let log = EventLog(fixture.sink)

        try await commitAndDrop(fixture)

        let events = await log.take()
        XCTAssertEqual(events, [.reconcile])
    }

    private func commitAndDrop(_ fixture: Fixture) async throws {
        let transaction = observing(fixture)
        _ = try await transaction.commit(heldDEK: fixture.dek, Self.swappingPassphrase(dek: fixture.dek, to: Self.p2))
        XCTAssertNotNil(transaction.heldEvent)
    }

    func testRestoreDropsHeldEventAndSendsReconcile() async throws {
        let fixture = try makeFixture()
        let log = EventLog(fixture.sink)
        let transaction = observing(fixture)
        let original = try fixture.file.envelope.encoded()
        let committed = try await transaction.commit(heldDEK: fixture.dek,
                                                     Self.swappingPassphrase(dek: fixture.dek, to: Self.p2))

        let outcome = try await transaction.restore(verbatim: original, ifStill: committed.bytes)
        XCTAssertEqual(outcome, .restored)
        XCTAssertNil(transaction.heldEvent)
        await transaction.committedIsFinal(committed)

        let events = await log.take()
        XCTAssertEqual(events, [.reconcile, .reconcile])
    }

    func testRestoreThatFindsAChangeKeepsHeldEvent() async throws {
        let fixture = try makeFixture()
        let log = EventLog(fixture.sink)
        let transaction = observing(fixture)
        let original = try fixture.file.envelope.encoded()
        let committed = try await transaction.commit(heldDEK: fixture.dek,
                                                     Self.swappingPassphrase(dek: fixture.dek, to: Self.p2))

        let outcome = try await transaction.restore(verbatim: original, ifStill: original)
        XCTAssertEqual(outcome, .changedSince)
        XCTAssertNotNil(transaction.heldEvent)
        await transaction.committedIsFinal(committed)

        let events = await log.take()
        XCTAssertEqual(events, [.reconcile, .commit(removed: [fixture.p1], rotationTest: nil, isRotation: false)])
    }

    func testRemovedCreatedFileSendsRebaseline() async throws {
        let fixture = try makeFixture()
        let log = EventLog(fixture.sink)
        let transaction = observing(fixture, base: RemovableFile(base: fixture.file, removal: .restored))

        let outcome = try await transaction.removeCreated(ifStill: Data())

        XCTAssertEqual(outcome, .restored)
        let events = await log.take()
        XCTAssertEqual(events, [.rebaseline])
    }

    func testCreatedFileThatChangedSendsNothing() async throws {
        let fixture = try makeFixture()
        let transaction = observing(fixture, base: RemovableFile(base: fixture.file, removal: .changedSince))

        let outcome = try await transaction.removeCreated(ifStill: Data())

        XCTAssertEqual(outcome, .changedSince)
        XCTAssertEqual(fixture.sink.pendingCount, 0)
    }

    func testCreateSendsReplace() async throws {
        let fixture = try makeFixture()
        let log = EventLog(fixture.sink)
        let transaction = observing(fixture)
        let replacement = try Envelope.create(accounts: [], passphrase: Self.p3, argon2: TestArgon2())

        _ = try await transaction.create(VaultCommit(envelope: replacement, accounts: [], dek: Data(),
                                                     backupPolicy: .keep))

        let events = await log.take()
        XCTAssertEqual(events, [.replace])
    }

    func testFailedCommitSendsReconcileAndDropsRotationTest() async throws {
        let fixture = try makeFixture()
        let log = EventLog(fixture.sink)
        let transaction = observing(fixture) { _, _, _ in .opens }
        let opened = OpenedVault(snapshot: try await fixture.file.read(), accounts: [])
        await transaction.prepareRotation(opened: opened, heldDEK: fixture.dek)
        XCTAssertNotNil(transaction.keptRotation)
        fixture.file.failNextCommit(with: VaultWriteError.keyChanged)

        do {
            _ = try await transaction.commit(heldDEK: fixture.dek,
                                             Self.swappingPassphrase(dek: fixture.dek, to: Self.p2, isRotation: true))
            XCTFail("the commit succeeded")
        } catch VaultWriteError.keyChanged {
        }

        XCTAssertNil(transaction.keptRotation)
        XCTAssertNil(transaction.heldEvent)
        let events = await log.take()
        XCTAssertEqual(events, [.reconcile])
    }

    func testRotationTestKeptWhenPriorUnchanged() async throws {
        let fixture = try makeFixture()
        let log = EventLog(fixture.sink)
        let transaction = observing(fixture) { _, _, _ in .opens }
        let opened = OpenedVault(snapshot: try await fixture.file.read(), accounts: [])
        await transaction.prepareRotation(opened: opened, heldDEK: fixture.dek)

        let committed = try await transaction.commit(
            heldDEK: fixture.dek, Self.swappingPassphrase(dek: fixture.dek, to: Self.p2, isRotation: true))
        XCTAssertNil(transaction.keptRotation)
        await transaction.committedIsFinal(committed)

        let events = await log.take()
        XCTAssertEqual(events, [.commit(removed: [fixture.p1], rotationTest: .opens, isRotation: true)])
    }

    func testRotationTestDiscardedWhenPriorChanged() async throws {
        let fixture = try makeFixture()
        let log = EventLog(fixture.sink)
        let transaction = observing(fixture) { _, _, _ in .opens }
        let opened = OpenedVault(snapshot: try await fixture.file.read(), accounts: [])
        await transaction.prepareRotation(opened: opened, heldDEK: fixture.dek)
        var changed = fixture.file.envelope
        try changed.addPassphraseWrap(dek: fixture.dek, passphrase: Self.p3, argon2: TestArgon2())
        fixture.file.replace(with: changed)

        let committed = try await transaction.commit(
            heldDEK: fixture.dek, Self.swappingPassphrase(dek: fixture.dek, to: Self.p2, isRotation: true))
        await transaction.committedIsFinal(committed)

        let events = await log.take()
        XCTAssertEqual(events, [.commit(removed: [fixture.p1], rotationTest: .unreadable, isRotation: true)])
    }

    func testRotationTestGetsPriorWithoutAppKeyWrap() async throws {
        let fixture = try makeFixture(appKeyPassphrase: Self.p3)
        let seen = TestBox<[String]>([])
        let transaction = observing(fixture) { _, prior, _ in
            seen.set(prior)
            return .noFile
        }
        let opened = OpenedVault(snapshot: try await fixture.file.read(), accounts: [])

        await transaction.prepareRotation(opened: opened, heldDEK: fixture.dek)

        XCTAssertEqual(seen.value, [fixture.p1])
        XCTAssertEqual(transaction.keptRotation, .init(prior: [fixture.p1], result: .noFile))
    }

    func testNoEventCarriesTheKey() async throws {
        let fixture = try makeFixture()
        let log = EventLog(fixture.sink)
        let transaction = observing(fixture) { _, _, _ in .opens }
        let opened = OpenedVault(snapshot: try await fixture.file.read(), accounts: [])
        await transaction.prepareRotation(opened: opened, heldDEK: fixture.dek)
        let committed = try await transaction.commit(
            heldDEK: fixture.dek, Self.swappingPassphrase(dek: fixture.dek, to: Self.p2, isRotation: true))
        await transaction.committedIsFinal(committed)
        _ = try await transaction.create(VaultCommit(envelope: committed.envelope, accounts: committed.accounts,
                                                     dek: fixture.dek, backupPolicy: .keep))

        let events = await log.take()
        XCTAssertEqual(events.count, 2)
        for event in log.raw { XCTAssertFalse(contains(event, bytes: fixture.dek, depth: 0)) }
    }

    private func contains(_ value: Any, bytes: Data, depth: Int) -> Bool {
        if let data = value as? Data { return data == bytes || data.range(of: bytes) != nil }
        if let text = value as? String { return text.contains(bytes.base64EncodedString()) }
        guard depth < 12 else { return false }
        return Mirror(reflecting: value).children.contains { contains($0.value, bytes: bytes, depth: depth + 1) }
    }
}

private final class TestBox<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value

    init(_ value: Value) { stored = value }

    var value: Value { lock.withLock { stored } }

    func set(_ value: Value) { lock.withLock { stored = value } }
}
