import Foundation
import TesseraCore

extension UserMessage {
    static let importStopped = "Import stopped. Nothing was added."

    /// Names an account by issuer and account name, as `GitHub (name@example.com)`,
    /// or by whichever of the two it has. Nil when it has neither.
    static func accountLabel(_ account: Account) -> String? {
        let issuer = account.issuer.trimmingCharacters(in: .whitespaces)
        let name = account.account.trimmingCharacters(in: .whitespaces)
        switch (issuer.isEmpty, name.isEmpty) {
        case (false, false): return "\(issuer) (\(name))"
        case (false, true): return issuer
        case (true, false): return name
        case (true, true): return nil
        }
    }

    static func added(_ account: Account) -> String {
        "Added \(accountLabel(account) ?? "1 account")"
    }

    static func alreadyInVault(named label: String) -> String { "\(label) is already in your vault" }

    static func alreadyInVault(_ account: Account) -> String {
        accountLabel(account).map { alreadyInVault(named: $0) } ?? text(for: AccountEntryError.duplicate, context: .add)
    }

    /// An import that would bring in more accounts than one import may hold. It
    /// adds none of them.
    static var tooManyAccounts: String {
        "More than \(Account.maxPerInput.formatted()) accounts in one import. Import them in smaller parts."
    }

    /// A recognized export that can’t be imported.
    static func importReason(for error: Importers.ImporterError) -> String {
        switch error {
        case .encrypted(let source, _): encryptedExport(source)
        case .malformed(let kind, _): malformedExport(kind)
        }
    }

    /// One item of an import that didn’t come in. The report row names its
    /// source, so the reason doesn’t repeat it.
    static func importReason(for kind: InputDetect.ItemError.Kind) -> String {
        switch kind {
        case .noInput: "Nothing to import."
        case .tooLarge: "Over the \(Importers.maxInputBytes >> 20) MiB size limit. Split it and import each part."
        case .encryptedExport(let source): encryptedExport(source)
        case .malformedExport(let kind): malformedExport(kind)
        case .unrecognizedExport: "Not an export from an app Tessera imports from."
        case .invalidMigrationLink: invalidMigrationLink
        case .invalidLink(let cause): importReason(for: cause)
        case .unrecognizedInput: "Not a setup link, an app export or a setup key."
        case .tooManyAccounts: tooManyAccounts
        }
    }

    private static let invalidLink = "This setup link isn’t valid. Copy or scan it again."
    private static let invalidMigrationLink = "This Google Authenticator export link isn’t valid. Copy or scan it again."

    private static func importReason(for cause: InputDetect.ItemError.LinkCause) -> String {
        switch cause {
        case .malformed: invalidLink
        case .missingSetupKey: "This setup link has no setup key."
        case .invalidSetupKey: "The setup key in this setup link isn’t valid."
        case .unsupportedType: unsupportedLinkValue("type")
        case .unsupportedAlgorithm: unsupportedLinkValue("algorithm")
        case .unsupportedDigits: unsupportedLinkValue("digits")
        case .unsupportedPeriod: unsupportedLinkValue("period")
        case .unsupportedCounter: unsupportedLinkValue("counter")
        case .missingCounter: "This setup link has no counter value."
        case .issuerMismatch: "This setup link names two different issuers."
        }
    }

    private static func unsupportedLinkValue(_ parameter: String) -> String {
        "This setup link has a \(parameter) value Tessera doesn’t support."
    }

    /// An account, setup link or code value the core refused.
    static func text(for error: AccountError) -> String {
        switch error.kind {
        case .unknownType: unknownTypeLeftOut
        case .emptyID: "This account has no ID."
        case .missingSecret: "The setup key is missing."
        case .invalidSecret: "The setup key isn’t valid."
        case .unsupportedAlgorithm: "Tessera supports only the SHA1, SHA256 and SHA512 algorithms."
        case .unsupportedDigits: "Tessera doesn’t support this number of digits."
        case .unsupportedPeriod: "The period must be at least 1 second."
        case .unsupportedCounter: "Tessera doesn’t support this counter value."
        case .missingCounter: "A counter-based (HOTP) account needs a counter value."
        case .issuerMismatch: "The setup link names two different issuers."
        case .invalidHandle: "The alias isn’t valid."
        case .duplicateHandle: "Two accounts have the same alias."
        case .negativeDeletedAt: "This account has a deletion time Tessera can’t read."
        case .negativeOrder: "This account has a list position Tessera can’t read."
        case .unsupportedType: "Tessera doesn’t support this code type."
        case .invalidLink: invalidLink
        case .invalidMigrationLink: invalidMigrationLink
        }
    }

    private static func encryptedExport(_ source: Importers.EncryptedSource) -> String {
        switch source {
        case .aegis:
            "This Aegis export is encrypted. In Aegis, choose Settings > Import/Export > Export with encryption turned off, then import that file."
        case .twoFAS:
            "This 2FAS export is encrypted. In 2FAS, turn off the backup password and export again, then import that file."
        case .enteAuth:
            "This Ente Auth export is encrypted. In Ente Auth, choose Export > Plain text, then import that file."
        case .bitwarden:
            "This Bitwarden export is password protected. In Bitwarden, export again with File format set to .json, then import that file."
        case .protonAuthenticator:
            "This Proton Authenticator export is encrypted. In Proton Authenticator, export again without a password, then import that file."
        case .stratum:
            "This Stratum backup is encrypted. In Stratum, choose Settings > Backup > Export unencrypted, then import that file."
        }
    }

    private static func malformedExport(_ kind: Importers.MalformedKind) -> String {
        switch kind {
        case .tooLarge:
            "This export is over the \(Importers.maxInputBytes >> 20) MiB size limit. Export fewer items, then import that file."
        case .archive: "This archive isn’t a 1Password export Tessera can read. Export again from 1Password as a .1pux file."
        case .noEntries: "No accounts with a 2FA code in this export."
        case .invalidJSON: "This export is damaged or incomplete. Export it again."
        case .invalidCSV: "This CSV export is damaged. Export it again."
        case .invalidNumber: badEntry("An entry in this export has a number Tessera can’t read.")
        case .missingSecret: badEntry("An entry in this export has no setup key.")
        case .invalidSecret: badEntry("An entry in this export has a setup key that isn’t valid.")
        case .unsupportedType: badEntry("An entry in this export uses a code type Tessera doesn’t support.")
        case .unsupportedAlgorithm: badEntry("An entry in this export uses a hash algorithm Tessera doesn’t support.")
        case .invalidLink: badEntry("An entry in this export has a setup link that isn’t valid.")
        case .invalidEntry: badEntry("An entry in this export isn’t valid.")
        case .tooManyAccounts: tooManyAccounts
        }
    }

    private static func badEntry(_ what: String) -> String {
        what + " Fix or remove it in the app it came from, then export again."
    }
}

extension ImportSummary {
    var addedText: String? {
        let skipped = Self.count(duplicates, "duplicate")
        guard added > 0 else {
            guard duplicates > 0 else { return nil }
            if duplicates == 1, let duplicateName { return UserMessage.alreadyInVault(named: duplicateName) }
            return "Skipped \(skipped)"
        }
        let addedPart = added == 1 ? addedName.map { "Added \($0)" } ?? "Added 1 account"
                                   : "Added \(Self.count(added, "account"))"
        return duplicates > 0 ? "\(addedPart) and skipped \(skipped)" : addedPart
    }

    var problemText: String? {
        var parts: [String] = []
        if noQRCount > 0 { parts.append("\(Self.count(noQRCount, "image")) had no QR code") }
        if itemFailCount > 0 { parts.append("\(Self.count(itemFailCount, "item")) couldn’t be imported") }
        return parts.isEmpty ? nil : parts.joined(separator: " and ")
    }

    var listNote: String? {
        problems.unlisted > 0 ? "Showing the first \(InputDetect.maxItemErrors)." : nil
    }

    var line: String {
        let parts = [addedText, problemText].compactMap { $0 }
        switch parts.count {
        case 0: return "No accounts added"
        case 1: return parts[0]
        default: return parts.map { "\($0)." }.joined(separator: " ")
        }
    }

    private static func count(_ n: Int, _ noun: String) -> String { "\(n) \(noun)\(n == 1 ? "" : "s")" }
}
