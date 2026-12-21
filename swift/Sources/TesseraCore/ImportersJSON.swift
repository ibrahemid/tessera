import Foundation

/// A JSON document read the way the Go importers read one with
/// `encoding/json`: RFC 8259 syntax checked in full before any value is used,
/// at most 10000 nested containers, duplicate names allowed, invalid UTF-8
/// inside strings accepted and decoded as U+FFFD per byte. The values are kept
/// as a flat pre-order list of nodes, so neither parsing nor walking recurses
/// on the input's nesting.
struct GoJSON {
    enum Kind { case null, falseValue, trueValue, number, string, array, object }

    /// One value: its kind, its byte range and the index of the first node
    /// after its subtree, in 16 bytes.
    struct Node {
        private let startOffset: Int32
        private var endOffset: Int32
        private var afterIndex: Int32
        let kind: Kind

        init(kind: Kind, start: Int, end: Int, after: Int) {
            self.kind = kind
            startOffset = Int32(start)
            endOffset = Int32(end)
            afterIndex = Int32(after)
        }

        var start: Int { Int(startOffset) }
        var end: Int {
            get { Int(endOffset) }
            set { endOffset = Int32(newValue) }
        }
        var after: Int {
            get { Int(afterIndex) }
            set { afterIndex = Int32(newValue) }
        }
    }

    static let maxDepth = 10000

    let bytes: [UInt8]
    private(set) var nodes: [Node] = []

    /// Parses `bytes` as exactly one JSON value surrounded by optional
    /// whitespace. Returns nil on any syntax error, on nesting deeper than
    /// `maxDepth`, or when `bytes` is longer than `Int32.max`. A value of B
    /// bytes has at most (B + 1) / 2 nodes, so the node list is reserved once.
    init?(_ bytes: [UInt8]) {
        guard bytes.count <= Int32.max else { return nil }
        self.bytes = bytes
        nodes.reserveCapacity((bytes.count + 1) / 2)
        guard parse() else { return nil }
    }

    var root: Int { 0 }

    private static func isSpace(_ c: UInt8) -> Bool {
        c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D
    }

    private func skipSpace(_ i: Int) -> Int {
        var j = i
        while j < bytes.count, Self.isSpace(bytes[j]) { j += 1 }
        return j
    }

    private func hex4(_ i: Int) -> UInt32? {
        guard i + 4 <= bytes.count else { return nil }
        var v: UInt32 = 0
        for k in i..<(i + 4) {
            let c = bytes[k]
            switch c {
            case 0x30...0x39: v = v << 4 | UInt32(c - 0x30)
            case 0x41...0x46: v = v << 4 | UInt32(c - 0x41 + 10)
            case 0x61...0x66: v = v << 4 | UInt32(c - 0x61 + 10)
            default: return nil
            }
        }
        return v
    }

    private func scanString(_ i: Int) -> Int? {
        var j = i + 1
        while j < bytes.count {
            let c = bytes[j]
            if c == 0x22 { return j + 1 }
            if c == 0x5C {
                guard j + 1 < bytes.count else { return nil }
                switch bytes[j + 1] {
                case 0x22, 0x5C, 0x2F, 0x62, 0x66, 0x6E, 0x72, 0x74:
                    j += 2
                case 0x75:
                    guard hex4(j + 2) != nil else { return nil }
                    j += 6
                default:
                    return nil
                }
                continue
            }
            if c < 0x20 { return nil }
            j += 1
        }
        return nil
    }

    private func isDigit(_ j: Int) -> Bool {
        j < bytes.count && bytes[j] >= 0x30 && bytes[j] <= 0x39
    }

    private func scanNumber(_ i: Int) -> Int? {
        var j = i
        if bytes[j] == 0x2D { j += 1 }
        guard j < bytes.count else { return nil }
        if bytes[j] == 0x30 {
            j += 1
        } else if isDigit(j) {
            while isDigit(j) { j += 1 }
        } else {
            return nil
        }
        if j < bytes.count, bytes[j] == 0x2E {
            j += 1
            guard isDigit(j) else { return nil }
            while isDigit(j) { j += 1 }
        }
        if j < bytes.count, bytes[j] == 0x65 || bytes[j] == 0x45 {
            j += 1
            if j < bytes.count, bytes[j] == 0x2B || bytes[j] == 0x2D { j += 1 }
            guard isDigit(j) else { return nil }
            while isDigit(j) { j += 1 }
        }
        return j
    }

    private func scanLiteral(_ i: Int, _ word: StaticString) -> Int? {
        let n = word.utf8CodeUnitCount
        guard i + n <= bytes.count else { return nil }
        let p = word.utf8Start
        for k in 0..<n where bytes[i + k] != p[k] { return nil }
        return i + n
    }

    private mutating func appendLeaf(_ kind: Kind, _ start: Int, _ end: Int) {
        nodes.append(Node(kind: kind, start: start, end: end, after: nodes.count + 1))
    }

    private mutating func parseKey(_ i: inout Int) -> Bool {
        i = skipSpace(i)
        guard i < bytes.count, bytes[i] == 0x22, let end = scanString(i) else { return false }
        appendLeaf(.string, i, end)
        i = skipSpace(end)
        guard i < bytes.count, bytes[i] == 0x3A else { return false }
        i += 1
        return true
    }

    private mutating func parse() -> Bool {
        var stack: [Int] = []
        var i = 0
        var expectingValue = true
        while true {
            if expectingValue {
                i = skipSpace(i)
                guard i < bytes.count else { return false }
                let c = bytes[i]
                switch c {
                case 0x7B, 0x5B:
                    guard stack.count < Self.maxDepth else { return false }
                    let isObject = c == 0x7B
                    nodes.append(Node(kind: isObject ? .object : .array, start: i, end: i, after: 0))
                    stack.append(nodes.count - 1)
                    i = skipSpace(i + 1)
                    guard i < bytes.count else { return false }
                    if bytes[i] == (isObject ? 0x7D : 0x5D) {
                        i += 1
                        let top = stack.removeLast()
                        nodes[top].end = i
                        nodes[top].after = nodes.count
                        expectingValue = false
                        continue
                    }
                    if isObject, !parseKey(&i) { return false }
                    continue
                case 0x22:
                    guard let end = scanString(i) else { return false }
                    appendLeaf(.string, i, end)
                    i = end
                case 0x74:
                    guard let end = scanLiteral(i, "true") else { return false }
                    appendLeaf(.trueValue, i, end)
                    i = end
                case 0x66:
                    guard let end = scanLiteral(i, "false") else { return false }
                    appendLeaf(.falseValue, i, end)
                    i = end
                case 0x6E:
                    guard let end = scanLiteral(i, "null") else { return false }
                    appendLeaf(.null, i, end)
                    i = end
                case 0x2D, 0x30...0x39:
                    guard let end = scanNumber(i) else { return false }
                    appendLeaf(.number, i, end)
                    i = end
                default:
                    return false
                }
                expectingValue = false
            } else {
                i = skipSpace(i)
                guard let top = stack.last else { return i == bytes.count }
                guard i < bytes.count else { return false }
                let isObject = nodes[top].kind == .object
                if bytes[i] == 0x2C {
                    i += 1
                    if isObject, !parseKey(&i) { return false }
                    expectingValue = true
                } else if bytes[i] == (isObject ? 0x7D : 0x5D) {
                    i += 1
                    stack.removeLast()
                    nodes[top].end = i
                    nodes[top].after = nodes.count
                } else {
                    return false
                }
            }
        }
    }

    // MARK: - reading values

    func kind(_ i: Int) -> Kind { nodes[i].kind }

    /// The node indexes of an array's elements, in input order.
    struct Elements: Sequence, IteratorProtocol {
        fileprivate let nodes: [Node]
        fileprivate var cursor: Int
        fileprivate let end: Int

        mutating func next() -> Int? {
            guard cursor < end else { return nil }
            defer { cursor = nodes[cursor].after }
            return cursor
        }
    }

    /// An object's members as (name node, value node) pairs, in input order.
    struct Members: Sequence, IteratorProtocol {
        fileprivate let nodes: [Node]
        fileprivate var cursor: Int
        fileprivate let end: Int

        mutating func next() -> (name: Int, value: Int)? {
            guard cursor < end else { return nil }
            defer { cursor = nodes[cursor + 1].after }
            return (cursor, cursor + 1)
        }
    }

    func elements(_ i: Int) -> Elements {
        Elements(nodes: nodes, cursor: i + 1, end: nodes[i].after)
    }

    /// `elements(i)` when node `i` is an array, else an empty sequence.
    func elements(ifArray i: Int?) -> Elements {
        guard let i, kind(i) == .array else { return Elements(nodes: nodes, cursor: 0, end: 0) }
        return elements(i)
    }

    func members(_ i: Int) -> Members {
        Members(nodes: nodes, cursor: i + 1, end: nodes[i].after)
    }

    /// The decoded bytes of a string node: escapes resolved, an unpaired
    /// surrogate escape and each byte of an invalid UTF-8 sequence replaced
    /// by U+FFFD. The result is always valid UTF-8.
    func unquotedBytes(_ i: Int) -> [UInt8] {
        let node = nodes[i]
        let end = node.end - 1
        var out: [UInt8] = []
        out.reserveCapacity(end - node.start)
        var j = node.start + 1
        while j < end {
            let c = bytes[j]
            if c == 0x5C {
                let e = bytes[j + 1]
                switch e {
                case 0x22, 0x5C, 0x2F: out.append(e); j += 2
                case 0x62: out.append(0x08); j += 2
                case 0x66: out.append(0x0C); j += 2
                case 0x6E: out.append(0x0A); j += 2
                case 0x72: out.append(0x0D); j += 2
                case 0x74: out.append(0x09); j += 2
                default:
                    let v1 = hex4(j + 2) ?? 0
                    j += 6
                    var r = v1
                    if (0xD800...0xDFFF).contains(v1) {
                        r = GoText.runeError
                        if j + 6 <= node.end, bytes[j] == 0x5C, bytes[j + 1] == 0x75,
                           let v2 = hex4(j + 2),
                           (0xD800..<0xDC00).contains(v1), (0xDC00..<0xE000).contains(v2) {
                            r = ((v1 - 0xD800) << 10 | (v2 - 0xDC00)) + 0x10000
                            j += 6
                        }
                    }
                    out.append(contentsOf: Array(String(Unicode.Scalar(r)!).utf8))
                }
            } else if c < 0x80 {
                out.append(c)
                j += 1
            } else {
                let (r, w) = GoText.decodeRune(bytes, j)
                if r == GoText.runeError && w == 1 {
                    out.append(contentsOf: [0xEF, 0xBF, 0xBD])
                } else {
                    out.append(contentsOf: bytes[j..<(j + w)])
                }
                j += w
            }
        }
        return out
    }

    func string(_ i: Int) -> String {
        String(decoding: unquotedBytes(i), as: UTF8.self)
    }

    func raw(_ i: Int) -> String {
        String(decoding: bytes[nodes[i].start..<nodes[i].end], as: UTF8.self)
    }

    /// A `map[string]json.RawMessage` view of an object restricted to `keys`:
    /// names to value nodes, the last duplicate winning.
    func probe(_ i: Int, keys: Set<[UInt8]>) -> [[UInt8]: Int] {
        var out: [[UInt8]: Int] = [:]
        for m in members(i) {
            let name = unquotedBytes(m.name)
            if keys.contains(name) { out[name] = m.value }
        }
        return out
    }

    /// Reports whether object node `i` has a member named `name`.
    func hasMember(_ i: Int, _ name: String) -> Bool {
        guard kind(i) == .object else { return false }
        let key = Array(name.utf8)
        return members(i).contains { unquotedBytes($0.name) == key }
    }

    /// Reports whether node `i` is an array whose elements are all objects or
    /// null, which is what decoding it into a slice of maps accepts, and
    /// returns its first element.
    func objectArray(_ i: Int) -> (ok: Bool, first: Int?) {
        guard kind(i) == .array else { return (false, nil) }
        var first: Int?
        for e in elements(i) {
            guard kind(e) == .object || kind(e) == .null else { return (false, nil) }
            if first == nil { first = e }
        }
        return (true, first)
    }
}

/// A Go slice that a decode checks in full but holds one element at a time:
/// the arrays met for it since the last null or empty one. Element j of the
/// slice that decoding the whole document builds is element j of each of
/// those arrays that has one, decoded in turn into one value.
struct GoStream<Element> {
    fileprivate var runs: [(node: Int, count: Int)] = []

    /// The slice's length.
    var count: Int { runs.last?.count ?? 0 }
}

/// A Go `encoding/json` type error, with Go's message text.
struct GoJSONTypeError: Error {
    let message: String
}

/// Decodes `GoJSON` nodes into Swift values with the semantics of Go's
/// `json.Unmarshal` into the importers' structs: member names match a field
/// exactly or else case-insensitively, unknown members are skipped, null
/// leaves a value unchanged, and the first type mismatch in input order is
/// reported with the message Go gives.
final class GoJSONDecoder {
    let doc: GoJSON
    private let rootName: String
    private var path: [String] = []
    private var checked = false

    init(_ doc: GoJSON, root: String) {
        self.doc = doc
        self.rootName = root
    }

    private func kindName(_ i: Int) -> String {
        switch doc.kind(i) {
        case .null: return "null"
        case .falseValue, .trueValue: return "bool"
        case .number: return "number"
        case .string: return "string"
        case .array: return "array"
        case .object: return "object"
        }
    }

    private func typeError(_ value: String, _ type: String) -> GoJSONTypeError {
        guard let last = path.last else {
            return GoJSONTypeError(message: "json: cannot unmarshal \(value) into Go value of type \(type)")
        }
        let isIndex = !last.isEmpty && last.utf8.allSatisfy { $0 >= 0x30 && $0 <= 0x39 }
        let into = isIndex ? "" : "Go struct field "
        let field = path.joined(separator: ".")
        return GoJSONTypeError(message: "json: cannot unmarshal \(value) into \(into)\(rootName).\(field) of type \(type)")
    }

    func string(_ i: Int, _ out: inout String) throws {
        switch doc.kind(i) {
        case .null: return
        case .string: out = doc.string(i)
        default: throw typeError(kindName(i), "string")
        }
    }

    private func integer(_ i: Int, type: String) throws -> Int64? {
        switch doc.kind(i) {
        case .null:
            return nil
        case .number:
            let raw = doc.raw(i)
            guard let v = GoText.parseInt64(raw) else { throw typeError("number \(raw)", type) }
            return v
        default:
            throw typeError(kindName(i), type)
        }
    }

    func int(_ i: Int, _ out: inout Int) throws {
        if let v = try integer(i, type: "int") { out = Int(v) }
    }

    func int64(_ i: Int, _ out: inout Int64) throws {
        if let v = try integer(i, type: "int64") { out = v }
    }

    /// Decodes an object into a struct whose JSON names are `fields`, calling
    /// `body(fieldIndex, valueNode)` for each member that matches one.
    func object(_ i: Int, type: String, fields: [String], _ body: (Int, Int) throws -> Void) throws {
        switch doc.kind(i) {
        case .null:
            return
        case .object:
            let exact = fields.map { Array($0.utf8) }
            for m in doc.members(i) {
                let name = doc.unquotedBytes(m.name)
                let key = String(decoding: name, as: UTF8.self)
                guard let f = exact.firstIndex(of: name)
                        ?? fields.firstIndex(where: { GoText.equalFold(key, ascii: $0) }) else { continue }
                path.append(key)
                try body(f, m.value)
                path.removeLast()
            }
        default:
            throw typeError(kindName(i), type)
        }
    }

    /// Decodes node `i` into a streamed slice. Until the first `each`, every
    /// element is checked by decoding it into a copy of `zero`; after that the
    /// elements are only counted.
    func stream<T>(_ i: Int, _ s: inout GoStream<T>, type: String, zero: T,
                   _ element: (Int, inout T) throws -> Void) throws {
        switch doc.kind(i) {
        case .null:
            s.runs.removeAll()
        case .array:
            var n = 0
            for e in doc.elements(i) {
                if !checked {
                    var scratch = zero
                    path.append(String(n))
                    try element(e, &scratch)
                    path.removeLast()
                }
                n += 1
            }
            if n == 0 { s.runs.removeAll() } else { s.runs.append((i, n)) }
        default:
            throw typeError(kindName(i), type)
        }
    }

    /// Calls `body` with each element of `s` in order, after the decode that
    /// filled `s` has checked the whole document. `body` returns false to stop.
    func each<T>(_ s: GoStream<T>, zero: T, _ element: (Int, inout T) throws -> Void,
                 _ body: (inout T) throws -> Bool) throws {
        checked = true
        var cursors = s.runs.map { (next: $0.node + 1, left: $0.count) }
        for _ in 0..<s.count {
            var v = zero
            var live = 0
            for r in cursors.indices {
                let c = cursors[r]
                try element(c.next, &v)
                if c.left > 1 {
                    cursors[live] = (doc.nodes[c.next].after, c.left - 1)
                    live += 1
                }
            }
            cursors.removeLast(cursors.count - live)
            guard try body(&v) else { return }
        }
    }

    func pointer<T>(_ i: Int, _ p: inout T?, zero: T, _ pointee: (Int, inout T) throws -> Void) throws {
        if doc.kind(i) == .null {
            p = nil
            return
        }
        var v = p ?? zero
        defer { p = v }
        try pointee(i, &v)
    }
}
