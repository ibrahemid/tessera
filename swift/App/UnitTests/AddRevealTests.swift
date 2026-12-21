import XCTest
import TesseraCore
@testable import Tessera

final class AddRevealTests: XCTestCase {
    private let accounts = [
        VaultFixture.account("g", issuer: "GitHub", account: "me", folder: "Work", pinned: true),
        VaultFixture.account("d", issuer: "Dropbox", account: "me", tags: ["home"]),
        VaultFixture.account("s", issuer: "Slack", account: "team", folder: "Work"),
    ]

    func testARevealKeepsAScopeAndSearchThatShowTheAccounts() {
        let place = VaultList.revealing(["s"], in: accounts, scope: .folder("Work"), query: "sla")
        XCTAssertEqual(place.scope, .folder("Work"))
        XCTAssertEqual(place.query, "sla")
    }

    func testARevealLeavesAScopeThatHidesTheAccount() {
        for scope in [VaultScope.pinned, .folder("Work"), .trash] {
            let place = VaultList.revealing(["d"], in: accounts, scope: scope, query: "")
            XCTAssertEqual(place.scope, .all)
            XCTAssertEqual(place.query, "")
        }
    }

    func testARevealClearsASearchThatHidesTheAccount() {
        let place = VaultList.revealing(["d"], in: accounts, scope: .all, query: "git")
        XCTAssertEqual(place.scope, .all)
        XCTAssertEqual(place.query, "")
    }

    func testARevealOfSeveralLeavesAScopeThatHidesAnyOfThem() {
        let place = VaultList.revealing(["g", "d"], in: accounts, scope: .tag("home"), query: "")
        XCTAssertEqual(place.scope, .all)
        XCTAssertEqual(place.query, "")
    }

    func testSelectingRevealedAccountsPutsTheCursorOnTheFirstShown() {
        var selection = VaultSelection()
        selection.select("g")
        selection.select(["s", "d", "gone"], in: ["g", "d", "s"])
        XCTAssertEqual(selection.ordered(in: ["g", "d", "s"]), ["d", "s"])
        XCTAssertEqual(selection.cursor, "d")
        XCTAssertTrue(selection.isMultiple)

        selection.select(["gone"], in: ["g", "d", "s"])
        XCTAssertEqual(selection.ordered(in: ["g", "d", "s"]), ["d", "s"])
    }

    func testAccountLabelsUseIssuerAndAccountName() {
        let both = VaultFixture.account("1", issuer: "GitHub", account: "name@example.com")
        let issuerOnly = VaultFixture.account("2", issuer: "GitHub")
        let nameOnly = VaultFixture.account("3", account: "name@example.com")
        let neither = VaultFixture.account("4")
        XCTAssertEqual(UserMessage.accountLabel(both), "GitHub (name@example.com)")
        XCTAssertEqual(UserMessage.accountLabel(issuerOnly), "GitHub")
        XCTAssertEqual(UserMessage.accountLabel(nameOnly), "name@example.com")
        XCTAssertNil(UserMessage.accountLabel(neither))
        XCTAssertEqual(UserMessage.added(both), "Added GitHub (name@example.com)")
        XCTAssertEqual(UserMessage.added(neither), "Added 1 account")
        XCTAssertEqual(UserMessage.alreadyInVault(both), "GitHub (name@example.com) is already in your vault")
        XCTAssertEqual(UserMessage.alreadyInVault(neither),
                       UserMessage.text(for: AccountEntryError.duplicate, context: .add))
    }

    func testTheSummaryNamesOneAddedAccount() {
        var one = ImportSummary(added: 1, duplicates: 0, failures: [])
        one.addedName = "GitHub (name@example.com)"
        XCTAssertEqual(one.line, "Added GitHub (name@example.com)")
        one.duplicates = 2
        XCTAssertEqual(one.line, "Added GitHub (name@example.com) and skipped 2 duplicates")

        var unnamed = ImportSummary(added: 1, duplicates: 0, failures: [])
        unnamed.addedName = nil
        XCTAssertEqual(unnamed.line, "Added 1 account")
    }

    func testTheSummaryNamesTheOneAccountAlreadyInTheVault() {
        var duplicate = ImportSummary(added: 0, duplicates: 1, failures: [])
        duplicate.duplicateName = "GitHub (name@example.com)"
        XCTAssertEqual(duplicate.line, "GitHub (name@example.com) is already in your vault")

        XCTAssertEqual(ImportSummary(added: 0, duplicates: 1, failures: []).line, "Skipped 1 duplicate")
    }

    func testTheSummaryCountsSeveralAccounts() {
        var several = ImportSummary(added: 3, duplicates: 2, failures: [])
        several.addedName = "GitHub (name@example.com)"
        several.duplicateName = "Dropbox (me)"
        XCTAssertEqual(several.line, "Added 3 accounts and skipped 2 duplicates")
    }
}

@MainActor
final class AddRevealModelTests: XCTestCase {
    private static func link(_ issuer: String, secret: String = "GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ") -> String {
        "otpauth://totp/\(issuer):me?secret=\(secret)&issuer=\(issuer)"
    }

    private func seededModel() async throws -> AppModel {
        let model = try await makeModelRig().openedModel()
        let seeded = [VaultFixture.account("seed", issuer: "GitHub", account: "me")]
        try model.stage { $0 = seeded }
        await model.settlePendingCommits()
        model.notice = nil
        model.revealRequest = nil
        return model
    }

    func testAnImportOfOneAccountNamesAndRevealsIt() async throws {
        let model = try await seededModel()
        let added = await model.importReporting(Self.link("Dropbox"))
        await model.settlePendingCommits()

        XCTAssertTrue(added)
        let report = try XCTUnwrap(model.importReport)
        let dropbox = try XCTUnwrap(model.accounts.first { $0.issuer == "Dropbox" })
        XCTAssertEqual(report.addedIDs, [dropbox.id])
        XCTAssertEqual(report.duplicateIDs, [])
        XCTAssertEqual(model.notice, .info("Added Dropbox (me)"))
        XCTAssertEqual(model.revealRequest?.ids, [dropbox.id])
    }

    func testAnImportOfSeveralAccountsCountsAndRevealsThem() async throws {
        let model = try await seededModel()
        let text = [Self.link("Dropbox"), Self.link("Slack", secret: "JBSWY3DPEHPK3PXP")].joined(separator: "\n")
        _ = await model.importReporting(text)
        await model.settlePendingCommits()

        let ids = model.accounts.filter { $0.id != "seed" }.map(\.id)
        XCTAssertEqual(ids.count, 2)
        XCTAssertEqual(Set(try XCTUnwrap(model.importReport).addedIDs), Set(ids))
        XCTAssertEqual(model.notice, .info("Added 2 accounts"))
        XCTAssertEqual(Set(try XCTUnwrap(model.revealRequest).ids), Set(ids))
    }

    func testAnImportOfAnAccountAlreadyInTheVaultNamesAndRevealsIt() async throws {
        let model = try await seededModel()
        let existing = try XCTUnwrap(model.accounts.first)
        let link = "otpauth://totp/GitHub:me?secret=\(Base32.encodeNoPad(existing.secret))&issuer=GitHub"
        let added = await model.importReporting(link)
        await model.settlePendingCommits()

        XCTAssertFalse(added)
        let report = try XCTUnwrap(model.importReport)
        XCTAssertEqual(report.addedIDs, [])
        XCTAssertEqual(report.duplicateIDs, ["seed"])
        XCTAssertFalse(report.needsReview)
        XCTAssertEqual(model.notice, .info("GitHub (me) is already in your vault"))
        XCTAssertEqual(model.revealRequest?.ids, ["seed"])
        XCTAssertEqual(model.accounts.map(\.id), ["seed"])
    }

    func testAnImportThatAddsAndRepeatsRevealsOnlyTheAdded() async throws {
        let model = try await seededModel()
        let existing = try XCTUnwrap(model.accounts.first)
        let repeatLink = "otpauth://totp/GitHub:me?secret=\(Base32.encodeNoPad(existing.secret))&issuer=GitHub"
        _ = await model.importReporting([repeatLink, Self.link("Dropbox")].joined(separator: "\n"))
        await model.settlePendingCommits()

        let dropbox = try XCTUnwrap(model.accounts.first { $0.issuer == "Dropbox" })
        XCTAssertEqual(model.importReport?.duplicateIDs, ["seed"])
        XCTAssertEqual(model.notice, .info("Added Dropbox (me) and skipped 1 duplicate"))
        XCTAssertEqual(model.revealRequest?.ids, [dropbox.id])
    }

    func testAManualAddNamesAndRevealsTheAccount() async throws {
        let model = try await seededModel()
        XCTAssertTrue(model.addManual(type: .totp, issuer: "Dropbox", account: "me",
                                      secretBase32: "GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ",
                                      algorithm: "SHA1", digits: 6, period: 30, counter: 0))
        await model.settlePendingCommits()
        await waitUntil { model.revealRequest != nil }

        let dropbox = try XCTUnwrap(model.accounts.first { $0.issuer == "Dropbox" })
        XCTAssertEqual(model.notice, .info("Added Dropbox (me)"))
        XCTAssertEqual(model.revealRequest?.ids, [dropbox.id])
    }

    func testAManualDuplicateRevealsTheAccountAlreadyInTheVault() async throws {
        let model = try await seededModel()
        let existing = try XCTUnwrap(model.accounts.first)
        XCTAssertFalse(model.addManual(type: .totp, issuer: "GitHub", account: "me",
                                       secretBase32: Base32.encodeNoPad(existing.secret),
                                       algorithm: "SHA1", digits: 6, period: 30, counter: 0))
        XCTAssertEqual(model.errorMessage, "GitHub (me) is already in your vault")
        XCTAssertEqual(model.revealRequest?.ids, ["seed"])
        XCTAssertNil(model.notice)
        XCTAssertEqual(model.accounts.map(\.id), ["seed"])
    }

    func testLockingDropsAPendingReveal() async throws {
        let model = try await seededModel()
        model.reveal(["seed"])
        model.clearSession()
        XCTAssertNil(model.revealRequest)
    }
}
