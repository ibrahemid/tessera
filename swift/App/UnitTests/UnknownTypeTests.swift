import LocalAuthentication
import SwiftUI
import XCTest
import TesseraCore
@testable import Tessera

enum UnknownTypeFixture {
    static let github = VaultFixture.account("g", issuer: "GitHub", account: "me", handle: "gi")
    static let unknown = VaultFixture.account("u", issuer: "Okta", account: "you", type: .unrecognized("push"),
                                              handle: "ok")
}

final class UnknownTypeGuardTests: XCTestCase {
    func testOnlyAnAccountWithoutACodeBlocksChanges() {
        let known = [UnknownTypeFixture.github, VaultFixture.account("h", type: .hotp),
                     VaultFixture.account("s", type: .steam)]
        XCTAssertFalse(UnknownTypeGuard.blocksChanges(known))
        XCTAssertFalse(UnknownTypeGuard.blocksChanges([]))
        XCTAssertTrue(UnknownTypeGuard.blocksChanges(known + [UnknownTypeFixture.unknown]))
        XCTAssertTrue(UnknownTypeGuard.blocksChanges(known + [TrashFixture.trashed(UnknownTypeFixture.unknown, at: 5)]))
    }

    func testTheCoreInvalidTypeErrorReadsAsTheUpdateSentence() throws {
        for id in ["u", "a\"b\\c", "x: invalid type \"y"] {
            let account = VaultFixture.account(id, issuer: "Okta", type: .unrecognized("push"))
            XCTAssertThrowsError(try account.validate()) { error in
                XCTAssertEqual(UserMessage.text(for: error, context: .save), UserMessage.unknownTypeBlocksChanges, id)
            }
        }
    }

    func testOtherAccountErrorsKeepTheirOwnText() {
        let empty = AccountError.invalid(.missingSecret, "account \"u\": empty secret")
        XCTAssertNil(UserMessage.unknownTypeText(for: empty))
        XCTAssertEqual(UserMessage.text(for: empty, context: .save), UserMessage.text(for: empty))
        for kind in AccountError.Kind.allCases where kind != .unknownType {
            XCTAssertNil(UserMessage.unknownTypeText(for: AccountError.invalid(kind, "account \"u\": invalid type \"push\"")))
        }
        XCTAssertNil(UserMessage.unknownTypeText(for: AccountError.invalid(.unsupportedType, "otpauth: unsupported type \"push\"")))
    }

    func testBlockedChangesAndMissingCodesHaveTheirSentences() {
        XCTAssertEqual(UserMessage.text(for: AccountChangesBlocked(), context: .save), UserMessage.unknownTypeBlocksChanges)
        XCTAssertEqual(UserMessage.text(for: OTP.UnknownTypeError(id: "u", type: "push"), context: .save),
                       UserMessage.unknownTypeHasNoCode)
    }

    func testTrashErrorsReadAsTheirOwnText() {
        for error in [TrashError.purgeChanged(2), .undoStale(["GitHub"]), .undoFolderStale("Work"), .undoTagStale("work"),
                      .undoOrderStale] {
            XCTAssertEqual(UserMessage.text(for: error, context: .save), UserMessage.text(for: error))
        }
    }
}

@MainActor
final class UnknownTypeModelTests: XCTestCase {
    private var duplicate: Account {
        var a = VaultFixture.account("d", issuer: "GitHub", account: "me", folder: "Work", handle: "gj")
        a.order = 2
        return a
    }

    private var seed: [Account] {
        var a = VaultFixture.account("a", issuer: "GitHub", account: "me", folder: "Work", handle: "gi", tags: ["dev"])
        a.order = 1
        let b = VaultFixture.account("b", issuer: "Bravo", folder: "Work", handle: "br")
        let h = VaultFixture.account("h", issuer: "Bank", type: .hotp, handle: "ba")
        let t = TrashFixture.trashed(VaultFixture.account("t", issuer: "Acme", handle: "ac"), at: 5)
        return [a, b, duplicate, h, t]
    }

    private func blockedModel() async throws -> AppModel {
        let model = try await makeModelRig().openedModel()
        let seeded = seed
        try model.stage { $0 = seeded }
        await model.settlePendingCommits()
        XCTAssertEqual(VaultFixture.ids(model.vaultAccounts).sorted(), ["a", "b", "d", "h", "t"])
        model.vaultAccounts.append(UnknownTypeFixture.unknown)
        XCTAssertTrue(model.hasUnrecognizedAccount)
        return model
    }

    private func account(_ id: String, in model: AppModel) throws -> Account {
        try XCTUnwrap(model.vaultAccounts.first { $0.id == id })
    }

    func testTheFlagFollowsEveryAccountInTheVault() async throws {
        let model = try await makeModelRig().openedModel()
        XCTAssertFalse(model.hasUnrecognizedAccount)
        model.vaultAccounts = [UnknownTypeFixture.github, UnknownTypeFixture.unknown]
        XCTAssertTrue(model.hasUnrecognizedAccount)
        model.vaultAccounts = [UnknownTypeFixture.github, TrashFixture.trashed(UnknownTypeFixture.unknown, at: 5)]
        XCTAssertTrue(model.hasUnrecognizedAccount)
        model.vaultAccounts = [UnknownTypeFixture.github]
        XCTAssertFalse(model.hasUnrecognizedAccount)
    }

    func testEveryListChangeIsRefusedWithTheSentence() async throws {
        let model = try await blockedModel()
        let a = try account("a", in: model), h = try account("h", in: model), trashed = model.trashedAccounts
        let section = model.accounts.map(\.id)
        let changes: [(String, () -> Void)] = [
            ("pin", { model.setPinned(true, ids: ["a"]) }),
            ("toggle pin", { model.togglePin(a) }),
            ("folder", { model.setFolder(ids: ["a"], to: "Home") }),
            ("tag", { model.addTag("ops", ids: ["a"]) }),
            ("untag", { model.removeTag("dev", ids: ["a"]) }),
            ("rename folder", { model.renameFolder("Work", to: "Office") }),
            ("remove folder", { model.removeFolder("Work") }),
            ("rename tag", { model.renameTag("dev", to: "ops") }),
            ("remove tag", { model.removeTagEverywhere("dev") }),
            ("trash", { model.trash(["a"]) }),
            ("restore", { model.restore(["t"]) }),
            ("move", { model.move(["b"], by: -1) }),
            ("drag", { model.move([section[1]], toOffset: 0, section: section) }),
            ("sort", { model.sortAutomatically() }),
            ("add", { model.addAccount(VaultFixture.account("n", issuer: "New", handle: "ne")) }),
            ("delete permanently", { model.deletePermanently(trashed) }),
            ("empty trash", { model.emptyTrash(trashed) }),
            ("advance", { model.advanceHOTP(h, to: DiscardingPasteboard()) }),
        ]
        let before = model.vaultAccounts
        for (name, change) in changes {
            model.clearNotice()
            change()
            XCTAssertEqual(model.vaultAccounts, before, name)
            XCTAssertEqual(model.notice, .failure(UserMessage.unknownTypeBlocksChanges), name)
        }
        await model.settlePendingCommits()
        XCTAssertEqual(model.vaultAccounts, before)
    }

    func testEditsAnswerWithTheSentence() async throws {
        let model = try await blockedModel()
        let a = try account("a", in: model), before = model.vaultAccounts
        XCTAssertEqual(model.applyEdit(a, issuer: "Git", accountLabel: "me", handle: "gi", folder: "Work"),
                       UserMessage.unknownTypeBlocksChanges)
        XCTAssertEqual(model.setHandle(a, to: "gh"), UserMessage.unknownTypeBlocksChanges)
        XCTAssertEqual(model.applyDetails(a, tags: ["ops"], note: "n", parameters: ParameterDraft(a)),
                       UserMessage.unknownTypeBlocksChanges)
        XCTAssertThrowsError(try model.removeDuplicates()) { error in
            XCTAssertEqual(error as? AccountChangesBlocked, AccountChangesBlocked())
        }
        XCTAssertEqual(model.vaultAccounts, before)
        await model.settlePendingCommits()
        XCTAssertEqual(model.vaultAccounts, before)
    }

    func testAddingAndImportingAnswerWithTheSentence() async throws {
        let model = try await blockedModel()
        let before = model.vaultAccounts
        XCTAssertFalse(model.addManual(type: .totp, issuer: "New", account: "me", secretBase32: "JBSWY3DPEHPK3PXP",
                                       algorithm: "SHA1", digits: 6, period: 30, counter: 0))
        XCTAssertEqual(model.errorMessage, UserMessage.unknownTypeBlocksChanges)
        model.errorMessage = nil

        let link = "otpauth://totp/Example:me?secret=JBSWY3DPEHPK3PXP&issuer=Example"
        let added = await model.importReporting(link)
        XCTAssertFalse(added)
        XCTAssertEqual(model.errorMessage, UserMessage.unknownTypeBlocksChanges)
        model.errorMessage = nil

        let file = try makeTemporaryDirectory("tessera-unknown").appendingPathComponent("links.txt")
        try Data(link.utf8).write(to: file)
        let result = await model.importFiles([file])
        XCTAssertTrue(result.failed)
        XCTAssertEqual(result.added, 0)
        XCTAssertEqual(model.errorMessage, UserMessage.unknownTypeBlocksChanges)
        XCTAssertNil(model.importProgress)

        await model.settlePendingCommits()
        XCTAssertEqual(model.vaultAccounts, before)
    }
}

final class UnknownTypeMenuTests: XCTestCase {
    func testCopyCodeIsOfferedOnlyForAnAccountWithACode() {
        XCTAssertFalse(AccountMenuState(targets: [UnknownTypeFixture.unknown]).offersCopy)
        XCTAssertTrue(AccountMenuState(targets: [UnknownTypeFixture.github]).offersCopy)
        XCTAssertTrue(AccountMenuState(targets: []).offersCopy)
    }

    func testExportTakesTheSelectionOnlyWhenSeveralLiveAccountsAreSelected() {
        let both = [UnknownTypeFixture.github, VaultFixture.account("b", issuer: "Bravo")]
        XCTAssertEqual(AccountMenuState(targets: both).exportIDs, ["g", "b"])
        XCTAssertEqual(AccountMenuState(targets: [UnknownTypeFixture.github]).exportIDs, [])
        XCTAssertEqual(AccountMenuState(targets: []).exportIDs, [])
        XCTAssertEqual(AccountMenuState(targets: both, inTrash: true).exportIDs, [])
    }

    func testExportAndMergeAreVaultCommands() {
        for action in [VaultAction.exportAccounts, .mergeVault] {
            XCTAssertFalse(action.targetsAccounts)
            XCTAssertTrue(AccountMenuState(targets: [], inTrash: true).offers(action))
            XCTAssertTrue(AccountMenuState(targets: [UnknownTypeFixture.github]).offers(action))
        }
    }

    func testEditReadsShowDetailsWhileTheVaultIsReadOnly() {
        let editable = AccountMenuState(targets: [UnknownTypeFixture.github])
        XCTAssertEqual(editable.editTitle, "Edit…")
        let readOnly = AccountMenuState(targets: [UnknownTypeFixture.github], readOnly: true)
        XCTAssertEqual(readOnly.editTitle, "Show Details…")
        XCTAssertEqual(RowAction.live(pinned: false, reorderable: false, readOnly: true).map(\.title),
                       ["Pin", "Show Details", "Show QR Code", "Move to Trash"])
    }

    func testSetupSecretItemsAreOffForAnUnknownType() {
        let unknown = AccountMenuState(targets: [UnknownTypeFixture.unknown])
        XCTAssertFalse(unknown.offersSetupSecret)
        for action in [VaultAction.showQR, .copySetupLink, .copySetupKey] {
            XCTAssertFalse(unknown.offers(action), "\(action)")
            XCTAssertTrue(AccountMenuState(targets: [UnknownTypeFixture.github]).offers(action), "\(action)")
        }
        XCTAssertTrue(AccountMenuState(targets: [UnknownTypeFixture.github]).offersSetupSecret)
        XCTAssertFalse(AccountMenuState(targets: []).offersSetupSecret)
        XCTAssertEqual(RowAction.live(pinned: false, reorderable: false, hasCode: false).map(\.action),
                       [.togglePin, .edit, .moveToTrash])
    }
}

final class UnknownTypeBannerTests: XCTestCase {
    private let duo = VaultFixture.account("d", issuer: "Duo", account: "admin", type: .unrecognized("push"))

    func testNoBannerWithoutAnUnknownType() {
        XCTAssertNil(UnknownTypeBanner([UnknownTypeFixture.github]))
        XCTAssertNil(UnknownTypeBanner([]))
    }

    func testOneAccountIsNamed() throws {
        let banner = try XCTUnwrap(UnknownTypeBanner([UnknownTypeFixture.github, UnknownTypeFixture.unknown]))
        XCTAssertEqual(banner.message,
                       "Okta uses an account type this version can’t edit. Update Tessera to make changes.")
    }

    func testSeveralAccountsNameTheFirstInListOrderAndCountTheRest() throws {
        let trashed = TrashFixture.trashed(VaultFixture.account("t", issuer: "Acme", type: .unrecognized("push")),
                                           at: TrashFixture.acmeTrashedAt)
        let two = try XCTUnwrap(UnknownTypeBanner([UnknownTypeFixture.unknown, UnknownTypeFixture.github, duo]))
        XCTAssertEqual(two.message, "Duo and 1 more account use account types this version can’t edit. "
                       + "Update Tessera to make changes.")
        let three = try XCTUnwrap(UnknownTypeBanner([trashed, UnknownTypeFixture.unknown, duo]))
        XCTAssertEqual(three.name, "Duo")
        XCTAssertEqual(three.message, "Duo and 2 more accounts use account types this version can’t edit. "
                       + "Update Tessera to make changes.")
    }

    func testATrashedAccountIsNamedWhenNoLiveOneIs() throws {
        let trashed = TrashFixture.trashed(UnknownTypeFixture.unknown, at: TrashFixture.acmeTrashedAt)
        XCTAssertEqual(try XCTUnwrap(UnknownTypeBanner([UnknownTypeFixture.github, trashed])).name, "Okta")
    }
}

@MainActor
private final class OpenedURLs {
    var urls: [URL] = []
}

@MainActor
final class UnknownTypeOpenerTests: XCTestCase {
    func testOpenAppStoreGoesThroughTheInjectedOpener() throws {
        let opened = OpenedURLs()
        UnknownTypeBanner.openAppStore(using: OpenURLAction { url in
            opened.urls.append(url)
            return .handled
        })
        XCTAssertEqual(opened.urls, [try XCTUnwrap(URL(string: "macappstore://apps.apple.com/app/id6788814172"))])
    }
}

@MainActor
final class UnknownTypeExportTests: XCTestCase {
    private let leftOut = ExportSkip(label: "Okta (you)", reason: UserMessage.unknownTypeLeftOut)

    func testAnExportLeavesOutAnUnknownTypeAndSaysSo() throws {
        let job = try ExportJob(format: .aegis, accounts: [UnknownTypeFixture.github, UnknownTypeFixture.unknown],
                                batchID: 1)
        XCTAssertEqual(job.exported, 1)
        XCTAssertEqual(job.skipped, [leftOut])
        guard case .files(let files) = job.rendered.output, let file = files.first else {
            return XCTFail("no export file")
        }
        let text = String(decoding: file.data, as: UTF8.self)
        XCTAssertTrue(text.contains("GitHub"))
        XCTAssertFalse(text.contains("Okta"))
    }

    func testAnExportOfOnlyUnknownTypesWritesNothing() throws {
        for format in [ExportFormat.aegis, .googleMigration] {
            let job = try ExportJob(format: format, accounts: [UnknownTypeFixture.unknown], batchID: 1)
            XCTAssertTrue(job.names.isEmpty, "\(format)")
            XCTAssertEqual(job.exported, 0, "\(format)")
            XCTAssertEqual(job.skipped, [leftOut], "\(format)")
        }
    }

    func testTransferCodesLeaveOutAnUnknownTypeAndSaySo() {
        let batches = TransferBatches(batchID: 1)
        batches.load([UnknownTypeFixture.github, UnknownTypeFixture.unknown])
        XCTAssertEqual(batches.batches.map(\.names), [["GitHub (me)"]])
        XCTAssertEqual(batches.skipped, [leftOut])
        let none = TransferBatches(batchID: 1)
        none.load([UnknownTypeFixture.unknown])
        XCTAssertNil(none.current)
        XCTAssertEqual(none.skipped, [leftOut])
    }

    func testAnExportThatWroteNothingBlamesTheFormatOnlyWhenTheFormatLeftEverythingOut() {
        let format = ExportSkip(label: "Steam", reason: ExportSkip.reason(.unsupportedType, format: .aegis))
        XCTAssertEqual(ExportSkip.noneWritten([format], format: .aegis), "Aegis can’t store any of these accounts.")
        XCTAssertEqual(ExportSkip.noneWritten([leftOut], format: .aegis), "Exported no accounts.")
        XCTAssertEqual(ExportSkip.noneWritten([format, leftOut], format: .aegis), "Exported no accounts.")
    }

    func testTransferCodesThatShowNothingBlameGoogleOnlyWhenItLeftEverythingOut() {
        let google = ExportSkip(label: "Steam", reason: ExportSkip.reason(.unsupportedType, format: .googleMigration))
        XCTAssertEqual(TransferQRView.emptyLine([google]), "Google Authenticator can’t store any of these accounts.")
        XCTAssertEqual(TransferQRView.emptyLine([leftOut]), "No accounts to transfer.")
        XCTAssertEqual(TransferQRView.emptyLine([google, leftOut]), "No accounts to transfer.")
        XCTAssertEqual(TransferQRView.emptyLine([]), "No accounts to transfer.")
    }
}

@MainActor
final class UnknownTypeOwnerCheckTests: XCTestCase {
    func testSetupSecretsOfAnAccountWithoutACodeStillAskTheOwner() async throws {
        let rig = try makeModelRig()
        let model = try await rig.openedModel()
        model.vaultAccounts = [UnknownTypeFixture.github, UnknownTypeFixture.unknown]
        rig.authenticator.fail(with: .authenticationFailed)
        let before = rig.authenticator.reasons.count
        let pasteboard = DiscardingPasteboard()
        for secret in [AppModel.SetupSecret.key, .link] {
            model.clearNotice()
            await model.copySetupSecret(secret, of: UnknownTypeFixture.unknown, to: pasteboard)
            XCTAssertEqual(model.notice, .failure(UserMessage.text(for: LAError(.authenticationFailed), context: .export)))
        }
        XCTAssertEqual(Array(rig.authenticator.reasons.dropFirst(before)),
                       [SecretRelease.copySetupKey.reason, SecretRelease.copySetupLink.reason])
        XCTAssertEqual(pasteboard.changeCount, 0)
    }

    func testASetupLinkOfAnUnknownTypeIsNeverMade() async {
        let model = AppModel(demo: .populated)
        let pasteboard = DiscardingPasteboard()
        await model.copySetupSecret(.link, of: UnknownTypeFixture.unknown, to: pasteboard)
        XCTAssertEqual(model.notice, .failure(UserMessage.unknownTypeLeftOut))
        XCTAssertEqual(pasteboard.changeCount, 0)
        XCTAssertNil(model.otpauthURI(for: UnknownTypeFixture.unknown))
        XCTAssertEqual(LinkExport.body(for: [UnknownTypeFixture.unknown]), "\n")
    }
}

@MainActor
final class UnknownTypeCopyTests: XCTestCase {
    func testTheCopyCodeIntentNeverCopiesAnAccountWithoutACode() async {
        let log = FeaturesIntentLog()
        let target = FeaturesCopyTarget(log: log, accounts: [UnknownTypeFixture.unknown])
        do {
            _ = try await CopyCodeGate.run(accountID: "u", target: target, authenticator: FeaturesAuthenticator(log: log))
            XCTFail("copied an account without a code")
        } catch {
            XCTAssertEqual(error as? CopyCodeError, .noCode)
        }
        XCTAssertEqual(log.events, ["auth:copy a code"])
        XCTAssertEqual(CopyCodeError.noCode.text, UserMessage.unknownTypeHasNoCode)
    }

    func testTheIntentSuggestsOnlyAccountsWithACode() {
        let suggested = AccountQuery.suggestions(from: [UnknownTypeFixture.github, UnknownTypeFixture.unknown])
        XCTAssertEqual(suggested.map(\.id), ["g"])
    }

    func testQuickAccessCopiesOnlyAnAccountWithACode() {
        let accounts = [UnknownTypeFixture.github, UnknownTypeFixture.unknown]
        XCTAssertNil(QuickAccessView.copyTarget("u", in: accounts))
        XCTAssertEqual(QuickAccessView.copyTarget("g", in: accounts)?.id, "g")
        XCTAssertNil(QuickAccessView.copyTarget(nil, in: accounts))
        XCTAssertNil(QuickAccessView.copyTarget("x", in: accounts))
    }
}
