import Foundation

extension Importers {

    struct OnePUXLoginField {
        var value = ""
        var designation = ""
    }

    struct OnePUXField {
        /// The raw `value` node, nil when the member is absent.
        var value: Int?
    }

    struct OnePUXSection {
        var fields = GoStream<OnePUXField>()
    }

    struct OnePUXItem {
        var notesPlain = ""
        var loginFields = GoStream<OnePUXLoginField>()
        var sections = GoStream<OnePUXSection>()
        var title = ""
        var tags: Int?
        var favIndex: Int?
    }

    struct OnePUXVault {
        var attrs: Int?
        var items = GoStream<OnePUXItem>()
    }

    struct OnePUXAccount {
        var vaults = GoStream<OnePUXVault>()
    }

    private enum OnePUXType {
        static let items = #"[]importers.onePUXItem"#
        static let vault = #"struct { Attrs jsontext.Value "json:\"attrs\""; Items []importers.onePUXItem "json:\"items\"" }"#
        static let vaults = "[]" + vault
        static let account = #"struct { Vaults []struct { Attrs jsontext.Value "json:\"attrs\""; Items []importers.onePUXItem "json:\"items\"" } "json:\"vaults\"" }"#
        static let accounts = "[]" + account
        static let loginField = #"struct { Value string "json:\"value\""; Designation string "json:\"designation\"" }"#
        static let field = #"struct { Value jsontext.Value "json:\"value\"" }"#
        static let section = #"struct { Fields []struct { Value jsontext.Value "json:\"value\"" } "json:\"fields\"" }"#
        static let details = #"struct { NotesPlain string "json:\"notesPlain\""; LoginFields []struct { Value string "json:\"value\""; Designation string "json:\"designation\"" } "json:\"loginFields\""; Sections []struct { Fields []struct { Value jsontext.Value "json:\"value\"" } "json:\"fields\"" } "json:\"sections\"" }"#
        static let overview = #"struct { Title string "json:\"title\""; Tags jsontext.Value "json:\"tags\"" }"#
    }

    private static func decodeOnePUXLoginField(_ d: GoJSONDecoder, _ node: Int, _ lf: inout OnePUXLoginField) throws {
        try d.object(node, type: OnePUXType.loginField, fields: ["value", "designation"]) { f, v in
            if f == 0 { try d.string(v, &lf.value) } else { try d.string(v, &lf.designation) }
        }
    }

    private static func decodeOnePUXField(_ d: GoJSONDecoder, _ node: Int, _ fl: inout OnePUXField) throws {
        try d.object(node, type: OnePUXType.field, fields: ["value"]) { _, v in fl.value = v }
    }

    private static func decodeOnePUXSection(_ d: GoJSONDecoder, _ node: Int, _ s: inout OnePUXSection) throws {
        try d.object(node, type: OnePUXType.section, fields: ["fields"]) { _, v in
            try d.stream(v, &s.fields, type: "[]" + OnePUXType.field, zero: OnePUXField()) { e, fl in
                try decodeOnePUXField(d, e, &fl)
            }
        }
    }

    private static func decodeOnePUXItem(_ d: GoJSONDecoder, _ node: Int, _ item: inout OnePUXItem) throws {
        try d.object(node, type: "importers.onePUXItem", fields: ["details", "overview", "favIndex"]) { f, v in
            if f == 2 {
                item.favIndex = v
                return
            }
            if f == 1 {
                try d.object(v, type: OnePUXType.overview, fields: ["title", "tags"]) { f, v in
                    if f == 0 { try d.string(v, &item.title) } else { item.tags = v }
                }
                return
            }
            try d.object(v, type: OnePUXType.details, fields: ["notesPlain", "loginFields", "sections"]) { f, v in
                switch f {
                case 0:
                    try d.string(v, &item.notesPlain)
                case 1:
                    try d.stream(v, &item.loginFields, type: "[]" + OnePUXType.loginField, zero: OnePUXLoginField()) { e, lf in
                        try decodeOnePUXLoginField(d, e, &lf)
                    }
                default:
                    try d.stream(v, &item.sections, type: "[]" + OnePUXType.section, zero: OnePUXSection()) { e, s in
                        try decodeOnePUXSection(d, e, &s)
                    }
                }
            }
        }
    }

    private static func decodeOnePUXVault(_ d: GoJSONDecoder, _ node: Int, _ vault: inout OnePUXVault) throws {
        try d.object(node, type: OnePUXType.vault, fields: ["attrs", "items"]) { f, v in
            if f == 0 {
                vault.attrs = v
                return
            }
            try d.stream(v, &vault.items, type: OnePUXType.items, zero: OnePUXItem()) { e, item in
                try decodeOnePUXItem(d, e, &item)
            }
        }
    }

    private static func decodeOnePUXAccount(_ d: GoJSONDecoder, _ node: Int, _ acct: inout OnePUXAccount) throws {
        try d.object(node, type: OnePUXType.account, fields: ["vaults"]) { _, v in
            try d.stream(v, &acct.vaults, type: OnePUXType.vaults, zero: OnePUXVault()) { e, vault in
                try decodeOnePUXVault(d, e, &vault)
            }
        }
    }

    /// The `totp` member of a field value decoded as `struct { TOTP string }`,
    /// or nil where that decode fails.
    private static func onePUXTOTP(_ doc: GoJSON, _ node: Int) -> String? {
        var totp = ""
        let d = GoJSONDecoder(doc, root: "")
        do {
            try d.object(node, type: "", fields: ["totp"]) { _, v in try d.string(v, &totp) }
        } catch {
            return nil
        }
        return totp
    }

    /// Reads the export.data document at the heart of a 1Password 1PUX archive.
    static func parse1PUXData(_ doc: GoJSON, limit: Int) throws -> [Account] {
        var accounts = GoStream<OnePUXAccount>()
        let d = GoJSONDecoder(doc, root: "onePUXFile")
        try wrapping("1password: ") {
            try d.object(doc.root, type: "importers.onePUXFile", fields: ["accounts"]) { _, v in
                try d.stream(v, &accounts, type: OnePUXType.accounts, zero: OnePUXAccount()) { e, acct in
                    try decodeOnePUXAccount(d, e, &acct)
                }
            }
        }
        var out = AccountList(limit: limit, count: 0)
        try d.each(accounts, zero: OnePUXAccount(), { e, x in try decodeOnePUXAccount(d, e, &x) }) { acct in
            try d.each(acct.vaults, zero: OnePUXVault(), { e, x in try decodeOnePUXVault(d, e, &x) }) { vault in
                let vaultName = rawObject(doc, vault.attrs, fields: ["name"]).flatMap { rawString(doc, $0[0]) } ?? ""
                let folder = TextClean.text(vaultName)
                try d.each(vault.items, zero: OnePUXItem(), { e, x in try decodeOnePUXItem(d, e, &x) }) { item in
                    var username = ""
                    try d.each(item.loginFields, zero: OnePUXLoginField(), { e, x in try decodeOnePUXLoginField(d, e, &x) }) { lf in
                        guard GoText.equal(lf.designation, "username") else { return true }
                        username = lf.value
                        return false
                    }
                    var fallback = OTPFallback(issuer: item.title, account: username)
                    var shared: (note: String, tags: [String], pinned: Bool)?
                    try d.each(item.sections, zero: OnePUXSection(), { e, x in try decodeOnePUXSection(d, e, &x) }) { section in
                        try d.each(section.fields, zero: OnePUXField(), { e, x in try decodeOnePUXField(d, e, &x) }) { field in
                            guard let node = field.value, let totp = onePUXTOTP(doc, node) else { return true }
                            let parsed: Account?
                            do { parsed = try parseOTPValue(totp, &fallback) }
                            catch {
                                throw entryError("1password item \(GoText.quoteValue(item.title)): ", error)
                            }
                            guard var a = parsed else { return true }
                            let values = shared ?? (TextClean.note(item.notesPlain), cleanTags(rawStrings(doc, item.tags)),
                                                    rawIsPositive(doc, item.favIndex))
                            shared = values
                            a.note = values.note
                            a.folder = folder
                            a.tags = values.tags
                            a.pinned = values.pinned
                            try out.add(a)
                            return true
                        }
                        return true
                    }
                    return true
                }
                return true
            }
            return true
        }
        return out.accounts
    }
}
