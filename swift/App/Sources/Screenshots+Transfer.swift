import SwiftUI
import LocalAuthentication
import TesseraCore

#if DEBUG
extension Screenshots {
    static var transferShots: [Shot] {
        let documents = URL(fileURLWithPath: "/Users/demo/Documents")
        let batchID: Int32 = 0x5e55
        let unsupported = accounts.filter { $0.type == .steam || $0.period != 30 }
        return [
            Shot(screen: "export", variant: "selected") { AnyView(ExportAccountsView(selectedIDs: ["1", "3", "7"])) },
            Shot(screen: "export", variant: "google") { AnyView(ExportAccountsView(format: .googleMigration)) },
            Shot(screen: "export", variant: "file-result") {
                AnyView(ExportAccountsView(format: .proton,
                                           finished: exportOutcome(.proton, in: documents, batchID: batchID)))
            },
            Shot(screen: "export", variant: "images-result") {
                AnyView(ExportAccountsView(format: .googleMigration,
                                           finished: exportOutcome(.googleMigration, in: documents, batchID: batchID)))
            },
            Shot(screen: "export", variant: "nothing") {
                AnyView(ExportAccountsView(format: .googleMigration,
                                           finished: ExportOutcome(written: [], exported: 0,
                                                                   skipped: exportSkips(.googleMigration, unsupported))))
            },
            Shot(screen: "export", variant: "error") {
                AnyView(ExportAccountsView(format: .aegis, error: UserMessage.text(
                    for: ExportError.write(documents.appendingPathComponent("aegis-export.json"), errno: EACCES))))
            },

            Shot(screen: "transfer", variant: "first") {
                AnyView(TransferQRView(accounts: transferAccounts, batchID: batchID, showing: 0))
            },
            Shot(screen: "transfer", variant: "last") {
                AnyView(TransferQRView(accounts: transferAccounts, batchID: batchID, showing: .max))
            },
            Shot(screen: "transfer", variant: "unsupported") {
                AnyView(TransferQRView(accounts: unsupported, batchID: batchID, showing: 0))
            },
            Shot(screen: "transfer", variant: "empty") {
                AnyView(TransferQRView(accounts: [], batchID: batchID, showing: 0))
            },
            Shot(screen: "transfer", variant: "checking") {
                AnyView(TransferQRView(accounts: transferAccounts, batchID: batchID, showing: 0, gate: .checking))
            },
            Shot(screen: "transfer", variant: "failed") {
                AnyView(TransferQRView(accounts: transferAccounts, batchID: batchID, showing: 0, gate: .failed(
                    UserMessage.text(for: LAError(.authenticationFailed), context: .export))))
            },

            Shot(screen: "merge", variant: "start") { AnyView(MergeVaultView()) },
            Shot(screen: "merge", variant: "file") {
                AnyView(MergeVaultView(fileName: "work-vault.json", version: 2))
            },
            Shot(screen: "merge", variant: "version1") {
                AnyView(MergeVaultView(fileName: "laptop-vault.json", version: 1, direction: .both))
            },
            Shot(screen: "merge", variant: "passphrase") {
                AnyView(MergeVaultView(fileName: "laptop-vault.json", version: 2, needsPassphrase: true,
                                       passphrase: "correct-horse"))
            },
            Shot(screen: "merge", variant: "passphrase-shown") {
                AnyView(MergeVaultView(fileName: "laptop-vault.json", version: 2, needsPassphrase: true,
                                       passphrase: "correct-horse", showsPassphrase: true))
            },
            Shot(screen: "merge", variant: "wrong-passphrase") {
                AnyView(MergeVaultView(fileName: "laptop-vault.json", version: 2, needsPassphrase: true,
                                       passphrase: "wrong-horse",
                                       error: UserMessage.text(for: MergeError.wrongPassphrase)))
            },
            Shot(screen: "merge", variant: "report") {
                AnyView(MergeVaultView(fileName: "laptop-vault.json", version: 2, direction: .both,
                                       report: MergeReport(here: MergeSideReport(added: 3, updated: 1, unchanged: 5),
                                                           there: MergeSideReport(added: 2, unchanged: 7, duplicate: 1))))
            },
            Shot(screen: "merge", variant: "partial") {
                AnyView(MergeVaultView(fileName: "laptop-vault.json", version: 2, direction: .both,
                                       error: UserMessage.text(for: MergeError.sourceChanged),
                                       report: MergeReport(here: MergeSideReport(added: 3, trashed: 1, unchanged: 5))))
            },
            Shot(screen: "merge", variant: "nothing") {
                AnyView(MergeVaultView(fileName: "empty-vault.json", version: 2,
                                       report: MergeReport(here: MergeSideReport())))
            },
        ]
    }

    static var transferAccounts: [Account] {
        let extra = ["Dropbox", "Figma", "Linear", "Notion", "Slack", "Stripe", "Vercel", "Fastmail"]
            .enumerated().map { i, issuer in
                Account(id: "t\(i)", type: .totp, issuer: issuer, account: "ibrahem",
                        secret: Data("transfersecret\(i)00000".utf8))
            }
        var list = accounts + extra
        Handles.assign(&list)
        return list
    }

    static func exportSkips(_ format: ExportFormat, _ list: [Account]) -> [ExportSkip] {
        (try? ExportJob(format: format, accounts: list, batchID: 1))?.skipped ?? []
    }

    static func exportOutcome(_ format: ExportFormat, in folder: URL, batchID: Int32) -> ExportOutcome? {
        guard let job = try? ExportJob(format: format, accounts: accounts, batchID: batchID) else { return nil }
        return ExportOutcome(written: job.names.map { folder.appendingPathComponent($0) },
                             exported: job.exported, skipped: job.skipped)
    }
}
#endif
