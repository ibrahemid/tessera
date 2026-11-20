import Darwin
import Foundation
import os
import TesseraCore

enum MergeDirection: CaseIterable, Identifiable {
    case intoThisVault, intoOtherFile, both

    var id: Self { self }
    var writesHere: Bool { self != .intoOtherFile }
    var writesThere: Bool { self != .intoThisVault }

    var title: String {
        switch self {
        case .intoThisVault: return "Into this vault"
        case .intoOtherFile: return "Into the other file"
        case .both: return "Both ways"
        }
    }
}

struct MergeSideReport: Equatable {
    var added = 0, updated = 0, trashed = 0, unchanged = 0, duplicate = 0, invalid = 0

    init(added: Int = 0, updated: Int = 0, trashed: Int = 0, unchanged: Int = 0, duplicate: Int = 0, invalid: Int = 0) {
        self.added = added
        self.updated = updated
        self.trashed = trashed
        self.unchanged = unchanged
        self.duplicate = duplicate
        self.invalid = invalid
    }

    init(_ counts: Merge.Counts) {
        self.init(added: counts.added, updated: counts.updated, trashed: counts.trashed,
                  unchanged: counts.unchanged, duplicate: counts.duplicate, invalid: counts.invalid)
    }

    /// The non-zero counts in plain words, in the order the CLI prints them.
    var phrase: String {
        [(added, "added"), (updated, "updated"), (trashed, "moved to the Trash"),
         (unchanged, "unchanged"), (duplicate, "already present"), (invalid, "invalid")]
            .filter { $0.0 > 0 }
            .map { "\($0.0) \($0.1)" }
            .joined(separator: ", ")
    }
}

struct MergeReport: Equatable {
    var here: MergeSideReport?
    var there: MergeSideReport?
}

/// A vault file chosen to merge with, before its key is known.
struct MergeCandidate: Sendable {
    let url: URL
    let envelope: Envelope

    /// Whether writing this file can raise it to a format older tools refuse.
    var isVersion1: Bool { envelope.version == 1 }
}

/// A vault file opened for a merge, with the DEK that opened it.
struct MergeSource: Sendable {
    let candidate: MergeCandidate
    let dek: Data

    var url: URL { candidate.url }
}

enum MergeOpening {
    case opened(MergeSource)
    case needsPassphrase(MergeCandidate)
    case failed(String)
}

enum MergeRunResult: Equatable {
    case merged(MergeReport)
    case cancelled
    case failed(String, partial: MergeReport)
}

/// One side of a merge: the core merge, then the handle pass every written
/// vault gets.
enum MergeStep {
    static func apply(destination: [Account], incoming: [Account]) throws -> (accounts: [Account], counts: Merge.Counts) {
        var (accounts, counts) = Merge.into(destination, incoming)
        Handles.assign(&accounts)
        try Handles.checkUniqueness(accounts)
        return (accounts, counts)
    }
}

/// Thrown from a transform when the merge changes nothing, so no write happens.
struct MergeUnchanged: Error {}

/// What the last run of a commit transform saw and counted; a transform can
/// run more than once when the file changes under it.
final class MergeRecord: Sendable {
    private let state = OSAllocatedUnfairLock<(before: [Account], counts: Merge.Counts)?>(initialState: nil)

    func set(before: [Account], counts: Merge.Counts) { state.withLock { $0 = (before, counts) } }

    var before: [Account]? { state.withLock { $0?.before } }
    var counts: Merge.Counts? { state.withLock { $0?.counts } }
}

enum MergeFiles {
    /// Whether both URLs name one file on disk, through a link or a second name included.
    static func isSameFile(_ a: URL, _ b: URL) -> Bool {
        var x = stat()
        var y = stat()
        guard stat(a.path, &x) == 0, stat(b.path, &y) == 0 else { return false }
        return x.st_dev == y.st_dev && x.st_ino == y.st_ino
    }
}
