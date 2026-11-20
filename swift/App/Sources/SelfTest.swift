import CryptoKit
import Foundation
import LocalAuthentication
import os
import Security
import TesseraArgon2
import TesseraCore

/// Exercises the seal/write/read/open path under whatever sandbox the running
/// binary is signed with. `Tessera --selftest` prints PASS/FAIL and exits.
///
/// It writes to a throwaway file in the sandbox temp directory and never goes
/// through `VaultStore`, which would resolve the user's real vault (an external
/// bookmark, `TESSERA_VAULT`, or the container file) and delete it on the way
/// out. The self-test must never touch a vault that holds accounts.
@MainActor
enum SelfTest {
    static func runIfRequested() -> Bool {
        guard CommandLine.arguments.contains("--selftest") else { return false }
        let argon2 = Argon2Reference()
        let pass = "selftest-passphrase"
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("tessera-selftest-\(UUID().uuidString).json")
        // exit() does not unwind, so every path cleans up before it.
        do {
            let acct = Account(id: "t1", type: .totp, issuer: "SelfTest", account: "x",
                               secret: Data("12345678901234567890".utf8), algorithm: "SHA1",
                               digits: 6, period: 30)
            let env = try Envelope.create(accounts: [acct], passphrase: pass, argon2: argon2)
            try env.encoded().write(to: url, options: [.atomic, .completeFileProtection])
            let reopened = try Envelope.decode(try Data(contentsOf: url))
            let got = try reopened.open(passphrase: pass, argon2: argon2)
            if got.count == 1 && got[0].issuer == "SelfTest" {
                print("SELFTEST PASS path=\(url.path)")
                try? FileManager.default.removeItem(at: url)
                exit(0)
            }
            print("SELFTEST FAIL: unexpected accounts \(got)")
            try? FileManager.default.removeItem(at: url)
            exit(1)
        } catch {
            print("SELFTEST FAIL: \(error)")
            try? FileManager.default.removeItem(at: url)
            exit(1)
        }
    }
}

#if DEBUG
/// `Tessera --selftest-se` runs the key flows on the Secure Enclave with vault files, key items and a
/// registry of its own, and never reads the real vault, its registry or its key items.
@MainActor
enum SelfTestSE {
    static let suiteName = "com.ibrahemid.tessera.selftest"
    nonisolated static let keychainService = "com.ibrahemid.tessera.selftest"
    private static let timeoutSeconds = 600

    static func runIfRequested() -> Bool {
        guard CommandLine.arguments.contains("--selftest-se") else { return false }
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("tessera-selftest-\(UUID().uuidString)", isDirectory: true)
        let runner = SelfTestSERunner(dependencies: .init(
            items: DataProtectionKeychain(service: keychainService), sweep: SelfTestKeychainSweep(),
            enclave: SecureEnclaveKeyFactory(), biometrics: LiveSelfTestBiometrics(), argon2: Argon2Reference(),
            suiteName: suiteName, directory: directory, makeTransaction: VaultTransactions.live))
        launch(timeoutSeconds: timeoutSeconds, run: { await runner.run { print($0) }.passed },
               cleanup: { [SelfTestSERunner.line("cleanup", runner.removeLeftovers())] },
               finish: { exit($0) })
        // Parks the main thread outside the app's run loop, so launch work never starts while main-actor hops still run.
        dispatchMain()
    }

    /// Starts `run` off the main actor and ends with its status, or after `timeoutSeconds` with a failure
    /// once `cleanup` has run, calling `finish` once.
    nonisolated static func launch(timeoutSeconds: Int, run: @escaping @Sendable () async -> Bool,
                                   cleanup: @escaping @Sendable () -> [String],
                                   finish: @escaping @Sendable (Int32) -> Void) {
        let ended = OSAllocatedUnfairLock(initialState: false)
        let end: @Sendable (Int32, () -> [String]) -> Void = { status, lines in
            let isFirst = ended.withLock { done -> Bool in
                defer { done = true }
                return !done
            }
            guard isFirst else { return }
            lines().forEach { print($0) }
            finish(status)
        }
        Task.detached { end(await run() ? 0 : 1) { [] } }
        DispatchQueue.global().asyncAfter(deadline: .now() + .seconds(timeoutSeconds)) {
            end(1) { ["SELFTEST-SE run FAIL no result after \(timeoutSeconds) s"] + cleanup() + ["SELFTEST-SE FAIL"] }
        }
    }
}

/// Deletes every key item under the self test's keychain service.
protocol SelfTestKeySweep: Sendable {
    func removeAll() throws(KeyItemError)
}

/// Matches data-protection keychain items by the self test's service alone, whichever run added them.
struct SelfTestKeychainSweep: SelfTestKeySweep {
    func removeAll() throws(KeyItemError) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: SelfTestSE.keychainService,
            kSecUseDataProtectionKeychain as String: true,
        ]
        let status = SecItemDelete(query as CFDictionary)
        if status == errSecItemNotFound { return }
        try KeyItemError.check(status, operation: "sweep")
    }
}

enum SelfTestSEStep: String, CaseIterable, Sendable {
    case sweep, entitlement, create
    case readBack = "read-back"
    case wrap, unwrap
    case legacyCreate = "legacy-create"
    case migrate
    case migratePending = "migrate-pending"
    case rotate
    case touchID = "touch-id"
    case delete
    case itemGone = "item-gone"
    case cleanup

    var needsSecureEnclave: Bool { ![.sweep, .entitlement, .cleanup].contains(self) }
}

enum SelfTestSEOutcome: Equatable, Sendable {
    case pass(String?)
    case fail(String)
    case skip(String)
}

enum SelfTestSEError: Error, Equatable, CustomStringConvertible {
    case expectation(String)
    case skipped(String)

    var description: String {
        switch self {
        case .expectation(let text), .skipped(let text): return text
        }
    }
}

protocol SelfTestBiometrics: Sendable {
    var isAvailable: Bool { get }
    func authenticatedContext(reason: String) async throws -> LAContext
}

struct LiveSelfTestBiometrics: SelfTestBiometrics {
    var isAvailable: Bool { LAContext().canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil) }

    func authenticatedContext(reason: String) async throws -> LAContext {
        let context = LAContext()
        _ = try await context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: reason)
        context.interactionNotAllowed = true
        return context
    }
}

struct SelfTestSEReport: Sendable {
    let lines: [String]
    let passed: Bool
}

struct SelfTestSERunner: Sendable {
    struct Dependencies: Sendable {
        let items: any KeyItemStore
        let sweep: any SelfTestKeySweep
        let enclave: any EnclaveKeyFactory
        let biometrics: any SelfTestBiometrics
        let argon2: any Argon2idProvider
        let suiteName: String
        let directory: URL
        let makeTransaction: @Sendable (VaultLocation) -> any VaultTransaction
    }

    static let prefix = "SELFTEST-SE"

    let dependencies: Dependencies

    func run(emit: @escaping @Sendable (String) -> Void = { _ in }) async -> SelfTestSEReport {
        var lines: [String] = []
        func write(_ line: String) {
            lines.append(line)
            emit(line)
        }
        let session: SelfTestSESession
        do {
            session = try SelfTestSESession(dependencies)
        } catch {
            write(Self.line("setup", .fail(Self.describe(error))))
            write("\(Self.prefix) FAIL")
            return SelfTestSEReport(lines: lines, passed: false)
        }
        var failed: SelfTestSEStep?
        for step in SelfTestSEStep.allCases {
            let outcome: SelfTestSEOutcome
            if step == .cleanup {
                outcome = session.cleanup()
            } else if let failed {
                outcome = .skip("after \(failed.rawValue) failed")
            } else if step.needsSecureEnclave, !dependencies.enclave.isAvailable {
                outcome = .skip("no Secure Enclave")
            } else {
                outcome = await session.perform(step)
            }
            if case .fail = outcome, failed == nil { failed = step }
            write(Self.line(step.rawValue, outcome))
        }
        let passed = failed == nil
        if !passed {
            write("\(Self.prefix) leftovers " + (session.leftovers.isEmpty ? "none" : session.leftovers.joined(separator: " ")))
        }
        write("\(Self.prefix) \(passed ? "PASS" : "FAIL")")
        return SelfTestSEReport(lines: lines, passed: passed)
    }

    /// Removes what a run can leave behind: every key item under the self test's service, its defaults and
    /// its folder.
    func removeLeftovers() -> SelfTestSEOutcome {
        var problems: [String] = []
        do {
            try dependencies.sweep.removeAll()
        } catch {
            problems.append("key items left: \(Self.describe(error))")
        }
        UserDefaults(suiteName: dependencies.suiteName)?.removePersistentDomain(forName: dependencies.suiteName)
        if FileManager.default.fileExists(atPath: dependencies.directory.path) {
            do {
                try FileManager.default.removeItem(at: dependencies.directory)
            } catch {
                problems.append("directory left: \(Self.describe(error))")
            }
        }
        return problems.isEmpty ? .pass(nil) : .fail(problems.joined(separator: "; "))
    }

    static func line(_ step: String, _ outcome: SelfTestSEOutcome) -> String {
        switch outcome {
        case .pass(let detail):
            let text = detail.map(oneLine) ?? ""
            return text.isEmpty ? "\(prefix) \(step) PASS" : "\(prefix) \(step) PASS \(text)"
        case .fail(let detail): return "\(prefix) \(step) FAIL \(nonEmpty(oneLine(detail)))"
        case .skip(let reason): return "\(prefix) \(step) SKIP \(nonEmpty(oneLine(reason)))"
        }
    }

    static func describe(_ error: any Error) -> String { nonEmpty(oneLine(String(describing: error))) }

    private static func oneLine(_ text: String) -> String {
        text.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
    }

    private static func nonEmpty(_ text: String) -> String { text.isEmpty ? "unknown" : text }
}

private final class SelfTestSESession {
    private static let passphrase = "selftest-passphrase"
    private static let touchIDReason = "test Touch ID for Tessera"
    private static let account = Account(id: "t1", type: .totp, issuer: "SelfTest", account: "x",
                                         secret: Data("12345678901234567890".utf8), algorithm: "SHA1",
                                         digits: 6, period: 30)

    private let deps: SelfTestSERunner.Dependencies
    private let directory: URL
    private let defaults: UserDefaults
    private let registry: SEKeyRegistry
    private let keyring: SEKeyring
    private let rollback: MigrationRollbackStore
    private let probeAccount = "selftest.probe.\(UUID().uuidString)"
    private var noted: Set<String> = []
    private var currentKey: SEKeyID?
    private var currentItem: KeyItem?
    private var currentDEK: Data?
    private var created: CommittedVault?
    private var legacyDEK: Data?
    private var prompts = 0
    private(set) var leftovers: [String] = []

    init(_ deps: SelfTestSERunner.Dependencies) throws {
        guard let defaults = UserDefaults(suiteName: deps.suiteName) else {
            throw SelfTestSEError.expectation("no defaults suite \(deps.suiteName)")
        }
        defaults.removePersistentDomain(forName: deps.suiteName)
        try FileManager.default.createDirectory(at: deps.directory, withIntermediateDirectories: true)
        self.deps = deps
        self.defaults = defaults
        directory = deps.directory.resolvingSymlinksInPath()
        registry = SEKeyRegistry(defaults: defaults)
        keyring = SEKeyring(items: deps.items, enclave: deps.enclave, registry: registry)
        rollback = MigrationRollbackStore(directory: directory.appendingPathComponent("rollback"), defaults: defaults)
    }

    private var vaultA: URL { directory.appendingPathComponent("vault.json") }
    private var vaultB: URL { directory.appendingPathComponent("legacy.json") }
    private var vaultC: URL { directory.appendingPathComponent("pending.json") }

    func perform(_ step: SelfTestSEStep) async -> SelfTestSEOutcome {
        do {
            return .pass(try await run(step))
        } catch let error as SelfTestSEError {
            switch error {
            case .expectation(let text): return .fail(text)
            case .skipped(let reason): return .skip(reason)
            }
        } catch {
            return .fail(SelfTestSERunner.describe(error))
        }
    }

    private func run(_ step: SelfTestSEStep) async throws -> String? {
        switch step {
        case .sweep:
            try deps.sweep.removeAll()
            return nil
        case .entitlement: return try entitlement()
        case .create: return try await create()
        case .readBack: return try readBack()
        case .wrap: return try wrap()
        case .unwrap: return try await unwrap()
        case .legacyCreate: return try await legacyCreate()
        case .migrate: return try await migrate()
        case .migratePending: return try await migratePending()
        case .rotate: return try await rotate()
        case .touchID: return try await touchID()
        case .delete: return try delete()
        case .itemGone: return try itemGone()
        case .cleanup: return nil
        }
    }

    // MARK: - Steps

    private func entitlement() throws -> String? {
        let probe = KeyItem(data: SecureRandom.bytes(32), isRotationPending: false, requiresBiometrics: false)
        try deps.items.add(probe, account: probeAccount)
        guard try deps.items.read(account: probeAccount) == probe else {
            throw SelfTestSEError.expectation("the probe item read back different")
        }
        try deps.items.delete(account: probeAccount)
        if let found = presence(of: probeAccount) { throw SelfTestSEError.expectation("probe after delete: \(found)") }
        return nil
    }

    private func create() async throws -> String? {
        let outcome = try await lifecycle(vaultA).createVault(accounts: [Self.account], requireBiometrics: false,
                                                              context: nil)
        let id = try onlyKey(outcome.committed.envelope)
        try expectState(outcome, .current)
        guard registry.ids(for: path(vaultA)).contains(id) else {
            throw SelfTestSEError.expectation("the key is not registered to the vault")
        }
        currentKey = id
        currentDEK = outcome.committed.dek
        created = outcome.committed
        return nil
    }

    private func readBack() throws -> String? {
        let id = try require(currentKey, "key")
        let item = try deps.items.read(account: id.account)
        guard !item.isRotationPending, !item.requiresBiometrics else {
            throw SelfTestSEError.expectation(
                "item flags pending=\(item.isRotationPending) touch-id=\(item.requiresBiometrics)")
        }
        _ = try deps.enclave.restoreKey(dataRepresentation: item.data, context: nil)
        currentItem = item
        return nil
    }

    private func wrap() throws -> String? {
        let id = try require(currentKey, "key")
        let item = try require(currentItem, "key item")
        let committed = try require(created, "vault")
        guard let wrap = committed.envelope.secureEnclaveWraps(.current).first(where: { $0.secureEnclaveKeyID == id })
        else { throw SelfTestSEError.expectation("no wrap names the key") }
        let key = try deps.enclave.restoreKey(dataRepresentation: item.data, context: nil)
        guard try SEWrapCodec.open(wrap: wrap, with: key) == committed.dek else {
            throw SelfTestSEError.expectation("the wrap opened to another DEK")
        }
        let sample = SecureRandom.bytes(32)
        guard try SEWrapCodec.open(wrap: try SEWrapCodec.seal(dek: sample, with: key, id: id), with: key) == sample else {
            throw SelfTestSEError.expectation("a fresh wrap opened to other bytes")
        }
        return nil
    }

    private func unwrap() async throws -> String? {
        let id = try require(currentKey, "key")
        let dek = try require(currentDEK, "DEK")
        let (_, opened) = try await open(vaultA)
        try expectCurrent(opened, id: id, dek: dek)
        return nil
    }

    private func legacyCreate() async throws -> String? {
        let made = try Envelope.createUnwrapped(accounts: [Self.account])
        var envelope = made.0
        let dek = made.1
        try envelope.addSecureEnclaveWrap(try writeLegacyWrap(dek: dek))
        _ = try await transaction(vaultB).create(VaultCommit(envelope: envelope, accounts: [Self.account], dek: dek,
                                                             backupPolicy: .keep))
        let (_, opened) = try await open(vaultB)
        guard case .legacy = opened, opened.dek == dek else {
            throw SelfTestSEError.expectation("the legacy wrap did not open to its DEK")
        }
        legacyDEK = dek
        return nil
    }

    private func migrate() async throws -> String? {
        let held = try require(legacyDEK, "legacy vault")
        let (vault, _) = try await open(vaultB)
        let outcome = try await lifecycle(vaultB).migrateLegacy(opened: vault, heldDEK: held, requireBiometrics: false,
                                                                context: nil)
        let id = try onlyKey(outcome.committed.envelope)
        try expectState(outcome, .current)
        let (reopened, opened) = try await open(vaultB)
        guard reopened.snapshot.envelope.secureEnclaveWraps(.legacy).isEmpty else {
            throw SelfTestSEError.expectation("a legacy wrap is still in the file")
        }
        try expectCurrent(opened, id: id, dek: outcome.committed.dek)
        guard outcome.committed.dek != held else { throw SelfTestSEError.expectation("the DEK did not change") }
        guard !FileManager.default.fileExists(atPath: VaultSidecar.backupURL(for: vaultB).path) else {
            throw SelfTestSEError.expectation("the .bak file is still there")
        }
        return "rotated"
    }

    private func migratePending() async throws -> String? {
        var envelope = try Envelope.create(accounts: [Self.account], passphrase: Self.passphrase, argon2: deps.argon2)
        let dek = try envelope.recoverDEK(passphrase: Self.passphrase, argon2: deps.argon2)
        try envelope.addSecureEnclaveWrap(try writeLegacyWrap(dek: dek))
        _ = try await transaction(vaultC).create(VaultCommit(envelope: envelope, accounts: [Self.account], dek: dek,
                                                             backupPolicy: .keep))
        let (legacy, _) = try await open(vaultC)
        let first = try await lifecycle(vaultC).migrateLegacy(opened: legacy, heldDEK: dek, requireBiometrics: false,
                                                              context: nil)
        let pendingKey = try onlyKey(first.committed.envelope)
        try expectState(first, .rotationPending)
        guard try deps.items.read(account: pendingKey.account).isRotationPending else {
            throw SelfTestSEError.expectation("the new item has no pending marker")
        }

        let (pending, opened) = try await open(vaultC)
        try expectCurrent(opened, id: pendingKey, dek: dek, isRotationPending: true)
        let second = try await lifecycle(vaultC).completePendingRotation(
            opened: pending, heldDEK: dek, passphrase: Self.passphrase, requireBiometrics: false, context: nil)
        let key = try onlyKey(second.committed.envelope)
        try expectState(second, .current)
        guard key != pendingKey else { throw SelfTestSEError.expectation("the key did not change") }
        guard !(try deps.items.read(account: key.account).isRotationPending) else {
            throw SelfTestSEError.expectation("the pending marker is still on the new item")
        }
        if let found = presence(of: pendingKey.account) {
            throw SelfTestSEError.expectation("pending key: \(found)")
        }
        let (finished, reopened) = try await open(vaultC)
        try expectCurrent(reopened, id: key, dek: second.committed.dek)
        guard second.committed.dek != dek,
              try finished.snapshot.envelope.recoverDEK(passphrase: Self.passphrase, argon2: deps.argon2)
                == second.committed.dek else {
            throw SelfTestSEError.expectation("the passphrase does not open the new DEK")
        }
        return "marker set then cleared"
    }

    private func rotate() async throws -> String? {
        let oldKey = try require(currentKey, "key")
        let held = try require(currentDEK, "DEK")
        let (vault, _) = try await open(vaultA)
        let outcome = try await lifecycle(vaultA).rotate(opened: vault, heldDEK: held, newPassphrase: Self.passphrase,
                                                         requireBiometrics: false, context: nil)
        let key = try onlyKey(outcome.committed.envelope)
        try expectState(outcome, .current)
        guard key != oldKey else { throw SelfTestSEError.expectation("the key did not change") }
        guard outcome.committed.dek != held else { throw SelfTestSEError.expectation("the DEK did not change") }
        if let found = presence(of: oldKey.account) { throw SelfTestSEError.expectation("old key: \(found)") }
        let (reopened, opened) = try await open(vaultA)
        try expectCurrent(opened, id: key, dek: outcome.committed.dek)
        guard try reopened.snapshot.envelope.recoverDEK(passphrase: Self.passphrase, argon2: deps.argon2)
            == outcome.committed.dek else {
            throw SelfTestSEError.expectation("the passphrase does not open the new DEK")
        }
        currentKey = key
        currentDEK = outcome.committed.dek
        return nil
    }

    private func touchID() async throws -> String? {
        guard deps.biometrics.isAvailable else { throw SelfTestSEError.skipped("no Touch ID") }
        let oldKey = try require(currentKey, "key")
        let held = try require(currentDEK, "DEK")
        let (vault, _) = try await open(vaultA)
        let context = try await deps.biometrics.authenticatedContext(reason: Self.touchIDReason)
        prompts += 1
        let outcome = try await lifecycle(vaultA).replaceKey(opened: vault, heldDEK: held, requireBiometrics: true,
                                                             context: context)
        let key = try onlyKey(outcome.committed.envelope)
        try expectState(outcome, .current)
        guard key != oldKey else { throw SelfTestSEError.expectation("the key did not change") }
        guard try deps.items.read(account: key.account).requiresBiometrics else {
            throw SelfTestSEError.expectation("the new item does not require Touch ID")
        }
        if let found = presence(of: oldKey.account) { throw SelfTestSEError.expectation("old key: \(found)") }
        let (_, opened) = try await open(vaultA, context: context)
        try expectCurrent(opened, id: key, dek: held, requiresBiometrics: true)
        currentKey = key
        return "prompts=\(prompts)"
    }

    private func delete() throws -> String? {
        let key = try require(currentKey, "key")
        try keyring.deleteKey(key, for: path(vaultA))
        guard !registry.ids(for: path(vaultA)).contains(key) else {
            throw SelfTestSEError.expectation("the key is still registered")
        }
        return nil
    }

    private func itemGone() throws -> String? {
        let key = try require(currentKey, "key")
        if let found = presence(of: key.account) { throw SelfTestSEError.expectation(found) }
        return nil
    }

    func cleanup() -> SelfTestSEOutcome {
        var accounts = noted
        accounts.insert(probeAccount)
        for url in [vaultA, vaultB, vaultC] {
            for id in registry.ids(for: path(url)) {
                accounts.insert(id.account)
                registry.unregister(id, for: path(url))
            }
        }
        for account in accounts { try? deps.items.delete(account: account) }
        leftovers = accounts.filter { presence(of: $0) != nil }.sorted()
        defaults.removePersistentDomain(forName: deps.suiteName)
        var problems: [String] = []
        if !leftovers.isEmpty { problems.append("\(leftovers.count) key items left") }
        do {
            try FileManager.default.removeItem(at: directory)
        } catch {
            problems.append("directory left: \(SelfTestSERunner.describe(error))")
        }
        return problems.isEmpty ? .pass(nil) : .fail(problems.joined(separator: "; "))
    }

    // MARK: - Helpers

    private func path(_ url: URL) -> String { SEKeyRegistry.normalizedPath(url.path) }

    private func transaction(_ url: URL) -> any VaultTransaction {
        deps.makeTransaction(VaultLocation(fileURL: url, access: .container))
    }

    private func lifecycle(_ url: URL) -> KeyLifecycle {
        KeyLifecycle(transaction: transaction(url), keyring: keyring, rollback: rollback, argon2: deps.argon2)
    }

    private func open(_ url: URL, context: LAContext? = nil) async throws -> (OpenedVault, SEUnwrap) {
        let snapshot = try await transaction(url).read()
        let opened = try keyring.unwrap(snapshot.envelope, context: context)
        let accounts = try snapshot.envelope.open(dek: opened.dek)
        guard accounts == [Self.account] else { throw SelfTestSEError.expectation("the accounts read back differ") }
        return (OpenedVault(snapshot: snapshot, accounts: accounts), opened)
    }

    private func onlyKey(_ envelope: Envelope) throws -> SEKeyID {
        let ids = envelope.secureEnclaveKeyIDs
        noted.formUnion(ids.map(\.account))
        guard ids.count == 1, let id = ids.first else {
            throw SelfTestSEError.expectation("\(ids.count) keys in the vault, expected 1")
        }
        return id
    }

    private func expectState(_ outcome: MigrationOutcome, _ state: MigrationOutcome.State) throws {
        guard outcome.state == state else { throw SelfTestSEError.expectation("state \(outcome.state), expected \(state)") }
    }

    private func expectCurrent(_ opened: SEUnwrap, id: SEKeyID, dek: Data, isRotationPending: Bool = false,
                               requiresBiometrics: Bool = false) throws {
        guard case .current(let got, let gotKey, let pending, let biometric, _) = opened else {
            throw SelfTestSEError.expectation("opened with a legacy wrap")
        }
        guard gotKey == id else { throw SelfTestSEError.expectation("opened with another key") }
        guard got == dek else { throw SelfTestSEError.expectation("opened to another DEK") }
        guard pending == isRotationPending, biometric == requiresBiometrics else {
            throw SelfTestSEError.expectation("item flags pending=\(pending) touch-id=\(biometric)")
        }
    }

    private func presence(of account: String) -> String? {
        do {
            _ = try deps.items.read(account: account)
            return "item still there"
        } catch KeyItemError.notFound {
            return nil
        } catch {
            return "read failed: \(error)"
        }
    }

    private func require<T>(_ value: T?, _ name: String) throws -> T {
        guard let value else { throw SelfTestSEError.expectation("no \(name) from an earlier step") }
        return value
    }

    /// The legacy wrap form, derived here rather than through `SEWrapCodec` so a change there fails this step.
    private func writeLegacyWrap(dek: Data) throws -> VaultWrap {
        let key = try deps.enclave.makeKey(requireBiometrics: false, context: nil)
        let shared = try key.sharedSecretFromKeyAgreement(with: key.publicKey)
        var wrapKey = shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: Data("tessera.se.salt.v1".utf8),
                                                     sharedInfo: Data("tessera.se.dek.v1".utf8), outputByteCount: 32)
            .withUnsafeBytes { Data($0) }
        defer { wrapKey.resetBytes(in: 0..<wrapKey.count) }
        let nonce = SecureRandom.bytes(XChaCha.nonceSize)
        let ct = try XChaCha.seal(dek, key: wrapKey, nonce: nonce)
        return VaultWrap(type: "secure-enclave", kdf: nil, params: nil, salt: nil,
                         se_key: key.dataRepresentation.base64EncodedString(),
                         nonce: nonce.base64EncodedString(), ct: ct.base64EncodedString())
    }
}
#endif
