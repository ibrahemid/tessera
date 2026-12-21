#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
import Foundation

public extension VaultWrap {
    var fingerprint: String? {
        guard Envelope.bytesEqual(type, Envelope.passphraseType) else { return nil }
        let kdfBytes = Array((kdf ?? "").utf8)
        guard !kdfBytes.contains(0x0A), let p = params,
              let saltBytes = GoBase64.decodeCanonical(salt ?? ""), saltBytes.count == Envelope.saltLength,
              let nonceBytes = GoBase64.decodeCanonical(nonce), nonceBytes.count == XChaCha.nonceSize,
              let ctBytes = GoBase64.decodeCanonical(ct) else { return nil }
        var input = Data("tessera-wrap\n".utf8)
        input.append(contentsOf: kdfBytes)
        input.append(0x0A)
        for value in [String(p.v), String(p.m), String(p.t), String(p.p)] {
            input.append(contentsOf: value.utf8)
            input.append(0x0A)
        }
        input.append(saltBytes)
        input.append(nonceBytes)
        input.append(ctBytes)
        return Envelope.hexSHA256(input)
    }
}

public extension Envelope {
    func passphraseWrapFingerprints(excludingSalt: String? = nil) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for wrap in wraps {
            if let excludingSalt, let salt = wrap.salt, Envelope.bytesEqual(salt, excludingSalt) { continue }
            guard let print = wrap.fingerprint, seen.insert(print).inserted else { continue }
            out.append(print)
        }
        return out
    }

    var digest: String {
        get throws { Envelope.hexSHA256(try encoded()) }
    }

    func payloadOpens(with dek: Data) -> Bool {
        (try? open(dek: dek)) != nil
    }

    internal static func hexSHA256(_ data: Data) -> String {
        let hex = Array("0123456789abcdef".utf8)
        var out: [UInt8] = []
        out.reserveCapacity(64)
        for b in SHA256.hash(data: data) {
            out.append(hex[Int(b >> 4)])
            out.append(hex[Int(b & 0x0F)])
        }
        return String(decoding: out, as: UTF8.self)
    }
}
