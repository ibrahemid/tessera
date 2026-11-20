import Foundation

extension Importers {

    struct FreeOTPPlusToken {
        var issuerInt = ""
        var issuerExt = ""
        var issuerAlt = ""
        var label = ""
        var labelAlt = ""
        var type = ""
        var algo = ""
        var secret = GoStream<Int>()
        var digits = 0
        var counter: Int64 = 0
        var period = 0
    }

    static func parseFreeOTPPlus(_ doc: GoJSON, limit: Int) throws -> [Account] {
        var tokens = GoStream<FreeOTPPlusToken>()
        var tokenOrder = GoStream<String>()
        let d = GoJSONDecoder(doc, root: "freeOTPPlusFile")
        func secretByte(_ e: Int, _ n: inout Int) throws { try d.int(e, &n) }
        func token(_ e: Int, _ x: inout FreeOTPPlusToken) throws {
            try d.object(e, type: "importers.freeOTPPlusToken",
                         fields: ["issuerInt", "issuerExt", "issuerAlt", "label", "labelAlt", "type",
                                  "algo", "secret", "digits", "counter", "period"]) { f, v in
                switch f {
                case 0: try d.string(v, &x.issuerInt)
                case 1: try d.string(v, &x.issuerExt)
                case 2: try d.string(v, &x.issuerAlt)
                case 3: try d.string(v, &x.label)
                case 4: try d.string(v, &x.labelAlt)
                case 5: try d.string(v, &x.type)
                case 6: try d.string(v, &x.algo)
                case 7: try d.stream(v, &x.secret, type: "[]int", zero: 0, secretByte)
                case 8: try d.int(v, &x.digits)
                case 9: try d.int64(v, &x.counter)
                default: try d.int(v, &x.period)
                }
            }
        }
        try wrapping("freeotp+: ") {
            try d.object(doc.root, type: "importers.freeOTPPlusFile", fields: ["tokens", "tokenOrder"]) { f, v in
                if f == 1 {
                    try d.stream(v, &tokenOrder, type: "[]string", zero: "") { e, s in try d.string(e, &s) }
                    return
                }
                try d.stream(v, &tokens, type: "[]importers.freeOTPPlusToken", zero: FreeOTPPlusToken(), token)
            }
        }
        var out = AccountList(limit: limit, count: tokens.count)
        try d.each(tokens, zero: FreeOTPPlusToken(), token) { tk in
            var issuer = tk.issuerExt
            if issuer.isEmpty { issuer = tk.issuerInt }
            if !tk.issuerAlt.isEmpty { issuer = tk.issuerAlt }
            var label = tk.label
            if !tk.labelAlt.isEmpty { label = tk.labelAlt }
            var typ = tk.type
            // FreeOTP+ has no Steam token type: a Steam account is stored as a
            // TOTP token whose issuer is "Steam" and whose codes come out of a
            // different alphabet.
            if GoText.equalFold(issuer, ascii: "Steam") && GoText.equalFold(typ, ascii: "TOTP") {
                typ = "steam"
            }
            let a = try wrapping("freeotp+ token \(GoText.quoteValue(issuer)): ") {
                let secret = try javaSignedBytes(d, tk.secret, secretByte)
                var counter = tk.counter
                // FreeOTP+ persists counter-1 and adds one back when it rebuilds
                // the URI, so the stored value is one step behind the real counter.
                if GoText.equalFold(tk.type, ascii: "HOTP") { counter &+= 1 }
                return try buildAccountRaw(type: typ, issuer: issuer, acct: label, secret: secret,
                                           algo: tk.algo, digits: tk.digits, period: tk.period, counter: counter)
            }
            try out.add(a)
            return true
        }
        return out.accounts
    }

    /// Converts Gson's byte[] rendering — a JSON array of Java signed bytes,
    /// -128..127 — into raw key bytes, one streamed element at a time.
    private static func javaSignedBytes(_ d: GoJSONDecoder, _ vals: GoStream<Int>,
                                        _ element: (Int, inout Int) throws -> Void) throws -> Data {
        var out = Data()
        var inRange = true
        try d.each(vals, zero: 0, element) { v in
            inRange = v >= -128 && v <= 255
            if inRange { out.append(UInt8(truncatingIfNeeded: v)) }
            return inRange
        }
        if !inRange { throw ImporterError.malformed(.invalidSecret, "secret byte out of range") }
        if out.isEmpty { throw ImporterError.malformed(.missingSecret, "missing secret") }
        return out
    }
}
