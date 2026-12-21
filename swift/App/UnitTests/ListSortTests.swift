import XCTest
import TesseraCore
@testable import Tessera

final class ListSortTests: XCTestCase {
    private func account(_ id: String, _ issuer: String, createdAt: Int64, pinned: Bool = false,
                         order: Int = 0) -> Account {
        var a = VaultFixture.account(id, issuer: issuer, account: "me", pinned: pinned)
        a.createdAt = createdAt
        a.order = order
        return a
    }

    private var vault: [Account] {
        [account("a", "Amazon", createdAt: 1_700_000_000),
         account("b", "Bitwarden", createdAt: 1_800_000_000),
         account("c", "Cloudflare", createdAt: 0),
         account("d", "Dropbox", createdAt: 1_750_000_000),
         account("e", "Etsy", createdAt: 1_750_000_000),
         account("f", "Figma", createdAt: 0),
         account("p", "PayPal", createdAt: 1_600_000_000, pinned: true),
         account("q", "Quay", createdAt: 1_650_000_000, pinned: true)]
    }

    func testDateAddedListsNewestFirstWithPinnedFirst() {
        let ids = VaultFixture.ids(VaultList.visible(vault, scope: .all, query: "", sort: .dateAdded))
        XCTAssertEqual(ids, ["q", "p", "b", "d", "e", "a", "c", "f"])
    }

    func testDateAddedKeepsTheStandardOrderForTiesAndUndatedAccounts() {
        var accounts = vault
        for i in accounts.indices where ["c", "d", "e", "f"].contains(accounts[i].id) {
            accounts[i].order = ["e": 1, "f": 2, "d": 3, "c": 4][accounts[i].id] ?? 0
        }
        let ids = VaultFixture.ids(VaultList.visible(accounts, scope: .all, query: "", sort: .dateAdded))
        XCTAssertEqual(ids, ["q", "p", "b", "e", "d", "a", "f", "c"])
    }

    func testDateAddedKeepsPinnedAndOthersSections() {
        let sections = VaultList.sections(vault, scope: .all, query: "", sort: .dateAdded)
        XCTAssertEqual(sections.map(\.kind), [.pinned, .others])
        XCTAssertEqual(VaultFixture.ids(sections[0].accounts), ["q", "p"])
    }

    func testStandardSortIsTheSharedDisplayOrder() {
        let shared = ManualOrder.displayOrder(Account.live(vault))
        XCTAssertEqual(VaultList.visible(vault, scope: .all, query: ""), shared)
        XCTAssertEqual(VaultList.visible(vault, scope: .all, query: "", sort: .standard), shared)
        XCTAssertEqual(VaultFixture.ids(shared), ["p", "q", "a", "b", "c", "d", "e", "f"])
    }

    func testDateAddedAppliesToSearchAndScopes() {
        XCTAssertEqual(VaultFixture.ids(VaultList.visible(vault, scope: .all, query: "me", sort: .dateAdded)),
                       ["q", "p", "b", "d", "e", "a", "c", "f"])
        XCTAssertEqual(VaultFixture.ids(VaultList.visible(vault, scope: .all, query: "a", sort: .dateAdded)),
                       ["q", "p", "b", "a", "c", "f"])
        XCTAssertEqual(VaultFixture.ids(VaultList.visible(vault, scope: .pinned, query: "", sort: .dateAdded)),
                       ["q", "p"])
    }

    func testTheTrashKeepsItsOwnOrder() {
        let accounts = TrashFixture.vault()
        XCTAssertEqual(VaultList.visible(accounts, scope: .trash, query: "", sort: .dateAdded),
                       VaultList.visible(accounts, scope: .trash, query: ""))
    }

    func testMenuBarListFollowsTheSort() {
        var list = QuickAccessList()
        XCTAssertEqual(VaultFixture.ids(list.visible(vault, sort: .dateAdded)),
                       ["q", "p", "b", "d", "e", "a", "c", "f"])
        list.query = "Dropbox"
        XCTAssertEqual(VaultFixture.ids(list.visible(vault, sort: .dateAdded)), ["d"])
    }

    func testReorderingIsOffWhileSortedByDateAdded() {
        XCTAssertTrue(VaultList.isReorderable(scope: .all, query: "", sort: .standard))
        XCTAssertFalse(VaultList.isReorderable(scope: .all, query: "", sort: .dateAdded))
        XCTAssertFalse(ListSort.dateAdded.allowsReorder)
    }

    func testTitlesNameTheCurrentOrder() {
        XCTAssertEqual(ListSort.standard.title(hasManualOrder: true), "My Order")
        XCTAssertEqual(ListSort.standard.title(hasManualOrder: false), "Name")
        XCTAssertEqual(ListSort.dateAdded.title(hasManualOrder: true), "Date Added")
        XCTAssertEqual(ListSort.dateAdded.title(hasManualOrder: false), "Date Added")
    }
}

@MainActor
final class ListSortModelTests: XCTestCase {
    func testTheSortPersistsAcrossLaunches() throws {
        let rig = try makeModelRig()
        let model = rig.makeModel()
        XCTAssertEqual(model.listSort, .standard)
        model.listSort = .dateAdded
        XCTAssertEqual(rig.defaults.string(forKey: AppModel.listSortPrefKey), "dateAdded")
        XCTAssertEqual(rig.makeModel().listSort, .dateAdded)
        model.listSort = .standard
        XCTAssertEqual(rig.makeModel().listSort, .standard)
    }

    func testAnUnknownStoredSortReadsAsTheStandardOrder() throws {
        let rig = try makeModelRig()
        rig.defaults.set("byColor", forKey: AppModel.listSortPrefKey)
        XCTAssertEqual(rig.makeModel().listSort, .standard)
    }

    func testMovesChangeNothingWhileSortedByDateAdded() async throws {
        let model = try await makeModelRig().openedModel()
        let seeded = ["a", "b", "c"].map { VaultFixture.account($0, issuer: $0.uppercased(), account: "me") }
        try model.stage { $0 = seeded }
        await model.settlePendingCommits()
        model.listSort = .dateAdded

        model.move(["c"], toOffset: 0, section: ["a", "b", "c"])
        model.move(Set(["c"]), by: -1)
        await model.settlePendingCommits()
        XCTAssertEqual(model.vaultAccounts.map(\.order), [0, 0, 0])

        model.listSort = .standard
        model.move(Set(["c"]), by: -1)
        await model.settlePendingCommits()
        XCTAssertTrue(model.hasManualOrder)
    }
}
