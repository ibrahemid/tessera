import XCTest
import Foundation
@testable import TesseraCore

final class AccountErrorKindTests: XCTestCase {

    private static let key = "JBSWY3DPEHPK3PXP"

    private func base(_ change: (inout Account) -> Void = { _ in }) -> Account {
        var a = Account(id: "u", type: .totp, issuer: "ACME", account: "a", secret: Data("x".utf8))
        change(&a)
        return a
    }

    private func failure(_ body: () throws -> Void, file: StaticString = #filePath,
                         line: UInt = #line) -> (AccountError.Kind, String)? {
        do {
            try body()
            XCTFail("no error", file: file, line: line)
        } catch let e as AccountError {
            return (e.kind, e.description)
        } catch {
            XCTFail("\(error) is not an AccountError", file: file, line: line)
        }
        return nil
    }

    func testValidateNamesEachCauseAndKeepsItsText() {
        let cases: [(AccountError.Kind, String, (inout Account) -> Void)] = [
            (.unknownType, #"account "u": invalid type "push""#, { $0.type = .unrecognized("push") }),
            (.emptyID, "account: empty id", { $0.id = "" }),
            (.missingSecret, #"account "u": empty secret"#, { $0.secret = Data() }),
            (.unsupportedAlgorithm, #"account "u": invalid algorithm "MD5""#, { $0.algorithm = "MD5" }),
            (.unsupportedDigits, #"account "u": digits must be 6-8, got 9"#, { $0.digits = 9 }),
            (.unsupportedPeriod, #"account "u": period must be positive, got 0"#, { $0.period = 0 }),
            (.unsupportedCounter, #"account "u": counter outside 0..9223372036854775806, got -1"#,
             { $0.counter = -1 }),
            (.invalidHandle, #"account "u": invalid handle "Bad""#, { $0.handle = "Bad" }),
            (.negativeDeletedAt, #"account "u": deleted_at must not be negative, got -1"#, { $0.deletedAt = -1 }),
            (.negativeOrder, #"account "u": order must not be negative, got -1"#, { $0.order = -1 }),
        ]
        for (kind, text, change) in cases {
            let a = base(change)
            let got = failure { try a.validate() }
            XCTAssertEqual(got?.0, kind, text)
            XCTAssertEqual(got?.1, text)
        }
    }

    func testHandleUniquenessNamesEachCause() {
        let bad = failure { try Handles.checkUniqueness([self.base { $0.handle = "Bad" }]) }
        XCTAssertEqual(bad?.0, .invalidHandle)
        XCTAssertEqual(bad?.1, #"account "u": invalid handle "Bad""#)
        let twice = failure {
            try Handles.checkUniqueness([self.base { $0.handle = "gh" }, self.base { $0.id = "v"; $0.handle = "gh" }])
        }
        XCTAssertEqual(twice?.0, .duplicateHandle)
        XCTAssertEqual(twice?.1, #"duplicate handle "gh" on accounts "u" and "v""#)
    }

    func testCodeChecksNameEachCause() {
        let now = Date(timeIntervalSince1970: 59)
        XCTAssertEqual(failure { _ = try OTP.code(for: self.base { $0.algorithm = "MD5" }, at: now) }?.0,
                       .unsupportedAlgorithm)
        XCTAssertEqual(failure { _ = try OTP.code(for: self.base { $0.secret = Data() }, at: now) }?.0,
                       .missingSecret)
        XCTAssertEqual(failure { _ = try OTP.code(for: self.base { $0.digits = 9 }, at: now) }?.0,
                       .unsupportedDigits)
        XCTAssertEqual(failure { _ = try OTP.code(for: self.base { $0.period = 0 }, at: now) }?.0,
                       .unsupportedPeriod)
        XCTAssertEqual(failure { _ = try OTP.code(for: self.base { $0.type = .hotp; $0.counter = -1 }, at: now) }?.0,
                       .unsupportedCounter)
        XCTAssertEqual(failure { _ = try OTP.decodeSteamSecret("%%") }?.0, .invalidSecret)
        XCTAssertEqual(failure { _ = try Base32.decode("1") }?.0, .invalidSecret)
    }

    func testMigrationLinkErrorsAreOneKind() {
        for uri in ["otpauth-migration://offline?data=%%%", "otpauth-migration://other?data=AA",
                    "otpauth-migration://offline", "http://offline?data=AA"] {
            XCTAssertEqual(failure { _ = try Migration.parse(uri) }?.0, .invalidMigrationLink, uri)
        }
    }

    private static let linkCases: [(String, InputDetect.ItemError.LinkCause, AccountError.Kind)] = [
        ("otpauth://totp/A?secret=\(key)&issuer=%zz", .malformed, .invalidLink),
        ("otpauth://totp/%zz:A?secret=\(key)", .malformed, .invalidLink),
        ("otpauth://totp/A", .missingSetupKey, .missingSecret),
        ("otpauth://totp/A?secret=1", .invalidSetupKey, .invalidSecret),
        ("otpauth://yandex/A?secret=\(key)", .unsupportedType, .unsupportedType),
        ("otpauth://totp/A?secret=\(key)&algorithm=MD5", .unsupportedAlgorithm, .unsupportedAlgorithm),
        ("otpauth://totp/A?secret=\(key)&digits=9", .unsupportedDigits, .unsupportedDigits),
        ("otpauth://steam/A?secret=\(key)&digits=6", .unsupportedDigits, .unsupportedDigits),
        ("otpauth://totp/A?secret=\(key)&period=0", .unsupportedPeriod, .unsupportedPeriod),
        ("otpauth://hotp/A?secret=\(key)&counter=-1", .unsupportedCounter, .unsupportedCounter),
        ("otpauth://hotp/A?secret=\(key)", .missingCounter, .missingCounter),
        ("otpauth://totp/X:A?secret=\(key)&issuer=Y", .issuerMismatch, .issuerMismatch),
    ]

    func testEachLinkCauseComesFromItsLink() {
        for (uri, cause, kind) in Self.linkCases {
            let got = failure { _ = try OTPAuth.parse(uri) }
            XCTAssertEqual(got?.0, kind, uri)
            let report = InputDetect.parseTextReport(uri)
            XCTAssertTrue(report.accounts.isEmpty, uri)
            XCTAssertEqual(report.errors.map(\.kind), [.invalidLink(cause)], uri)
            XCTAssertEqual(report.errors.first?.reason, got?.1, uri)
        }
        XCTAssertEqual(Set(Self.linkCases.map { $0.1 }), Set(InputDetect.ItemError.LinkCause.allCases))
    }

    func testEveryAccountKindHasALinkCause() {
        for kind in AccountError.Kind.allCases {
            let cause = InputDetect.ItemError.LinkCause(AccountError.invalid(kind, "x"))
            let linkOnly: Set<AccountError.Kind> = [.invalidLink, .invalidMigrationLink, .emptyID, .invalidHandle,
                                                    .duplicateHandle, .negativeDeletedAt, .negativeOrder]
            XCTAssertEqual(cause == .malformed, linkOnly.contains(kind), "\(kind)")
        }
        XCTAssertEqual(InputDetect.ItemError.LinkCause(CocoaError(.fileReadUnknown)), .malformed)
    }

    func testTheRemainingAllowanceCapsAText() {
        let lines = String(repeating: "otpauth://totp/A?secret=\(Self.key)\n", count: 3)
        let fits = InputDetect.parseTextReport(lines, limit: 3)
        XCTAssertEqual(fits.accounts.count, 3)
        XCTAssertTrue(fits.errors.isEmpty)
        let past = InputDetect.parseTextReport(lines, limit: 2)
        XCTAssertTrue(past.accounts.isEmpty)
        XCTAssertEqual(past.errors.map(\.kind), [.tooManyAccounts])
        XCTAssertEqual(past.errors.first?.line, 3)
        let none = InputDetect.parseTextReport("nope", limit: 0)
        XCTAssertEqual(none.errors.map(\.kind), [.unrecognizedInput])
    }
}
