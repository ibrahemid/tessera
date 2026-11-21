import XCTest
import TesseraCore
@testable import Tessera

final class TrashListTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_012)
    private let enUS = Locale(identifier: "en_US")
    private let utc = TimeZone(identifier: "UTC") ?? .gmt

    private func vault() -> [Account] {
        TrashFixture.vault() + [
            TrashFixture.trashed(VaultFixture.account("d", issuer: "Figma", account: "design", handle: "fi"),
                                 at: TrashFixture.dropboxTrashedAt),
            VaultFixture.account("e", issuer: "Zoom", account: "me", handle: "zo", pinned: true, updatedAt: 1),
        ]
    }

    private func label(secondsAgo: Int64) -> String {
        TrashDate.label(deletedAt: Int64(now.timeIntervalSince1970) - secondsAgo, now: now, locale: enUS, timeZone: utc)
    }

    func testTrashListsOnlyTrashedAccountsNewestFirst() {
        let sections = VaultList.sections(vault(), scope: .trash, query: "")
        XCTAssertEqual(sections.map(\.kind), [.single])
        XCTAssertEqual(VaultFixture.ids(sections.flatMap(\.accounts)), ["c", "d", "b"])
    }

    func testSearchFiltersInsideTheTrashOnly() {
        XCTAssertEqual(VaultFixture.ids(VaultList.visible(vault(), scope: .trash, query: "me")), ["c", "b"])
        XCTAssertEqual(VaultFixture.ids(VaultList.visible(vault(), scope: .trash, query: "design")), ["d"])
        XCTAssertTrue(VaultList.sections(vault(), scope: .trash, query: "github").isEmpty)
    }

    func testLiveScopesLeaveTrashedAccountsOut() {
        XCTAssertEqual(Set(VaultFixture.ids(VaultList.visible(vault(), scope: .all, query: ""))), ["a", "e"])
        XCTAssertEqual(VaultFixture.ids(VaultList.visible(vault(), scope: .all, query: "me")), ["e", "a"])
        XCTAssertEqual(VaultFixture.ids(VaultList.visible(vault(), scope: .pinned, query: "")), ["e"])
    }

    func testEmptyTrashHasNoSections() {
        let live = Account.live(vault())
        XCTAssertTrue(VaultList.sections(live, scope: .trash, query: "").isEmpty)
        XCTAssertEqual(VaultList.counts(live).trash, 0)
    }

    func testCountsKeepTrashedAccountsInTheTrashCount() {
        let counts = VaultList.counts(vault())
        XCTAssertEqual(counts.all, 2)
        XCTAssertEqual(counts.pinned, 1)
        XCTAssertEqual(counts.trash, 3)
    }

    func testTrashMenuOffersOnlyRestoreAndDeletePermanently() {
        let state = AccountMenuState(targets: Account.trashed(vault()), inTrash: true)
        XCTAssertTrue(state.offers(.restore))
        XCTAssertTrue(state.offers(.deletePermanently))
        let liveActions: [VaultAction] = [.copy, .advance, .edit, .togglePin, .showQR, .copySetupLink, .copySetupKey,
                                          .moveToTrash, .moveToFolder("Work"), .newFolder, .removeFromFolder,
                                          .addTag("dev"), .newTag, .removeTag("dev")]
        for action in liveActions { XCTAssertFalse(state.offers(action), "\(action)") }
        XCTAssertTrue(state.offers(.emptyTrash))
        XCTAssertTrue(state.offers(.add))
    }

    func testLiveMenuNeverOffersTrashActions() {
        let state = AccountMenuState(targets: Account.live(vault()))
        XCTAssertFalse(state.offers(.restore))
        XCTAssertFalse(state.offers(.deletePermanently))
        XCTAssertTrue(state.offers(.moveToTrash))
        XCTAssertTrue(state.offers(.togglePin))
    }

    func testDeletePermanentlyIsDisabledWhileSearchHasFocus() {
        let targets = Account.trashed(vault())
        XCTAssertTrue(AccountMenuState(targets: targets, inTrash: true).canDelete)
        XCTAssertFalse(AccountMenuState(targets: targets, inTrash: true, searchFocused: true).canDelete)
        XCTAssertFalse(AccountMenuState(targets: [], inTrash: true).canDelete)
    }

    func testPurgeOfASelectionKeepsOnlyTrashedTargets() throws {
        let purge = try XCTUnwrap(TrashPurge(selected: vault()))
        XCTAssertEqual(purge.kind, .selected)
        XCTAssertEqual(VaultFixture.ids(purge.snapshot), ["b", "c", "d"])
        XCTAssertEqual(purge.confirmation.title, "Delete 3 accounts permanently?")
        XCTAssertEqual(purge.confirmation.action, "Delete Permanently")
        XCTAssertNil(TrashPurge(selected: Account.live(vault())))
    }

    func testPurgeOfOneAccountNamesIt() throws {
        let acme = try XCTUnwrap(Account.trashed(vault()).first { $0.id == "b" })
        let purge = try XCTUnwrap(TrashPurge(selected: [acme]))
        XCTAssertEqual(purge.confirmation.title, "Delete \(acme.displayName) permanently?")
        XCTAssertEqual(purge.confirmation.message, "You can’t undo this.")
    }

    func testEmptyingTheTrashTakesEveryTrashedAccount() throws {
        let purge = try XCTUnwrap(TrashPurge(everything: vault()))
        XCTAssertEqual(purge.kind, .everything)
        XCTAssertEqual(VaultFixture.ids(purge.snapshot), ["c", "d", "b"])
        XCTAssertEqual(purge.confirmation.title, "Empty the Trash?")
        XCTAssertEqual(purge.confirmation.message, "Deletes 3 accounts permanently. You can’t undo this.")
        XCTAssertEqual(purge.confirmation.action, "Empty Trash")
        XCTAssertNil(TrashPurge(everything: Account.live(vault())))
    }

    func testPurgeIdentityFollowsKindAndSnapshot() throws {
        let selected = try XCTUnwrap(TrashPurge(selected: Account.trashed(vault())))
        let everything = try XCTUnwrap(TrashPurge(everything: vault()))
        XCTAssertNotEqual(selected.id, everything.id)
    }

    func testDeletedLabelIsRelativeForAWeek() {
        XCTAssertEqual(label(secondsAgo: 0), "Deleted just now")
        XCTAssertEqual(label(secondsAgo: 59), "Deleted just now")
        XCTAssertEqual(label(secondsAgo: -30), "Deleted just now")
        XCTAssertEqual(label(secondsAgo: 60), "Deleted 1 minute ago")
        XCTAssertEqual(label(secondsAgo: 2 * 3_600), "Deleted 2 hours ago")
        XCTAssertEqual(label(secondsAgo: 86_400), "Deleted yesterday")
        XCTAssertEqual(label(secondsAgo: 3 * 86_400), "Deleted 3 days ago")
    }

    func testDeletedLabelShowsTheDateAfterAWeek() {
        XCTAssertEqual(label(secondsAgo: 7 * 86_400), "Deleted Jan 8, 2027")
        XCTAssertEqual(label(secondsAgo: 12 * 86_400), "Deleted Jan 3, 2027")
    }
}
