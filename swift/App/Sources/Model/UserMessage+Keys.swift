import Foundation
import Security
import TesseraCore

extension UserMessage {
    static let changeRecoveryPassphraseReason = "change the recovery passphrase"
    static let turnOnTouchIDReason = "turn on Touch ID for Tessera"
    static let turnOffTouchIDReason = "turn off Touch ID for Tessera"
    static let recoveryPassphraseUnchanged = "The recovery passphrase is unchanged."

    private static let keyEntryDamaged = "This vault’s key for this Mac is damaged. Open the vault with its recovery passphrase."
    private static let keyMissing = "This Mac’s key for the vault isn’t in the Keychain. Open the vault with its recovery passphrase."

    static func text(for e: SEKeyError) -> String {
        switch e {
        case .notAvailable: return "This Mac has no Secure Enclave, so Touch ID can’t protect the vault."
        case .noWrap: return "This vault has no key for this Mac. Open it with its recovery passphrase."
        case .keyItemMissing: return keyMissing
        case .readBackMismatch: return "The Keychain returned a different key than Tessera saved, so nothing changed. Try again."
        case .verifyFailed: return "The new key didn’t open the vault, so Tessera kept the old one. Try again."
        case .deriveFailed: return "The Secure Enclave couldn’t unlock the vault key. Try again."
        case .malformedWrap: return keyEntryDamaged
        }
    }

    static func text(for e: KeyItemError) -> String {
        switch e {
        case .missingEntitlement: return "This copy of Tessera can’t use the Keychain. Reinstall Tessera from the App Store."
        case .notFound: return keyMissing
        case .duplicate: return "The Keychain already holds a key with this name, so nothing changed. Try again."
        case .interactionNotAllowed: return "The Keychain is locked. Unlock your Mac, then try again."
        case .unexpected(let status, _):
            return "The Keychain reported error \(status). Lock and unlock your Mac, then try again."
        }
    }

    static func text(for e: MigrationError) -> String {
        switch e {
        case .legacyWrapChanged:
            return "The vault changed while Tessera was updating its key. Tessera tries again the next time the vault opens."
        case .wrapsChanged:
            return "Another app changed how the vault opens while Tessera was updating its key, so nothing changed. Try again."
        case .verificationFailed:
            return "Tessera couldn’t confirm the updated vault, so it kept the previous version. Try again."
        case .restoreFailed:
            return "Tessera couldn’t put back the previous vault after a failed key update. Open the vault with its recovery passphrase or restore from a backup."
        case .changedByAnotherApp:
            return "Another app changed the vault while Tessera was updating its key. Tessera kept that version. Try again."
        }
    }

    static func text(for e: MigrationRollbackError) -> String {
        switch e {
        case .io:
            return "Tessera couldn’t save a safety copy of the vault, so nothing changed. Check that the disk has free space, then try again."
        }
    }

    static func text(for e: EnvelopeError) -> String {
        switch e {
        case .noWraps: return "This vault has no way to open it. Restore from a backup."
        case .tooManyWraps: return "This vault already has 16 ways to open it, the most it can hold, so Tessera can’t add another."
        case .appOnlyVault: return "This vault has no passphrase. It opens only with this Mac’s key."
        case .invalidSecureEnclaveWrap: return keyEntryDamaged
        case .backupNeedsPassphrase: return "Only a vault with a recovery passphrase can be backed up. Set one in Settings, then try again."
        }
    }

    /// One notice for the unlock methods a key change removed, nil when none were.
    static func removedWrapsNotice(_ removed: [RemovedWrap]) -> String? {
        var names: [String] = []
        if removed.contains(.secureEnclave) { names.append("another Mac’s key") }
        if removed.contains(.passphrase) { names.append("a second passphrase") }
        if removed.contains(where: { if case .unknown = $0 { return true } else { return false } }) {
            names.append("a method from a newer Tessera")
        }
        guard !names.isEmpty else { return nil }
        let list = names.count == 1 ? names[0] : names.dropLast().joined(separator: ", ") + " and " + names[names.count - 1]
        return "The new key no longer opens with \(list). Add \(names.count == 1 ? "it" : "them") again where \(names.count == 1 ? "it was" : "they were") set up."
    }

    static func isKeychainCancel(_ error: any Error) -> Bool {
        if case KeyItemError.unexpected(let status, _) = error, status == errSecUserCanceled { return true }
        return false
    }
}
