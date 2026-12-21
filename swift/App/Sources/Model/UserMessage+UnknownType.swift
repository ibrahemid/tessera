import Foundation
import TesseraCore

extension UserMessage {
    static let unknownTypeBlocksChanges =
        "This vault has an account type this version of Tessera doesn’t support. Update Tessera to make changes."
    static let unknownTypeBlocksBackupExport =
        "This vault has an account type this version of Tessera doesn’t support. Update Tessera to export a backup."
    static let unknownTypeHasNoCode = "This version of Tessera can’t make codes for this account. Update Tessera to see them."
    static let unknownTypeLeftOut = "This version of Tessera doesn’t support its type."
    static let unknownTypeInOtherVault =
        "The other vault has an account type this version of Tessera doesn’t support. Update Tessera to merge into it."

    static func unknownTypeText(for error: Error) -> String? {
        if error is AccountChangesBlocked { return unknownTypeBlocksChanges }
        if error is OTP.UnknownTypeError { return unknownTypeHasNoCode }
        if isInvalidTypeError(error) { return unknownTypeBlocksChanges }
        return nil
    }

    static func isInvalidTypeError(_ error: Error) -> Bool {
        (error as? AccountError)?.kind == .unknownType
    }
}
