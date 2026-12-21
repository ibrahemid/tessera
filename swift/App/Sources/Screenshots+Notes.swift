import SwiftUI
import TesseraCore

#if DEBUG
extension Screenshots {
    static var notesShots: [Shot] {
        let noted = withNote(accounts[0])
        let unknown = unknownAccount
        return [
            Shot(screen: "notes", variant: "edit") { AnyView(EditAccountView(account: noted)) },
            Shot(screen: "notes", variant: "editempty") { AnyView(EditAccountView(account: accounts[2])) },
            Shot(screen: "notes", variant: "rows", size: mainSize, chrome: .window,
                 setUp: addNotes, view: vault(VaultPreset(selected: ["3"]))),
            Shot(screen: "notes", variant: "rowscompact", size: compactSize, chrome: .window, compact: true,
                 setUp: addNotes, view: vault(VaultPreset(selected: ["3"]))),
            Shot(screen: "notes", variant: "rowsnarrow", size: narrowSize, chrome: .window, compact: true,
                 setUp: addNotes, view: vault(VaultPreset(selected: ["3"]))),

            Shot(screen: "unknown", variant: "row", size: mainSize, chrome: .window,
                 setUp: addUnknown, view: vault(VaultPreset())),
            Shot(screen: "unknown", variant: "selected", size: mainSize, chrome: .window,
                 setUp: addUnknown, view: vault(VaultPreset(selected: [unknown.id]))),
            Shot(screen: "unknown", variant: "narrow", size: narrowSize, chrome: .window, compact: true,
                 setUp: addUnknown, view: vault(VaultPreset(selected: [unknown.id]))),
            Shot(screen: "unknown", variant: "hidden", size: mainSize, chrome: .window,
                 setUp: addUnknown, view: vault(VaultPreset(hideCodes: true))),
            Shot(screen: "unknown", variant: "quick", setUp: addUnknown) {
                let clock = QuickAccessClock()
                clock.freeze(at: frozenNow)
                return AnyView(QuickAccessView(clock: clock, cursor: unknown.id, hideCodes: false))
            },
            Shot(screen: "unknown", variant: "edit", setUp: addUnknown) {
                AnyView(EditAccountView(account: unknown, draft: ParameterDraft(unknown)))
            },
            Shot(screen: "unknown", variant: "editother", setUp: addUnknown) {
                AnyView(EditAccountView(account: accounts[0]))
            },
            Shot(screen: "unknown", variant: "export", setUp: addUnknown) {
                AnyView(ExportAccountsView(format: .aegis, finished: unknownExport(accounts + [unknown])))
            },
            Shot(screen: "unknown", variant: "exportonly", setUp: addUnknown) {
                AnyView(ExportAccountsView(format: .aegis, finished: unknownExport([unknown])))
            },
            Shot(screen: "unknown", variant: "transfer", setUp: addUnknown) {
                AnyView(TransferQRView(accounts: accounts + [unknown], batchID: 0x5e55, showing: 0))
            },
            Shot(screen: "unknown", variant: "transferonly", setUp: addUnknown) {
                AnyView(TransferQRView(accounts: [unknown], batchID: 0x5e55, showing: 0))
            },
            Shot(screen: "unknown", variant: "qr", setUp: addUnknown) {
                AnyView(QRExportView(account: unknown, copiedSecret: false))
            },
            Shot(screen: "unknown", variant: "backupexport", setUp: addUnknown) { AnyView(ExportBackupView()) },
            Shot(screen: "unknown", variant: "links", setUp: addUnknown) {
                AnyView(SettingsView(tab: .backup, feedback: [.links: .info("Exported 7 links to tessera-accounts.txt")],
                                     linksLeftOut: [ExportSkip.unknownType(unknown)]))
            },
        ]
    }

    private static func unknownExport(_ list: [Account]) -> ExportOutcome? {
        guard let job = try? ExportJob(format: .aegis, accounts: list, batchID: 1) else { return nil }
        let folder = URL(fileURLWithPath: "/Users/demo/Documents")
        return ExportOutcome(written: job.names.map { folder.appendingPathComponent($0) },
                             exported: job.exported, skipped: job.skipped)
    }

    private static var unknownAccount: Account {
        var account = Account(id: "8", type: .unrecognized("push"), issuer: "Okta", account: "you@example.com",
                              secret: Data("oktasecret0000000000".utf8))
        account.handle = "okta"
        return account
    }

    private static func withNote(_ account: Account) -> Account {
        var a = account
        a.note = "Recovery codes are in the safe.\nBackup phone ends in 42."
        return a
    }

    private static func addNotes(_ model: AppModel) {
        let notes = ["1": "Recovery codes are in the safe.\nBackup phone ends in 42.",
                     "3": "Personal account", "7": "Branch: Main Street", "6": "Card reader in the desk drawer"]
        for i in model.vaultAccounts.indices {
            if let n = notes[model.vaultAccounts[i].id] { model.vaultAccounts[i].note = n }
        }
    }

    private static func addUnknown(_ model: AppModel) {
        var list = model.vaultAccounts
        list.insert(unknownAccount, at: 2)
        model.vaultAccounts = list
    }
}
#endif
