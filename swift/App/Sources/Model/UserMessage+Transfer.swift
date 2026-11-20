import Darwin
import Foundation

enum ExportError: Error, Equatable, LocalizedError {
    case nothingToExport, write(URL, errno: Int32)

    var errorDescription: String? { UserMessage.text(for: self) }
}

enum MergeError: Error, Equatable, LocalizedError {
    case sameFile, noPassphraseWrap, wrongPassphrase, unreadable(URL), newerFormat(URL), sourceChanged

    var errorDescription: String? { UserMessage.text(for: self) }
}

extension UserMessage {
    static func text(for e: ExportError) -> String {
        switch e {
        case .nothingToExport:
            return "There are no accounts to export."
        case .write(let url, let code):
            return "Couldn’t save to \(url.lastPathComponent): \(transferReason(code)). Choose another folder."
        }
    }

    static func text(for e: MergeError) -> String {
        switch e {
        case .sameFile:
            return "That’s the vault Tessera has open. Choose another vault file."
        case .noPassphraseWrap:
            return "That vault has no passphrase. Tessera merges only with a vault that has one."
        case .wrongPassphrase:
            return "That passphrase doesn’t open the other vault."
        case .unreadable(let url):
            return "Couldn’t read \(url.lastPathComponent). Choose another vault file."
        case .newerFormat(let url):
            return "\(url.lastPathComponent) was saved by a newer version of Tessera. Update Tessera to merge with it."
        case .sourceChanged:
            return "The other vault changed during the merge. Merge again."
        }
    }

    private static func transferReason(_ code: Int32) -> String {
        String(cString: strerror(code)).lowercased()
    }
}
