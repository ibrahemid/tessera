import XCTest
@testable import Tessera

final class ProcessSlotTests: XCTestCase {
    private func makeSlotDirectory() -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("tessera-slot-tests-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return directory
    }

    func testTwoHoldersGetDifferentSlots() throws {
        let directory = makeSlotDirectory()
        let first = try ProcessSlot.claim(in: directory, count: 4)
        let second = try ProcessSlot.claim(in: directory, count: 4)
        XCTAssertEqual(first.number, 0)
        XCTAssertEqual(second.number, 1)
    }

    func testAReleasedSlotIsClaimedAgain() throws {
        let directory = makeSlotDirectory()
        var first: ProcessSlot? = try ProcessSlot.claim(in: directory, count: 4)
        let second = try ProcessSlot.claim(in: directory, count: 4)
        XCTAssertEqual(first?.number, 0)
        first = nil
        let third = try ProcessSlot.claim(in: directory, count: 4)
        XCTAssertEqual(third.number, 0)
        XCTAssertEqual(second.number, 1)
    }

    func testClaimingWhenEverySlotIsHeldThrows() throws {
        let directory = makeSlotDirectory()
        let held = try (0..<2).map { _ in try ProcessSlot.claim(in: directory, count: 2) }
        XCTAssertEqual(held.map(\.number), [0, 1])
        XCTAssertThrowsError(try ProcessSlot.claim(in: directory, count: 2)) {
            XCTAssertEqual($0 as? ProcessSlotError, .allTaken(count: 2, directory: directory.path))
        }
    }

    func testTheSlotsStayAFixedSetOfFiles() throws {
        let directory = makeSlotDirectory()
        for _ in 0..<5 {
            _ = try ProcessSlot.claim(in: directory, count: 3)
        }
        let slots = [try ProcessSlot.claim(in: directory, count: 3), try ProcessSlot.claim(in: directory, count: 3)]
        XCTAssertEqual(slots.map(\.number), [0, 1])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted(), ["0.lock", "1.lock"])
    }

    func testAnotherProcessInTheContainerGetsOtherSuitesAndRollbackFolders() throws {
        let own = AppDependencies.processSlotNumber
        let other = try ProcessSlot.claim(in: AppDependencies.slotDirectory, count: AppDependencies.slotCount)
        XCTAssertNotEqual(other.number, own)
        XCTAssertEqual(AppDependencies.demoSuiteName, "com.ibrahemid.tessera.demo.\(own)")
        XCTAssertEqual(AppDependencies.uiTestSuiteName, "com.ibrahemid.tessera.uitest.\(own)")
        addTeardownBlock {
            UserDefaults().removePersistentDomain(forName: AppDependencies.uiTestSuiteName)
        }
        let demo = AppDependencies.demo()
        let uiTest = AppDependencies.uiTest()
        XCTAssertEqual(demo.rollback.directory.lastPathComponent, "tessera-demo-rollback-\(own)")
        XCTAssertEqual(uiTest.rollback.directory.lastPathComponent, "tessera-uitest-rollback-\(own)")
    }
}
