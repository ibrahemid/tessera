import XCTest
import TesseraCore
@testable import Tessera

final class DuplicateKeysTests: XCTestCase {
    private let dropbox = VaultFixture.account("new", issuer: "Dropbox", account: "me")

    func testKeyIsTheCoreContentKey() {
        let variant = VaultFixture.account("2", issuer: "DROPBOX", account: "ME")
        XCTAssertEqual(DuplicateKeys.key(dropbox), Merge.ContentKey(dropbox))
        XCTAssertEqual(DuplicateKeys.key(dropbox), DuplicateKeys.key(variant))
        var otherSecret = variant
        otherSecret.secret = Data("abcdefghijabcdefghij".utf8)
        XCTAssertNotEqual(DuplicateKeys.key(dropbox), DuplicateKeys.key(otherSecret))
    }

    func testATrashedAccountIsNotADuplicate() {
        let trashed = TrashFixture.vault()
        XCTAssertTrue(trashed.contains { DuplicateKeys.key($0) == DuplicateKeys.key(dropbox) })
        XCTAssertFalse(DuplicateKeys.live(in: trashed).contains(DuplicateKeys.key(dropbox)))
    }

    func testALiveAccountIsADuplicate() {
        var accounts = TrashFixture.vault()
        VaultEdit.restore(["c"], at: 1_800_000_000, in: &accounts)
        XCTAssertTrue(DuplicateKeys.live(in: accounts).contains(DuplicateKeys.key(dropbox)))
        XCTAssertEqual(DuplicateKeys.live(in: accounts).count, 2)
    }

    func testAppendingSkipsLiveDuplicatesOnly() throws {
        var accounts = TrashFixture.vault()
        let github = VaultFixture.account("dup", issuer: "GitHub", account: "me")
        try VaultChange.appendingNew([dropbox, github])(&accounts)
        XCTAssertEqual(VaultFixture.ids(accounts), ["a", "b", "c", "new"])
    }

    func testDroppingDuplicatesKeepsTheTrash() {
        let live = VaultFixture.account("d", issuer: "Dropbox", account: "me")
        let accounts = TrashFixture.vault() + [live, VaultFixture.account("e", issuer: "GitHub", account: "me")]
        XCTAssertEqual(VaultFixture.ids(VaultChange.droppingDuplicates(accounts)), ["a", "b", "c", "d"])
    }
}

@MainActor
final class DuplicateKeysModelTests: XCTestCase {
    private static let link = "otpauth://totp/Dropbox:me?secret=GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ&issuer=Dropbox"

    private func modelWithTrash(dropboxLive: Bool = false) async throws -> AppModel {
        let model = try await makeModelRig().openedModel()
        var accounts = TrashFixture.vault()
        if dropboxLive { accounts[2].deletedAt = 0 }
        let seeded = accounts
        try model.stage { $0 = seeded }
        await model.settlePendingCommits()
        return model
    }

    func testATrashedDuplicateDoesNotBlockAnImport() async throws {
        let model = try await modelWithTrash()
        let added = await model.importReporting(Self.link)
        XCTAssertTrue(added)
        await model.settlePendingCommits()
        XCTAssertEqual(model.accounts.map(\.issuer), ["GitHub", "Dropbox"])
        XCTAssertEqual(VaultFixture.ids(model.trashedAccounts), ["c", "b"])
    }

    func testALiveDuplicateBlocksAnImport() async throws {
        let model = try await modelWithTrash(dropboxLive: true)
        let added = await model.importReporting(Self.link)
        XCTAssertFalse(added)
        await model.settlePendingCommits()
        XCTAssertEqual(VaultFixture.ids(model.accounts), ["a", "c"])
    }

    func testATrashedDuplicateDoesNotBlockAManualAdd() async throws {
        let model = try await modelWithTrash()
        XCTAssertTrue(addDropbox(to: model))
        await model.settlePendingCommits()
        XCTAssertEqual(model.accounts.map(\.issuer), ["GitHub", "Dropbox"])
        XCTAssertNil(model.errorMessage)
    }

    func testALiveDuplicateBlocksAManualAdd() async throws {
        let model = try await modelWithTrash(dropboxLive: true)
        XCTAssertFalse(addDropbox(to: model))
        XCTAssertEqual(model.errorMessage, UserMessage.text(for: AccountEntryError.duplicate, context: .add))
    }

    private func addDropbox(to model: AppModel) -> Bool {
        model.addManual(type: .totp, issuer: "Dropbox", account: "me", secretBase32: "GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ",
                        algorithm: "SHA1", digits: 6, period: 30, counter: 0)
    }
}
