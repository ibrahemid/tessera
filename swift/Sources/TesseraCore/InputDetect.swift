import Foundation

/// Classifies a text payload and turns it into accounts. Mirrors the Go
/// `internal/detect` package and the precedence in `spec/otpauth.md` ("Input
/// detection") byte-for-byte, so a given input yields the same `InputKind`,
/// accounts and per-item errors in both cores. Used for pasted text, decoded
/// QR payloads, and text/JSON files.
public enum InputDetect {

    /// The classification of a single-payload (single-line) input.
    public enum InputKind: Sendable, Equatable {
        case migration
        case otpauth
        /// An app-export JSON blob (Aegis, 2FAS, Raivo, andOTP, FreeOTP+,
        /// Stratum, Bitwarden, Proton Authenticator, Ente Auth, 1PUX).
        case exportJSON
        /// An app-export CSV (Apple Passwords, 1Password).
        case exportCSV
        /// A binary app export: a 1Password .1pux archive or an encrypted
        /// Stratum backup.
        case exportBinary
        case setupKey
        case invalid

        /// The spec-canonical name of the kind.
        var name: String {
            switch self {
            case .migration: return "migration"
            case .otpauth: return "otpauth"
            case .exportJSON: return "export-json"
            case .exportCSV: return "export-csv"
            case .exportBinary: return "export-binary"
            case .setupKey: return "setup-key"
            case .invalid: return "invalid"
            }
        }

        var isExport: Bool { self == .exportJSON || self == .exportCSV || self == .exportBinary }
    }

    /// One item that failed to parse in a batch. Carries the line index, a
    /// redacted preview of the offending input (never a full secret), the
    /// Go core's reason text, and the kind of failure. Recorded per item so a
    /// batch never aborts.
    public struct ItemError: Error, Equatable, Sendable {
        /// 1-based line number within the input.
        public let line: Int
        /// Redacted, safe-to-show preview of the input: its kind and length for
        /// a link or anything shaped like a setup key, else its kind and at
        /// most its first four characters.
        public let display: String
        /// Factual reason the item was not imported.
        public let reason: String
        /// What kind of failure `reason` describes.
        public let kind: Kind

        public init(line: Int, display: String, reason: String, kind: Kind) {
            self.line = line
            self.display = display
            self.reason = reason
            self.kind = kind
        }

        /// Why an item was not imported.
        public enum Kind: Sendable, Equatable {
            /// The input is empty or only whitespace.
            case noInput
            /// The input is larger than `Importers.maxInputBytes`.
            case tooLarge
            /// A recognized app export that is encrypted.
            case encryptedExport(Importers.EncryptedSource)
            /// A recognized app export that could not be imported.
            case malformedExport(Importers.MalformedKind)
            /// JSON, CSV or binary input that is no supported app's export.
            case unrecognizedExport
            /// An `otpauth-migration://` link that does not parse.
            case invalidMigrationLink
            /// An `otpauth://` link that does not parse, and why.
            case invalidLink(LinkCause)
            /// A line that is none of the supported inputs.
            case unrecognizedInput
            /// The input yields more than `Account.maxPerInput` accounts.
            case tooManyAccounts

            init(_ error: Importers.ImporterError) {
                switch error {
                case .encrypted(let source, _): self = .encryptedExport(source)
                case .malformed(.tooManyAccounts, _): self = .tooManyAccounts
                case .malformed(let kind, _): self = .malformedExport(kind)
                }
            }
        }

        /// Why an `otpauth://` link does not parse.
        public enum LinkCause: Sendable, Equatable, CaseIterable {
            /// Not a well-formed link: its URI, scheme, label or query encoding.
            case malformed
            /// No `secret` parameter.
            case missingSetupKey
            /// A `secret` that is not valid base32.
            case invalidSetupKey
            /// A link type other than totp, hotp or steam.
            case unsupportedType
            /// An `algorithm` other than SHA1, SHA256 or SHA512.
            case unsupportedAlgorithm
            /// A `digits` value outside the type's range.
            case unsupportedDigits
            /// A `period` that is not a positive integer.
            case unsupportedPeriod
            /// A `counter` that is not an integer in the vault's range.
            case unsupportedCounter
            /// An HOTP link without a `counter`.
            case missingCounter
            /// A label issuer and an `issuer` parameter that differ.
            case issuerMismatch

            init(_ error: Error) {
                guard let e = error as? AccountError else {
                    self = .malformed
                    return
                }
                switch e.kind {
                case .missingSecret: self = .missingSetupKey
                case .invalidSecret: self = .invalidSetupKey
                case .unsupportedType, .unknownType: self = .unsupportedType
                case .unsupportedAlgorithm: self = .unsupportedAlgorithm
                case .unsupportedDigits: self = .unsupportedDigits
                case .unsupportedPeriod: self = .unsupportedPeriod
                case .unsupportedCounter: self = .unsupportedCounter
                case .missingCounter: self = .missingCounter
                case .issuerMismatch: self = .issuerMismatch
                case .invalidLink, .invalidMigrationLink, .emptyID, .invalidHandle, .duplicateHandle,
                     .negativeDeletedAt, .negativeOrder:
                    self = .malformed
                }
            }
        }
    }

    private static let minSetupKeyLen = 16

    /// How many per-item errors `parseTextReport` keeps, the first ones in
    /// input order; it counts the rest (`/spec/otpauth.md`, input limits).
    public static let maxItemErrors = 100

    private static let migrationScheme = "otpauth-migration://"

    /// Classify a single payload by the first matching rule (see spec).
    public static func classify(_ input: String) -> InputKind {
        let trimmed = GoText.trimSpace(input)
        guard let first = trimmed.utf8.first else { return .invalid }
        // Lowering maps scalar by scalar, so the prefix decides a scheme check
        // the same as the whole input.
        let prefix = trimmed.unicodeScalars.prefix(migrationScheme.utf8.count)
        let lower = GoText.toLower(String(String.UnicodeScalarView(prefix)))
        if GoText.hasPrefix(lower, migrationScheme) { return .migration }
        if GoText.hasPrefix(lower, "otpauth://") { return .otpauth }
        if first == UInt8(ascii: "[") || first == UInt8(ascii: "{") { return .exportJSON }
        if Importers.matchCSVHeader(trimmed.utf8.prefix { $0 != 0x0A }) != nil { return .exportCSV }
        // The binary magics must be checked before the setup-key guardrail: both
        // spellings of the Stratum header are 16 letters that decode as base32.
        if Importers.isZip(trimmed.utf8) || Importers.isStratumEncrypted(trimmed.utf8) { return .exportBinary }
        if isLikelyBase32Secret(trimmed) { return .setupKey }
        return .invalid
    }

    /// The base32 setup-key guardrail (spec rule 4). After stripping ASCII
    /// spaces and `-`, the input qualifies only if it is a single token matching
    /// `^[A-Za-z2-7]+$` (case-insensitive), at least 16 bytes, that decodes
    /// cleanly under the lenient base32 rules.
    public static func isLikelyBase32Secret(_ input: String) -> Bool {
        var length = 0
        for u in input.unicodeScalars {
            switch u.value {
            case 0x41...0x5A, 0x61...0x7A, 0x32...0x37: length += 1
            case 0x20, 0x2D: continue
            default: return false
            }
        }
        if length < minSetupKeyLen { return false }
        return (try? Base32.decode(stripSpacesDashes(input))) != nil
    }

    /// Parse a (possibly multiline) text payload into accounts, recording a
    /// per-item `ItemError` for anything that does not parse. Never throws;
    /// never aborts the batch. A blob that classifies as a whole-blob export
    /// is parsed as one export; otherwise each non-empty line is classified
    /// independently by the same precedence as `classify`. Keeps the first
    /// `maxItemErrors` errors; `parseTextReport` also counts the rest. A text
    /// that yields more than `Account.maxPerInput` accounts yields none, and
    /// one `tooManyAccounts` error at the line of the first account past it.
    public static func parseText(_ input: String) -> (accounts: [Account], errors: [ItemError]) {
        let report = parseTextReport(input)
        return (report.accounts, report.errors)
    }

    /// `parseText` with `omittedErrors`, the number of per-item errors past
    /// the first `maxItemErrors`, which are counted instead of kept.
    public static func parseTextReport(_ input: String)
        -> (accounts: [Account], errors: [ItemError], omittedErrors: Int) {
        parseTextReport(input, limit: Account.maxPerInput)
    }

    /// `parseTextReport` for a text that may yield at most `limit` accounts,
    /// for a caller that already holds accounts from the same input or run.
    /// Past `limit` it reports as past `Account.maxPerInput`: no accounts and
    /// one `tooManyAccounts` error.
    public static func parseTextReport(_ input: String, limit: Int)
        -> (accounts: [Account], errors: [ItemError], omittedErrors: Int) {
        if input.utf8.count > Importers.maxInputBytes {
            return ([], [ItemError(line: 1, display: "", reason: Importers.inputTooLarge, kind: .tooLarge)], 0)
        }
        let trimmed = GoText.trimSpace(input)
        if trimmed.isEmpty { return ([], [ItemError(line: 1, display: "", reason: "no input", kind: .noInput)], 0) }
        let blobKind = classify(trimmed)
        if blobKind.isExport {
            switch Importers.detect(Array(input.utf8), limit: limit) {
            case .success(let found)?:
                return (found.accounts, [], 0)
            case .failure(let source, let error)?:
                return ([], [ItemError(line: 1, display: redact(blobKind, source), reason: error.description,
                                      kind: ItemError.Kind(error))], 0)
            case nil:
                return ([], [ItemError(line: 1, display: redact(.invalid, trimmed), reason: "unrecognized export",
                                      kind: .unrecognizedExport)], 0)
            }
        }

        // Wrapped-URI repair (spec § input detection): textareas and mail
        // clients hard-wrap long URIs, so a single URI with embedded line
        // breaks is one URI, not a batch. Applies only when the whole input
        // holds exactly one scheme and the first line alone is a true fragment
        // (fails to parse); a complete first line means the input is a batch.
        if trimmed.unicodeScalars.contains(where: { $0 == "\n" || $0 == "\r" }),
           blobKind == .otpauth || blobKind == .migration,
           countOccurrences(Array(GoText.toLower(trimmed).utf8), of: Array("otpauth".utf8)) == 1 {
            let scalars = trimmed.unicodeScalars
            let end = scalars.firstIndex { $0 == "\n" || $0 == "\r" } ?? scalars.endIndex
            let firstLine = GoText.trimSpace(String(scalars[..<end]))
            let joined = String(String.UnicodeScalarView(scalars.filter { !GoText.isSpace($0.value) }))
            if blobKind == .migration, (try? Migration.parse(firstLine)) == nil {
                do { return (try Migration.parse(joined, limit: limit), [], 0) }
                catch is TooManyAccountsError { return tooMany(firstLineNumber(input), blobKind, joined) }
                catch {}
            }
            if blobKind == .otpauth, (try? OTPAuth.parse(firstLine)) == nil,
               let parsed = try? OTPAuth.parse(joined) {
                if limit < 1 { return tooMany(firstLineNumber(input), blobKind, joined) }
                return ([parsed], [], 0)
            }
        }

        var accounts: [Account] = []
        var failed = ItemErrors()
        let scalars = input.unicodeScalars
        var next: String.UnicodeScalarView.Index? = scalars.startIndex
        var lineNo = 0
        while let start = next {
            let end = scalars[start...].firstIndex(of: "\n") ?? scalars.endIndex
            next = end == scalars.endIndex ? nil : scalars.index(after: end)
            lineNo += 1
            let line = trimmedLine(scalars[start..<end])
            if line.isEmpty { continue }
            let kind = classify(line)
            let remaining = limit - accounts.count
            switch kind {
            case .migration:
                do {
                    let parsed = try Migration.parse(line, limit: remaining)
                    reserveLines(&accounts, input.utf8[start...], remaining)
                    accounts.append(contentsOf: parsed)
                } catch is TooManyAccountsError { return tooMany(lineNo, kind, line) }
                catch {
                    failed.add(ItemError(line: lineNo, display: redact(kind, line), reason: Importers.message(error),
                                         kind: .invalidMigrationLink))
                }
            case .otpauth:
                let parsed: Account
                do { parsed = try OTPAuth.parse(line) }
                catch {
                    failed.add(ItemError(line: lineNo, display: redact(kind, line), reason: Importers.message(error),
                                         kind: .invalidLink(ItemError.LinkCause(error))))
                    continue
                }
                if remaining < 1 { return tooMany(lineNo, kind, line) }
                reserveLines(&accounts, input.utf8[start...], remaining)
                accounts.append(parsed)
            case .exportJSON, .exportCSV, .exportBinary:
                switch Importers.detect(Array(line.utf8), limit: remaining) {
                case .success(let found)?:
                    reserveLines(&accounts, input.utf8[start...], remaining)
                    accounts.append(contentsOf: found.accounts)
                case .failure(let source, let error)? where error.kind == .tooManyAccounts:
                    return tooMany(lineNo, kind, source)
                case .failure(let source, let error)?:
                    failed.add(ItemError(line: lineNo, display: redact(kind, source), reason: error.description,
                                         kind: ItemError.Kind(error)))
                case nil:
                    failed.add(ItemError(line: lineNo, display: redact(.invalid, line), reason: "unrecognized export",
                                         kind: .unrecognizedExport))
                }
            case .setupKey:
                if remaining < 1 { return tooMany(lineNo, kind, line) }
                reserveLines(&accounts, input.utf8[start...], remaining)
                accounts.append(setupKeyAccount(line))
            case .invalid:
                failed.add(ItemError(line: lineNo, display: redact(.invalid, line), reason: "unrecognized input",
                                     kind: .unrecognizedInput))
            }
        }
        return (accounts, failed.kept, failed.omitted)
    }

    /// Sizes a list that has no room yet for one account per line of `rest`,
    /// at most `limit` of them.
    private static func reserveLines(_ accounts: inout [Account], _ rest: Substring.UTF8View, _ limit: Int) {
        guard accounts.capacity == 0 else { return }
        accounts.reserveCapacity(max(0, min(rest.lazy.filter { $0 == 0x0A }.count + 1, limit)))
    }

    /// The report of an input that yields more than `Account.maxPerInput`
    /// accounts: one error, at the line of the first account past the cap.
    private static func tooMany(_ line: Int, _ kind: InputKind, _ input: String)
        -> (accounts: [Account], errors: [ItemError], omittedErrors: Int) {
        ([], [ItemError(line: line, display: redact(kind, input), reason: TooManyAccountsError().description,
                        kind: .tooManyAccounts)], 0)
    }

    /// The number of the first line of `text` that holds more than white space.
    private static func firstLineNumber(_ text: String) -> Int {
        var line = 1
        for u in text.unicodeScalars {
            guard GoText.isSpace(u.value) else { break }
            if u == "\n" { line += 1 }
        }
        return line
    }

    /// Go `strings.TrimSpace` of one line of the input, copying only the
    /// trimmed text.
    private static func trimmedLine(_ line: Substring.UnicodeScalarView) -> String {
        guard let first = line.firstIndex(where: { !GoText.isSpace($0.value) }) else { return "" }
        let last = line.lastIndex(where: { !GoText.isSpace($0.value) })!
        return String(line[first...last])
    }

    /// Keeps the first `maxItemErrors` item errors and counts the rest,
    /// building (and redacting) only the ones it keeps.
    private struct ItemErrors {
        var kept: [ItemError] = []
        var omitted = 0

        mutating func add(_ error: @autoclosure () -> ItemError) {
            if kept.count >= InputDetect.maxItemErrors {
                omitted += 1
                return
            }
            kept.append(error())
        }
    }

    // MARK: - Helpers

    /// A safe display form for a payload, so an error can name the item
    /// without exposing the secret. A link, or unrecognized text holding a link
    /// or made only of ASCII letters and digits grouped by spaces, tabs, `-` or
    /// `=`, shows its kind and length in characters; anything else shows its
    /// kind and first four characters.
    static func redact(_ kind: InputKind, _ raw: String) -> String {
        let trimmed = GoText.trimSpace(raw)
        let scalars = trimmed.unicodeScalars
        if scalars.isEmpty { return kind.name }
        if kind == .migration || kind == .otpauth || kind == .setupKey || (kind == .invalid && looksSecret(trimmed)) {
            let count = scalars.count
            return "\(kind.name) (\(count) \(count == 1 ? "character" : "characters"))"
        }
        var prefix = String(String.UnicodeScalarView(scalars.prefix(4)))
        if scalars.dropFirst(4).first != nil { prefix += "…" }
        return kind.name + " " + prefix
    }

    private static func looksSecret(_ text: String) -> Bool {
        var last2: UInt8 = 0
        var last1: UInt8 = 0
        for c in text.utf8 {
            if last2 == UInt8(ascii: ":"), last1 == UInt8(ascii: "/"), c == UInt8(ascii: "/") { return true }
            (last2, last1) = (last1, c)
        }
        var hasAlnum = false
        for c in text.utf8 {
            switch c {
            case UInt8(ascii: "A")...UInt8(ascii: "Z"), UInt8(ascii: "a")...UInt8(ascii: "z"),
                 UInt8(ascii: "0")...UInt8(ascii: "9"):
                hasAlnum = true
            case UInt8(ascii: " "), UInt8(ascii: "\t"), UInt8(ascii: "-"), UInt8(ascii: "="):
                continue
            default:
                return false
            }
        }
        return hasAlnum
    }

    /// A TOTP account from a bare base32 setup key with the spec defaults. The
    /// key already passed `isLikelyBase32Secret`, so the decode cannot fail.
    private static func setupKeyAccount(_ key: String) -> Account {
        let secret = (try? Base32.decode(stripSpacesDashes(key))) ?? Data()
        return Account(id: "", type: .totp, issuer: "", account: "",
                       secret: secret, algorithm: "SHA1", digits: 6, period: 30)
    }

    private static func stripSpacesDashes(_ s: String) -> String {
        String(String.UnicodeScalarView(s.unicodeScalars.filter { $0 != " " && $0 != "-" }))
    }

    /// Go `strings.Count`: non-overlapping occurrences of a non-empty needle.
    private static func countOccurrences(_ hay: [UInt8], of needle: [UInt8]) -> Int {
        var count = 0
        var i = 0
        while i + needle.count <= hay.count {
            if hay[i..<(i + needle.count)].elementsEqual(needle) {
                count += 1
                i += needle.count
            } else {
                i += 1
            }
        }
        return count
    }
}
