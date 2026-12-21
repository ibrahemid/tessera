import XCTest
import TesseraCore
@testable import Tessera

final class ImportReasonTests: XCTestCase {
    private static let coreText = "core text that must not reach a person"

    private static var importerErrors: [Importers.ImporterError] {
        Importers.EncryptedSource.allCases.map { .encrypted($0, coreText) }
            + Importers.MalformedKind.allCases.map { .malformed($0, coreText) }
    }

    private static var itemKinds: [InputDetect.ItemError.Kind] {
        let kinds: [InputDetect.ItemError.Kind] = [.noInput, .tooLarge, .unrecognizedExport, .invalidMigrationLink,
                                                   .unrecognizedInput, .tooManyAccounts]
            + InputDetect.ItemError.LinkCause.allCases.map { .invalidLink($0) }
            + Importers.EncryptedSource.allCases.map { .encryptedExport($0) }
            + Importers.MalformedKind.allCases.map { .malformedExport($0) }
        XCTAssertTrue(kinds.allSatisfy(isListed))
        return kinds
    }

    /// Stops compiling when the core adds a kind the list above doesn’t name.
    private static func isListed(_ kind: InputDetect.ItemError.Kind) -> Bool {
        switch kind {
        case .noInput, .tooLarge, .encryptedExport, .malformedExport, .unrecognizedExport, .invalidMigrationLink,
             .invalidLink, .unrecognizedInput, .tooManyAccounts:
            true
        }
    }

    func testEveryImporterErrorHasAppWording() {
        for error in Self.importerErrors {
            let text = UserMessage.importReason(for: error)
            XCTAssertFalse(text.localizedCaseInsensitiveContains(Self.coreText), "\(error)")
            XCTAssertEqual(UserMessage.text(for: error, context: .add), text, "\(error)")
            assertFollowsCopyRules(text, "\(error)")
        }
    }

    func testEveryItemKindHasAppWording() {
        for kind in Self.itemKinds {
            let text = UserMessage.importReason(for: kind)
            assertFollowsCopyRules(text, "\(kind)")
        }
        for source in Importers.EncryptedSource.allCases {
            XCTAssertEqual(UserMessage.importReason(for: .encryptedExport(source)),
                           UserMessage.importReason(for: .encrypted(source, Self.coreText)), "\(source)")
        }
        for kind in Importers.MalformedKind.allCases {
            XCTAssertEqual(UserMessage.importReason(for: .malformedExport(kind)),
                           UserMessage.importReason(for: .malformed(kind, Self.coreText)), "\(kind)")
        }
    }

    func testEachEncryptedExportNamesItsApp() {
        let texts = Importers.EncryptedSource.allCases.map { UserMessage.importReason(for: .encryptedExport($0)) }
        XCTAssertEqual(Set(texts).count, texts.count)
        XCTAssertTrue(texts.allSatisfy { $0.contains(", then import that file.") })
    }

    func testRealEncryptedExportsShowNoCoreText() throws {
        let exports: [Importers.EncryptedSource: Data] = [
            .aegis: Data(#"{"db":"c2VjcmV0"}"#.utf8),
            .twoFAS: Data(#"{"servicesEncrypted":"c2VjcmV0","services":[]}"#.utf8),
            .enteAuth: Data(#"{"encryptedData":"c2VjcmV0","encryptionNonce":"bm9uY2U="}"#.utf8),
            .bitwarden: Data(#"{"encrypted":true,"data":"c2VjcmV0"}"#.utf8),
            .protonAuthenticator: Data(#"{"salt":"c2FsdA==","content":"c2VjcmV0"}"#.utf8),
            .stratum: Data("AUTHENTICATORPRO".utf8) + Data([0x00, 0x01, 0x02, 0x03]),
        ]
        XCTAssertEqual(Set(exports.keys), Set(Importers.EncryptedSource.allCases))
        for (source, data) in exports {
            do {
                _ = try Importers.parse(data)
                XCTFail("\(source) parsed")
            } catch let error as Importers.ImporterError {
                XCTAssertEqual(error.source, source)
                let text = UserMessage.text(for: error, context: .add)
                XCTAssertFalse(text.localizedCaseInsensitiveContains(error.description), "\(source)")
                XCTAssertEqual(text, UserMessage.importReason(for: .encryptedExport(source)))
            }
        }
    }

    func testRealItemErrorsShowNoCoreText() {
        let inputs = [
            "",
            "hello there",
            "otpauth://totp/Bad?secret=1",
            "otpauth-migration://offline?data=%%%",
            #"{"unknown":1}"#,
            #"{"db":"c2VjcmV0"}"#,
            "[]",
        ]
        var seen: [InputDetect.ItemError.Kind] = []
        for input in inputs {
            let report = InputDetect.parseTextReport(input)
            XCTAssertEqual(report.errors.count, 1, input)
            for e in report.errors {
                seen.append(e.kind)
                let failure = ImportItemFailure(source: "Line \(e.line)", item: e)
                XCTAssertFalse(failure.reason.localizedCaseInsensitiveContains(e.reason), "\(e.kind): \(e.reason)")
                XCTAssertTrue(e.display.isEmpty || !failure.reason.contains(e.display), "\(e.kind): \(e.display)")
                XCTAssertEqual(failure.reason, UserMessage.importReason(for: e.kind))
            }
        }
        XCTAssertEqual(seen, [.noInput, .unrecognizedInput, .invalidLink(.invalidSetupKey), .invalidMigrationLink,
                              .unrecognizedExport,
                              .encryptedExport(.aegis), .malformedExport(.noEntries)])
    }

    func testEveryAccountErrorKindHasAppWording() {
        let contexts: [UserMessage.Context] = [.unlock, .restore, .add, .scan, .settings, .save, .export]
        for kind in AccountError.Kind.allCases {
            let error = AccountError.invalid(kind, Self.coreText)
            let text = UserMessage.text(for: error)
            XCTAssertFalse(text.localizedCaseInsensitiveContains(Self.coreText), "\(kind)")
            assertFollowsCopyRules(text, "\(kind)")
            for context in contexts {
                let shown = UserMessage.text(for: error, context: context)
                XCTAssertFalse(shown.localizedCaseInsensitiveContains(Self.coreText), "\(kind) \(context)")
                assertFollowsCopyRules(shown, "\(kind) \(context)")
            }
        }
    }

    func testEachLinkCauseHasItsOwnSentence() {
        let causes = InputDetect.ItemError.LinkCause.allCases
        let texts = causes.map { UserMessage.importReason(for: .invalidLink($0)) }
        XCTAssertEqual(Set(texts).count, causes.count)
        for (cause, text) in zip(causes, texts) where cause != .malformed {
            XCTAssertNotEqual(text, UserMessage.importReason(for: .invalidLink(.malformed)), "\(cause)")
        }
    }

    func testRealLinkErrorsShowNoCoreText() {
        let key = "JBSWY3DPEHPK3PXP"
        let links: [(String, InputDetect.ItemError.LinkCause)] = [
            ("otpauth://totp/%zz:A?secret=\(key)", .malformed),
            ("otpauth://totp/A", .missingSetupKey),
            ("otpauth://totp/A?secret=1", .invalidSetupKey),
            ("otpauth://yandex/A?secret=\(key)", .unsupportedType),
            ("otpauth://totp/A?secret=\(key)&algorithm=MD5", .unsupportedAlgorithm),
            ("otpauth://totp/A?secret=\(key)&digits=9", .unsupportedDigits),
            ("otpauth://totp/A?secret=\(key)&period=0", .unsupportedPeriod),
            ("otpauth://hotp/A?secret=\(key)&counter=-1", .unsupportedCounter),
            ("otpauth://hotp/A?secret=\(key)", .missingCounter),
            ("otpauth://totp/X:A?secret=\(key)&issuer=Y", .issuerMismatch),
        ]
        XCTAssertEqual(Set(links.map(\.1)), Set(InputDetect.ItemError.LinkCause.allCases))
        for (link, cause) in links {
            let errors = InputDetect.parseTextReport(link).errors
            XCTAssertEqual(errors.map(\.kind), [.invalidLink(cause)], link)
            for e in errors {
                let failure = ImportItemFailure(source: "Line \(e.line)", item: e)
                XCTAssertFalse(failure.reason.localizedCaseInsensitiveContains(e.reason), "\(cause): \(e.reason)")
                XCTAssertEqual(failure.reason, UserMessage.importReason(for: e.kind))
            }
        }
    }

    func testTheAccountCapHasOneSentence() {
        let text = UserMessage.tooManyAccounts
        XCTAssertFalse(text.localizedCaseInsensitiveContains(TooManyAccountsError().description))
        XCTAssertFalse(text.localizedCaseInsensitiveContains("input is larger than"))
        XCTAssertEqual(UserMessage.importReason(for: .tooManyAccounts), text)
        XCTAssertEqual(UserMessage.importReason(for: .malformed(.tooManyAccounts, TooManyAccountsError().description)), text)
        XCTAssertTrue(text.contains(Account.maxPerInput.formatted()))
    }

    private func assertFollowsCopyRules(_ text: String, _ message: String,
                                        file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(text.isEmpty, message, file: file, line: line)
        XCTAssertTrue(text.hasSuffix("."), message, file: file, line: line)
        for banned in ["...", "—", "!", "'", "otpauth"] {
            XCTAssertFalse(text.contains(banned), "\(banned) in \(message)", file: file, line: line)
        }
    }
}
