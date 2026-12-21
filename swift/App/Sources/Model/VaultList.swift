import AppKit
import Foundation
import SwiftUI
import TesseraCore

enum VaultScope: Hashable {
    case all, pinned, folder(String)
    case tag(String)
    case trash
}

struct VaultSection: Equatable, Identifiable {
    enum Kind: Hashable { case pinned, others, single }
    let kind: Kind
    let accounts: [Account]
    var id: Kind { kind }
}

struct VaultCounts: Equatable {
    var all = 0
    var pinned = 0
    var folders: [String: Int] = [:]
    var tags: [String: Int] = [:]
    var trash = 0
}

struct FolderRemoval: Equatable, Identifiable {
    static let action = "Remove Folder"

    let folder: String
    let count: Int
    var id: String { folder }

    init(folder: String, accounts: [Account]) {
        self.folder = folder
        count = accounts.filter { $0.folder == folder }.count
    }

    var title: String { "Remove the \(folder) folder?" }

    var message: String {
        count == 1
            ? "1 account in it stays in your vault, outside any folder."
            : "\(count) accounts in it stay in your vault, outside any folder."
    }
}

struct TagRemoval: Equatable, Identifiable {
    static let action = UserMessage.removeTagUndoName

    let tag: String
    let count: Int
    var id: String { tag }

    init(tag: String, accounts: [Account]) {
        self.tag = tag
        count = accounts.filter { $0.tags.contains(tag) }.count
    }

    var title: String { "Remove #\(tag) from every account?" }

    var message: String {
        count == 1
            ? "1 account loses the tag and stays in your vault."
            : "\(count) accounts lose the tag and stay in your vault."
    }
}

/// A confirmed purge works on this snapshot: accounts that change after it
/// was taken are left alone.
struct TrashPurge: Equatable, Identifiable {
    enum Kind: Equatable { case selected, everything }

    let kind: Kind
    let snapshot: [Account]

    var id: String { "\(kind):" + snapshot.map(\.id).joined(separator: ",") }

    init?(selected targets: [Account]) {
        let trashed = targets.filter(\.isTrashed)
        guard !trashed.isEmpty else { return nil }
        kind = .selected
        snapshot = trashed
    }

    init?(everything accounts: [Account]) {
        let trashed = TrashOrder.newestFirst(accounts)
        guard !trashed.isEmpty else { return nil }
        kind = .everything
        snapshot = trashed
    }

    var confirmation: UserMessage.PurgeConfirmation {
        let names = snapshot.map(\.displayName)
        return kind == .selected
            ? UserMessage.deletePermanentlyConfirmation(names)
            : UserMessage.emptyTrashConfirmation(names)
    }
}

struct UnknownTypeBanner: Equatable {
    static let action = "Open App Store"
    static let appStoreURL = URL(string: "macappstore://apps.apple.com/app/id6788814172")!

    let name: String
    let others: Int

    init?(_ accounts: [Account]) {
        let ordered = VaultList.visible(accounts, scope: .all, query: "") + TrashOrder.newestFirst(accounts)
        let unknown = ordered.filter { !RowCode($0).hasCode }
        guard let first = unknown.first else { return nil }
        name = first.displayName
        others = unknown.count - 1
    }

    var message: String {
        let ask = "Update Tessera to make changes."
        switch others {
        case 0: return "\(name) uses an account type this version can’t edit. \(ask)"
        case 1: return "\(name) and 1 more account use account types this version can’t edit. \(ask)"
        default: return "\(name) and \(others) more accounts use account types this version can’t edit. \(ask)"
        }
    }

    @MainActor static func openAppStore(using open: OpenURLAction) {
        open(appStoreURL)
    }
}

enum VaultList {
    static func matches(_ account: Account, query: String) -> Bool {
        let terms = query.split(whereSeparator: \.isWhitespace).compactMap { raw -> String? in
            let term = raw.drop { $0 == "#" }
            return term.isEmpty ? nil : String(term)
        }
        guard !terms.isEmpty else { return true }
        let fields = [account.issuer, account.account, account.handle, account.folder] + account.tags
        return terms.allSatisfy { term in
            fields.contains { $0.range(of: term, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
        }
    }

    static func inScope(_ account: Account, _ scope: VaultScope) -> Bool {
        if scope == .trash { return account.isTrashed }
        guard !account.isTrashed else { return false }
        switch scope {
        case .all, .trash: return true
        case .pinned: return account.pinned
        case .folder(let f): return account.folder == f
        case .tag(let t): return account.tags.contains(t)
        }
    }

    /// `accounts` is the whole payload: the Trash scope lists its trashed
    /// accounts newest first, every other scope only live ones in display order.
    static func sections(_ accounts: [Account], scope: VaultScope, query: String,
                         sort: ListSort = .standard) -> [VaultSection] {
        guard scope != .trash else {
            let shown = TrashOrder.newestFirst(accounts).filter { matches($0, query: query) }
            return shown.isEmpty ? [] : [VaultSection(kind: .single, accounts: shown)]
        }
        let shown = ManualOrder.displayOrder(Account.live(accounts), sort: sort)
            .filter { inScope($0, scope) && matches($0, query: query) }
        guard scope == .all else {
            return shown.isEmpty ? [] : [VaultSection(kind: .single, accounts: shown)]
        }
        let pinned = shown.filter(\.pinned)
        let others = shown.filter { !$0.pinned }
        if pinned.isEmpty || others.isEmpty {
            return shown.isEmpty ? [] : [VaultSection(kind: .single, accounts: pinned + others)]
        }
        return [VaultSection(kind: .pinned, accounts: pinned), VaultSection(kind: .others, accounts: others)]
    }

    static func visible(_ accounts: [Account], scope: VaultScope, query: String,
                        sort: ListSort = .standard) -> [Account] {
        sections(accounts, scope: scope, query: query, sort: sort).flatMap(\.accounts)
    }

    static func isReorderable(scope: VaultScope, query: String, sort: ListSort = .standard) -> Bool {
        sort.allowsReorder && scope == .all && query.trimmingCharacters(in: .whitespaces).isEmpty
    }

    /// The scope and search that show every one of `ids`: the current ones
    /// when they already do, otherwise every account with no search.
    static func revealing(_ ids: [String], in accounts: [Account], scope: VaultScope, query: String,
                          sort: ListSort = .standard) -> (scope: VaultScope, query: String) {
        let shown = Set(visible(accounts, scope: scope, query: query, sort: sort).map(\.id))
        return ids.allSatisfy(shown.contains) ? (scope, query) : (.all, "")
    }

    static func counts(_ accounts: [Account]) -> VaultCounts {
        var c = VaultCounts()
        for a in accounts {
            guard !a.isTrashed else {
                c.trash += 1
                continue
            }
            c.all += 1
            if a.pinned { c.pinned += 1 }
            if !a.folder.isEmpty { c.folders[a.folder, default: 0] += 1 }
            for t in Set(a.tags) { c.tags[t, default: 0] += 1 }
        }
        return c
    }

    static func tags(in accounts: [Account]) -> [String] {
        Array(Set(accounts.flatMap(\.tags))).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    static func dragPayload(for id: String, selection: VaultSelection, order: [String]) -> String {
        selection.isMultiple && selection.contains(id) ? selection.ordered(in: order).joined(separator: "\n") : id
    }

    static func droppedIDs(_ items: [String], known: Set<String>) -> Set<String> {
        Set(items.flatMap { $0.split(whereSeparator: \.isNewline).map(String.init) }.filter(known.contains))
    }
}

enum RowClick: Equatable {
    case activate, toggle, extend

    init(modifiers: NSEvent.ModifierFlags) {
        if modifiers.contains(.command) {
            self = .toggle
        } else if modifiers.contains(.shift) {
            self = .extend
        } else {
            self = .activate
        }
    }
}

enum TypeToSearch {
    static func text(from characters: String, modifiers: EventModifiers) -> String? {
        guard modifiers.isDisjoint(with: [.command, .control, .option]), !characters.isEmpty else { return nil }
        let printable = characters.unicodeScalars.allSatisfy { scalar in
            !CharacterSet.controlCharacters.contains(scalar) && !(0xF700...0xF8FF).contains(scalar.value)
        }
        return printable ? characters : nil
    }
}

enum VaultKeyRoute: Equatable {
    case move(by: Int, extending: Bool)
    case reorder(by: Int)
    case delete
    case activate
    case escape
    case type(String)

    static func route(key: KeyEquivalent, characters: String, modifiers: EventModifiers,
                      searchFocused: Bool, listFocused: Bool = false) -> VaultKeyRoute? {
        let step = key == .downArrow ? 1 : key == .upArrow ? -1 : nil
        let held = modifiers.intersection([.command, .control, .option, .shift])
        if let step, searchFocused || listFocused {
            if held == [.command, .option] { return .reorder(by: step) }
            guard held.isSubset(of: .shift) else { return nil }
            return .move(by: step, extending: held == .shift)
        }
        guard listFocused && !searchFocused else {
            return searchFocused ? nil : TypeToSearch.text(from: characters, modifiers: modifiers).map(VaultKeyRoute.type)
        }
        if held.isEmpty {
            switch key {
            // KeyPress reports the Delete key as U+007F; KeyEquivalent.delete is U+0008.
            case .delete, KeyEquivalent("\u{7F}"): return .delete
            case .return: return .activate
            case .escape: return .escape
            default: break
            }
        }
        return TypeToSearch.text(from: characters, modifiers: modifiers).map(VaultKeyRoute.type)
    }
}

struct VaultSelection: Equatable {
    private(set) var ids: Set<String> = []
    private(set) var cursor: String?
    private(set) var anchor: String?

    var count: Int { ids.count }
    var isEmpty: Bool { ids.isEmpty }
    var isMultiple: Bool { ids.count > 1 }
    var single: String? { ids.count == 1 ? ids.first : nil }

    func contains(_ id: String) -> Bool { ids.contains(id) }

    func ordered(in order: [String]) -> [String] { order.filter { ids.contains($0) } }

    mutating func select(_ id: String) {
        ids = [id]
        cursor = id
        anchor = id
    }

    /// Selects the ones among `picked` that `order` shows, with the cursor on
    /// the first of them. Changes nothing when `order` shows none.
    mutating func select(_ picked: [String], in order: [String]) {
        let wanted = Set(picked)
        let shown = order.filter(wanted.contains)
        guard let first = shown.first else { return }
        ids = Set(shown)
        cursor = first
        anchor = first
    }

    mutating func toggle(_ id: String, in order: [String]) {
        if ids.contains(id) {
            ids.remove(id)
            if cursor == id || cursor.map({ !ids.contains($0) }) == true {
                cursor = order.first { ids.contains($0) }
            }
            anchor = cursor
        } else {
            ids.insert(id)
            cursor = id
            anchor = id
        }
    }

    mutating func extend(to id: String, in order: [String]) {
        guard let end = order.firstIndex(of: id) else { return }
        let start = anchor.flatMap { order.firstIndex(of: $0) } ?? cursor.flatMap { order.firstIndex(of: $0) } ?? end
        ids = Set(order[min(start, end)...max(start, end)])
        anchor = order[start]
        cursor = id
    }

    mutating func move(by delta: Int, in order: [String], extending: Bool) {
        guard !order.isEmpty, delta != 0 else { return }
        let target: String
        if let c = cursor, let i = order.firstIndex(of: c) {
            target = order[max(0, min(order.count - 1, i + delta))]
        } else {
            target = delta > 0 ? order[0] : order[order.count - 1]
        }
        if extending { extend(to: target, in: order) } else { select(target) }
    }

    mutating func prune(to order: [String]) {
        let shown = Set(order)
        ids.formIntersection(shown)
        if let c = cursor, !shown.contains(c) { cursor = order.first { ids.contains($0) } }
        if let a = anchor, !shown.contains(a) { anchor = cursor }
    }

    mutating func clear() {
        ids = []
        cursor = nil
        anchor = nil
    }

    mutating func click(_ id: String, _ kind: RowClick, in order: [String]) {
        switch kind {
        case .activate: select(id)
        case .toggle: toggle(id, in: order)
        case .extend: extend(to: id, in: order)
        }
    }

    func targets(clicked id: String?, in order: [String]) -> [String] {
        guard let id else { return ordered(in: order) }
        return isMultiple && ids.contains(id) ? ordered(in: order) : [id]
    }

    func activationTarget(in order: [String]) -> String? {
        if let cursor, order.contains(cursor) { return cursor }
        return order.first
    }
}

enum TickSchedule {
    static let lead: TimeInterval = 0.02

    static func nextFire(after date: Date) -> Date {
        Date(timeIntervalSince1970: date.timeIntervalSince1970.rounded(.down) + 1 + lead)
    }
}

enum CodeTiming {
    static let copyNextBelow: TimeInterval = 3
    static let showNextWithin = 5

    static func isTimeBased(_ a: Account) -> Bool { a.type != .hotp && period(of: a) > 0 }

    static func period(of a: Account) -> Int { a.type == .steam ? 30 : a.period }

    static func remaining(_ a: Account, at time: Date) -> Int {
        OTP.remainingSeconds(time: time, period: period(of: a))
    }

    static func windowEnd(_ a: Account, at time: Date) -> Date {
        let p = Int64(period(of: a))
        guard p > 0 else { return time }
        let t = Int64(time.timeIntervalSince1970.rounded(.down))
        return Date(timeIntervalSince1970: TimeInterval((t / p + 1) * p))
    }

    static func shouldCopyNext(_ a: Account, at time: Date) -> Bool {
        isTimeBased(a) && windowEnd(a, at: time).timeIntervalSince(time) < copyNextBelow
    }

    static func showsNext(_ a: Account, at time: Date, selected: Bool) -> Bool {
        isTimeBased(a) && (selected || remaining(a, at: time) <= showNextWithin)
    }
}

enum RingMotion {
    static func animates(from old: Double?, to new: Double, reduceMotion: Bool) -> Bool {
        guard !reduceMotion, let old else { return false }
        return new < old
    }
}

enum VaultEdit {
    static func normalizedTag(_ raw: String) -> String? {
        let t = TextClean.text(raw).drop { $0 == "#" }
        let tag = String(t).trimmingCharacters(in: .whitespacesAndNewlines)
        return tag.isEmpty ? nil : tag
    }

    @discardableResult
    static func setPinned(_ pinned: Bool, ids: Set<String>, in accounts: inout [Account], at stamp: Int64) -> Int {
        apply(to: &accounts, at: stamp) { a in
            guard ids.contains(a.id), a.pinned != pinned else { return false }
            a.pinned = pinned
            return true
        }
    }

    @discardableResult
    static func setFolder(_ folder: String, ids: Set<String>, in accounts: inout [Account], at stamp: Int64) -> Int {
        let name = folder.trimmingCharacters(in: .whitespaces)
        return apply(to: &accounts, at: stamp) { a in
            guard ids.contains(a.id), a.folder != name else { return false }
            a.folder = name
            return true
        }
    }

    @discardableResult
    static func addTag(_ raw: String, ids: Set<String>, in accounts: inout [Account], at stamp: Int64) -> Int {
        guard let tag = normalizedTag(raw) else { return 0 }
        return apply(to: &accounts, at: stamp) { a in
            guard ids.contains(a.id), !a.tags.contains(tag) else { return false }
            a.tags.append(tag)
            return true
        }
    }

    @discardableResult
    static func removeTag(_ tag: String, ids: Set<String>, in accounts: inout [Account], at stamp: Int64) -> Int {
        apply(to: &accounts, at: stamp) { a in
            guard ids.contains(a.id), a.tags.contains(tag) else { return false }
            a.tags.removeAll { $0 == tag }
            return true
        }
    }

    @discardableResult
    static func renameFolder(_ old: String, to new: String, in accounts: inout [Account], at stamp: Int64) -> Int {
        let name = new.trimmingCharacters(in: .whitespaces)
        guard !old.isEmpty, !name.isEmpty, name != old else { return 0 }
        return apply(to: &accounts, at: stamp) { a in
            guard a.folder == old else { return false }
            a.folder = name
            return true
        }
    }

    @discardableResult
    static func removeFolder(_ name: String, in accounts: inout [Account], at stamp: Int64) -> Int {
        guard !name.isEmpty else { return 0 }
        return apply(to: &accounts, at: stamp) { a in
            guard a.folder == name else { return false }
            a.folder = ""
            return true
        }
    }

    /// Puts `name` back on the accounts among `ids` that still have no folder
    /// and still carry `removedAt` as their `updatedAt`, so a later edit wins.
    @discardableResult
    static func restoreFolder(_ name: String, ids: Set<String>, removedAt: Int64,
                              in accounts: inout [Account], at stamp: Int64) -> Int {
        guard !name.isEmpty else { return 0 }
        return apply(to: &accounts, at: stamp) { a in
            guard ids.contains(a.id), a.folder.isEmpty, a.updatedAt == removedAt else { return false }
            a.folder = name
            return true
        }
    }

    @discardableResult
    static func renameTag(_ old: String, to raw: String, in accounts: inout [Account], at stamp: Int64) -> Int {
        guard !old.isEmpty, let new = normalizedTag(raw), new != old else { return 0 }
        return apply(to: &accounts, at: stamp) { a in
            guard let i = a.tags.firstIndex(of: old) else { return false }
            if !a.tags.contains(new) { a.tags[i] = new }
            a.tags.removeAll { $0 == old }
            return true
        }
    }

    @discardableResult
    static func removeTagEverywhere(_ tag: String, in accounts: inout [Account], at stamp: Int64) -> Int {
        apply(to: &accounts, at: stamp) { a in
            guard a.tags.contains(tag) else { return false }
            a.tags.removeAll { $0 == tag }
            return true
        }
    }

    struct TagEdit: Equatable, Sendable {
        let before: [String]
        let after: [String]
    }

    static func tagEdits(from old: [Account], to new: [Account]) -> [String: TagEdit] {
        let before = Dictionary(old.map { ($0.id, $0.tags) }, uniquingKeysWith: { a, _ in a })
        var edits: [String: TagEdit] = [:]
        for a in new {
            guard let tags = before[a.id], tags != a.tags else { continue }
            edits[a.id] = TagEdit(before: tags, after: a.tags)
        }
        return edits
    }

    @discardableResult
    static func restoreTags(_ edits: [String: TagEdit], changedAt: Int64,
                            in accounts: inout [Account], at stamp: Int64) -> Int {
        apply(to: &accounts, at: stamp) { a in
            guard let edit = edits[a.id], a.updatedAt == changedAt, a.tags == edit.after else { return false }
            a.tags = edit.before
            return true
        }
    }

    private static func apply(to accounts: inout [Account], at stamp: Int64,
                              _ change: (inout Account) -> Bool) -> Int {
        var changed = 0
        for i in accounts.indices where change(&accounts[i]) {
            accounts[i].updatedAt = stamp
            changed += 1
        }
        return changed
    }
}
