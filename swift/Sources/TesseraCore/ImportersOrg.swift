import Foundation

extension Importers {

    static func rawString(_ doc: GoJSON, _ node: Int?) -> String? {
        guard let node, doc.kind(node) == .string else { return nil }
        return doc.string(node)
    }

    static func rawIsTrue(_ doc: GoJSON, _ node: Int?) -> Bool {
        guard let node else { return false }
        return doc.kind(node) == .trueValue
    }

    static func rawIsPositive(_ doc: GoJSON, _ node: Int?) -> Bool {
        guard let node, doc.kind(node) == .number else { return false }
        let raw = Array(doc.raw(node).utf8)
        guard let first = raw.first, first >= 0x30, first <= 0x39 else { return false }
        let mantissa = raw.prefix { $0 != 0x65 && $0 != 0x45 }
        return mantissa.contains { $0 >= 0x31 && $0 <= 0x39 }
    }

    static func rawElements(_ doc: GoJSON, _ node: Int?) -> GoJSON.Elements {
        doc.elements(ifArray: node)
    }

    static func rawObject(_ doc: GoJSON, _ node: Int?, fields: [String]) -> [Int?]? {
        guard let node, doc.kind(node) == .object else { return nil }
        var values = [Int?](repeating: nil, count: fields.count)
        let d = GoJSONDecoder(doc, root: "")
        try? d.object(node, type: "", fields: fields) { f, v in values[f] = v }
        return values
    }

    static func rawStrings(_ doc: GoJSON, _ node: Int?) -> some Sequence<String> {
        rawElements(doc, node).lazy.compactMap { rawString(doc, $0) }
    }

    /// Each distinct cleaned group name of one input, held once. Accounts pick
    /// names by slot, so a name shared by many accounts is cleaned, hashed and
    /// compared once per input instead of once per account.
    struct GroupTable {
        private(set) var names: [String] = []
        private var slots: [[UInt8]: Int] = [:]
        private var stamps: [Int] = []
        private var stamp = 0
        private var picked: [Int] = []

        /// The slot of a cleaned, non-empty name, added when new.
        mutating func slot(_ name: String) -> Int {
            let key = Array(name.utf8)
            if let s = slots[key] { return s }
            let s = names.count
            names.append(name)
            stamps.append(0)
            slots[key] = s
            return s
        }

        /// Starts the group list of the next account.
        mutating func begin() {
            stamp += 1
            picked.removeAll(keepingCapacity: true)
        }

        private mutating func pick(_ s: Int) {
            guard stamps[s] != stamp else { return }
            stamps[s] = stamp
            picked.append(s)
        }

        /// Picks the group whose id is the JSON string at `node`, if `idx` has it.
        mutating func pickID(_ idx: [[UInt8]: Int], _ doc: GoJSON, _ node: Int?) {
            guard let id = rawString(doc, node), let s = idx[Array(id.utf8)] else { return }
            pick(s)
        }

        /// Picks the groups whose ids are the JSON strings in the array at `node`.
        mutating func pickIDs(_ idx: [[UInt8]: Int], _ doc: GoJSON, _ node: Int?) {
            for e in rawElements(doc, node) { pickID(idx, doc, e) }
        }

        /// Picks a cleaned name given inline rather than by id.
        mutating func pickName(_ name: String) {
            if !name.isEmpty { pick(slot(name)) }
        }

        /// The groups picked since `begin`, in the order first picked, as a
        /// folder and tags sharing each name with every account in its group.
        func place() -> (folder: String, tags: [String]) {
            guard let first = picked.first else { return ("", []) }
            return (names[first], picked.dropFirst().map { names[$0] })
        }
    }

    /// Maps each group id in the array at `node` to the slot of its cleaned
    /// name. A later row with the same id replaces an earlier one, and a name
    /// that cleans to empty leaves its id naming no group.
    static func indexGroups(_ doc: GoJSON, _ node: Int?, idKey: String, into table: inout GroupTable) -> [[UInt8]: Int] {
        var idx: [[UInt8]: Int] = [:]
        for e in rawElements(doc, node) {
            guard let g = rawObject(doc, e, fields: [idKey, "name"]),
                  let id = rawString(doc, g[0]),
                  let name = rawString(doc, g[1]) else { continue }
            let clean = TextClean.text(name)
            if clean.isEmpty {
                idx[Array(id.utf8)] = nil
            } else {
                idx[Array(id.utf8)] = table.slot(clean)
            }
        }
        return idx
    }

    static func cleanTags<S: Sequence<String>>(_ tags: S) -> [String] {
        var out: [String] = []
        var seen = Set<[UInt8]>()
        for t in tags {
            let c = TextClean.text(t)
            if c.isEmpty || !seen.insert(Array(c.utf8)).inserted { continue }
            out.append(c)
        }
        return out
    }
}
