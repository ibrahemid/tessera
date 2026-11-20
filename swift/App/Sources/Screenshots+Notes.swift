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
            Shot(screen: "unknown", variant: "edit") {
                AnyView(EditAccountView(account: unknown, draft: ParameterDraft(unknown)))
            },
        ]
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
