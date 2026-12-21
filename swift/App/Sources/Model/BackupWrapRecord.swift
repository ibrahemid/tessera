import Foundation

enum KeyTestResult: String, Codable, Sendable {
    case opens, differs, noFile, unreadable
}

struct BackupWrapRecord: Codable, Equatable, Sendable {
    var backedUp: [String] = []
    var superseded: [String] = []
    var retired: [String] = []
    var unverified: [String] = []
    var undecided: [String] = []
    var cleanupOwed = false
    var undecidedFiles = 0
    var undecidedReported = false
    var vaultSHA256 = ""

    static let supersededCap = 32, retiredCap = 32, unverifiedCap = 64

    init() {}

    private enum CodingKeys: String, CodingKey {
        case backedUp = "backed_up"
        case superseded, retired, unverified, undecided
        case cleanupOwed = "cleanup_owed"
        case undecidedFiles = "undecided_files"
        case undecidedReported = "undecided_reported"
        case vaultSHA256 = "vault_sha256"
    }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        backedUp = try c.decodeIfPresent([String].self, forKey: .backedUp) ?? []
        superseded = try c.decodeIfPresent([String].self, forKey: .superseded) ?? []
        retired = try c.decodeIfPresent([String].self, forKey: .retired) ?? []
        unverified = try c.decodeIfPresent([String].self, forKey: .unverified) ?? []
        undecided = try c.decodeIfPresent([String].self, forKey: .undecided) ?? []
        cleanupOwed = try c.decodeIfPresent(Bool.self, forKey: .cleanupOwed) ?? false
        undecidedFiles = try c.decodeIfPresent(Int.self, forKey: .undecidedFiles) ?? 0
        undecidedReported = try c.decodeIfPresent(Bool.self, forKey: .undecidedReported) ?? false
        vaultSHA256 = try c.decodeIfPresent(String.self, forKey: .vaultSHA256) ?? ""
    }

    mutating func observe(current: [String]) {
        let now = Set(current)
        let known = Set(superseded + retired + undecided)
        let missing = backedUp.filter { !now.contains($0) && !known.contains($0) }
        unverified = Self.union(unverified, missing)
        backedUp = backedUp.filter { now.contains($0) }
        dropFromClasses(now)
        trim()
    }

    mutating func retire(removed: [String], current: [String]) {
        let now = Set(current)
        let held = Set(undecided)
        let leaving = Self.union(removed, superseded).filter { !now.contains($0) && !held.contains($0) }
        let gone = Set(leaving)
        let before = Set(retired)
        backedUp = backedUp.filter { !gone.contains($0) }
        unverified = unverified.filter { !gone.contains($0) }
        superseded = []
        retired = Self.union(retired, leaving)
        if leaving.contains(where: { !before.contains($0) }) { cleanupOwed = true }
        dropFromClasses(now)
        trim()
    }

    mutating func supersede(removed: [String], current: [String]) {
        let now = Set(current)
        let adding = removed.filter { !now.contains($0) }
        let moved = Set(adding)
        backedUp = backedUp.filter { !moved.contains($0) }
        retired = retired.filter { !moved.contains($0) }
        unverified = unverified.filter { !moved.contains($0) }
        undecided = undecided.filter { !moved.contains($0) }
        superseded = Self.union(superseded, adding)
        dropFromClasses(now)
        trim()
    }

    mutating func rebaseline(current: [String]) {
        backedUp = []
        superseded = []
        unverified = []
        vaultSHA256 = ""
        dropFromClasses(Set(current))
        trim()
    }

    var keyTestWraps: [String] {
        unverified.isEmpty ? [] : Self.union(unverified, superseded)
    }

    var rotationKeyTestWraps: [String] {
        Self.union(unverified, superseded)
    }

    mutating func keyTested(_ result: KeyTestResult) {
        switch result {
        case .opens:
            superseded = Self.union(superseded, unverified)
        case .differs:
            moveToUndecided()
        case .unreadable:
            if !unverified.isEmpty { moveToUndecided() }
        case .noFile:
            break
        }
        unverified = []
        trim()
    }

    private mutating func moveToUndecided() {
        let adding = Self.union(unverified, superseded)
        let before = Set(undecided)
        undecided = Self.union(undecided, adding)
        superseded = []
        if adding.contains(where: { !before.contains($0) }) { undecidedReported = false }
    }

    mutating func deleteUndecided() {
        let moving = Set(undecided)
        if !undecided.isEmpty { cleanupOwed = true }
        backedUp = backedUp.filter { !moving.contains($0) }
        superseded = superseded.filter { !moving.contains($0) }
        unverified = unverified.filter { !moving.contains($0) }
        retired = Self.union(retired, undecided)
        undecided = []
        undecidedFiles = 0
        undecidedReported = false
        trim()
    }

    mutating func keepUndecided() {
        undecided = []
        undecidedFiles = 0
        undecidedReported = false
    }

    mutating func backed(written: [String], digest: String) {
        backedUp = Self.union([], written)
        vaultSHA256 = digest
        dropFromClasses(Set(written))
        trim()
    }

    mutating func cleaned(covering: [String]) {
        if Set(retired).isSubset(of: Set(covering)) { cleanupOwed = false }
        trim()
    }

    mutating func counted(undecidedFiles n: Int) {
        undecidedFiles = n
        if n == 0 {
            undecided = []
            undecidedReported = false
        }
    }

    var needsReport: Bool { undecidedFiles > 0 && !undecidedReported }

    mutating func markReported() { undecidedReported = true }

    func belongs(fileWraps: [String], current: [String]) -> Bool {
        let owned = Set(current).union(superseded).union(retired)
        return fileWraps.contains { owned.contains($0) }
    }

    func isUndecided(fileWraps: [String], current: [String]) -> Bool {
        guard !belongs(fileWraps: fileWraps, current: current) else { return false }
        let held = Set(undecided)
        return fileWraps.contains { held.contains($0) }
    }

    func isCleanupTarget(fileWraps: [String], current: [String]) -> Bool {
        let gone = Set(retired)
        let now = Set(current)
        return fileWraps.contains { gone.contains($0) } && !fileWraps.contains { now.contains($0) }
    }

    func needsBackup(digest: String) -> Bool { vaultSHA256 != digest }

    private mutating func dropFromClasses(_ wraps: Set<String>) {
        guard !wraps.isEmpty else { return }
        superseded = superseded.filter { !wraps.contains($0) }
        retired = retired.filter { !wraps.contains($0) }
        unverified = unverified.filter { !wraps.contains($0) }
        undecided = undecided.filter { !wraps.contains($0) }
    }

    private mutating func trim() {
        superseded = Array(superseded.suffix(Self.supersededCap))
        if !cleanupOwed { retired = Array(retired.suffix(Self.retiredCap)) }
        unverified = Array(unverified.suffix(Self.unverifiedCap))
    }

    private static func union(_ base: [String], _ adding: [String]) -> [String] {
        var seen = Set(base)
        var out = base
        for item in adding where seen.insert(item).inserted { out.append(item) }
        return out
    }
}
