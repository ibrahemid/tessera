import XCTest
import TesseraCore
@testable import Tessera

final class InterfaceTagRemovalTests: XCTestCase {
    private let accounts = [VaultFixture.account("a", tags: ["dev"]),
                            VaultFixture.account("b", tags: ["dev", "ops"]),
                            VaultFixture.account("c", tags: ["ops"]),
                            VaultFixture.account("d")]

    func testCountsOnlyTheAccountsCarryingTheTag() {
        XCTAssertEqual(TagRemoval(tag: "dev", accounts: accounts).count, 2)
        XCTAssertEqual(TagRemoval(tag: "ops", accounts: accounts).count, 2)
        XCTAssertEqual(TagRemoval(tag: "home", accounts: accounts).count, 0)
    }

    func testTitleNamesTheTagWithItsMark() {
        XCTAssertEqual(TagRemoval(tag: "dev", accounts: accounts).title, "Remove #dev from every account?")
    }

    func testMessageStatesHowManyAccountsLoseTheTag() {
        XCTAssertEqual(TagRemoval(tag: "dev", accounts: accounts).message,
                       "2 accounts lose the tag and stay in your vault.")
        XCTAssertEqual(TagRemoval(tag: "dev", accounts: Array(accounts.prefix(1))).message,
                       "1 account loses the tag and stays in your vault.")
    }

    func testActionMatchesTheUndoName() {
        XCTAssertEqual(TagRemoval.action, "Remove Tag")
        XCTAssertEqual(TagRemoval.action, UserMessage.removeTagUndoName)
    }

    func testIdentityFollowsTheTag() {
        XCTAssertEqual(TagRemoval(tag: "dev", accounts: accounts).id, "dev")
    }
}
