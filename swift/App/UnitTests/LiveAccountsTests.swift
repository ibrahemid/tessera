import XCTest
import TesseraCore
@testable import Tessera

@MainActor
final class LiveAccountsTests: XCTestCase {
    func testLiveAccountsKeepThePayloadOrder() {
        let model = AppModel(demo: .empty)
        model.vaultAccounts = [TrashFixture.trashed(VaultFixture.account("x", issuer: "Acme"), at: 10),
                               VaultFixture.account("b", issuer: "Zeta"),
                               VaultFixture.account("a", issuer: "Alpha"),
                               TrashFixture.trashed(VaultFixture.account("y", issuer: "Beta"), at: 20)]
        XCTAssertEqual(VaultFixture.ids(model.accounts), ["b", "a"])
        XCTAssertEqual(VaultFixture.ids(model.vaultAccounts), ["x", "b", "a", "y"])
    }

    func testTrashListsNewestFirstWithTiesInDisplayOrder() {
        let model = AppModel(demo: .empty)
        let stamp: Int64 = 1_750_000_000
        model.vaultAccounts = [TrashFixture.trashed(VaultFixture.account("z", issuer: "Zeta"), at: stamp),
                               VaultFixture.account("live", issuer: "Live"),
                               TrashFixture.trashed(VaultFixture.account("y", issuer: "alpha"), at: stamp),
                               TrashFixture.trashed(VaultFixture.account("w", issuer: "Beta"), at: stamp + 9),
                               TrashFixture.trashed(VaultFixture.account("v", issuer: "Old"), at: stamp - 9)]
        XCTAssertEqual(VaultFixture.ids(model.trashedAccounts), ["w", "y", "z", "v"])
    }

    func testFoldersAndTagsIgnoreTheTrash() {
        let model = AppModel(demo: .empty)
        model.vaultAccounts = [VaultFixture.account("a", issuer: "GitHub", folder: "Work", tags: ["dev"]),
                               TrashFixture.trashed(VaultFixture.account("b", issuer: "Acme", folder: "Old",
                                                                          tags: ["gone"]), at: 10)]
        XCTAssertEqual(model.folders, ["Work"])
        XCTAssertEqual(model.allTags, ["dev"])
    }

    func testTrashingAnAccountMovesItBetweenTheLists() {
        let model = AppModel(demo: .empty)
        model.vaultAccounts = TrashFixture.vault()
        XCTAssertEqual(VaultFixture.ids(model.accounts), ["a"])
        XCTAssertEqual(VaultFixture.ids(model.trashedAccounts), ["c", "b"])
        model.vaultAccounts[0].deletedAt = TrashFixture.dropboxTrashedAt + 1
        XCTAssertTrue(model.accounts.isEmpty)
        XCTAssertEqual(VaultFixture.ids(model.trashedAccounts), ["a", "c", "b"])
    }

    func testThePopulatedDemoDerivesItsLists() {
        let model = AppModel(demo: .populated)
        XCTAssertEqual(model.accounts.count, AppModel.sampleAccounts.count)
        XCTAssertEqual(model.accounts.map(\.id), model.vaultAccounts.map(\.id))
        XCTAssertTrue(model.trashedAccounts.isEmpty)
    }

    func testLockClearsBothLists() {
        let model = AppModel(demo: .populated)
        model.vaultAccounts = TrashFixture.vault()
        model.lock(reason: .manual)
        XCTAssertTrue(model.vaultAccounts.isEmpty)
        XCTAssertTrue(model.accounts.isEmpty)
        XCTAssertTrue(model.trashedAccounts.isEmpty)
    }
}
