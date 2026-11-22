import XCTest
@testable import Tessera

final class TestDefaultsPoolTests: XCTestCase {
    private let pool = TestDefaultsPool.shared

    private func pooledName(_ index: Int) -> String {
        "\(TestDefaultsPool.namePrefix).\(AppDependencies.processSlotNumber).\(index)"
    }

    func testATestStartsFromTheFirstNameOfItsSlot() {
        XCTAssertEqual(pool.slot, AppDependencies.processSlotNumber)
        XCTAssertEqual(makeSuiteName(), pooledName(0))
    }

    func testAnotherTestGetsTheSameNamesAgain() {
        XCTAssertEqual([makeSuiteName(), makeSuiteName()], [pooledName(0), pooledName(1)])
    }

    func testTwoSuitesHeldAtOnceDiffer() throws {
        let first = makeSuiteName()
        let second = makeSuiteName()
        XCTAssertNotEqual(first, second)
        try pool.defaults(named: first).set("first", forKey: "value")
        XCTAssertNil(try pool.defaults(named: second).object(forKey: "value"))
        XCTAssertEqual(try pool.defaults(named: first).string(forKey: "value"), "first")
    }

    func testAHandedOutSuiteIsEmptyWhenThePreviousHolderLeftValues() throws {
        let previous = pool.claimName()
        addTeardownBlock { [pool] in pool.free(previous) }
        let stale = try pool.defaults(named: previous)
        stale.set("kept", forKey: "value")
        pool.free(previous)
        stale.set("written after the name was freed", forKey: "late")

        let next = makeSuiteName()
        XCTAssertEqual(next, previous)
        let defaults = try pool.defaults(named: next)
        XCTAssertNil(defaults.object(forKey: "value"))
        XCTAssertNil(defaults.object(forKey: "late"))
    }

    func testFreeingANameEmptiesItsSuiteAndClosesIt() throws {
        let name = pool.claimName()
        addTeardownBlock { [pool] in pool.free(name) }
        let defaults = try pool.defaults(named: name)
        defaults.set(1, forKey: "count")
        pool.free(name)
        XCTAssertNil(defaults.object(forKey: "count"))
        XCTAssertThrowsError(try pool.defaults(named: name)) {
            XCTAssertEqual($0 as? TestDefaultsPoolError, .notHeld(suiteName: name))
        }
    }
}
