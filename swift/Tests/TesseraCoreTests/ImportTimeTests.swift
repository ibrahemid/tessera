import XCTest
import Foundation
@testable import TesseraCore

/// Ports go/internal/importers/time_test.go and go/internal/detect/time_test.go:
/// the same inputs, timed at a small and an eight times larger size.
final class ImportTimeTests: XCTestCase {

    private static let count = 500
    private static let sharedBytes = 16
    private static let secret = "JBSWY3DPEHPK3PXP"
    private static let link = "otpauth://totp/A?secret=JBSWY3DPEHPK3PXP"
    private static let setupKey = "ZB573K4APD63E6RLD3WAHI3QFZ35RLEP"

    private struct GrowthCase {
        let name: String
        let unit: String
        let build: (Int) -> (data: [UInt8], accounts: Int)
    }

    private struct TextCase {
        let name: String
        let unit: String
        let build: (Int) -> (text: String, accounts: Int, errors: Int)
    }

    private static func growthName(_ n: Int) -> String {
        String(repeating: "Name ", count: n / 5) + "N"
    }

    private static func growthSecret(_ i: Int) -> String {
        let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567")
        var out = "JBSWY3DP", i = i
        for _ in 0..<8 {
            out.append(alphabet[i % 32])
            i /= 32
        }
        return out
    }

    private static func joinN(_ n: Int, _ f: (Int) -> String) -> String {
        (0..<n).map(f).joined(separator: ",")
    }

    private static func alternate(_ n: Int, _ a: String, _ b: String) -> String {
        joinN(n) { #"""# + ($0 % 2 == 0 ? a : b) + #"""# }
    }

    private static func bytes(_ s: String) -> [UInt8] { Array(s.utf8) }

    private static func groupCases() -> [GrowthCase] {
        func twoFAS(_ group: String) -> String {
            #"{"name":"A","secret":"\#(secret)","otp":{"tokenType":"TOTP"},"groupId":"\#(group)"}"#
        }
        func aegis(_ groups: String) -> String {
            #"{"type":"totp","name":"a","info":{"secret":"\#(secret)"},"groups":[\#(groups)],"group":"L"}"#
        }
        func bitwarden(_ folder: String, _ collections: String) -> String {
            #"{"name":"A","folderId":"\#(folder)","collectionIds":[\#(collections)],"login":{"totp":"\#(secret)"}}"#
        }
        func stratum(_ secret: String) -> String {
            #"{"Type":2,"Issuer":"A","Secret":"\#(secret)","Digits":6,"Period":30}"#
        }
        func member(_ category: String, _ secret: String) -> String {
            #"{"CategoryId":"\#(category)","AuthenticatorSecret":"\#(secret)"}"#
        }
        func onePUX(_ i: Int) -> String {
            #"{"details":{"sections":[{"fields":[{"value":{"totp":"\#(secret)"}}]}]},"overview":{"title":"T\#(i)"}}"#
        }
        return [
            GrowthCase(name: "2FAS/groups", unit: "services each in its own group") { n in
                (bytes(#"{"groups":["# + joinN(n) { #"{"id":"g\#($0)","name":"n\#($0)"}"# } + #"],"services":["#
                    + joinN(n) { twoFAS("g\($0)") } + "]}"), n)
            },
            GrowthCase(name: "2FAS/shared", unit: "services in one group named in 16 bytes per service") { n in
                (bytes(#"{"groups":[{"id":"g","name":""# + growthName(sharedBytes * n) + #""}],"services":["#
                    + joinN(n) { _ in twoFAS("g") } + "]}"), n)
            },
            GrowthCase(name: "Aegis/groups", unit: "entries each in its own group") { n in
                (bytes(#"{"version":1,"db":{"version":3,"groups":["# + joinN(n) { #"{"uuid":"g\#($0)","name":"n\#($0)"}"# }
                    + #"],"entries":["# + joinN(n) { aegis(#""g\#($0)""#) } + "]}}"), n)
            },
            GrowthCase(name: "Aegis/shared", unit: "entries in one group named in 16 bytes per entry") { n in
                (bytes(#"{"version":1,"db":{"version":3,"groups":[{"uuid":"g","name":""# + growthName(sharedBytes * n)
                    + #""}],"entries":["# + joinN(n) { _ in aegis(#""g","g""#) } + "]}}"), n)
            },
            GrowthCase(name: "Aegis/references", unit: "references to two groups named in 16 bytes per reference") { n in
                (bytes(#"{"version":1,"db":{"version":3,"groups":[{"uuid":"g","name":""# + growthName(sharedBytes * n)
                    + #""},{"uuid":"h","name":""# + growthName(sharedBytes * n) + #"H"}],"entries":["#
                    + aegis(alternate(n, "g", "h")) + "]}}"), 1)
            },
            GrowthCase(name: "Bitwarden/groups", unit: "items each in its own folder and collection") { n in
                (bytes(#"{"folders":["# + joinN(n) { #"{"id":"f\#($0)","name":"f\#($0)"}"# }
                    + #"],"collections":["# + joinN(n) { #"{"id":"c\#($0)","name":"c\#($0)"}"# }
                    + #"],"items":["# + joinN(n) { bitwarden("f\($0)", #""c\#($0)""#) } + "]}"), n)
            },
            GrowthCase(name: "Bitwarden/shared", unit: "items in one folder and two collections named in 16 bytes per item") { n in
                (bytes(#"{"folders":[{"id":"f","name":""# + growthName(sharedBytes * n) + #""}],"collections":[{"id":"c","name":""#
                    + growthName(sharedBytes * n) + #""},{"id":"d","name":""# + growthName(sharedBytes * n) + #"D"}],"items":["#
                    + joinN(n) { _ in bitwarden("f", #""c","d","c""#) } + "]}"), n)
            },
            GrowthCase(name: "Bitwarden/references", unit: "references to two collections named in 16 bytes per reference") { n in
                (bytes(#"{"folders":[{"id":"f","name":""# + growthName(sharedBytes * n) + #""}],"collections":[{"id":"c","name":""#
                    + growthName(sharedBytes * n) + #""},{"id":"d","name":""# + growthName(sharedBytes * n) + #"D"}],"items":["#
                    + bitwarden("f", alternate(n, "c", "d")) + "]}"), 1)
            },
            GrowthCase(name: "Stratum/groups", unit: "authenticators each in its own category") { n in
                (bytes(#"{"Categories":["# + joinN(n) { #"{"Id":"k\#($0)","Name":"n\#($0)"}"# }
                    + #"],"AuthenticatorCategories":["# + joinN(n) { member("k\($0)", growthSecret($0)) }
                    + #"],"Authenticators":["# + joinN(n) { stratum(growthSecret($0)) } + "]}"), n)
            },
            GrowthCase(name: "Stratum/shared", unit: "authenticators in one category named in 16 bytes per authenticator") { n in
                (bytes(#"{"Categories":[{"Id":"k","Name":""# + growthName(sharedBytes * n) + #""}],"AuthenticatorCategories":["#
                    + joinN(n) { member("k", growthSecret($0)) + "," + member("k", growthSecret($0)) }
                    + #"],"Authenticators":["# + joinN(n) { stratum(growthSecret($0)) } + "]}"), n)
            },
            GrowthCase(name: "Stratum/references", unit: "memberships in two categories named in 16 bytes per membership") { n in
                (bytes(#"{"Categories":[{"Id":"k","Name":""# + growthName(sharedBytes * n) + #""},{"Id":"l","Name":""#
                    + growthName(sharedBytes * n) + #"L"}],"AuthenticatorCategories":["#
                    + joinN(n) { member($0 % 2 == 0 ? "k" : "l", secret) }
                    + #"],"Authenticators":["# + stratum(secret) + "]}"), 1)
            },
            GrowthCase(name: "1Password/shared", unit: "items in one vault named in 16 bytes per item") { n in
                (bytes(#"{"accounts":[{"vaults":[{"attrs":{"name":""# + growthName(sharedBytes * n) + #""},"items":["#
                    + joinN(n, onePUX) + "]}]}]}"), n)
            },
            GrowthCase(name: "1Password/fields",
                       unit: "fields of one item whose title, username, note and tags take 16 bytes per field") { n in
                let big = growthName(sharedBytes * n)
                return (bytes(#"{"accounts":[{"vaults":[{"attrs":{"name":"V"},"items":[{"favIndex":1,"details":{"notesPlain":""#
                    + big + #"","loginFields":[{"value":""# + big + #"","designation":"username"}],"sections":[{"fields":["#
                    + joinN(n) { _ in #"{"value":{"totp":"\#(secret)"}}"# } + #"]}]},"overview":{"title":""# + big
                    + #"","tags":[""# + big + #"",""# + big + #"T"]}}]}]}]}"#), n)
            },
        ]
    }

    /// `f`'s entry with its name or title replaced by `name`.
    private static func namedEntry(_ f: LimitTests.CapFormat, _ name: String) -> String {
        for quoted in [#""A""#, #""a""#] {
            if let r = f.entry.range(of: quoted) {
                return f.entry.replacingCharacters(in: r, with: #"""# + name + #"""#)
            }
        }
        return name + f.entry.dropFirst()
    }

    private static func growthCases() -> [GrowthCase] {
        LimitTests.formats.flatMap { f in [
            GrowthCase(name: f.name + "/entries", unit: "entries") { n in
                (f.build(Array(repeating: f.entry, count: n)), n)
            },
            GrowthCase(name: f.name + "/entry", unit: "bytes in one entry name, in 64ths") { n in
                (f.build([namedEntry(f, growthName(64 * n))]), 1)
            },
        ] } + groupCases()
    }

    func testParseTimeGrowsLinearly() throws {
        for c in Self.growthCases() {
            var inputs: [Data] = []
            for n in [Self.count, 8 * Self.count] {
                let (data, want) = c.build(n)
                let found = try XCTUnwrap(try Importers.parse(Data(data)), c.name)
                XCTAssertEqual(found.accounts.count, want, "\(c.name): \(n) \(c.unit)")
                inputs.append(Data(data))
            }
            assertSubquadratic(Self.count, 8 * Self.count, c.unit, c.name) { isLarge in
                _ = try? Importers.parse(inputs[isLarge ? 1 : 0])
            }
        }
    }

    // MARK: - Text

    private static func varint(_ value: Int) -> [UInt8] {
        var v = value, out: [UInt8] = []
        while v >= 0x80 {
            out.append(UInt8(v & 0x7F) | 0x80)
            v >>= 7
        }
        return out + [UInt8(v)]
    }

    private static func migrationLink(_ names: [String]) -> String {
        let secret = bytes("0123456789")
        var payload: [UInt8] = []
        for name in names {
            let n = bytes(name)
            let p = [0x0A] + varint(secret.count) + secret + [0x12] + varint(n.count) + n + [0x30, 0x02]
            payload += [0x0A] + varint(p.count) + p
        }
        return "otpauth-migration://offline?data=" + GoURL.escape(Data(payload).base64EncodedString(), .queryComponent)
    }

    private static func textCases() -> [TextCase] {
        func lines(_ n: Int, _ line: String) -> String { String(repeating: line + "\n", count: n) }
        func longLink(_ n: Int) -> String {
            "otpauth://totp/" + String(repeating: "Name", count: 16 * n) + "?secret=JBSWY3DPEHPK3PXP"
        }
        return [
            TextCase(name: "links", unit: "link lines") { n in (lines(n, link), n, 0) },
            TextCase(name: "link", unit: "bytes in one link label, in 64ths") { n in (longLink(n), 1, 0) },
            TextCase(name: "wrapped link", unit: "bytes in one link wrapped every 64 bytes, in 64ths") { n in
                let utf8 = Array(longLink(n).utf8)
                let wrapped = stride(from: 0, to: utf8.count, by: 64).map {
                    String(decoding: utf8[$0..<min($0 + 64, utf8.count)], as: UTF8.self) + "\n"
                }
                return (wrapped.joined(), 1, 0)
            },
            TextCase(name: "setup keys", unit: "setup key lines") { n in (lines(n, setupKey), n, 0) },
            TextCase(name: "errors", unit: "failing lines") { n in (lines(n, "otpauth://nope"), 0, InputDetect.maxItemErrors) },
            TextCase(name: "migration links", unit: "migration lines") { n in (lines(n, migrationLink(["a"])), n, 0) },
            TextCase(name: "migration parameters", unit: "parameters in one migration link") { n in
                (migrationLink(Array(repeating: "a", count: n)), n, 0)
            },
            TextCase(name: "migration parameter", unit: "bytes in one migration parameter name, in 64ths") { n in
                (migrationLink([String(repeating: "Name", count: 16 * n)]), 1, 0)
            },
            TextCase(name: "export lines", unit: "Raivo export lines") { n in
                (link + "\n" + lines(n, #"[{"issuer":"A","secret":"JBSWY3DPEHPK3PXP","kind":"TOTP"}]"#), n + 1, 0)
            },
        ]
    }

    func testParseTextTimeGrowsLinearly() {
        for c in Self.textCases() {
            var inputs: [String] = []
            for n in [Self.count, 8 * Self.count] {
                let (text, accounts, errors) = c.build(n)
                let found = InputDetect.parseText(text)
                XCTAssertEqual(found.accounts.count, accounts, "\(c.name): \(n) \(c.unit)")
                XCTAssertEqual(found.errors.count, errors, "\(c.name): \(n) \(c.unit)")
                inputs.append(text)
            }
            assertSubquadratic(Self.count, 8 * Self.count, c.unit, c.name) { isLarge in
                _ = InputDetect.parseText(inputs[isLarge ? 1 : 0])
            }
        }
    }

    private func assertSubquadratic(_ smallCount: Int, _ largeCount: Int, _ unit: String, _ name: String,
                                    file: StaticString = #filePath, line: UInt = #line,
                                    _ run: (_ isLarge: Bool) -> Void) {
        var fastestSmall = Duration.seconds(Int64.max), fastestLarge = Duration.seconds(Int64.max)
        let clock = ContinuousClock()
        for _ in 0..<7 {
            fastestSmall = min(fastestSmall, clock.measure { run(false) })
            fastestLarge = min(fastestLarge, clock.measure { run(true) })
        }
        let ratio = fastestLarge / fastestSmall, bound = 24.0
        XCTAssertLessThan(ratio, bound, "\(name): \(largeCount) \(unit) took \(fastestLarge), \(smallCount) took \(fastestSmall): "
                          + "ratio \(ratio), bound \(bound); linear gives about 8, n squared 64", file: file, line: line)
    }
}
