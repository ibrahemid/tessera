import SwiftUI
import TesseraCore

#if DEBUG
extension Screenshots {
    static var securityShots: [Shot] {
        let root = { AnyView(RootView()) }
        let report = UserMessage.keyChangeLine(UserMessage.keyChangeFinished,
                                               report: UserMessage.removedWrapsNotice([.secureEnclave, .unknown("")]))
        let leftovers = UserMessage.resetLeftovers(ResetLeftovers(keptCopies: [.rollback], deletedCopies: [.backup],
                                                                  keptKeys: 1)) ?? ""
        let wrongPassphrase = UserMessage.text(for: VaultError.wrongPassphrase, context: .unlock)
        return [
            Shot(screen: "security", variant: "pendingfinish", setUp: { m in
                m.isRotationPending = true
                addRecoveryPassphrase(m)
            }) { AnyView(SettingsView(tab: .security)) },
            Shot(screen: "security", variant: "pendingpassphrase", setUp: { $0.isRotationPending = true }) {
                AnyView(SettingsView(tab: .security))
            },
            Shot(screen: "security", variant: "report", setUp: addRecoveryPassphrase) {
                AnyView(SettingsView(tab: .security, feedback: [.passphrase: .info(report)]))
            },
            Shot(screen: "touchidrecovery", variant: "sheet") {
                AnyView(RecoveryPassphraseView(purpose: .touchID, passphrase: "", confirm: ""))
            },
            Shot(screen: "touchidrecovery", variant: "confirm") {
                AnyView(RecoveryPassphraseView(purpose: .touchID, passphrase: "", confirm: "", confirmingWithout: true))
            },
            Shot(screen: "touchidrecovery", variant: "turningon") {
                AnyView(RecoveryPassphraseView(purpose: .touchID, passphrase: "", confirm: "", saving: true,
                                               confirmingWithout: true))
            },
            Shot(screen: "finishkeychange", variant: "sheet") { AnyView(FinishKeyChangeView(passphrase: "")) },
            Shot(screen: "finishkeychange", variant: "error") {
                AnyView(FinishKeyChangeView(passphrase: "recovery-passphrase", error: wrongPassphrase))
            },
            Shot(screen: "damaged", variant: "copies", size: mainSize, chrome: .window, state: .locked,
                 setUp: { $0.damagedVault = damagedInfo(copies: true) }, view: root),
            Shot(screen: "damaged", variant: "nocopies", size: mainSize, chrome: .window, state: .locked,
                 setUp: { $0.damagedVault = damagedInfo(copies: false) }, view: root),
            Shot(screen: "newervault", variant: "window", size: mainSize, chrome: .window, state: .locked,
                 setUp: { m in
                     m.newerFormatVault = damagedInfo(copies: false).vault
                     m.damagedVault = damagedInfo(copies: true)
                 }, view: root),
            Shot(screen: "settings", variant: "vault-newer", state: .locked,
                 setUp: { $0.newerFormatVault = damagedInfo(copies: false).vault }) { AnyView(SettingsView(tab: .vault)) },
            Shot(screen: "reset", variant: "copies", size: mainSize, chrome: .window, state: .locked,
                 setUp: { m in
                     m.needsReset = true
                     m.damagedVault = damagedInfo(copies: true)
                 }, view: root),
            Shot(screen: "reset", variant: "leftovers", size: mainSize, chrome: .window, state: .locked,
                 setUp: { m in
                     m.needsReset = true
                     m.damagedVault = damagedInfo(copies: false)
                     m.errorMessage = leftovers
                 }, view: root),
            Shot(screen: "notice", variant: "resetleftovers", size: mainSize, chrome: .window,
                 setUp: { $0.present(.failure(leftovers)) }, view: root),
            Shot(screen: "recovery", variant: "error", size: mainSize, chrome: .window, state: .locked,
                 setUp: { m in
                     m.needsRecovery = true
                     m.errorMessage = UserMessage.notAVault
                 }, view: root),
            Shot(screen: "settings", variant: "vault-external",
                 environment: [VaultStore.environmentKey: damagedInfo(copies: false).vault.path]) {
                AnyView(SettingsView(tab: .vault))
            },
        ]
    }

    /// A display path only: shots never read it.
    private static func damagedInfo(copies: Bool) -> DamagedVaultInfo {
        let vault = RealHome.url().appendingPathComponent("Documents/Tessera/vault.json")
        return DamagedVaultInfo(vault: vault, backup: copies ? VaultSidecar.backupURL(for: vault) : nil,
                                rollback: copies ? vault.appendingPathExtension("rollback") : nil)
    }

    private static func addRecoveryPassphrase(_ m: AppModel) {
        guard var envelope = try? Envelope.createUnwrapped(accounts: []).0 else { return }
        envelope.wraps.append(VaultWrap(type: "passphrase", kdf: "argon2id", params: nil,
                                        salt: Data(count: 16).base64EncodedString(), se_key: nil,
                                        nonce: "", ct: ""))
        m.envelope = envelope
    }
}
#endif
