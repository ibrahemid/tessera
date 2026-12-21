import XCTest
import Foundation
@testable import TesseraCore

/// Ports go/internal/importers/quote_test.go.
final class ImportersQuoteTests: XCTestCase {

    private static let long = String(repeating: "X", count: 32)

    func testImporterErrorsBoundQuotedValues() {
        let long = Self.long
        let cases: [(String, String)] = [
            (#"[{"secret":"JBSWY3DPEHPK3PXP","issuer":"i","label":"a","type":""# + long + #""}]"#,
             #"andotp entry "i": unsupported account type "XXXXXXXXXXXXXXXX"… (32 bytes)"#),
            (#"[{"secret":"JBSWY3DPEHPK3PXP","issuer":""# + long + #"","label":"a","type":"TOTP","algorithm":""# + long + #""}]"#,
             #"andotp entry "XXXXXXXXXXXXXXXX"… (32 bytes): unsupported algorithm "XXXXXXXXXXXXXXXX"… (32 bytes)"#),
            (#"[{"issuer":"i","secret":"JBSWY3DPEHPK3PXP","kind":"TOTP","digits":""# + long + #""}]"#,
             #"raivo entry "i": digits: not a number: "XXXXXXXXXXXXXXXX"… (32 bytes)"#),
        ]
        for (input, want) in cases {
            XCTAssertThrowsError(try Importers.parse(Data(input.utf8)), input) { error in
                XCTAssertEqual("\(error)", want, input)
            }
        }
    }

    func testImporterErrorsQuoteJSONDecodedText() {
        let cases: [([UInt8], String)] = [
            (Array(#"[{"secret":"JBSWY3DPEHPK3PXP","issuer":"i","label":"a","type":"aaaaaaaaaaaaa\udc00zzzz"}]"#.utf8),
             "andotp entry \"i\": unsupported account type \"aaaaaaaaaaaaa\u{FFFD}\"\u{2026} (20 bytes)"),
            (Array(#"[{"secret":"JBSWY3DPEHPK3PXP","issuer":"aaaaaaaaaaaaa"#.utf8) + [0x80, 0x80, 0x80, 0x80]
                + Array(#"zzzz","label":"a","type":"x"}]"#.utf8),
             "andotp entry \"aaaaaaaaaaaaa\u{FFFD}\"\u{2026} (29 bytes): unsupported account type \"x\""),
        ]
        for (input, want) in cases {
            XCTAssertThrowsError(try Importers.parse(Data(input))) { error in
                XCTAssertEqual("\(error)", want)
            }
        }
    }

    func testImporterErrorsNeverQuoteTheSecret() {
        let secret = "JBSWY3DPEHPK3PX1ZZZZ"
        let inputs = [
            #"[{"secret":""# + secret + #"","issuer":"i","label":"a","type":"TOTP"}]"#,
            #"[{"issuer":"i","secret":""# + secret + #"","kind":"TOTP"}]"#,
            #"{"version":1,"db":{"version":3,"entries":[{"type":"totp","name":"a","info":{"secret":""# + secret + #""}}]}}"#,
            #"{"services":[{"name":"A","secret":""# + secret + #"","otp":{"tokenType":"TOTP"}}]}"#,
            #"{"items":[{"name":"A","login":{"totp":""# + secret + #""}}]}"#,
            "Title,Url,Username,Password,OTPAuth,Favorite,Archived,Tags,Notes\nA,,,," + secret + ",,,,\n",
        ]
        for input in inputs {
            XCTAssertThrowsError(try Importers.parse(Data(input.utf8)), input) { error in
                XCTAssertFalse("\(error)".contains(secret), "\(error)")
                XCTAssertFalse("\(error)".contains("JBSWY"), "\(error)")
            }
        }
    }
}
