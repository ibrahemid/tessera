import XCTest
@testable import TesseraCore

/// The accounts cap of `/spec/otpauth.md` (input limits), case for case with
/// the Go `cap_test.go` suites.
final class LimitTests: XCTestCase {

    private static let secret = "JBSWY3DPEHPK3PXP"
    private static let link = "otpauth://totp/A?secret=JBSWY3DPEHPK3PXP"
    private static let setupKey = "ZB573K4APD63E6RLD3WAHI3QFZ35RLEP"
    private static let tooManyText = "input has more than 100000 accounts"

    struct CapFormat {
        let name: String
        let prefix: String, sep: String, suffix: String
        let entry: String, bad: String, broken: String
        var zip = false

        func build(_ entries: [String]) -> [UInt8] {
            let body = Array((prefix + entries.joined(separator: sep) + suffix).utf8)
            return zip ? LimitTests.storedZip(body) : body
        }
    }

    private static func onePUX(_ totp: String) -> String {
        #"{"details":{"sections":[{"fields":[{"value":{"totp":""# + totp + #""}}]}]},"overview":{"title":"A"}}"#
    }

    static let formats: [CapFormat] = [
        CapFormat(name: "2FAS", prefix: #"{"services":["#, sep: ",", suffix: "]}",
                  entry: #"{"name":"A","secret":"\#(secret)","otp":{"tokenType":"TOTP"}}"#,
                  bad: #"{"name":"A","secret":"\#(secret)","otp":{"tokenType":"NOPE"}}"#, broken: #"{"name":1}"#),
        CapFormat(name: "Aegis", prefix: #"{"version":1,"db":{"version":3,"entries":["#, sep: ",", suffix: "]}}",
                  entry: #"{"type":"totp","name":"a","info":{"secret":"\#(secret)"}}"#,
                  bad: #"{"type":"nope","name":"a","info":{"secret":"\#(secret)"}}"#, broken: #"{"name":1}"#),
        CapFormat(name: "andOTP", prefix: "[", sep: ",", suffix: "]",
                  entry: #"{"secret":"\#(secret)","issuer":"A","label":"a","type":"TOTP"}"#,
                  bad: #"{"secret":"\#(secret)","issuer":"A","label":"a","type":"NOPE"}"#, broken: #"{"issuer":1}"#),
        CapFormat(name: "Raivo", prefix: "[", sep: ",", suffix: "]",
                  entry: #"{"issuer":"A","secret":"\#(secret)","kind":"TOTP"}"#,
                  bad: #"{"issuer":"A","secret":"\#(secret)","kind":"NOPE"}"#, broken: #"{"issuer":1}"#),
        CapFormat(name: "Bitwarden", prefix: #"{"folders":[],"items":["#, sep: ",", suffix: "]}",
                  entry: #"{"name":"A","login":{"totp":"\#(secret)"}}"#,
                  bad: #"{"name":"A","login":{"totp":"otpauth://nope"}}"#, broken: #"{"name":1}"#),
        CapFormat(name: "Bitwarden Authenticator", prefix: #"{"items":["#, sep: ",", suffix: "]}",
                  entry: #"{"name":"A","login":{"totp":"\#(secret)"}}"#,
                  bad: #"{"name":"A","login":{"totp":"otpauth://nope"}}"#, broken: #"{"name":1}"#),
        CapFormat(name: "Proton Authenticator", prefix: #"{"version":1,"entries":["#, sep: ",", suffix: "]}",
                  entry: #"{"content":{"uri":"otpauth://totp/A?secret=\#(secret)","entry_type":"Totp","name":"A"}}"#,
                  bad: #"{"content":{"uri":"otpauth://nope","entry_type":"Totp","name":"A"}}"#,
                  broken: #"{"content":{"name":1}}"#),
        CapFormat(name: "FreeOTP+", prefix: #"{"tokenOrder":[],"tokens":["#, sep: ",", suffix: "]}",
                  entry: #"{"issuerExt":"A","label":"a","type":"TOTP","algo":"SHA1","secret":[72,101,108,108,111],"digits":6,"period":30}"#,
                  bad: #"{"issuerExt":"A","label":"a","type":"NOPE","algo":"SHA1","secret":[72,101,108,108,111],"digits":6,"period":30}"#,
                  broken: #"{"issuerExt":1}"#),
        CapFormat(name: "Stratum", prefix: #"{"Authenticators":["#, sep: ",", suffix: "]}",
                  entry: #"{"Type":2,"Issuer":"A","Secret":"\#(secret)","Digits":6,"Period":30}"#,
                  bad: #"{"Type":9,"Issuer":"A","Secret":"\#(secret)","Digits":6,"Period":30}"#, broken: #"{"Issuer":1}"#),
        CapFormat(name: "1Password", prefix: #"{"accounts":[{"vaults":[{"items":["#, sep: ",", suffix: "]}]}]}",
                  entry: onePUX(secret), bad: onePUX("otpauth://nope"), broken: #"{"overview":{"title":1}}"#),
        CapFormat(name: "1Password archive", prefix: #"{"accounts":[{"vaults":[{"items":["#, sep: ",", suffix: "]}]}]}",
                  entry: onePUX(secret), bad: onePUX("otpauth://nope"), broken: #"{"overview":{"title":1}}"#, zip: true),
        CapFormat(name: "1Password CSV", prefix: "Title,Url,Username,Password,OTPAuth,Favorite,Archived,Tags,Notes\n",
                  sep: "\n", suffix: "\n", entry: "A,,,," + secret, bad: "A,,,,otpauth://nope", broken: "\"A"),
        CapFormat(name: "Apple Passwords CSV", prefix: "Title,URL,Username,Password,Notes,OTPAuth\n",
                  sep: "\n", suffix: "\n", entry: "A,,,,," + secret, bad: "A,,,,,otpauth://nope", broken: "\"A"),
    ]

    /// A zip holding `export.data` stored, as Go's `zip.Writer` writes one.
    private static func storedZip(_ data: [UInt8]) -> [UInt8] {
        func u16(_ v: Int) -> [UInt8] { [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF)] }
        func u32(_ v: UInt32) -> [UInt8] { u16(Int(v & 0xFFFF)) + u16(Int(v >> 16)) }
        let name = Array("export.data".utf8)
        let size = UInt32(data.count)
        let fields = u16(0) + u16(0) + u16(0) + u32(ZipArchive.crc32(data)) + u32(size) + u32(size)
            + u16(name.count) + u16(0)
        let local = u32(0x0403_4B50) + u16(20) + u16(0) + fields + name + data
        let directory = u32(0x0201_4B50) + u16(20) + u16(20) + u16(0) + fields
            + u16(0) + u16(0) + u16(0) + u32(0) + u32(0) + name
        return local + directory + u32(0x0605_4B50) + u16(0) + u16(0) + u16(1) + u16(1)
            + u32(UInt32(directory.count)) + u32(UInt32(local.count)) + u16(0)
    }

    private func failure(_ f: CapFormat, _ entries: [String], limit: Int) -> Importers.ImporterError? {
        guard case .failure(_, let error)? = Importers.detect(f.build(entries), limit: limit) else { return nil }
        return error
    }

    func testEachFormatFailsAtTheFirstAccountPastTheLimit() {
        let limit = 3
        for f in Self.formats {
            let full = Array(repeating: f.entry, count: limit)
            if case .success(let found)? = Importers.detect(f.build(full), limit: limit) {
                XCTAssertEqual(found.accounts.count, limit, f.name)
            } else {
                XCTFail("\(f.name): at the limit")
            }
            let past = full + [f.entry]
            XCTAssertEqual(failure(f, past, limit: limit), .tooManyAccounts, "\(f.name): past the limit")
            XCTAssertEqual(failure(f, past + [f.bad], limit: limit), .tooManyAccounts,
                           "\(f.name): an entry error after the cap")
            let before = failure(f, [f.bad] + past, limit: limit)
            XCTAssertNotNil(before, f.name)
            XCTAssertNotEqual(before?.kind, .tooManyAccounts, "\(f.name): an entry error before the cap")
            let broken = failure(f, past + [f.broken], limit: limit)
            XCTAssertNotNil(broken, f.name)
            XCTAssertNotEqual(broken?.kind, .tooManyAccounts, "\(f.name): a check error after the cap")
        }
    }

    func testParseCapsAnExportAtMaxPerInput() throws {
        let f = Self.formats[3]
        let atCap = Array(repeating: f.entry, count: Account.maxPerInput)
        XCTAssertEqual(try Importers.parse(Data(f.build(atCap)))?.accounts.count, Account.maxPerInput)
        XCTAssertThrowsError(try Importers.parse(Data(f.build(atCap + [f.entry])))) { error in
            XCTAssertEqual(error as? Importers.ImporterError, .tooManyAccounts)
            XCTAssertEqual("\(error)", Self.tooManyText)
        }
        XCTAssertEqual(Importers.ImporterError.tooManyAccounts.kind, .tooManyAccounts)
        XCTAssertEqual(TooManyAccountsError().description, Self.tooManyText)
        XCTAssertEqual(Account.maxPerInput, 100_000)
    }

    // MARK: - Migration

    private static func migrationParam(_ secret: String) -> [UInt8] {
        [0x0A, UInt8(secret.utf8.count)] + Array(secret.utf8) + [0x12, 0x01, 0x61, 0x30, 0x02]
    }

    private static func migrationLink(_ params: [[UInt8]], trailing: [UInt8] = []) -> String {
        var payload: [UInt8] = []
        for p in params { payload += [0x0A, UInt8(p.count)] + p }
        payload += trailing
        return "otpauth-migration://offline?data="
            + GoURL.escape(Data(payload).base64EncodedString(), .queryComponent)
    }

    private static func migrationParams(_ n: Int) -> [[UInt8]] {
        Array(repeating: migrationParam("0123456789"), count: n)
    }

    private func migrationMessage(_ uri: String, limit: Int) -> String? {
        do { _ = try Migration.parse(uri, limit: limit); return nil } catch { return Importers.message(error) }
    }

    func testMigrationFailsAtTheFirstParameterPastTheLimit() throws {
        let limit = 3
        XCTAssertEqual(try Migration.parse(Self.migrationLink(Self.migrationParams(limit)), limit: limit).count, limit)
        XCTAssertThrowsError(try Migration.parse(Self.migrationLink(Self.migrationParams(limit + 1)), limit: limit)) {
            XCTAssertTrue($0 is TooManyAccountsError)
        }
        let after = Self.migrationParams(limit + 1) + [Self.migrationParam("")]
        XCTAssertThrowsError(try Migration.parse(Self.migrationLink(after), limit: limit)) {
            XCTAssertTrue($0 is TooManyAccountsError, "an empty secret after the cap")
        }
        let at = Self.migrationParams(limit) + [Self.migrationParam("")] + Self.migrationParams(1)
        XCTAssertEqual(migrationMessage(Self.migrationLink(at), limit: limit),
                       "migration: otp parameter 3: empty secret")
        let before = Self.migrationParams(1) + [Self.migrationParam("")] + Self.migrationParams(limit)
        XCTAssertEqual(migrationMessage(Self.migrationLink(before), limit: limit),
                       "migration: otp parameter 1: empty secret")
        let wire = Self.migrationLink(Self.migrationParams(limit + 1), trailing: [0x0A, 0x05])
        XCTAssertEqual(migrationMessage(wire, limit: limit), "migration: malformed otp_parameters: unexpected EOF")
    }

    func testMigrationFailsPastMaxPerInput() throws {
        XCTAssertEqual(try Migration.parse(Self.migrationLink(Self.migrationParams(Account.maxPerInput))).count,
                       Account.maxPerInput)
        XCTAssertThrowsError(try Migration.parse(Self.migrationLink(Self.migrationParams(Account.maxPerInput + 1)))) {
            XCTAssertEqual($0 as? TooManyAccountsError, TooManyAccountsError())
            XCTAssertEqual(Importers.message($0), Self.tooManyText)
        }
    }

    // MARK: - Text

    private func assertTooMany(_ report: (accounts: [Account], errors: [InputDetect.ItemError], omittedErrors: Int),
                               line: Int, _ name: String, file: StaticString = #filePath, lineNumber: UInt = #line) {
        XCTAssertTrue(report.accounts.isEmpty, name, file: file, line: lineNumber)
        XCTAssertEqual(report.omittedErrors, 0, name, file: file, line: lineNumber)
        XCTAssertEqual(report.errors.count, 1, name, file: file, line: lineNumber)
        XCTAssertEqual(report.errors.first?.kind, .tooManyAccounts, name, file: file, line: lineNumber)
        XCTAssertEqual(report.errors.first?.reason, Self.tooManyText, name, file: file, line: lineNumber)
        XCTAssertEqual(report.errors.first?.line, line, name, file: file, line: lineNumber)
    }

    func testTextCountsAccountsAcrossLines() {
        let limit = 3
        let export = #"[{"issuer":"A","secret":"JBSWY3DPEHPK3PXP","kind":"TOTP"},{"issuer":"B","secret":"JBSWY3DPEHPK3PXP","kind":"TOTP"},{"issuer":"C","secret":"JBSWY3DPEHPK3PXP","kind":"TOTP"}]"#
        let cases: [(String, String, Int)] = [
            ("links", String(repeating: Self.link + "\n", count: 4), 4),
            ("setup keys", String(repeating: Self.setupKey + "\n", count: 4), 4),
            ("migration line", Self.link + "\n" + Self.setupKey + "\n" + Self.migrationLink(Self.migrationParams(2)), 3),
            ("export line", Self.link + "\n" + export, 2),
            ("errors before the cap",
             "junk\n" + String(repeating: Self.link + "\n", count: 3) + "otpauth://nope\n" + Self.setupKey + "\njunk", 6),
        ]
        for (name, text, line) in cases {
            assertTooMany(InputDetect.parseTextReport(text, limit: limit), line: line, name)
        }
        let at = InputDetect.parseTextReport(String(repeating: Self.link + "\n", count: 3) + "junk", limit: limit)
        XCTAssertEqual(at.accounts.count, limit)
        XCTAssertEqual(at.errors.map(\.kind), [.unrecognizedInput])
    }

    func testTextCapsAWholeInput() {
        let export = #"[{"issuer":"A","secret":"JBSWY3DPEHPK3PXP","kind":"TOTP"},"# + "\n"
            + #"{"issuer":"B","secret":"JBSWY3DPEHPK3PXP","kind":"TOTP"}]"#
        let whole = InputDetect.parseTextReport(export, limit: 1)
        assertTooMany(whole, line: 1, "a whole-blob export")
        XCTAssertEqual(whole.errors.first?.display, InputDetect.redact(.exportJSON, "Raivo"))

        let link = Self.migrationLink(Self.migrationParams(3))
        let cut = link.index(link.startIndex, offsetBy: 30)
        let wrapped = "\n\n" + link[..<cut] + "\n" + link[cut...]
        assertTooMany(InputDetect.parseTextReport(wrapped, limit: 2), line: 3, "a wrapped migration link")
        let fits = InputDetect.parseTextReport(wrapped, limit: 3)
        XCTAssertEqual(fits.accounts.count, 3)
        XCTAssertTrue(fits.errors.isEmpty)

        assertTooMany(InputDetect.parseTextReport("otpauth://totp/A?\nsecret=JBSWY3DPEHPK3PXP", limit: 0),
                      line: 1, "a wrapped link")
    }

    func testTextCapsAtMaxPerInput() {
        let atCap = InputDetect.parseTextReport(String(repeating: Self.setupKey + "\n", count: Account.maxPerInput))
        XCTAssertEqual(atCap.accounts.count, Account.maxPerInput)
        XCTAssertTrue(atCap.errors.isEmpty)
        let past = InputDetect.parseText(String(repeating: Self.setupKey + "\n", count: Account.maxPerInput + 1))
        assertTooMany((past.accounts, past.errors, 0), line: Account.maxPerInput + 1, "setup keys past the cap")
    }

    func testTextSizesItsAccountsByLine() {
        let count = 20000
        let input = Array(repeating: Self.setupKey, count: count).joined(separator: "\n")
        // Holds reservations until the allocator stops handing back larger blocks freed by earlier tests.
        var held: [[Account]] = []
        repeat {
            var reserved: [Account] = []
            reserved.reserveCapacity(count)
            held.append(reserved)
        } while (held.last?.capacity ?? 0) >= count + count / 50 && held.count < 16
        let report = InputDetect.parseTextReport(input)
        withExtendedLifetime(held) {}
        XCTAssertEqual(report.accounts.count, count)
        XCTAssertLessThan(report.accounts.capacity, count + count / 50)
    }
}
