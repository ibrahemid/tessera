import Foundation
import AppKit
import UniformTypeIdentifiers
import TesseraCore

/// One item that did not import, for the per-item result surface.
struct ImportItemFailure: Identifiable, Sendable {
    enum Kind: Sendable { case noQR, item }
    let id = UUID()
    var source: String    // "Line 3", a file name, or an issuer/account label
    var reason: String
    var kind: Kind = .item
}

extension ImportItemFailure {
    /// An item the core couldn’t import, in the app’s words.
    init(source: String, item: InputDetect.ItemError) {
        self.init(source: source, reason: UserMessage.importReason(for: item.kind))
    }
}

/// The problems of one import: the first `InputDetect.maxItemErrors` in order,
/// and a count of the rest.
struct ImportProblems: Sendable {
    private(set) var listed: [ImportItemFailure] = []
    private(set) var unlistedNoQR = 0
    private(set) var unlistedItems = 0

    init() {}

    init(_ failures: [ImportItemFailure]) {
        for f in failures { add(f) }
    }

    var unlisted: Int { unlistedNoQR + unlistedItems }
    var isEmpty: Bool { listed.isEmpty && unlisted == 0 }
    var noQRCount: Int { listed.lazy.filter { $0.kind == .noQR }.count + unlistedNoQR }
    var itemCount: Int { listed.lazy.filter { $0.kind == .item }.count + unlistedItems }

    mutating func add(_ failure: ImportItemFailure) {
        if listed.count < InputDetect.maxItemErrors {
            listed.append(failure)
            return
        }
        switch failure.kind {
        case .noQR: unlistedNoQR += 1
        case .item: unlistedItems += 1
        }
    }

    /// The item errors of one parse, each named by `source`, and the number of
    /// errors the parse counted without keeping.
    mutating func add(_ errors: [InputDetect.ItemError], omitted: Int, source: (InputDetect.ItemError) -> String) {
        for e in errors { add(ImportItemFailure(source: source(e), item: e)) }
        unlistedItems += omitted
    }
}

/// Combined result of a bulk import across text, images, and files.
struct ImportSummary: Sendable {
    var added: Int
    var duplicates: Int
    var problems: ImportProblems
    var addedIDs: [String] = []
    /// Accounts already in the vault that the input repeated.
    var duplicateIDs: [String] = []
    /// The one account added, named for the user; nil for several or none.
    var addedName: String?
    /// The one account the input repeated, named for the user.
    var duplicateName: String?

    init(added: Int, duplicates: Int, problems: ImportProblems) {
        self.added = added
        self.duplicates = duplicates
        self.problems = problems
    }

    init(added: Int, duplicates: Int, failures: [ImportItemFailure]) {
        self.init(added: added, duplicates: duplicates, problems: ImportProblems(failures))
    }

    /// The problems the report lists.
    var failures: [ImportItemFailure] { problems.listed }
    var noQRCount: Int { problems.noQRCount }
    var itemFailCount: Int { problems.itemCount }
    var hasDetail: Bool { !problems.isEmpty }
    var isEmpty: Bool { added == 0 && duplicates == 0 && problems.isEmpty }
    /// Something failed or nothing came in: the per-item report should open
    /// rather than a one-line notice.
    var needsReview: Bool { !problems.isEmpty || (added == 0 && duplicates == 0) }
}

/// What a file import left for the screen that started it.
struct ImportResult: Equatable {
    var added = 0
    /// A Tessera encrypted backup among the files. It restores with its password
    /// instead of importing.
    var backup: URL?
    var failed = false
    /// Stopped before it finished: nothing was added.
    var stopped = false
}

extension AppModel {
    static let importFileTypes: [UTType] = [.png, .jpeg, .tiff, .gif, .bmp, .heic, .webP, .image,
                                            .plainText, .text, .json]

    /// Import free text (pasted input, or newline-joined QR payloads). Classifies
    /// each line via `InputDetect`, imports every item that parses, and records a
    /// per-line failure for anything that doesn't. Never aborts on a bad line.
    /// While another import runs it changes nothing and returns false.
    @discardableResult
    func importReporting(_ text: String) async -> Bool {
        guard !isImporting else { return false }
        isImporting = true
        defer { isImporting = false }
        let (accounts, errors, omitted) = InputDetect.parseTextReport(text)
        var problems = ImportProblems()
        problems.add(errors, omitted: omitted) { "Line \($0.line)" }
        return (await finishImport(accounts: accounts, problems: problems) ?? 0) > 0
    }

    /// Ask for images or export files to import. Empty when the user cancels.
    func chooseImportFiles() -> [URL] {
        promptOpen(types: Self.importFileTypes,
                   message: "Choose images with 2FA QR codes, an app export (Aegis, 2FAS, Raivo, Google Authenticator) or a Tessera backup.",
                   multiple: true, allowsOther: true)
    }

    /// Import dropped or picked files. Each file is read and QR scanned off the
    /// main thread, with `importProgress` updated after it; accounts merge once
    /// at the end, and one bad file never aborts the batch. The first Tessera
    /// backup comes back in the result for a restore; any further ones are
    /// reported as not imported. After `stopImport()` the import ends before
    /// its next file, adds nothing and leaves no report. While another import
    /// runs it changes nothing.
    func importFiles(_ urls: [URL]) async -> ImportResult {
        guard !urls.isEmpty, !isImporting else { return ImportResult() }
        isImporting = true
        defer { isImporting = false }
        errorMessage = nil
        if blocksAccountChanges {
            errorMessage = UserMessage.unknownTypeBlocksChanges
            return ImportResult(failed: true)
        }
        importProgress = ImportProgress(done: 0, total: urls.count)
        defer { importProgress = nil }

        var scan = ImportScan()
        for (i, url) in urls.enumerated() {
            if importProgress?.isStopping == true { break }
            let sofar = scan
            let (next, withinLimit) = await Task.detached(priority: .userInitiated) {
                var step = sofar
                let withinLimit = ImportScanner.scan(url, into: &step)
                return (step, withinLimit)
            }.value
            scan = next
            importProgress?.done = i + 1
            if !withinLimit { break }
        }
        if importProgress?.isStopping == true {
            importReport = nil
            return ImportResult(stopped: true)
        }
        var problems = scan.problems
        for extra in scan.backups.dropFirst() {
            problems.add(ImportItemFailure(source: extra.lastPathComponent,
                                           reason: "Tessera backup. Restore one backup at a time from Settings > Backup."))
        }
        let backup = scan.backups.first
        if backup != nil && scan.accounts.isEmpty && problems.isEmpty {
            importReport = nil
            return ImportResult(backup: backup)
        }
        guard let added = await finishImport(accounts: scan.accounts, problems: problems) else { return ImportResult() }
        return ImportResult(added: added, backup: backup, failed: errorMessage != nil)
    }

    /// Ends the running file import before its next file.
    func stopImport() {
        guard importProgress?.isStopping == false else { return }
        importProgress?.isStopping = true
    }

    /// Merge parsed accounts once and, after the commit settles, publish the
    /// combined per-item report. A failed commit publishes only `errorMessage`.
    /// Returns the number of accounts added, or nil when the vault locked
    /// before the commit settled.
    private func finishImport(accounts: [Account], problems inputProblems: ImportProblems) async -> Int? {
        errorMessage = nil
        importReport = nil
        if blocksAccountChanges {
            errorMessage = UserMessage.unknownTypeBlocksChanges
            return 0
        }
        let (candidates, duplicates, existing, mergeFailures) = sortImported(accounts)
        if !candidates.isEmpty {
            let generation = lockGeneration
            let outcome: CommitOutcome
            do {
                outcome = try await stage(VaultChange.appendingNew(candidates), onFailure: .reload).value
            } catch {
                errorMessage = UserMessage.text(for: error, context: .add)
                return 0
            }
            guard generation == lockGeneration, !isLocked else { return nil }
            if case .failed(let error) = outcome {
                errorMessage = UserMessage.text(for: error, context: .add)
                return 0
            }
        }
        var problems = inputProblems
        for f in mergeFailures { problems.add(f) }
        var summary = ImportSummary(added: candidates.count, duplicates: duplicates, problems: problems)
        summary.addedIDs = candidates.map(\.id)
        summary.duplicateIDs = existing.map(\.id)
        if candidates.count == 1 { summary.addedName = UserMessage.accountLabel(candidates[0]) }
        if duplicates == 1, let only = existing.first { summary.duplicateName = UserMessage.accountLabel(only) }
        importReport = summary
        if problems.isEmpty && (!candidates.isEmpty || duplicates > 0) { present(.info(summary.line)) }
        reveal(summary.addedIDs.isEmpty ? summary.duplicateIDs : summary.addedIDs)
        return candidates.count
    }

    /// Sorts parsed accounts into new ones, stamped, and duplicates, with the
    /// vault accounts those duplicates repeat, and collects per-account
    /// validation failures (never a full secret).
    private func sortImported(_ parsed: [Account]) -> (candidates: [Account], duplicates: Int, existing: [Account],
                                                       failures: [ImportItemFailure]) {
        var inVault: [Merge.ContentKey: Account] = [:]
        for a in Account.live(vaultAccounts) {
            let key = DuplicateKeys.key(a)
            if inVault[key] == nil { inVault[key] = a }
        }
        var seen = Set(inVault.keys)
        var candidates: [Account] = []
        var duplicates = 0
        var existing: [Account] = []
        var existingIDs: Set<String> = []
        var failures: [ImportItemFailure] = []
        for a0 in parsed {
            let key = DuplicateKeys.key(a0)
            if seen.contains(key) {
                duplicates += 1
                if let match = inVault[key], existingIDs.insert(match.id).inserted { existing.append(match) }
                continue
            }
            let a = stamped(a0)
            do { try a.validate() }
            catch {
                let label = a0.issuer.isEmpty ? (a0.account.isEmpty ? "setup key" : a0.account) : a0.issuer
                failures.append(ImportItemFailure(source: label, reason: reasonText(error)))
                continue
            }
            seen.insert(key)
            candidates.append(a)
        }
        return (candidates, duplicates, existing, failures)
    }

    /// A user-facing reason from a thrown error, never exposing a secret.
    private func reasonText(_ error: Error) -> String {
        UserMessage.text(for: error, context: .add)
    }
}
