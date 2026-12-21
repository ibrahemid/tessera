import Foundation
import AppKit
import LocalAuthentication
import SwiftUI
import TesseraCore
import TesseraArgon2

/// Central app state: vault lifecycle, account list, live codes. The vault is
/// created silently on first run and opened automatically from the Keychain; an
/// optional "Require Touch ID" setting gates that open with biometrics.
@MainActor
final class AppModel: ObservableObject {
    @Published var isLocked = true {
        didSet {
            ticker.setEnabled(!isLocked)
            backupLockChanged(wasLocked: oldValue)
        }
    }
    @Published var isOpening = true
    /// Opens running or queued.
    var runningOpens = 0
    /// Resets confirmed and not yet finished or refused.
    var runningResets = 0
    /// Reset confirmations and restore-before-reset sheets on screen.
    var shownResetPrompts: Set<UUID> = []
    /// What a reset stopped during an open says once that open is done.
    var heldResetProblem: String?
    @Published var needsReset = false        // vault on disk but no way to decrypt it here
    @Published var needsPassphrase = false   // vault openable with its passphrase (e.g. CLI-created)
    @Published var needsRecovery = false     // Secure Enclave key is gone and there is no passphrase wrap
    /// The passphrase prompt was reached because Touch ID stopped working, not
    /// because the vault came from the CLI. Only the wording differs.
    @Published var passphraseIsRecovery = false
    @Published var vaultUnreachable = false  // external vault is configured but missing/unreadable
    @Published var vaultAccounts: [Account] = [] { didSet { deriveAccountLists() } }
    @Published private(set) var accounts: [Account] = []
    @Published private(set) var trashedAccounts: [Account] = []
    /// Distinct non-empty folder names; derived on account changes, not per render tick.
    @Published private(set) var folders: [String] = []
    @Published private(set) var hasUnrecognizedAccount = false
    @Published var errorMessage: String?
    /// Transient feedback in the main window's capsule.
    enum Notice: Equatable {
        case info(String)
        case failure(String)
        /// A failure whose per-item lines open from a disclosure.
        case failureDetail(String, detail: [String])
        case undoable(String, NoticeAction)
    }
    @Published var notice: Notice? {
        didSet {
            noticeToken = UUID()
            if notice == nil { showPendingNotice() }
        }
    }
    var pendingNotice: Notice?
    /// A key change report from an unlock the main window didn't show.
    var heldKeyChangeReport: HeldKeyChangeReport?
    var isMainWindowKey = true
    /// Bumped on every assignment to `notice` so a repeated identical message
    /// restarts its auto-dismiss timer instead of being coalesced away.
    @Published private(set) var noticeToken = UUID()
    @Published var vaultExists: Bool
    @Published var importReport: ImportSummary?   // per-item result of the last bulk import
    @Published var importProgress: ImportProgress?
    /// An import is running, from its parse until its commit settles.
    @Published var isImporting = false
    @Published var pendingLink: LinkPrefill?
    /// Accounts an add just put in the vault, or found already there, for the main window to show.
    @Published var revealRequest: AccountReveal?
    @Published var requireBiometrics: Bool
    /// Whether the vault carries an argon2id passphrase wrap other than the app
    /// key's: the recovery path when Touch ID can't open it, and what lets the
    /// tess CLI open it too.
    @Published private(set) var hasRecoveryPassphrase = false
    @Published var damagedVault: DamagedVaultInfo?
    /// The vault file a newer Tessera saved, which this build can't read.
    @Published var newerFormatVault: URL?
    /// This Mac's key opens the vault but the old key is still in the file
    /// until the recovery passphrase finishes the change.
    @Published var isRotationPending = false

    static let biometricsPrefKey = "tessera.requireTouchID"
    static let compactPrefKey = "tessera.compact"
    /// How long a copied code or secret stays on the pasteboard.
    static let pasteboardExpiry: TimeInterval = 30

    /// The 1 Hz clock. Views that render countdowns observe this, not the model.
    let ticker = Ticker()
    private(set) lazy var quickAccess = QuickAccessSettings(defaults: dependencies.defaults)
    private(set) lazy var backupSettings = BackupSettings(defaults: dependencies.defaults,
                                                          vaultKey: { [unowned self] in store.vaultKey })

    let store: VaultStore
    let dependencies: AppDependencies
    let clipboard = SecretClipboard()
    let isDemo: Bool
    var argon2: any Argon2idProvider { dependencies.argon2 }
    var envelope: Envelope? { didSet { refreshRecoveryState() } }
    var dek: Data?            // held after unlock; enables edits with no prompt
    var appKey: Data?         // held after unlock; needed to retoggle Touch ID
    /// The salt of the passphrase wrap that the app key opens, on Macs without a Secure Enclave.
    var appKeyWrapSalt: String? { didSet { refreshRecoveryState() } }
    var lastVaultModified: Date?   // for detecting an external CLI rewrite
    var pendingSwitchMessage: String?   // "Now using X", shown once the switched vault unlocks
    let lockSignal = LockGenerationSignal()
    var lockGeneration: UInt64 { lockSignal.current }
    var persistence = PersistenceState()
    let backupEvents = BackupEventSink()
    private let observers = NotificationObservers()
    /// Codes memoized per account until its period slot (or the account itself)
    /// changes, so a tick re-renders rows without recomputing every HMAC.
    var codeCache: [String: (slot: Int64, updatedAt: Int64, code: String)] = [:]

    init(dependencies: AppDependencies) {
        self.dependencies = dependencies
        store = Self.makeStore(dependencies)
        isDemo = false
        vaultExists = store.exists
        requireBiometrics = dependencies.defaults.bool(forKey: AppModel.biometricsPrefKey)
        // Pick up edits the tess CLI made to a shared external vault when the app
        // returns to the foreground.
        let center = NotificationCenter.default
        observers.add(center, center.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in Task { @MainActor in self?.reloadIfExternalChanged() } })
        let events = backupEvents.events
        Task { @MainActor [weak self] in
            for await (context, event) in events {
                guard let self else { return }
                self.handleBackupEvent(context, event)
                self.backupEvents.markHandled()
            }
        }
        backupSettings.sync()
    }

    private static func makeStore(_ dependencies: AppDependencies) -> VaultStore {
        VaultStore(defaults: dependencies.defaults, environment: dependencies.environment,
                   containerVaultURL: dependencies.containerVaultURL)
    }

    private func deriveAccountLists() {
        let live = Account.live(vaultAccounts)
        if live != accounts { accounts = live }
        let trashed = TrashOrder.newestFirst(vaultAccounts)
        if trashed != trashedAccounts { trashedAccounts = trashed }
        let f = Array(Set(live.map(\.folder).filter { !$0.isEmpty })).sorted()
        if f != folders { folders = f }
        let blocked = UnknownTypeGuard.blocksChanges(vaultAccounts)
        if blocked != hasUnrecognizedAccount { hasUnrecognizedAccount = blocked }
        codeCache.removeAll(keepingCapacity: true)
    }

    private func refreshRecoveryState() {
        let appKeySalt = appKeyWrapSalt
        let hasRecovery = envelope?.wraps.contains { $0.isPassphraseWrap && $0.salt != appKeySalt } ?? false
        if hasRecovery != hasRecoveryPassphrase { hasRecoveryPassphrase = hasRecovery }
    }

    #if DEBUG
    /// In-memory model for screenshots/previews; never touches disk or Keychain.
    /// Debug-only: the shipping binary carries no sample data and no way to
    /// reach a fake vault.
    enum DemoState { case populated, empty, locked, fresh }
    init(demo: DemoState, dependencies: AppDependencies = .demo()) {
        self.dependencies = dependencies
        store = Self.makeStore(dependencies)
        isDemo = true
        isOpening = false
        requireBiometrics = true
        switch demo {
        case .populated:
            vaultExists = true; isLocked = false
            var demo = AppModel.sampleAccounts
            Handles.assign(&demo)
            vaultAccounts = demo
        case .empty:
            vaultExists = true; isLocked = false; vaultAccounts = []
        case .locked:
            vaultExists = true; isLocked = true
        case .fresh:
            vaultExists = false; isLocked = true
        }
        // Property observers don't fire during init, so derive and start the clock by hand.
        deriveAccountLists()
        ticker.setEnabled(!isLocked)
    }

    nonisolated static var sampleAccounts: [Account] {
        func s(_ str: String) -> Data { Data(str.utf8) }
        return [
            Account(id: "1", type: .totp, issuer: "GitHub", account: "ibrahem", secret: s("12345678901234567890"), algorithm: "SHA1", digits: 6, period: 30, pinned: true),
            Account(id: "2", type: .totp, issuer: "Cloudflare", account: "ibra@ibrahemid.com", secret: s("abcdefghij1234567890"), algorithm: "SHA1", digits: 6, period: 30, pinned: true),
            Account(id: "3", type: .totp, issuer: "Google", account: "you@gmail.com", secret: s("zyxwvutsrqponmlkjihg"), algorithm: "SHA1", digits: 6, period: 30),
            Account(id: "4", type: .steam, issuer: "Steam", account: "ibrahem", secret: s("steamsecret12345"), algorithm: "SHA1", digits: 5, period: 30),
            Account(id: "5", type: .totp, issuer: "AWS", account: "root", secret: s("awssecretkey00000000"), algorithm: "SHA256", digits: 6, period: 30),
            Account(id: "6", type: .hotp, issuer: "Bank", account: "•••• 4291", secret: s("banksecret0000000000"), algorithm: "SHA1", digits: 6, counter: 12),
        ]
    }
    #endif
}
