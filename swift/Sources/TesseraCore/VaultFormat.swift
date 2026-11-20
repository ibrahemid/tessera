import Foundation

extension Envelope {
    /// The newest vault format version this build reads.
    public static let newestVersion = 2

    /// Whether `data` is a vault this build can't read because a newer
    /// Tessera saved it: its version is a whole number above `newestVersion`,
    /// or it names an AEAD this build doesn't know. False for a vault that
    /// reads and for a damaged one.
    public static func isNewerFormat(_ data: Data) -> Bool {
        do {
            _ = try decode(data)
            return false
        } catch VaultError.unsupportedAEAD {
            return true
        } catch VaultError.unsupportedVersion {
            guard let version = versionNumber(in: data) else { return false }
            return version > newestVersion
        } catch {
            return false
        }
    }

    private static let maxVersionDigits = 18

    private static func versionNumber(in data: Data) -> Int? {
        let src = [UInt8](data)
        guard let root = try? StrictJSON.parse(src, rule: .finiteDouble), root.kind == .object,
              let node = root.member("version"), node.kind == .number else { return nil }
        let digits = src[node.range]
        guard let first = digits.first, first != UInt8(ascii: "0"), digits.count <= maxVersionDigits,
              digits.allSatisfy({ (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0) }) else { return nil }
        return Int(String(decoding: digits, as: UTF8.self))
    }
}
