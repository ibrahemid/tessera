import Foundation
import ImageIO
import UniformTypeIdentifiers
import TesseraCore

/// Files read so far in a running import, for the progress line.
struct ImportProgress: Equatable, Sendable {
    var done: Int
    var total: Int
    /// Stop was chosen; the import ends before its next file.
    var isStopping = false
}

/// Everything a batch of files yielded before merging: accounts to add, items
/// that failed, and Tessera encrypted backups, which restore with a password
/// instead of importing.
struct ImportScan: Sendable {
    var accounts: [Account] = []
    var problems = ImportProblems()
    var backups: [URL] = []

    /// The problems the report lists.
    var failures: [ImportItemFailure] { problems.listed }
}

/// Reads and classifies dropped or picked files. Pure file work with no app
/// state, so it runs off the main thread.
enum ImportScanner {
    /// Scan every file in order, calling `progress` with the count done after
    /// each one. One unreadable file never stops the batch. A batch that would
    /// yield more than `accountLimit` accounts, in one file or image or in all
    /// of them, stops there and yields nothing but that one problem.
    static func scan(_ urls: [URL], accountLimit: Int = Account.maxPerInput,
                     progress: @Sendable (Int) -> Void = { _ in }) -> ImportScan {
        var result = ImportScan()
        for (i, url) in urls.enumerated() {
            guard scan(url, accountLimit: accountLimit, into: &result) else { return result }
            progress(i + 1)
        }
        return result
    }

    /// Adds one file of a batch to `result`. False when the batch passed
    /// `accountLimit`; `result` then holds nothing but that one problem.
    static func scan(_ url: URL, accountLimit: Int = Account.maxPerInput, into result: inout ImportScan) -> Bool {
        guard let hit = scanFile(url, limit: accountLimit, into: &result) else { return true }
        var problems = ImportProblems()
        problems.add(ImportItemFailure(source: hit.source, reason: UserMessage.tooManyAccounts))
        result = ImportScan(problems: problems)
        return false
    }

    /// The file or image at which a batch passed its account limit.
    private struct AccountCapHit {
        let source: String
    }

    static func isTesseraBackup(_ data: Data) -> Bool {
        (try? Envelope.decode(data)) != nil
    }

    /// Content type first, extension as the fallback for files without metadata.
    static func isImage(_ url: URL) -> Bool {
        if let type = try? url.resourceValues(forKeys: [.contentTypeKey]).contentType {
            return type.conforms(to: .image)
        }
        let ext = url.pathExtension.lowercased()
        return ["png", "jpg", "jpeg", "heic", "webp", "tiff", "tif", "gif", "bmp"].contains(ext)
    }

    private static func scanFile(_ url: URL, limit: Int, into result: inout ImportScan) -> AccountCapHit? {
        let name = url.lastPathComponent
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }

        if isImage(url) {
            return scanImage(url, name: name, limit: limit, into: &result)
        }
        let data: Data
        do { data = try InputFile.read(url, limit: .fileBytes) }
        catch {
            result.problems.add(ImportItemFailure(source: name, reason: readReason(error, fallback: "Couldn’t read this file.")))
            return nil
        }
        if isTesseraBackup(data) {
            result.backups.append(url)
            return nil
        }
        // A recognized app export wins; its error (an encrypted export, say)
        // says more than a generic line-parse failure.
        let found: (accounts: [Account], source: String)?
        do { found = try Importers.parse(data) }
        catch let e as Importers.ImporterError {
            if e.kind == .tooManyAccounts { return AccountCapHit(source: name) }
            result.problems.add(ImportItemFailure(source: name, reason: UserMessage.importReason(for: e)))
            return nil
        } catch {
            result.problems.add(ImportItemFailure(source: name, reason: UserMessage.text(for: error, context: .add)))
            return nil
        }
        if let found {
            return append(found.accounts, from: name, limit: limit, into: &result)
        }
        guard let text = String(data: data, encoding: .utf8) else {
            result.problems.add(ImportItemFailure(source: name, reason: "Not a QR image or a file Tessera can import."))
            return nil
        }
        let (accounts, errors, omitted) = InputDetect.parseTextReport(text)
        if errors.contains(where: { $0.kind == .tooManyAccounts }) { return AccountCapHit(source: name) }
        if accounts.isEmpty && errors.allSatisfy({ $0.kind == .noInput }) {
            result.problems.add(ImportItemFailure(source: name, reason: "Nothing to import in this file."))
            return nil
        }
        if let hit = append(accounts, from: name, limit: limit, into: &result) { return hit }
        result.problems.add(errors, omitted: omitted) { "\(name) line \($0.line)" }
        return nil
    }

    /// Every QR code of an image is one input, named by its number when the
    /// image holds more than one.
    private static func scanImage(_ url: URL, name: String, limit: Int, into result: inout ImportScan) -> AccountCapHit? {
        let image: CGImage
        do { image = try InputFile.image(at: url) }
        catch {
            result.problems.add(ImportItemFailure(source: name, reason: readReason(error, fallback: "Couldn’t read this image.")))
            return nil
        }
        let payloads: [String]
        do { payloads = try QRCapture.detectAll(in: image) }
        catch {
            result.problems.add(ImportItemFailure(source: name, reason: UserMessage.text(for: error, context: .add)))
            return nil
        }
        if payloads.isEmpty {
            result.problems.add(ImportItemFailure(source: name, reason: "No QR code found.", kind: .noQR))
            return nil
        }
        for (i, payload) in payloads.enumerated() {
            let (accounts, errors, omitted) = InputDetect.parseTextReport(payload)
            if errors.contains(where: { $0.kind == .tooManyAccounts }) { return AccountCapHit(source: name) }
            if let hit = append(accounts, from: name, limit: limit, into: &result) { return hit }
            let source = payloads.count > 1 ? "\(name) (QR \(i + 1))" : name
            result.problems.add(errors, omitted: omitted) { _ in source }
        }
        return nil
    }

    /// Adds the accounts of one input unless the batch would then hold more
    /// than `limit`.
    private static func append(_ accounts: [Account], from source: String, limit: Int,
                               into result: inout ImportScan) -> AccountCapHit? {
        if accounts.count > limit - result.accounts.count { return AccountCapHit(source: source) }
        result.accounts.append(contentsOf: accounts)
        return nil
    }

    private static func readReason(_ error: Error, fallback: String) -> String {
        guard let refused = error as? InputLimitError else { return fallback }
        return UserMessage.importReason(for: refused.limit)
    }
}
