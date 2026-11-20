import Foundation
import LocalAuthentication
import os
import TesseraCore
import XCTest
@testable import Tessera

enum ModelRigError: Error, Equatable {
    case stillLocked
    case noKeyHere
    case unexpectedResult(String)
}

/// Holds a transaction's reads or commits until released.
final class TransactionHold: Sendable {
    enum Gate: Sendable, Hashable { case read, commit }

    private struct State {
        var held: Set<Gate> = []
        var waiters: [(gate: Gate, continuation: CheckedContinuation<Void, Never>)] = []
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    func hold(_ gate: Gate) { state.withLock { _ = $0.held.insert(gate) } }

    func release(_ gate: Gate) {
        let resumed = state.withLock { s -> [CheckedContinuation<Void, Never>] in
            s.held.remove(gate)
            let matching = s.waiters.filter { $0.gate == gate }.map(\.continuation)
            s.waiters.removeAll { $0.gate == gate }
            return matching
        }
        resumed.forEach { $0.resume() }
    }

    func waiting(_ gate: Gate) -> Int { state.withLock { s in s.waiters.filter { $0.gate == gate }.count } }

    func pass(_ gate: Gate) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let passes = state.withLock { s -> Bool in
                guard s.held.contains(gate) else { return true }
                s.waiters.append((gate, continuation))
                return false
            }
            if passes { continuation.resume() }
        }
    }
}

/// A transaction that waits at `hold` before each read and commit.
struct HeldTransaction: VaultTransaction {
    let base: any VaultTransaction
    let hold: TransactionHold

    var location: VaultLocation { base.location }

    func read() async throws -> VaultSnapshot {
        await hold.pass(.read)
        return try await base.read()
    }

    func commit(heldDEK: Data,
                _ transform: @escaping @Sendable (OpenedVault) throws -> VaultCommit) async throws -> CommittedVault {
        await hold.pass(.commit)
        return try await base.commit(heldDEK: heldDEK, transform)
    }

    func create(_ commit: VaultCommit) async throws -> CommittedVault { try await base.create(commit) }

    func restore(verbatim bytes: Data, ifStill committed: Data) async throws -> RestoreOutcome {
        try await base.restore(verbatim: bytes, ifStill: committed)
    }

    func removeCreated(ifStill committed: Data) async throws -> RestoreOutcome {
        try await base.removeCreated(ifStill: committed)
    }

    func readBackup() async throws -> VaultSnapshot? { try await base.readBackup() }

    func deleteBackup() async throws { try await base.deleteBackup() }
}

/// An owner check that passes, or fails with the code set for it, and
/// records each reason it was asked with.
final class ScriptedAuthenticator: OwnerAuthenticating, Sendable {
    private struct State {
        var reasons: [String] = []
        var failure: LAError.Code?
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    var reasons: [String] { state.withLock { $0.reasons } }

    func fail(with code: LAError.Code?) { state.withLock { $0.failure = code } }

    func authenticate(reason: String) async throws {
        let failure = state.withLock { s -> LAError.Code? in
            s.reasons.append(reason)
            return s.failure
        }
        if let failure { throw LAError(failure) }
    }
}

/// An `AppModel` over a vault file in a temporary folder, in-memory key
/// stores, a software enclave and a defaults suite of the test's own.
@MainActor
final class ModelRig {
    let directory: URL
    let vaultURL: URL
    let defaults: UserDefaults
    let items = FaultyKeyItemStore()
    let appKeys = InMemoryAppKeyStore(biometricsAvailable: true)
    let authenticator = ScriptedAuthenticator()
    let hold = TransactionHold()
    let argon2 = TestArgon2()
    let isEnclaveAvailable: Bool

    init(directory: URL, defaults: UserDefaults, isEnclaveAvailable: Bool = true) {
        let resolved = directory.resolvingSymlinksInPath()
        self.directory = resolved
        vaultURL = resolved.appendingPathComponent("vault.json")
        self.defaults = defaults
        self.isEnclaveAvailable = isEnclaveAvailable
    }

    var location: VaultLocation { VaultLocation(fileURL: vaultURL, access: .container) }
    var vaultPath: String { SEKeyRegistry.normalizedPath(vaultURL.path) }
    var backupURL: URL { VaultSidecar.backupURL(for: vaultURL) }
    var lockURL: URL { VaultSidecar.lockURL(for: vaultURL) }
    var enclave: SoftwareEnclaveKeyFactory {
        SoftwareEnclaveKeyFactory(deviceTag: KeyFixture.thisMac, isAvailable: isEnclaveAvailable)
    }
    var registry: SEKeyRegistry { SEKeyRegistry(defaults: defaults) }
    var rollback: MigrationRollbackStore {
        MigrationRollbackStore(directory: directory.appendingPathComponent("rollback"), defaults: defaults)
    }
    var keyring: SEKeyring { SEKeyring(items: items, enclave: enclave, registry: registry) }

    var dependencies: AppDependencies {
        let hold = hold
        return AppDependencies(
            makeTransaction: { HeldTransaction(base: VaultTransactions.live($0), hold: hold) },
            keyItems: items,
            enclave: enclave,
            authenticator: authenticator,
            registry: registry,
            rollback: rollback,
            defaults: defaults,
            appKeys: appKeys,
            argon2: argon2,
            environment: [:],
            containerVaultURL: vaultURL)
    }

    func makeModel() -> AppModel { AppModel(dependencies: dependencies) }

    /// A model that opened the vault, creating it on first use, with its
    /// staged writes settled.
    func openedModel() async throws -> AppModel {
        let model = makeModel()
        await model.open()
        await model.settlePendingCommits()
        guard !model.isLocked else { throw ModelRigError.stillLocked }
        return model
    }

    func saveRecovery(_ passphrase: String, in model: AppModel) async throws {
        let result = await model.saveRecoveryPassphrase(passphrase)
        guard result == .saved else { throw ModelRigError.unexpectedResult("\(result)") }
    }

    func setTouchID(_ on: Bool, in model: AppModel, withoutRecovery: Bool = true) async throws {
        let result = await model.setRequireBiometrics(on, withoutRecovery: withoutRecovery)
        guard result == .done else { throw ModelRigError.unexpectedResult("\(result)") }
    }

    // MARK: Files

    func write(_ envelope: Envelope) async throws {
        _ = try await VaultTransactions.live(location).create(
            VaultCommit(envelope: envelope, accounts: [], dek: Data(), backupPolicy: .keep))
    }

    func writeBytes(_ bytes: Data, to url: URL? = nil) throws {
        let target = url ?? vaultURL
        guard FileManager.default.createFile(atPath: target.path, contents: bytes,
                                             attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
    }

    func fileBytes() throws -> Data { try Data(contentsOf: vaultURL) }

    func fileEnvelope() throws -> Envelope { try Envelope.decode(try fileBytes()) }

    /// Writes a vault whose Secure Enclave wrap is this Mac's legacy wrap,
    /// after a passphrase wrap when `passphrase` is set, then `extraWraps`.
    /// Returns the DEK.
    @discardableResult
    func writeLegacyVault(passphrase: String? = nil, extraWraps: [VaultWrap] = []) async throws -> Data {
        var envelope: Envelope
        let dek: Data
        if let passphrase {
            envelope = try Envelope.create(accounts: KeyFixture.accounts, passphrase: passphrase, argon2: argon2)
            dek = try envelope.recoverDEK(passphrase: passphrase, argon2: argon2)
        } else {
            let made = try Envelope.createUnwrapped(accounts: KeyFixture.accounts)
            envelope = made.0
            dek = made.1
        }
        try envelope.addSecureEnclaveWrap(try KeyFixture.legacyWrap(dek: dek))
        envelope.wraps.append(contentsOf: extraWraps)
        try await write(envelope)
        return dek
    }

    // MARK: Keys

    /// The DEK this Mac's key opens in `envelope`.
    func thisMacDEK(_ envelope: Envelope) throws -> Data { try keyring.unwrap(envelope, context: nil).dek }

    /// Puts bytes that no enclave restores in place of the key item for `id`.
    func damageItem(_ id: SEKeyID) throws {
        let item = try items.base.read(account: id.account)
        try items.base.delete(account: id.account)
        try items.base.add(KeyItem(data: Data(repeating: 0, count: 8), isRotationPending: item.isRotationPending,
                                   requiresBiometrics: item.requiresBiometrics), account: id.account)
    }

    /// The key item of this Mac's current key in `envelope`.
    func thisMacKey(_ envelope: Envelope) throws -> (id: SEKeyID, item: KeyItem) {
        guard let local = try keyring.localKeys(in: envelope).first else { throw ModelRigError.noKeyHere }
        return (local.id, local.item)
    }

    func hasItem(_ id: SEKeyID) -> Bool { items.accounts.contains(id.account) }
}

extension XCTestCase {
    /// A rig over a temporary folder and a defaults suite, both removed when the test ends.
    @MainActor
    func makeModelRig(isEnclaveAvailable: Bool = true) throws -> ModelRig {
        ModelRig(directory: try makeTemporaryDirectory("tessera-model"), defaults: try makeThrowawayDefaults(),
                 isEnclaveAvailable: isEnclaveAvailable)
    }
}
