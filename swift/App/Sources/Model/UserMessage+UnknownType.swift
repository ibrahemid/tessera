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
        guard case AccountError.invalid(let raw)? = error as? AccountError else { return false }
        return isInvalidTypeMessage(raw)
    }

    static func isInvalidTypeMessage(_ raw: String) -> Bool {
        let prefix = "account \""
        guard raw.hasPrefix(prefix) else { return false }
        var i = raw.index(raw.startIndex, offsetBy: prefix.count)
        while i < raw.endIndex {
            let c = raw[i]
            if c == "\\" {
                i = raw.index(after: i)
                guard i < raw.endIndex else { return false }
            } else if c == "\"" {
                return raw[raw.index(after: i)...].hasPrefix(": invalid type \"")
            }
            i = raw.index(after: i)
        }
        return false
    }
}
