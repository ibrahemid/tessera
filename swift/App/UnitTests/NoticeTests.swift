import XCTest
@testable import Tessera

@MainActor
final class NoticeTests: XCTestCase {
    private let undoID = UUID()
    private var undoable: AppModel.Notice {
        .undoable("Moved GitHub to the Trash", NoticeAction(id: undoID, title: "Undo") {})
    }

    func testABackgroundNoticeWaitsBehindAnUndoableOne() {
        let model = AppModel(demo: .populated)
        model.present(undoable)
        model.present(.failure("Backup failed"), source: .background)
        XCTAssertEqual(model.notice, undoable)
        XCTAssertEqual(model.pendingNotice, .failure("Backup failed"))
    }

    func testTheWaitingNoticeShowsWhenTheUndoableOneCloses() {
        let model = AppModel(demo: .populated)
        model.present(undoable)
        model.present(.failure("Backup failed"), source: .background)
        model.notice = nil
        XCTAssertEqual(model.notice, .failure("Backup failed"))
        XCTAssertNil(model.pendingNotice)
    }

    func testThePendingSlotKeepsTheNewestNotice() {
        let model = AppModel(demo: .populated)
        model.present(undoable)
        model.present(.failure("First"), source: .background)
        model.present(.failure("Second"), source: .background)
        XCTAssertEqual(model.pendingNotice, .failure("Second"))
    }

    func testABackgroundNoticeReplacesAnInfoNotice() {
        let model = AppModel(demo: .populated)
        model.present(.info("Copied GitHub"))
        model.present(.failure("Backup failed"), source: .background)
        XCTAssertEqual(model.notice, .failure("Backup failed"))
        XCTAssertNil(model.pendingNotice)
    }

    func testAnActionNoticeReplacesAnUndoableOne() {
        let model = AppModel(demo: .populated)
        model.present(undoable)
        model.present(.info("Copied GitHub"))
        XCTAssertEqual(model.notice, .info("Copied GitHub"))
    }

    func testLockDropsTheWaitingNotice() {
        let model = AppModel(demo: .populated)
        model.present(undoable)
        model.present(.failure("Backup failed"), source: .background)
        model.lock(reason: .manual)
        XCTAssertNil(model.notice)
        XCTAssertNil(model.pendingNotice)
    }

    func testNoticeActionsCompareByID() {
        let id = UUID()
        XCTAssertEqual(NoticeAction(id: id, title: "Undo") {}, NoticeAction(id: id, title: "Restore") {})
        XCTAssertNotEqual(NoticeAction(title: "Undo") {}, NoticeAction(title: "Undo") {})
    }

    func testTheActionRunsItsWork() {
        var ran = false
        let action = NoticeAction(title: "Undo") { ran = true }
        action.perform()
        XCTAssertTrue(ran)
    }
}
