import CryptoKit
import Foundation
import TesseraCore
import XCTest
@testable import Tessera

final class WrapFingerprintTests: XCTestCase {
    private func vectorWrap(p: UInt8 = 4) -> VaultWrap {
        VaultWrap(type: "passphrase", kdf: "argon2id", params: Argon2Params(v: 1, m: 131072, t: 3, p: p),
                  salt: Data(0..<16).base64EncodedString(), se_key: nil,
                  nonce: Data(16..<40).base64EncodedString(), ct: Data(40..<88).base64EncodedString())
    }

    private func sealed(_ passphrases: [String]) throws -> (Envelope, Data) {
        var (envelope, dek) = try Envelope.createUnwrapped(accounts: [VaultFixture.account("a", issuer: "x")])
        for passphrase in passphrases {
            var single = envelope
            try single.setPassphraseWrap(dek: dek, passphrase: passphrase, argon2: TestArgon2())
            envelope.wraps.append(single.wraps[single.wraps.count - 1])
        }
        return (envelope, dek)
    }

    func testMatchesSpecVector() throws {
        let decoded = try Envelope.decode(Data("""
        {"version":1,"aead":"xchacha20poly1305","wraps":[{"type":"passphrase","kdf":"argon2id",\
        "params":{"v":1,"m":131072,"t":3,"p":4},"salt":"AAECAwQFBgcICQoLDA0ODw==",\
        "nonce":"EBESExQVFhcYGRobHB0eHyAhIiMkJSYn",\
        "ct":"KCkqKywtLi8wMTIzNDU2Nzg5Ojs8PT4/QEFCQ0RFRkdISUpLTE1OT1BRUlNUVVZX"}],\
        "payload":{"nonce":"EBESExQVFhcYGRobHB0eHyAhIiMkJSYn","ct":"AAAA"}}
        """.utf8))
        XCTAssertEqual(vectorWrap().fingerprint, "10b3ffab89b8d7526d0e7b0aeb5d49690a8270e71e3d4090373e61362af411c9")
        XCTAssertEqual(decoded.wraps[0].fingerprint, vectorWrap().fingerprint)
        XCTAssertEqual(vectorWrap(p: 5).fingerprint, "6f73c5d56af4a30b207f8198fe0b29c5bfdcdd0b1c667662c37ea76c333271ee")
    }

    func testCoversEveryField() throws {
        let base = try XCTUnwrap(vectorWrap().fingerprint)
        let other16 = Data(repeating: 9, count: 16).base64EncodedString()
        let other24 = Data(repeating: 9, count: 24).base64EncodedString()
        let changes: [(String, (inout VaultWrap) -> Void)] = [
            ("kdf", { $0.kdf = "argon2i" }),
            ("kdf absent", { $0.kdf = nil }),
            ("v", { $0.params?.v = 2 }),
            ("v negative", { $0.params?.v = -1 }),
            ("m", { $0.params?.m = 65536 }),
            ("t", { $0.params?.t = 4 }),
            ("p", { $0.params?.p = 1 }),
            ("salt", { $0.salt = other16 }),
            ("nonce", { $0.nonce = other24 }),
            ("ct", { $0.ct = Data(40..<87).base64EncodedString() }),
        ]
        var seen: Set<String> = [base]
        for (field, change) in changes {
            var wrap = vectorWrap()
            change(&wrap)
            let print = try XCTUnwrap(wrap.fingerprint, field)
            XCTAssertTrue(seen.insert(print).inserted, field)
        }
    }

    func testIgnoresUnknownMembers() throws {
        let json = """
        {"version":1,"aead":"xchacha20poly1305","wraps":[{"type":"passphrase","kdf":"argon2id",\
        "params":{"v":1,"m":131072,"t":3,"p":4,"x":7},"salt":"AAECAwQFBgcICQoLDA0ODw==",\
        "nonce":"EBESExQVFhcYGRobHB0eHyAhIiMkJSYn","note":"later",\
        "ct":"KCkqKywtLi8wMTIzNDU2Nzg5Ojs8PT4/QEFCQ0RFRkdISUpLTE1OT1BRUlNUVVZX"}],\
        "payload":{"nonce":"EBESExQVFhcYGRobHB0eHyAhIiMkJSYn","ct":"AAAA"},"x_future":1}
        """
        let decoded = try Envelope.decode(Data(json.utf8))
        XCTAssertEqual(decoded.wraps[0].fingerprint, vectorWrap().fingerprint)
        var withKey = vectorWrap()
        withKey.se_key = Data(repeating: 1, count: 16).base64EncodedString()
        XCTAssertEqual(withKey.fingerprint, vectorWrap().fingerprint)
    }

    func testOnlyPassphraseWrapsHaveFingerprints() throws {
        let secureEnclave = try VaultWrap.secureEnclave(keyID: Data(repeating: 1, count: 16),
                                                        nonce: Data(repeating: 2, count: XChaCha.nonceSize),
                                                        ct: Data(repeating: 3, count: 48))
        XCTAssertNil(secureEnclave.fingerprint)
        XCTAssertNil(KeyFixture.unknownWrap().fingerprint)
        var shortSalt = vectorWrap()
        shortSalt.salt = Data(0..<15).base64EncodedString()
        XCTAssertNil(shortSalt.fingerprint)
        var noSalt = vectorWrap()
        noSalt.salt = nil
        XCTAssertNil(noSalt.fingerprint)
        var shortNonce = vectorWrap()
        shortNonce.nonce = Data(0..<23).base64EncodedString()
        XCTAssertNil(shortNonce.fingerprint)
        var lineFeed = vectorWrap()
        lineFeed.kdf = "argon2id\n"
        XCTAssertNil(lineFeed.fingerprint)
        var noParams = vectorWrap()
        noParams.params = nil
        XCTAssertNil(noParams.fingerprint)
        var loose = vectorWrap()
        loose.salt = "AAECAwQFBgcICQoLDA0ODw"
        XCTAssertNil(loose.fingerprint)
        let unparsable = try Envelope.decode(Data("""
        {"version":1,"aead":"xchacha20poly1305","wraps":[{"type":"passphrase","kdf":"argon2id",\
        "params":{"v":1,"m":131072,"t":3},"salt":"AAECAwQFBgcICQoLDA0ODw==",\
        "nonce":"EBESExQVFhcYGRobHB0eHyAhIiMkJSYn","ct":"KCkq"}],\
        "payload":{"nonce":"EBESExQVFhcYGRobHB0eHyAhIiMkJSYn","ct":"AAAA"}}
        """.utf8))
        XCTAssertNil(unparsable.wraps[0].fingerprint)
    }

    func testExcludingSaltLeavesAppKeyWrapOut() throws {
        var (envelope, _) = try sealed(["one", "two"])
        envelope.wraps.append(envelope.wraps[0])
        let all = envelope.passphraseWrapFingerprints()
        XCTAssertEqual(all, envelope.wraps.prefix(2).compactMap(\.fingerprint))
        XCTAssertEqual(all.count, 2)
        let appKeySalt = try XCTUnwrap(envelope.wraps[1].salt)
        XCTAssertEqual(envelope.passphraseWrapFingerprints(excludingSalt: appKeySalt), [all[0]])
        XCTAssertEqual(envelope.passphraseWrapFingerprints(excludingSalt: "AAAAAAAAAAAAAAAAAAAAAA=="), all)
    }

    func testDigestIsSHA256OfEncoding() throws {
        let (envelope, _) = try sealed(["one"])
        let encoded = try envelope.encoded()
        let want = SHA256.hash(data: encoded).map { String(format: "%02x", $0) }.joined()
        XCTAssertEqual(try envelope.digest, want)
        var other = envelope
        other.wraps.append(KeyFixture.unknownWrap())
        XCTAssertNotEqual(try other.digest, want)
    }

    func testPayloadOpensWithItsKeyOnly() throws {
        let (envelope, dek) = try sealed(["one"])
        XCTAssertTrue(envelope.payloadOpens(with: dek))
        XCTAssertFalse(envelope.payloadOpens(with: Data(repeating: 7, count: 32)))
        var tampered = envelope
        var ct = try XCTUnwrap(Data(base64Encoded: envelope.payload.ct))
        ct[0] ^= 1
        tampered.payload.ct = ct.base64EncodedString()
        XCTAssertFalse(tampered.payloadOpens(with: dek))
    }
}
