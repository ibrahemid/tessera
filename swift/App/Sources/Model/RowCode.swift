import Foundation
import TesseraCore

enum RowCode: Equatable {
    case timeBased
    case counter
    case unavailable

    init(_ account: Account) {
        switch account.type {
        case .totp, .steam: self = .timeBased
        case .hotp: self = .counter
        case .unrecognized: self = .unavailable
        }
    }

    var hasCode: Bool { self != .unavailable }
}

struct RowSpeech: Equatable {
    static let unavailable = "Unknown code type"
    static let unavailableHelp = "Update Tessera to see its codes."
    static let copied = "Copied"

    let kind: RowCode
    var code = ""
    var counter: Int64 = 0
    var remaining = 0
    var next: String?
    var masked = false
    var note = ""

    var value: String {
        guard let line = Self.noteLine(note) else { return codeValue }
        return "\(codeValue), note: \(line)"
    }

    var hint: String {
        switch kind {
        case .timeBased: return "Copies the code"
        case .counter: return "Advances the counter and copies the new code"
        case .unavailable: return ""
        }
    }

    private var codeValue: String {
        switch kind {
        case .unavailable: return "\(Self.unavailable), update Tessera to see its codes"
        case _ where masked: return "Code hidden"
        case .counter: return "\(Self.spelled(code)), counter \(counter)"
        case .timeBased:
            let base = "\(Self.spelled(code)), \(remaining) seconds left"
            guard let next, !next.isEmpty else { return base }
            return "\(base), next code \(Self.spelled(next))"
        }
    }

    static func label(for account: Account) -> String {
        let name = account.issuer.isEmpty || account.account.isEmpty
            ? account.displayName : "\(account.issuer), \(account.account)"
        var parts = [name]
        if !account.handle.isEmpty { parts.append("alias \(account.handle)") }
        if account.pinned { parts.append("pinned") }
        if !account.tags.isEmpty { parts.append("tags \(account.tags.joined(separator: ", "))") }
        return parts.joined(separator: ", ")
    }

    static func noteLine(_ note: String) -> String? {
        note.split(whereSeparator: \.isNewline).lazy.map { TextClean.text(String($0)) }.first { !$0.isEmpty }
    }

    private static func spelled(_ code: String) -> String {
        code.map(String.init).joined(separator: " ")
    }
}
