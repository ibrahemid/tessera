import LocalAuthentication
import XCTest
import TesseraCore
@testable import Tessera

@MainActor
final class TransferBatchTests: XCTestCase {
    private func accounts(_ count: Int) -> [Account] {
        (0..<count).map { VaultFixture.account("a\($0)", issuer: "Issuer \($0)", account: "me") }
    }

    private func loaded(_ accounts: [Account], batchID: Int32 = Int32.random(in: .min ... .max),
                        center: NotificationCenter = .default) -> TransferBatches {
        let batches = TransferBatches(batchID: batchID, center: center)
        batches.load(accounts)
        return batches
    }

    func testNothingIsRenderedUntilTheCodesAreLoaded() {
        let batches = TransferBatches(batchID: 9)
        XCTAssertFalse(batches.isLoaded)
        XCTAssertTrue(batches.batches.isEmpty)
        XCTAssertTrue(batches.skipped.isEmpty)
        batches.load(accounts(3))
        XCTAssertTrue(batches.isLoaded)
        XCTAssertEqual(batches.batches.flatMap(\.names).count, 3)
        batches.load(accounts(15))
        XCTAssertEqual(batches.batches.flatMap(\.names).count, 3)
    }

    func testAccountsSplitIntoBatchesOfTen() throws {
        let batches = loaded(accounts(25), batchID: 42)
        XCTAssertEqual(batches.batches.map(\.names.count), [10, 10, 5])
        XCTAssertEqual(batches.batches.map(\.index), [0, 1, 2])
        XCTAssertEqual(Set(batches.batches.map(\.count)), [3])
        XCTAssertEqual(batches.batches.flatMap(\.names), (0..<25).map { "Issuer \($0) (me)" })
        for batch in batches.batches {
            XCTAssertEqual(try Migration.parse(batch.uri).count, batch.names.count)
        }
    }

    func testLongNamesStayWithinTheCodeSizeLimit() throws {
        let long = (0..<12).map {
            VaultFixture.account("l\($0)", issuer: String(repeating: "Issuer\($0) ", count: 12),
                                 account: String(repeating: "x", count: 60))
        }
        let batches = loaded(long, batchID: 7)
        XCTAssertGreaterThan(batches.batches.count, 2)
        XCTAssertEqual(batches.batches.flatMap(\.names).count, long.count)
        guard case .transferCodes(let codes) = try Exporters.render(.googleMigration, long, batchID: 7).output else {
            return XCTFail("not transfer codes")
        }
        XCTAssertEqual(batches.batches.map(\.uri), codes.map(\.uri))
    }

    func testEveryBatchSharesOneBatchID() throws {
        let batches = loaded(accounts(12))
        guard case .transferCodes(let codes) = try Exporters.render(.googleMigration, accounts(12),
                                                                    batchID: batches.batchID).output else {
            return XCTFail("not transfer codes")
        }
        XCTAssertEqual(batches.batches.map(\.uri), codes.map(\.uri))
    }

    func testUnsupportedAccountsAreListed() {
        let steam = VaultFixture.account("s", issuer: "Steam", account: "me", type: .steam)
        let short = VaultFixture.account("p", issuer: "AWS", period: 15)
        let batches = loaded([steam, VaultFixture.account("g", issuer: "GitHub"), short], batchID: 1)
        XCTAssertEqual(batches.batches.map(\.names), [["GitHub"]])
        XCTAssertEqual(batches.skipped, [
            ExportSkip(label: "Steam (me)", reason: "Google Authenticator can’t store this type of account."),
            ExportSkip(label: "AWS", reason: "Google Authenticator stores only 30-second codes."),
        ])
        let none = loaded([steam], batchID: 1)
        XCTAssertNil(none.current)
        XCTAssertEqual(none.skipped.count, 1)
        XCTAssertNil(loaded([], batchID: 1).current)
    }

    func testNavigationStopsAtTheEnds() {
        let batches = loaded(accounts(21), batchID: 3)
        XCTAssertEqual(batches.current?.index, 0)
        XCTAssertFalse(batches.canGoBack)
        batches.previous()
        XCTAssertEqual(batches.current?.index, 0)
        batches.next()
        batches.next()
        XCTAssertEqual(batches.current?.index, 2)
        XCTAssertFalse(batches.canGoForward)
        batches.next()
        XCTAssertEqual(batches.current?.index, 2)
        batches.previous()
        XCTAssertEqual(batches.current?.index, 1)
        XCTAssertTrue(batches.canGoBack)
        XCTAssertTrue(batches.canGoForward)
    }

    func testLockingDropsTheCodes() {
        let center = NotificationCenter()
        let batches = loaded(accounts(11), batchID: 5, center: center)
        XCTAssertEqual(batches.batches.count, 2)
        batches.next()
        center.post(name: .tesseraVaultDidLock, object: nil)
        XCTAssertTrue(batches.batches.isEmpty)
        XCTAssertTrue(batches.skipped.isEmpty)
        XCTAssertNil(batches.current)
    }

    func testTheCodesAreBuiltOnlyOnceTheOwnerConfirms() async throws {
        let rig = try makeModelRig()
        let model = try await rig.openedModel()
        let batches = TransferBatches(batchID: 3)
        rig.hold.hold(.ownerCheck)
        let opening = Task { await batches.open(accounts(3), through: SecretGate(.transferCodes), model: model) }
        await waitUntil { rig.hold.waiting(.ownerCheck) == 1 }
        XCTAssertFalse(batches.isLoaded)
        XCTAssertTrue(batches.batches.isEmpty)
        rig.hold.release(.ownerCheck)
        let stays = await opening.value
        XCTAssertTrue(stays)
        XCTAssertTrue(batches.isLoaded)
        XCTAssertEqual(batches.batches.flatMap(\.names).count, 3)
    }

    func testAFailedOrCancelledCheckBuildsNoCodes() async throws {
        let rig = try makeModelRig()
        let model = try await rig.openedModel()
        for (failure, stays) in [(LAError.Code.authenticationFailed, true), (.userCancel, false)] {
            rig.authenticator.fail(with: failure)
            let batches = TransferBatches(batchID: 3)
            let gate = SecretGate(.transferCodes)
            let opened = await batches.open(accounts(3), through: gate, model: model)
            XCTAssertEqual(opened, stays, "\(failure)")
            XCTAssertFalse(gate.isOpen, "\(failure)")
            XCTAssertFalse(batches.isLoaded, "\(failure)")
            XCTAssertTrue(batches.batches.isEmpty, "\(failure)")
            if stays {
                rig.authenticator.fail(with: nil)
                let retried = await batches.open(accounts(3), through: gate, model: model)
                XCTAssertTrue(retried)
                XCTAssertTrue(batches.isLoaded)
                XCTAssertEqual(batches.batches.flatMap(\.names).count, 3)
            }
        }
    }

    func testNamesFallBackWhenAFieldIsEmpty() {
        XCTAssertEqual(TransferBatch.name(VaultFixture.account("1", issuer: "GitHub", account: "me")), "GitHub (me)")
        XCTAssertEqual(TransferBatch.name(VaultFixture.account("2", issuer: "GitHub")), "GitHub")
        XCTAssertEqual(TransferBatch.name(VaultFixture.account("3", account: "me")), "me")
        XCTAssertEqual(TransferBatch.name(VaultFixture.account("4")), "Unnamed account")
    }
}
