import Foundation
import TesseraCore

struct AccountChangesBlocked: Error, Equatable {}

enum UnknownTypeGuard {
    static func blocksChanges(_ accounts: [Account]) -> Bool { accounts.contains { !RowCode($0).hasCode } }
}

extension VaultPersisting {
    var blocksAccountChanges: Bool { UnknownTypeGuard.blocksChanges(vaultAccounts) }

    func checkAccountChange() throws {
        if blocksAccountChanges { throw AccountChangesBlocked() }
    }

    func admitsAccountChange() -> Bool {
        guard blocksAccountChanges else { return true }
        present(.failure(UserMessage.unknownTypeBlocksChanges), source: .action)
        return false
    }
}
