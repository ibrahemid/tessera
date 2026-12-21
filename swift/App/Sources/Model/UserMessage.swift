import Foundation
import CoreGraphics
import LocalAuthentication
import ScreenCaptureKit
import TesseraCore

enum AccountEntryError: Error {
    case invalidSetupKey
    case duplicate
}

enum UserMessage {
    enum Context { case unlock, restore, add, scan, settings, save, export }

    static let screenRecordingDenied = "Tessera needs Screen Recording permission to scan."
    static let screenRecordingSettingsURL =
        URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!

    static func text(for error: Error, context: Context, url: URL? = nil) -> String {
        if isScreenRecordingDenied(error) { return screenRecordingDenied }
        if let e = error as? AccountEntryError { return text(for: e) }
        if let e = error as? VaultError { return text(for: e, context: context) }
        if case VaultWriteError.tooLarge(let target, _, _) = error, context == .export {
            return backupExportTooLarge(target.lastPathComponent)
        }
        if context == .export, let line = exportFailure(error, url: url) { return line }
        if let e = error as? VaultWriteError { return text(for: e) }
        if let e = error as? VaultLockError { return text(for: e) }
        if let t = unknownTypeText(for: error) { return t }
        if let e = error as? TrashError { return text(for: e) }
        if let e = error as? AccountError { return text(for: e) }
        if let e = error as? Importers.ImporterError { return importReason(for: e) }
        if let e = error as? InputLimitError { return text(for: e) }
        if error is XChaCha.CryptoError || error is DecodingError { return damagedFile(context) }
        if let e = error as? VaultEditError { return text(for: e) }
        if let e = error as? AppKey.AppKeyError { return text(for: e) }
        if let e = error as? SEKeyError { return text(for: e) }
        if let e = error as? KeyItemError { return text(for: e) }
        if let e = error as? MigrationError { return text(for: e) }
        if let e = error as? MigrationRollbackError { return text(for: e) }
        if let e = error as? EnvelopeError { return text(for: e) }
        if let e = error as? QRCapture.CaptureError { return text(for: e) }
        if let e = error as? AutoBackupError { return text(for: e) }
        if let e = error as? ExportError { return text(for: e) }
        if let e = error as? MergeError { return text(for: e) }
        if let e = error as? LAError, let t = text(for: e.code) { return t }
        if let c = error as? CocoaError, fileWriteCodes.contains(c.code),
           let target = url ?? c.url ?? c.filePath.map({ URL(fileURLWithPath: $0) }) {
            return saveFailure(c, fileName: target.lastPathComponent)
        }
        return context == .export ? exportFailure(.other, fileName: url?.lastPathComponent) : error.localizedDescription
    }

    enum ExportFailure: Equatable { case diskFull, noPermission, readOnly, other }

    /// An export's write failure in Tessera's words, nil for an error with its own sentence.
    static func exportFailure(_ error: Error, url: URL?) -> String? {
        let failure: (ExportFailure, URL?)
        switch error {
        case VaultWriteError.io(_, let target, let code):
            failure = (exportFailure(code: code), target)
        case VaultWriteError.lock(.io(let target, let code)), VaultLockError.io(let target, let code):
            failure = (exportFailure(code: code), target)
        case let c as CocoaError where fileWriteCodes.contains(c.code):
            failure = (exportFailure(c.code), c.url ?? c.filePath.map { URL(fileURLWithPath: $0) })
        case let p as POSIXError:
            failure = (exportFailure(code: p.code.rawValue), nil)
        default:
            return nil
        }
        return exportFailure(failure.0, fileName: (url ?? failure.1)?.lastPathComponent)
    }

    static func exportFailure(_ failure: ExportFailure, fileName: String?) -> String {
        let target = fileName.map { "Couldn’t save to \($0)" } ?? "Couldn’t save the file"
        switch failure {
        case .diskFull: return target + ": the disk is full. Free some space or choose another folder."
        case .noPermission: return target + ": Tessera can’t write to that folder. Choose another folder."
        case .readOnly: return target + ": that disk is read-only. Choose another folder."
        case .other: return target + ". Choose another folder."
        }
    }

    private static func exportFailure(code: Int32) -> ExportFailure {
        switch code {
        case ENOSPC, EDQUOT: return .diskFull
        case EACCES, EPERM: return .noPermission
        case EROFS: return .readOnly
        default: return .other
        }
    }

    private static func exportFailure(_ code: CocoaError.Code) -> ExportFailure {
        switch code {
        case .fileWriteOutOfSpace: return .diskFull
        case .fileWriteNoPermission: return .noPermission
        case .fileWriteVolumeReadOnly: return .readOnly
        default: return .other
        }
    }

    /// The file name, then only the reason: the system's full description
    /// already says the file couldn't be saved.
    private static func saveFailure(_ error: CocoaError, fileName: String) -> String {
        let ns = error as NSError
        let reason = ns.localizedFailureReason.map(sentence)
            ?? (ns.userInfo[NSUnderlyingErrorKey] as? NSError).flatMap(posixReason)
        guard let reason, !reason.isEmpty else { return "Couldn’t save to \(fileName)." }
        return "Couldn’t save to \(fileName): \(reason)"
    }

    private static func posixReason(_ error: NSError) -> String? {
        guard error.domain == NSPOSIXErrorDomain, let text = strerror(Int32(error.code)) else { return nil }
        return sentence(String(cString: text))
    }

    static func textUnlessCancelled(for error: Error, context: Context, url: URL? = nil) -> String? {
        isUserCancel(error) ? nil : text(for: error, context: context, url: url)
    }

    static func isUserCancel(_ error: Error) -> Bool {
        if case AppKey.AppKeyError.keychain(let s) = error, s == errSecUserCanceled { return true }
        if isKeychainCancel(error) { return true }
        if let la = error as? LAError, [.userCancel, .systemCancel, .appCancel].contains(la.code) { return true }
        let ns = error as NSError
        if ns.domain == LAErrorDomain, [-2, -4, -9].contains(ns.code) { return true }
        return ns.code == Int(errSecUserCanceled)
    }

    static func isScreenRecordingDenied(_ error: Error) -> Bool {
        let ns = error as NSError
        guard ns.domain == SCStreamErrorDomain else { return false }
        return ns.code == SCStreamError.Code.userDeclined.rawValue || !CGPreflightScreenCaptureAccess()
    }

    private static let fileWriteCodes: Set<CocoaError.Code> = [
        .fileWriteUnknown, .fileWriteNoPermission, .fileWriteInvalidFileName, .fileWriteFileExists,
        .fileWriteInapplicableStringEncoding, .fileWriteUnsupportedScheme, .fileWriteOutOfSpace,
        .fileWriteVolumeReadOnly,
    ]

    private static let invalidSetupKey = "That setup key isn’t valid. It uses letters A to Z and digits 2 to 7."

    private static func text(for e: AccountEntryError) -> String {
        switch e {
        case .invalidSetupKey: return invalidSetupKey
        case .duplicate: return "This account is already in your vault."
        }
    }

    private static func text(for e: VaultError, context: Context) -> String {
        switch e {
        case .wrongPassphrase:
            switch context {
            case .unlock: return "That passphrase doesn’t open this vault."
            case .restore: return "That password doesn’t open this backup."
            case .add, .scan, .settings, .save, .export: return "Unlock the vault first."
            }
        case .noPassphraseWrap:
            return context == .restore
                ? "This file has no backup password. Choose a file made with Export… in Settings > Backup."
                : "This vault has no passphrase. Open it with Touch ID."
        case .corrupt, .unsupportedVersion, .unsupportedAEAD, .badBase64:
            return damagedFile(context)
        }
    }

    private static func damagedFile(_ context: Context) -> String {
        context == .restore
            ? "This file is damaged or from a newer Tessera. Choose another backup."
            : "This file is damaged or from a newer Tessera. Restore from a backup."
    }

    private static func text(for e: AppKey.AppKeyError) -> String {
        switch e {
        case .keychain(let s):
            return "Couldn’t read the vault key from the Keychain (error \(s)). Lock and unlock your Mac, then try again."
        case .missing:
            return "Couldn’t find the vault key in the Keychain. Quit and reopen Tessera."
        }
    }

    private static func text(for e: QRCapture.CaptureError) -> String {
        switch e {
        case .noDisplay: return "No display is available to scan. Wake the display and scan again."
        case .noQRFound: return "No 2FA QR code is visible. Show the QR code on screen and scan again."
        }
    }

    private static func text(for code: LAError.Code) -> String? {
        switch code {
        case .authenticationFailed: return "Touch ID didn’t recognize that finger."
        case .biometryLockout:
            return "Touch ID is locked after too many tries. Lock and unlock your Mac with its password, then try again."
        default: return nil
        }
    }

    private static func sentence(_ s: String) -> String {
        let t = s.trimmingCharacters(in: .whitespaces)
        guard let first = t.first else { return t }
        let body = first.uppercased() + t.dropFirst()
        return body.hasSuffix(".") ? body : body + "."
    }
}
