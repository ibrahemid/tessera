import AppKit
import SwiftUI
import XCTest
import TesseraCore
@testable import Tessera

enum VaultFixture {
    static func account(_ id: String, issuer: String = "", account: String = "", type: OTPType = .totp,
                        period: Int = 30, folder: String = "", handle: String = "", tags: [String] = [],
                        pinned: Bool = false, updatedAt: Int64 = 0) -> Account {
        Account(id: id, type: type, issuer: issuer, account: account, secret: Data("12345678901234567890".utf8),
                period: period, folder: folder, handle: handle, tags: tags, pinned: pinned, updatedAt: updatedAt)
    }

    static func ids(_ accounts: [Account]) -> [String] { accounts.map(\.id) }
}

final class VaultListTests: XCTestCase {
    private let github = VaultFixture.account("g", issuer: "GitHub", account: "me@example.com", folder: "Work",
                                              handle: "gh", tags: ["dev", "Ops"])

    func testEmptyQueryMatchesEverything() {
        XCTAssertTrue(VaultList.matches(github, query: ""))
        XCTAssertTrue(VaultList.matches(github, query: "   "))
        XCTAssertTrue(VaultList.matches(github, query: "#"))
    }

    func testQueryMatchesIssuerAccountAliasFolderAndTags() {
        for q in ["git", "EXAMPLE", "gh", "work", "dev", "#ops", "ops"] {
            XCTAssertTrue(VaultList.matches(github, query: q), q)
        }
        XCTAssertFalse(VaultList.matches(github, query: "bank"))
    }

    func testEveryTermMustMatchSomeField() {
        XCTAssertTrue(VaultList.matches(github, query: "git #dev"))
        XCTAssertFalse(VaultList.matches(github, query: "git bank"))
    }

    func testQueryIgnoresDiacritics() {
        let cafe = VaultFixture.account("c", issuer: "Café")
        XCTAssertTrue(VaultList.matches(cafe, query: "cafe"))
    }

    func testAllScopeListsPinnedFirstThenOthersInDisplayOrder() {
        let accounts = [VaultFixture.account("a", issuer: "Zoom"), VaultFixture.account("b", issuer: "Slack", pinned: true),
                        VaultFixture.account("c", issuer: "Acme"), VaultFixture.account("d", issuer: "Bank", pinned: true)]
        let sections = VaultList.sections(accounts, scope: .all, query: "")
        XCTAssertEqual(sections.map(\.kind), [.pinned, .others])
        XCTAssertEqual(VaultFixture.ids(sections[0].accounts), ["d", "b"])
        XCTAssertEqual(VaultFixture.ids(sections[1].accounts), ["c", "a"])
        XCTAssertEqual(VaultFixture.ids(VaultList.visible(accounts, scope: .all, query: "")), ["d", "b", "c", "a"])
    }

    func testAllScopeFollowsAManualOrder() {
        var accounts = [VaultFixture.account("a", issuer: "Zoom"), VaultFixture.account("b", issuer: "Slack", pinned: true),
                        VaultFixture.account("c", issuer: "Acme"), VaultFixture.account("d", issuer: "Bank", pinned: true)]
        accounts[0].order = 1
        accounts[1].order = 2
        accounts[2].order = 3
        accounts[3].order = 4
        XCTAssertEqual(VaultFixture.ids(VaultList.visible(accounts, scope: .all, query: "")), ["b", "d", "a", "c"])
    }

    func testAllScopeWithoutPinsIsOneSection() {
        let accounts = [VaultFixture.account("a", issuer: "Bank"), VaultFixture.account("b", issuer: "Acme")]
        let sections = VaultList.sections(accounts, scope: .all, query: "")
        XCTAssertEqual(sections.map(\.kind), [.single])
        XCTAssertEqual(VaultFixture.ids(sections[0].accounts), ["b", "a"])
    }

    func testFolderAndPinnedScopesFollowDisplayOrder() {
        let accounts = [VaultFixture.account("a", issuer: "Acme", folder: "Work"),
                        VaultFixture.account("b", issuer: "Zoom", folder: "Home", pinned: true),
                        VaultFixture.account("c", issuer: "Slack", folder: "Work", pinned: true)]
        XCTAssertEqual(VaultFixture.ids(VaultList.visible(accounts, scope: .folder("Work"), query: "")), ["c", "a"])
        XCTAssertEqual(VaultFixture.ids(VaultList.visible(accounts, scope: .pinned, query: "")), ["c", "b"])
        XCTAssertEqual(VaultList.sections(accounts, scope: .folder("Work"), query: "").map(\.kind), [.single])
    }

    func testNoMatchesYieldsNoSections() {
        XCTAssertTrue(VaultList.sections([github], scope: .all, query: "zzz").isEmpty)
        XCTAssertTrue(VaultList.sections([], scope: .all, query: "").isEmpty)
    }

    func testOnlyUnfilteredAllIsReorderable() {
        XCTAssertTrue(VaultList.isReorderable(scope: .all, query: ""))
        XCTAssertTrue(VaultList.isReorderable(scope: .all, query: "  "))
        XCTAssertFalse(VaultList.isReorderable(scope: .all, query: "git"))
        XCTAssertFalse(VaultList.isReorderable(scope: .pinned, query: ""))
        XCTAssertFalse(VaultList.isReorderable(scope: .folder("Work"), query: ""))
    }

    func testCountsCoverAllPinnedAndEachFolder() {
        let accounts = [VaultFixture.account("a", folder: "Work", pinned: true), VaultFixture.account("b", folder: "Work"),
                        VaultFixture.account("c", folder: "Home"), VaultFixture.account("d")]
        XCTAssertEqual(VaultList.counts(accounts), VaultCounts(all: 4, pinned: 1, folders: ["Work": 2, "Home": 1]))
    }

    func testTagsAreUniqueAndSorted() {
        let accounts = [VaultFixture.account("a", tags: ["ops", "beta"]), VaultFixture.account("b", tags: ["Alpha", "ops"]),
                        VaultFixture.account("c")]
        XCTAssertEqual(VaultList.tags(in: accounts), ["Alpha", "beta", "ops"])
    }

    func testDragPayloadCarriesTheWholeSelectionOnlyWhenDraggingASelectedRow() {
        var selection = VaultSelection()
        let order = ["a", "b", "c"]
        XCTAssertEqual(VaultList.dragPayload(for: "b", selection: selection, order: order), "b")
        selection.toggle("c", in: order)
        selection.toggle("a", in: order)
        XCTAssertEqual(VaultList.dragPayload(for: "c", selection: selection, order: order), "a\nc")
        XCTAssertEqual(VaultList.dragPayload(for: "b", selection: selection, order: order), "b")
    }

    func testDroppedIDsKeepOnlyKnownAccounts() {
        XCTAssertEqual(VaultList.droppedIDs(["a\nc", "zz", "b"], known: ["a", "b", "c"]), ["a", "b", "c"])
        XCTAssertEqual(VaultList.droppedIDs(["/tmp/file.png"], known: ["a"]), [])
    }

    func testRowClickReadsModifiers() {
        XCTAssertEqual(RowClick(modifiers: []), .activate)
        XCTAssertEqual(RowClick(modifiers: .command), .toggle)
        XCTAssertEqual(RowClick(modifiers: .shift), .extend)
        XCTAssertEqual(RowClick(modifiers: [.command, .shift]), .toggle)
        XCTAssertEqual(RowClick(modifiers: .option), .activate)
    }

    func testTypeToSearchAcceptsPrintableTextOnly() {
        XCTAssertEqual(TypeToSearch.text(from: "g", modifiers: []), "g")
        XCTAssertEqual(TypeToSearch.text(from: "G", modifiers: .shift), "G")
        XCTAssertNil(TypeToSearch.text(from: "c", modifiers: .command))
        XCTAssertNil(TypeToSearch.text(from: "c", modifiers: .control))
        XCTAssertNil(TypeToSearch.text(from: "c", modifiers: .option))
        XCTAssertNil(TypeToSearch.text(from: "", modifiers: []))
        XCTAssertNil(TypeToSearch.text(from: "\r", modifiers: []))
        XCTAssertNil(TypeToSearch.text(from: "\u{1B}", modifiers: []))
        XCTAssertNil(TypeToSearch.text(from: "\u{F700}", modifiers: []))
    }

    func testKeyRouteMovesWithArrowsWhileSearchHasFocus() {
        let down = String(UnicodeScalar(UInt16(NSDownArrowFunctionKey))!)
        let up = String(UnicodeScalar(UInt16(NSUpArrowFunctionKey))!)
        XCTAssertEqual(VaultKeyRoute.route(key: .downArrow, characters: down, modifiers: .numericPad,
                                           searchFocused: true), .move(by: 1, extending: false))
        XCTAssertEqual(VaultKeyRoute.route(key: .upArrow, characters: up, modifiers: .shift,
                                           searchFocused: true), .move(by: -1, extending: true))
        XCTAssertNil(VaultKeyRoute.route(key: .downArrow, characters: down, modifiers: .command, searchFocused: true))
        XCTAssertNil(VaultKeyRoute.route(key: .downArrow, characters: down, modifiers: [], searchFocused: false))
        XCTAssertNil(VaultKeyRoute.route(key: .leftArrow, characters: "", modifiers: [], searchFocused: true))
    }

    func testKeyRouteTypesIntoSearchOnlyFromElsewhere() {
        XCTAssertEqual(VaultKeyRoute.route(key: KeyEquivalent("g"), characters: "g", modifiers: [], searchFocused: false),
                       .type("g"))
        XCTAssertNil(VaultKeyRoute.route(key: KeyEquivalent("g"), characters: "g", modifiers: [], searchFocused: true))
        XCTAssertNil(VaultKeyRoute.route(key: KeyEquivalent("c"), characters: "c", modifiers: .command, searchFocused: false))
    }

    private func listRoute(_ key: KeyEquivalent, _ characters: String = "", _ modifiers: EventModifiers = [],
                           search: Bool = false, list: Bool = true) -> VaultKeyRoute? {
        VaultKeyRoute.route(key: key, characters: characters, modifiers: modifiers, searchFocused: search, listFocused: list)
    }

    func testKeyRouteMovesOneStepWithArrowsWhileTheListHasFocus() {
        XCTAssertEqual(listRoute(.downArrow, "", .numericPad), .move(by: 1, extending: false))
        XCTAssertEqual(listRoute(.upArrow), .move(by: -1, extending: false))
        XCTAssertEqual(listRoute(.downArrow, "", [.shift, .numericPad]), .move(by: 1, extending: true))
        XCTAssertNil(listRoute(.leftArrow))
        XCTAssertNil(listRoute(.downArrow, list: false))
    }

    func testKeyRouteDeletesOnlyWhileTheListHasFocus() {
        XCTAssertEqual(listRoute(.delete, "\u{7F}"), .delete)
        XCTAssertEqual(listRoute(KeyEquivalent("\u{7F}"), "\u{7F}"), .delete)
        XCTAssertNil(listRoute(KeyEquivalent("\u{7F}"), "\u{7F}", search: true, list: false))
        XCTAssertNil(listRoute(.delete, "\u{7F}", search: true, list: false))
        XCTAssertNil(listRoute(.delete, "\u{7F}", search: true))
        XCTAssertNil(listRoute(.delete, "\u{7F}", list: false))
        XCTAssertNil(listRoute(.delete, "\u{7F}", .command))
        XCTAssertNil(listRoute(.delete, "\u{7F}", .shift))
    }

    func testKeyRouteReordersWithOptionCommandArrows() {
        XCTAssertEqual(listRoute(.upArrow, "", [.option, .command, .numericPad]), .reorder(by: -1))
        XCTAssertEqual(listRoute(.downArrow, "", [.option, .command]), .reorder(by: 1))
        XCTAssertEqual(listRoute(.downArrow, "", [.option, .command], search: true, list: false), .reorder(by: 1))
        XCTAssertNil(listRoute(.downArrow, "", [.option, .command], list: false))
        XCTAssertNil(listRoute(.downArrow, "", [.option, .command, .shift]))
        XCTAssertNil(listRoute(.downArrow, "", [.option, .command, .control]))
        XCTAssertNil(listRoute(.downArrow, "", .option))
    }

    func testKeyRouteSendsCommandArrowsNowhere() {
        XCTAssertNil(listRoute(.upArrow, "", .command))
        XCTAssertNil(listRoute(.downArrow, "", [.command, .shift]))
        XCTAssertNil(listRoute(.upArrow, "", .command, search: true, list: false))
    }

    func testKeyRouteActsOnTheSelectionAndKeepsTypeToSearchFromTheList() {
        XCTAssertEqual(listRoute(.return, "\r"), .activate)
        XCTAssertEqual(listRoute(.escape, "\u{1B}"), .escape)
        XCTAssertEqual(listRoute(KeyEquivalent("g"), "g"), .type("g"))
        XCTAssertNil(listRoute(.return, "\r", search: true, list: false))
        XCTAssertNil(listRoute(.escape, "\u{1B}", search: true, list: false))
        XCTAssertNil(listRoute(.return, "\r", .command))
    }
}
