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

    func testDismissClosesOnlyTheNoticeStillShowing() {
        let model = AppModel(demo: .populated)
        model.present(.info("Copied GitHub"))
        model.dismissNotice(.info("Copied Steam"))
        XCTAssertEqual(model.notice, .info("Copied GitHub"))
        model.dismissNotice(.info("Copied GitHub"))
        XCTAssertNil(model.notice)
    }

    func testDismissingAnUndoableNoticeShowsTheWaitingOne() {
        let model = AppModel(demo: .populated)
        model.present(undoable)
        model.present(.failure("Backup failed"), source: .background)
        model.dismissNotice(undoable)
        XCTAssertEqual(model.notice, .failure("Backup failed"))
    }

    func testUndoableNoticesStayLongest() {
        XCTAssertEqual(undoable.lifetime, .seconds(8))
        XCTAssertGreaterThan(AppModel.Notice.failure("x").lifetime, AppModel.Notice.info("x").lifetime)
        XCTAssertLessThan(AppModel.Notice.failure("x").lifetime, undoable.lifetime)
    }

    func testOfferUndoRegistersWithTheUndoManagerUnderItsName() {
        let model = AppModel(demo: .populated)
        let undo = UndoManager()
        undo.groupsByEvent = false
        var runs = 0
        undo.beginUndoGrouping()
        model.offerUndo("Moved GitHub to the Trash", actionName: "Move to Trash", undoManager: undo) { runs += 1 }
        undo.endUndoGrouping()
        XCTAssertEqual(undo.undoActionName, "Move to Trash")
        guard case .undoable(let text, let action)? = model.notice else { return XCTFail("no undoable notice") }
        XCTAssertEqual(text, "Moved GitHub to the Trash")
        action.perform()
        action.perform()
        XCTAssertEqual(runs, 1)
        XCTAssertFalse(undo.canUndo)
    }

    private func recordingAnnouncements() -> () -> [NoticeAnnouncement] {
        var heard: [NoticeAnnouncement] = []
        AppModel.announceNotice = { heard.append($0) }
        addTeardownBlock { @MainActor in AppModel.announceNotice = NoticeAnnouncement.post }
        return { heard }
    }

    func testEveryNoticeKindIsAnnouncedWhenItAppears() {
        let heard = recordingAnnouncements()
        let model = AppModel(demo: .populated)
        model.present(.info("Copied GitHub"))
        model.present(.failure("Couldn’t save the vault."))
        model.present(undoable)
        XCTAssertEqual(heard(), [
            NoticeAnnouncement(text: "Copied GitHub", isUrgent: false),
            NoticeAnnouncement(text: "Couldn’t save the vault.", isUrgent: true),
            NoticeAnnouncement(text: "Moved GitHub to the Trash. Undo available.", isUrgent: false),
        ])
    }

    func testAWaitingNoticeIsAnnouncedWhenItShows() {
        let heard = recordingAnnouncements()
        let model = AppModel(demo: .populated)
        model.present(undoable)
        model.present(.failure("Backup failed"), source: .background)
        XCTAssertEqual(heard().count, 1)
        model.dismissNotice(undoable)
        XCTAssertEqual(heard().last, NoticeAnnouncement(text: "Backup failed", isUrgent: true))
        XCTAssertEqual(heard().count, 2)
    }

    func testAnUndoableTextEndingInAFullStopIsSpokenOnce() {
        let notice = AppModel.Notice.undoable("Sorted by name.", NoticeAction(title: "Undo") {})
        XCTAssertEqual(notice.announcement.text, "Sorted by name. Undo available.")
    }

    func testACopyIsAnnouncedOnce() {
        let heard = recordingAnnouncements()
        let model = AppModel(demo: .populated)
        model.announce("Copied GitHub")
        XCTAssertEqual(heard(), [NoticeAnnouncement(text: "Copied GitHub", isUrgent: false)])
    }

    func testOfferUndoWithoutAnUndoManagerStillOffersTheNotice() {
        let model = AppModel(demo: .populated)
        var runs = 0
        let ticket = model.offerUndo("Removed the Work folder", actionName: "Remove Folder", undoManager: nil) { runs += 1 }
        if case .undoable(_, let action)? = model.notice { action.perform() }
        XCTAssertEqual(runs, 1)
        XCTAssertTrue(ticket.isSpent)
    }
}
