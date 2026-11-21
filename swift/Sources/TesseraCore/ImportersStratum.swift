import Foundation

extension Importers {

    struct StratumEntry {
        var type = 0
        var issuer = ""
        var username = ""
        var secret = ""
        var algorithm = 0
        var digits = 0
        var period = 0
        var counter: Int64 = 0
    }

    static func parseStratum(_ doc: GoJSON, limit: Int) throws -> [Account] {
        var entries = GoStream<StratumEntry>()
        var categoryList: Int?
        var membershipList: Int?
        let d = GoJSONDecoder(doc, root: "stratumFile")
        func entry(_ e: Int, _ x: inout StratumEntry) throws {
            try d.object(e, type: "importers.stratumEntry",
                         fields: ["Type", "Issuer", "Username", "Secret", "Algorithm", "Digits", "Period", "Counter"]) { f, v in
                switch f {
                case 0: try d.int(v, &x.type)
                case 1: try d.string(v, &x.issuer)
                case 2: try d.string(v, &x.username)
                case 3: try d.string(v, &x.secret)
                case 4: try d.int(v, &x.algorithm)
                case 5: try d.int(v, &x.digits)
                case 6: try d.int(v, &x.period)
                default: try d.int64(v, &x.counter)
                }
            }
        }
        try wrapping("stratum: ") {
            try d.object(doc.root, type: "importers.stratumFile",
                         fields: ["Authenticators", "Categories", "AuthenticatorCategories"]) { f, v in
                if f == 1 { categoryList = v; return }
                if f == 2 { membershipList = v; return }
                try d.stream(v, &entries, type: "[]importers.stratumEntry", zero: StratumEntry(), entry)
            }
        }
        var table = GroupTable()
        let categories = indexGroups(doc, categoryList, idKey: "Id", into: &table)
        var memberships: [[UInt8]: [Int?]] = [:]
        for raw in rawElements(doc, membershipList) {
            guard let m = rawObject(doc, raw, fields: ["CategoryId", "AuthenticatorSecret"]),
                  let secret = rawString(doc, m[1]) else { continue }
            memberships[Array(secret.utf8), default: []].append(m[0])
        }
        var placed: [[UInt8]: (folder: String, tags: [String])] = [:]
        var out = AccountList(limit: limit, count: entries.count)
        try d.each(entries, zero: StratumEntry(), entry) { e in
            var a = try wrapping("stratum entry \(GoText.quoteValue(e.issuer)): ") {
                let typ = try stratumType(e.type)
                let algo = try stratumAlgorithm(e.algorithm)
                return try buildAccount(type: typ, issuer: e.issuer, acct: e.username, secretB32: e.secret,
                                        algo: algo, digits: e.digits, period: e.period, counter: e.counter)
            }
            let secret = Array(e.secret.utf8)
            if let ids = memberships[secret] {
                if let p = placed[secret] {
                    (a.folder, a.tags) = p
                } else {
                    table.begin()
                    for id in ids { table.pickID(categories, doc, id) }
                    let p = table.place()
                    placed[secret] = p
                    (a.folder, a.tags) = p
                }
            }
            try out.add(a)
            return true
        }
        return out.accounts
    }

    private static func stratumType(_ t: Int) throws -> String {
        switch t {
        case 1: return "hotp"
        case 2: return "totp"
        case 3: throw ImporterError.malformed(.unsupportedType, "unsupported account type mOTP")
        case 4: return "steam"
        case 5: throw ImporterError.malformed(.unsupportedType, "unsupported account type Yandex OTP")
        default: throw ImporterError.malformed(.unsupportedType, "unsupported account type \(t)")
        }
    }

    private static func stratumAlgorithm(_ a: Int) throws -> String {
        switch a {
        case 0: return "SHA1"
        case 1: return "SHA256"
        case 2: return "SHA512"
        default: throw ImporterError.malformed(.unsupportedAlgorithm, "unsupported algorithm \(a)")
        }
    }
}
