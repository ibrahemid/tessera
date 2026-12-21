import Foundation
import TesseraCore

struct ParameterDraft: Equatable {
    var type: OTPType
    var algorithm: String
    var digits: Int
    var period: Int
    var counter: Int64
    var secretText = ""

    static let algorithms = ["SHA1", "SHA256", "SHA512"]
    static let types: [OTPType] = [.totp, .hotp, .steam]

    init() {
        type = .totp
        algorithm = "SHA1"
        digits = 6
        period = 30
        counter = 0
    }

    init(_ account: Account) {
        type = account.type
        algorithm = account.algorithm
        digits = account.digits
        period = account.period
        counter = account.counter
    }

    mutating func setType(_ new: OTPType) {
        guard new != type else { return }
        if new == .steam {
            digits = 5
            period = 30
            algorithm = "SHA1"
        } else if type == .steam {
            digits = 6
        }
        if new != .hotp, period <= 0 { period = 30 }
        type = new
    }

    var summary: String {
        switch type {
        case .steam: return "Steam · \(period)s"
        case .hotp: return "HOTP · \(algorithm) · \(digits) digits · counter \(counter)"
        default: return "\(type.rawValue.uppercased()) · \(algorithm) · \(digits) digits · \(period)s"
        }
    }

    mutating func adopt(_ link: Account) {
        type = link.type
        algorithm = link.algorithm
        digits = link.digits
        period = link.period
        counter = link.counter
    }
}

enum SecretInput: Equatable {
    case keep
    case key(Data)
    case link(Account)
    case invalid
}

enum ParameterEdit {
    static func secretInput(_ raw: String) -> SecretInput {
        let text = TextClean.text(raw)
        guard !text.isEmpty else { return .keep }
        switch InputDetect.classify(text) {
        case .otpauth:
            return (try? OTPAuth.parse(text)).map(SecretInput.link) ?? .invalid
        case .migration, .exportJSON, .exportCSV, .exportBinary:
            return .invalid
        case .setupKey, .invalid:
            guard let secret = try? Base32.decode(text), !secret.isEmpty else { return .invalid }
            return .key(secret)
        }
    }

    static func updated(_ account: Account, with draft: ParameterDraft) throws -> Account {
        var a = account
        a.type = draft.type
        a.algorithm = draft.algorithm
        a.digits = draft.type == .steam ? 5 : draft.digits
        a.period = draft.type == .steam ? 30 : draft.period
        a.counter = draft.type == .hotp ? draft.counter : account.counter
        switch secretInput(draft.secretText) {
        case .keep: break
        case .key(let secret): a.secret = secret
        case .link(let link): a.secret = link.secret
        case .invalid: throw ParameterEditError.invalidSecret
        }
        guard a.type.isRecognized else { throw ParameterEditError.unknownType }
        try a.validate()
        return a
    }

    static func changesCodes(_ account: Account, draft: ParameterDraft) -> Bool {
        if secretInput(draft.secretText) != .keep { return true }
        guard draft.type.isRecognized else { return false }
        guard let a = try? updated(account, with: draft) else { return true }
        return a.type != account.type || a.algorithm != account.algorithm || a.digits != account.digits
            || (a.type != .hotp && a.period != account.period)
            || (a.type == .hotp && a.counter != account.counter)
    }

    static func needsConfirmation(_ account: Account, draft: ParameterDraft) -> Bool {
        draft.type != account.type || secretInput(draft.secretText) != .keep
    }

    static func confirmationTitle(for account: Account) -> String {
        "Change the codes for \(account.displayName)?"
    }

    static let confirmationMessage =
        "Tessera will show different codes. Sign-in works only if the service uses the same setup key and settings."
}

enum ParameterEditError: Error, Equatable {
    case invalidSecret
    case unknownType

    var text: String {
        switch self {
        case .invalidSecret: return "Paste a setup key or a setup link."
        case .unknownType: return "Update Tessera to save changes to this account."
        }
    }
}

enum TagDraft {
    static func normalized(_ tags: [String]) -> [String] {
        var seen = Set<String>()
        return tags.compactMap(VaultEdit.normalizedTag).filter { seen.insert($0).inserted }
    }

    static func adding(_ raw: String, to tags: [String]) -> [String] {
        guard let tag = VaultEdit.normalizedTag(raw), !tags.contains(tag) else { return tags }
        return tags + [tag]
    }
}

enum NoteEdit {
    static func cleaned(_ raw: String) -> String { TextClean.note(raw) }
}

extension AppModel {
    func applyDetails(_ account: Account, tags: [String], note: String,
                      parameters draft: ParameterDraft) -> String? {
        do {
            try checkAccountChange()
            guard let i = accounts.firstIndex(where: { $0.id == account.id }) else { return nil }
            var a = try ParameterEdit.updated(accounts[i], with: draft)
            a.tags = TagDraft.normalized(tags)
            a.note = NoteEdit.cleaned(note)
            guard a != accounts[i] else { return nil }
            a.updatedAt = Int64(Date().timeIntervalSince1970)
            try stage(VaultChange.replacing(account.id, from: accounts[i], with: a))
            return nil
        } catch let e as ParameterEditError {
            return e.text
        } catch {
            return UserMessage.textUnlessCancelled(for: error, context: .save)
        }
    }
}
