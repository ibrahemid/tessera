import Foundation
import TesseraArgon2
import TesseraCore

struct AppDependencies {
    var makeTransaction: @Sendable (VaultLocation) -> any VaultTransaction
    var keyItems: any KeyItemStore
    var enclave: any EnclaveKeyFactory
    var authenticator: any OwnerAuthenticating
    var registry: SEKeyRegistry
    var rollback: MigrationRollbackStore
    var defaults: UserDefaults
    var appKeys: any AppKeyStoring
    var argon2: any Argon2idProvider
    var environment: [String: String]
    var containerVaultURL: URL?
    /// Takes away each file a reset of the built-in vault removes.
    var trashFile: @Sendable (URL) throws -> Void
    var checkpoint: any MigrationCheckpoint = NoCheckpoint()
    var backupWriter = AutoBackupWriter()

    var keyring: SEKeyring { SEKeyring(items: keyItems, enclave: enclave, registry: registry) }

    func lifecycle(transaction: any VaultTransaction,
                   isCurrent: @escaping @Sendable () -> Bool) -> KeyLifecycle {
        KeyLifecycle(transaction: transaction, keyring: keyring, rollback: rollback, argon2: argon2,
                     checkpoint: checkpoint, isCurrent: isCurrent)
    }

    static func live() -> AppDependencies {
        let defaults = UserDefaults.standard
        return AppDependencies(
            makeTransaction: { VaultTransactions.live($0) },
            keyItems: DataProtectionKeychain(),
            enclave: SecureEnclaveKeyFactory(),
            authenticator: LAOwnerAuthenticator(),
            registry: SEKeyRegistry(defaults: defaults),
            rollback: MigrationRollbackStore(directory: VaultStore.defaultContainerVaultURL().deletingLastPathComponent(),
                                             defaults: defaults),
            defaults: defaults,
            appKeys: KeychainAppKeyStore(),
            argon2: Argon2Reference(),
            environment: ProcessInfo.processInfo.environment,
            containerVaultURL: nil,
            trashFile: { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) })
    }

    #if DEBUG
    static let uiTestArgument = "-uitest"
    static let slotDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("tessera-slots", isDirectory: true)
    static let slotCount = 16

    /// The slot that names this process's suites and rollback folders: every Debug process shares one container.
    private static let processSlot: ProcessSlot = {
        do {
            return try ProcessSlot.claim(in: slotDirectory, count: slotCount)
        } catch {
            fatalError("\(error)")
        }
    }()

    static var processSlotNumber: Int { processSlot.number }
    static var uiTestSuiteName: String { "com.ibrahemid.tessera.uitest.\(processSlotNumber)" }
    static var demoSuiteName: String { "com.ibrahemid.tessera.demo.\(processSlotNumber)" }

    /// In-memory key stores and a software enclave over a defaults suite of
    /// their own, cleared first. Reset removes files instead of
    /// filling the Trash.
    static func inMemory(suiteName: String, rollbackFolder: String) -> AppDependencies {
        let defaults = UserDefaults(suiteName: suiteName) ?? .standard
        defaults.removePersistentDomain(forName: suiteName)
        let rollback = FileManager.default.temporaryDirectory.appendingPathComponent(rollbackFolder, isDirectory: true)
        return AppDependencies(
            makeTransaction: { VaultTransactions.live($0) },
            keyItems: InMemoryKeyItemStore(),
            enclave: SoftwareEnclaveKeyFactory(),
            authenticator: UITestOwnerAuthenticator(),
            registry: SEKeyRegistry(defaults: defaults),
            rollback: MigrationRollbackStore(directory: rollback, defaults: defaults),
            defaults: defaults,
            appKeys: InMemoryAppKeyStore(),
            argon2: Argon2Reference(),
            environment: ProcessInfo.processInfo.environment,
            containerVaultURL: nil,
            trashFile: { try DurableFile.remove($0) })
    }

    static func uiTest() -> AppDependencies {
        inMemory(suiteName: uiTestSuiteName, rollbackFolder: "tessera-uitest-rollback-\(processSlotNumber)")
    }

    /// For demo models, previews and the render harness: nothing they do reaches the Keychain or the app's defaults.
    static func demo() -> AppDependencies {
        var deps = inMemory(suiteName: demoSuiteName, rollbackFolder: "tessera-demo-rollback-\(processSlotNumber)")
        deps.environment = [:]
        return deps
    }

    static func select(arguments: [String]) -> AppDependencies {
        arguments.contains(uiTestArgument) ? uiTest() : live()
    }
    #endif
}

extension AppModel {
    /// Render modes get an inert model: no vault file and no Keychain access.
    static func makeForLaunch() -> AppModel {
        #if DEBUG
        if Screenshots.isRequested || CommandLine.arguments.contains("--marketing") {
            return AppModel(demo: .locked)
        }
        return AppModel(dependencies: .select(arguments: CommandLine.arguments))
        #else
        return AppModel(dependencies: .live())
        #endif
    }
}
