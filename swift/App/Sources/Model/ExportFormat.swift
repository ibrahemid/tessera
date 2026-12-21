import Darwin
import Foundation
import TesseraCore

enum ExportFormat: String, CaseIterable, Identifiable {
    case aegis, twofas = "2fas", bitwarden, proton, andotp, appleCSV = "apple-csv", googleMigration = "google-migration"

    var id: String { rawValue }

    /// Writes one image per transfer batch into a folder instead of one file.
    var writesFolder: Bool { self == .googleMigration }

    var coreFormat: Exporters.Format {
        switch self {
        case .aegis: return .aegis
        case .twofas: return .twoFAS
        case .bitwarden: return .bitwarden
        case .proton: return .proton
        case .andotp: return .andOTP
        case .appleCSV: return .appleCSV
        case .googleMigration: return .googleMigration
        }
    }

    var title: String {
        switch self {
        case .aegis: return "Aegis"
        case .twofas: return "2FAS"
        case .bitwarden: return "Bitwarden Authenticator"
        case .proton: return "Proton Authenticator"
        case .andotp: return "andOTP"
        case .appleCSV: return "Apple Passwords"
        case .googleMigration: return "Google Authenticator"
        }
    }
}

enum ExportScope: Hashable { case all, selected }

struct ExportSkip: Equatable {
    let label: String
    let reason: String
}

extension ExportSkip {
    private static let notePrefix = "the note of "

    init(_ skipped: Exporters.Skipped, format: ExportFormat) {
        var label = skipped.label
        if skipped.kind == .formulaNote, label.hasPrefix(Self.notePrefix) {
            label.removeFirst(Self.notePrefix.count)
        }
        self.init(label: label, reason: Self.reason(skipped.kind, format: format))
    }

    static func reason(_ kind: Exporters.SkipKind, format: ExportFormat) -> String {
        switch kind {
        case .unsupportedType: return "\(format.title) can’t store this type of account."
        case .unsupportedAlgorithm: return "\(format.title) can’t store its algorithm."
        case .unsupportedDigits: return "\(format.title) can’t store codes of this length."
        case .unsupportedPeriod: return "\(format.title) stores only 30-second codes."
        case .formulaName: return "Its name starts with =, +, - or @, which a spreadsheet runs as a formula."
        case .formulaNote: return "Exported without its note, which starts with =, +, - or @."
        case .emptySecret: return "It has no setup key."
        case .unknownType: return UserMessage.unknownTypeLeftOut
        }
    }

    /// Whether the account itself stays out of the export, not only part of it.
    static func leavesAccountOut(_ kind: Exporters.SkipKind) -> Bool { kind != .formulaNote }

    static func unknownType(_ account: Account) -> ExportSkip {
        ExportSkip(label: TransferBatch.name(account), reason: UserMessage.unknownTypeLeftOut)
    }

    static func withoutUnknownTypes(_ accounts: [Account]) -> (supported: [Account], skipped: [ExportSkip]) {
        (accounts.filter { RowCode($0).hasCode }, accounts.filter { !RowCode($0).hasCode }.map(unknownType))
    }

    var isUnknownType: Bool { reason == UserMessage.unknownTypeLeftOut }

    static let noAccountsExported = "Exported no accounts."

    static func noneWritten(_ skipped: [ExportSkip], format: ExportFormat) -> String {
        skipped.contains(where: \.isUnknownType) ? noAccountsExported : "\(format.title) can’t store any of these accounts."
    }
}

struct ExportOutcome: Equatable {
    let written: [URL]
    let exported: Int
    let skipped: [ExportSkip]
}

enum ExportResult: Equatable {
    case exported(ExportOutcome)
    case cancelled
    case failed(String)
}

/// What one export writes, computed before any panel opens.
struct ExportJob {
    let format: ExportFormat
    let rendered: Exporters.Rendered
    let exported: Int
    let skipped: [ExportSkip]

    init(format: ExportFormat, accounts: [Account], batchID: Int32) throws {
        let (supported, unknown) = ExportSkip.withoutUnknownTypes(accounts)
        let rendered = supported.isEmpty
            ? Exporters.Rendered(format: format.coreFormat, output: Self.emptyOutput(format), skipped: [])
            : try Exporters.render(format.coreFormat, supported, batchID: batchID)
        self.format = format
        self.rendered = rendered
        skipped = rendered.skipped.map { ExportSkip($0, format: format) } + unknown
        let out = rendered.skipped.filter { ExportSkip.leavesAccountOut($0.kind) }.count
        exported = Self.names(rendered).isEmpty ? 0 : supported.count - out
    }

    private static func emptyOutput(_ format: ExportFormat) -> Exporters.Output {
        format == .googleMigration ? .transferCodes([]) : .files([])
    }

    /// The names the export writes: one file, or one image per transfer batch.
    static func names(_ rendered: Exporters.Rendered) -> [String] {
        switch rendered.output {
        case .files(let files): return files.map(\.name)
        case .transferCodes(let codes): return codes.map(\.name)
        }
    }

    var names: [String] { Self.names(rendered) }
}

/// What an export writes and leaves out, worked out from the accounts' metadata:
/// each secret is replaced by zeros of the same length, so nothing secret is rendered.
struct ExportPlan: Equatable {
    let names: [String]
    let exported: Int
    let skipped: [ExportSkip]

    init(format: ExportFormat, accounts: [Account]) throws {
        let job = try ExportJob(format: format, accounts: accounts.map(Self.withoutSecret), batchID: 0)
        names = job.names
        exported = job.exported
        skipped = job.skipped
    }

    private static func withoutSecret(_ account: Account) -> Account {
        var copy = account
        copy.secret = Data(count: account.secret.count)
        return copy
    }
}

enum ExportFiles {
    /// The planned names that already exist, so the user is asked before they're replaced.
    static func namesToReplace(_ planned: [String], exists: (String) -> Bool) -> [String] {
        planned.filter(exists)
    }

    /// Whether anything, a link included, is at `name` in `folder`.
    static func exists(_ name: String, in folder: URL) -> Bool {
        var info = stat()
        return lstat(folder.appendingPathComponent(name, isDirectory: false).path, &info) == 0
    }
}
