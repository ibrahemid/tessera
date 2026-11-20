import XCTest
import Foundation
@testable import TesseraCore

final class VaultFormatTests: XCTestCase {
    private func vaultText() throws -> String {
        let account = Account(id: "a1", type: .totp, issuer: "Example", account: "me@example.com",
                              secret: Data(repeating: 7, count: 20))
        let envelope = try Envelope.create(accounts: [account], passphrase: "test-passphrase-1", argon2: XorArgon2())
        return String(decoding: try envelope.encoded(), as: UTF8.self)
    }

    private func replacing(_ field: String, with value: String) throws -> Data {
        let text = try vaultText()
        let pattern = "\"\(field)\"\\s*:\\s*(\"[^\"]*\"|[0-9]+)"
        guard let range = text.range(of: pattern, options: .regularExpression) else {
            XCTFail("no \(field) in the vault")
            return Data()
        }
        return Data(text.replacingCharacters(in: range, with: "\"\(field)\":\(value)").utf8)
    }

    func testAVaultThatReadsIsNotNewer() throws {
        XCTAssertFalse(Envelope.isNewerFormat(Data(try vaultText().utf8)))
    }

    func testAVersionAboveTheNewestIsNewer() throws {
        for version in ["\(Envelope.newestVersion + 1)", "10", "999999999999999999"] {
            let data = try replacing("version", with: version)
            XCTAssertThrowsError(try Envelope.decode(data))
            XCTAssertTrue(Envelope.isNewerFormat(data), version)
        }
    }

    func testAnUnknownAEADIsNewer() throws {
        let data = try replacing("aead", with: "\"aes-256-gcm-siv\"")
        XCTAssertThrowsError(try Envelope.decode(data)) {
            guard case VaultError.unsupportedAEAD = $0 else { return XCTFail("\($0)") }
        }
        XCTAssertTrue(Envelope.isNewerFormat(data))
    }

    func testAVersionThatIsNoWholeNumberAboveTheNewestIsDamaged() throws {
        for version in ["0", "-3", "3.0", "3e0", "03", "\"3\"", "null", "true", "9999999999999999999"] {
            XCTAssertFalse(Envelope.isNewerFormat(try replacing("version", with: version)), version)
        }
    }

    func testBytesThatAreNoVaultAreDamaged() {
        for text in ["", "{", "[]", "{\"version\":3", "{\"aead\":\"x\"}", "not json"] {
            XCTAssertFalse(Envelope.isNewerFormat(Data(text.utf8)), text)
        }
    }

    func testANewerVersionWithAnotherAEADIsNewer() throws {
        let text = String(decoding: try replacing("aead", with: "\"aes-256-gcm-siv\""), as: UTF8.self)
        let data = Data(text.replacingOccurrences(of: #""version"\s*:\s*\d+"#, with: "\"version\":3",
                                                  options: .regularExpression).utf8)
        XCTAssertTrue(Envelope.isNewerFormat(data))
    }
}
