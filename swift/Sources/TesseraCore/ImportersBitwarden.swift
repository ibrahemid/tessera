import Foundation

extension Importers {

    struct BitwardenLogin {
        var username = ""
        var totp = ""
    }

    struct BitwardenItem {
        var name = ""
        var notes = ""
        var login: BitwardenLogin?
        var folderID: Int?
        var collectionIDs: Int?
        var favorite: Int?
    }

    private static let bitwardenLoginType = #"struct { Username string "json:\"username\""; TOTP string "json:\"totp\"" }"#

    /// Walks the item list shared by the Bitwarden password manager and
    /// Bitwarden Authenticator exports. Items with no login object and items
    /// whose totp field is empty carry no second factor and are skipped.
    static func parseBitwardenItems(_ doc: GoJSON, limit: Int) throws -> [Account] {
        var items = GoStream<BitwardenItem>()
        var folderList: Int?
        var collectionList: Int?
        let d = GoJSONDecoder(doc, root: "bitwardenFile")
        func item(_ e: Int, _ x: inout BitwardenItem) throws {
            try d.object(e, type: "importers.bitwardenItem",
                         fields: ["name", "notes", "login", "folderId", "collectionIds", "favorite"]) { f, v in
                switch f {
                case 0: try d.string(v, &x.name)
                case 1: try d.string(v, &x.notes)
                case 3: x.folderID = v
                case 4: x.collectionIDs = v
                case 5: x.favorite = v
                default:
                    try d.pointer(v, &x.login, zero: BitwardenLogin()) { p, login in
                        try d.object(p, type: bitwardenLoginType, fields: ["username", "totp"]) { f, v in
                            if f == 0 { try d.string(v, &login.username) } else { try d.string(v, &login.totp) }
                        }
                    }
                }
            }
        }
        try wrapping("bitwarden: ") {
            try d.object(doc.root, type: "importers.bitwardenFile", fields: ["items", "folders", "collections"]) { f, v in
                if f == 1 { folderList = v; return }
                if f == 2 { collectionList = v; return }
                try d.stream(v, &items, type: "[]importers.bitwardenItem", zero: BitwardenItem(), item)
            }
        }
        var table = GroupTable()
        let folders = indexGroups(doc, folderList, idKey: "id", into: &table)
        let collections = indexGroups(doc, collectionList, idKey: "id", into: &table)
        var out = AccountList(limit: limit, count: items.count)
        try d.each(items, zero: BitwardenItem(), item) { it in
            guard let login = it.login else { return true }
            let parsed: Account?
            do { parsed = try parseOTPValue(login.totp, it.name, login.username) }
            catch { throw entryError("bitwarden item \(GoText.quoteValue(it.name)): ", error) }
            guard var a = parsed else { return true }
            a.note = TextClean.note(it.notes)
            table.begin()
            table.pickID(folders, doc, it.folderID)
            table.pickIDs(collections, doc, it.collectionIDs)
            (a.folder, a.tags) = table.place()
            a.pinned = rawIsTrue(doc, it.favorite)
            try out.add(a)
            return true
        }
        return out.accounts
    }
}
