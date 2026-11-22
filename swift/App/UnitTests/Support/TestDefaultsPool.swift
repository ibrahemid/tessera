import Foundation
import os
import XCTest
@testable import Tessera

enum TestDefaultsPoolError: Error, Equatable, CustomStringConvertible {
    case notHeld(suiteName: String)
    case refused(suiteName: String)

    var description: String {
        switch self {
        case let .notHeld(name): "\(name) is not held: take a suite name from makeSuiteName()"
        case let .refused(name): "UserDefaults refused the suite name \(name)"
        }
    }
}

/// Defaults suites for unit tests from a fixed set of names, `tessera.tests.<slot>.<n>`: `<slot>` is this
/// process's slot and `<n>` the lowest index no test holds, so every run reuses the same preference files.
final class TestDefaultsPool: Sendable {
    static let namePrefix = "tessera.tests"
    static let shared = TestDefaultsPool(slot: AppDependencies.processSlotNumber)

    let slot: Int
    private let held = OSAllocatedUnfairLock(initialState: Set<String>())

    private init(slot: Int) {
        self.slot = slot
    }

    func name(at index: Int) -> String {
        "\(Self.namePrefix).\(slot).\(index)"
    }

    /// Holds the lowest free name and empties its domain, so nothing a previous holder wrote is left.
    func claimName() -> String {
        let claimed = held.withLock { held in
            var index = 0
            while held.contains(self.name(at: index)) { index += 1 }
            let available = self.name(at: index)
            held.insert(available)
            return available
        }
        Self.empty(claimed)
        return claimed
    }

    /// Empties the domain and frees the name for the next holder.
    func free(_ name: String) {
        Self.empty(name)
        _ = held.withLock { $0.remove(name) }
    }

    /// An instance over a suite the pool holds.
    func defaults(named name: String) throws(TestDefaultsPoolError) -> UserDefaults {
        guard held.withLock({ $0.contains(name) }) else { throw .notHeld(suiteName: name) }
        guard let defaults = UserDefaults(suiteName: name) else { throw .refused(suiteName: name) }
        return defaults
    }

    private static func empty(_ name: String) {
        UserDefaults().removePersistentDomain(forName: name)
    }
}

extension XCTestCase {
    /// A suite name from the pool, emptied now and again when the test ends, when the name is freed.
    func makeSuiteName() -> String {
        let pool = TestDefaultsPool.shared
        let name = pool.claimName()
        addTeardownBlock { pool.free(name) }
        return name
    }

    /// A UserDefaults suite from the pool, emptied now and again when the test ends.
    func makeThrowawayDefaults() throws -> UserDefaults {
        try TestDefaultsPool.shared.defaults(named: makeSuiteName())
    }
}
