import XCTest
import TesseraCore
@testable import Tessera

final class InterfaceMenuStateTests: XCTestCase {
    func testPinUsesTheRowStarSymbol() {
        let state = AccountMenuState(targets: [VaultFixture.account("a")])
        XCTAssertEqual(state.pinTitle, "Pin")
        XCTAssertEqual(state.pinSymbol, "star")
    }

    func testUnpinUsesTheSlashedStar() {
        let state = AccountMenuState(targets: [VaultFixture.account("a", pinned: true)])
        XCTAssertEqual(state.pinTitle, "Unpin")
        XCTAssertEqual(state.pinSymbol, "star.slash")
    }

    func testMixedSelectionOffersPin() {
        let state = AccountMenuState(targets: [VaultFixture.account("a", pinned: true), VaultFixture.account("b")])
        XCTAssertEqual(state.pinTitle, "Pin")
        XCTAssertEqual(state.pinSymbol, "star")
    }

    func testEditCopyTakesTheCodeOnlyWhileTheListHasFocus() {
        let github = VaultFixture.account("g")
        XCTAssertEqual(AccountMenuState(targets: [github]).copyTarget(listFocused: true)?.id, "g")
        XCTAssertNil(AccountMenuState(targets: [github]).copyTarget(listFocused: false))
        XCTAssertNil(AccountMenuState(targets: [github], searchFocused: true).copyTarget(listFocused: true))
    }

    func testEditCopyLeavesTheTrashMultipleRowsAndUnknownTypesAlone() {
        let github = VaultFixture.account("g")
        XCTAssertNil(AccountMenuState(targets: [github], inTrash: true).copyTarget(listFocused: true))
        XCTAssertNil(AccountMenuState(targets: [github, VaultFixture.account("h")]).copyTarget(listFocused: true))
        XCTAssertNil(AccountMenuState(targets: []).copyTarget(listFocused: true))
        let push = VaultFixture.account("u", type: .unrecognized("push"))
        XCTAssertNil(AccountMenuState(targets: [push]).copyTarget(listFocused: true))
    }

    func testRowActionsNameMoveToTrashForTheSelection() throws {
        let actions = RowAction.live(pinned: false, reorderable: false)
        let trash = try XCTUnwrap(actions.first { $0.action == .moveToTrash })
        XCTAssertEqual(trash.title, "Move to Trash")
        XCTAssertEqual(trash.title, UserMessage.moveToTrash)
        XCTAssertTrue(trash.followsSelection)
        XCTAssertFalse(actions.contains { $0.title == "Delete" })
        XCTAssertEqual(actions.map(\.title), ["Pin", "Edit", "Show QR Code", "Move to Trash"])
    }

    func testRowActionsFollowThePinAndOrder() {
        XCTAssertEqual(RowAction.live(pinned: true, reorderable: true).map(\.title),
                       ["Unpin", "Edit", "Show QR Code", "Move to Trash", "Move Up", "Move Down"])
        XCTAssertEqual(RowAction.live(pinned: true, reorderable: true).filter(\.followsSelection).map(\.action),
                       [.moveToTrash, .moveUp, .moveDown])
    }

    func testTrashRowsOfferRestoreAndPermanentDeletion() {
        XCTAssertEqual(RowAction.trash.map(\.title), ["Restore", "Delete Permanently"])
        XCTAssertEqual(RowAction.trash.map(\.action), [.restore, .deletePermanently])
    }
}
