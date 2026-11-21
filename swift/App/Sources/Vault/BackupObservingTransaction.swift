import Foundation
import os
import TesseraCore

struct BackupContext: Sendable, Equatable {
    let vaultKey: String
    let vault: URL
    let appKeyWrapSalt: String?
}

struct CommittedEnvelope: Sendable {
    let envelope: Envelope
    let isRotation: Bool
    let appKeyWrapSalt: String?

    init(_ committed: CommittedVault) {
        envelope = committed.envelope
        isRotation = committed.isRotation
        appKeyWrapSalt = committed.appKeyWrapSalt
    }
}

enum AutoBackupEvent: Sendable {
    case commit(CommittedEnvelope, prior: [String], removed: [String], rotationTest: KeyTestResult?)
    case replace(CommittedEnvelope)
    case rebaseline
    case reconcile
}

final class BackupEventSink: Sendable {
    private struct State {
        var pending = 0
        var waiters: [CheckedContinuation<Void, Never>] = []
    }

    let events: AsyncStream<(BackupContext, AutoBackupEvent)>
    private let continuation: AsyncStream<(BackupContext, AutoBackupEvent)>.Continuation
    private let state = OSAllocatedUnfairLock(initialState: State())

    init() {
        (events, continuation) = AsyncStream<(BackupContext, AutoBackupEvent)>.makeStream()
    }

    deinit { continuation.finish() }

    var pendingCount: Int { state.withLock { $0.pending } }

    func send(_ context: BackupContext, _ event: AutoBackupEvent) {
        state.withLock { $0.pending += 1 }
        if case .terminated = continuation.yield((context, event)) { markHandled() }
    }

    func markHandled() {
        let resumed = state.withLock { s -> [CheckedContinuation<Void, Never>] in
            s.pending = max(0, s.pending - 1)
            guard s.pending == 0 else { return [] }
            defer { s.waiters = [] }
            return s.waiters
        }
        resumed.forEach { $0.resume() }
    }

    func waitUntilHandled() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let isIdle = state.withLock { s -> Bool in
                guard s.pending > 0 else { return true }
                s.waiters.append(continuation)
                return false
            }
            if isIdle { continuation.resume() }
        }
    }
}

typealias RotationTester = @Sendable (_ context: BackupContext, _ prior: [String], _ oldDEK: Data) async
    -> KeyTestResult?

final class BackupObservingTransaction: VaultTransaction, Sendable {
    struct KeptRotation: Sendable, Equatable {
        let prior: [String]
        let result: KeyTestResult?
    }

    private struct State: Sendable {
        var held: AutoBackupEvent?
        var kept: KeptRotation?
    }

    private let base: any VaultTransaction
    private let context: BackupContext
    private let sink: BackupEventSink
    private let testRotation: RotationTester
    private let state = OSAllocatedUnfairLock(initialState: State())

    init(base: any VaultTransaction, context: BackupContext, sink: BackupEventSink,
         testRotation: @escaping RotationTester) {
        self.base = base
        self.context = context
        self.sink = sink
        self.testRotation = testRotation
    }

    deinit {
        if state.withLock({ $0.held }) != nil { sink.send(context, .reconcile) }
    }

    var location: VaultLocation { base.location }

    var keptRotation: KeptRotation? { state.withLock { $0.kept } }

    var heldEvent: AutoBackupEvent? { state.withLock { $0.held } }

    func read() async throws -> VaultSnapshot { try await base.read() }

    func readBackup() async throws -> VaultSnapshot? { try await base.readBackup() }

    func deleteBackup() async throws { try await base.deleteBackup() }

    func prepareRotation(opened: OpenedVault, heldDEK: Data) async {
        let prior = opened.snapshot.envelope.passphraseWrapFingerprints(excludingSalt: context.appKeyWrapSalt)
        let result = await testRotation(context, prior, heldDEK)
        state.withLock { $0.kept = KeptRotation(prior: prior, result: result) }
    }

    func commit(heldDEK: Data,
                _ transform: @escaping @Sendable (OpenedVault) throws -> VaultCommit) async throws -> CommittedVault {
        let seen = OSAllocatedUnfairLock<Envelope?>(initialState: nil)
        let committed: CommittedVault
        do {
            committed = try await base.commit(heldDEK: heldDEK) { opened in
                seen.withLock { $0 = opened.snapshot.envelope }
                return try transform(opened)
            }
        } catch {
            state.withLock { $0.kept = nil }
            sink.send(context, .reconcile)
            throw error
        }
        let kept = state.withLock { s -> KeptRotation? in
            defer { s.kept = nil }
            return s.kept
        }
        guard let before = seen.withLock({ $0 }) else {
            sink.send(context, .reconcile)
            return committed
        }
        let prior = before.passphraseWrapFingerprints(excludingSalt: context.appKeyWrapSalt)
        let after = Set(committed.envelope.passphraseWrapFingerprints(
            excludingSalt: committed.appKeyWrapSalt ?? context.appKeyWrapSalt))
        let removed = prior.filter { !after.contains($0) }
        var rotationTest: KeyTestResult?
        if committed.isRotation, let kept {
            rotationTest = Set(kept.prior) == Set(prior) ? kept.result : .unreadable
        }
        let event = AutoBackupEvent.commit(CommittedEnvelope(committed), prior: prior, removed: removed,
                                           rotationTest: rotationTest)
        guard committed.isRotation || !removed.isEmpty else {
            sink.send(context, event)
            return committed
        }
        let displaced = state.withLock { s -> AutoBackupEvent? in
            defer { s.held = event }
            return s.held
        }
        if displaced != nil { sink.send(context, .reconcile) }
        return committed
    }

    func committedIsFinal(_ committed: CommittedVault) async {
        let held = state.withLock { s -> AutoBackupEvent? in
            defer { s.held = nil }
            return s.held
        }
        sink.send(context, held ?? .reconcile)
    }

    func create(_ commit: VaultCommit) async throws -> CommittedVault {
        let committed = try await base.create(commit)
        sink.send(context, .replace(CommittedEnvelope(committed)))
        return committed
    }

    func restore(verbatim bytes: Data, ifStill committed: Data) async throws -> RestoreOutcome {
        let outcome = try await base.restore(verbatim: bytes, ifStill: committed)
        if outcome == .restored { state.withLock { $0.held = nil } }
        sink.send(context, .reconcile)
        return outcome
    }

    func removeCreated(ifStill committed: Data) async throws -> RestoreOutcome {
        let outcome = try await base.removeCreated(ifStill: committed)
        if outcome == .restored { sink.send(context, .rebaseline) }
        return outcome
    }
}
