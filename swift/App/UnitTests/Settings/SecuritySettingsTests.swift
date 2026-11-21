import Foundation
import TesseraCore
import XCTest
@testable import Tessera

@MainActor
final class SecuritySettingsTests: XCTestCase {
    private static let recovery = "recovery-passphrase-1"

    func testTouchIDChangeResultsMapToWhatTheTabShows() {
        XCTAssertEqual(TouchIDChangeResponse(.done), .nothing)
        XCTAssertEqual(TouchIDChangeResponse(.cancelled), .nothing)
        XCTAssertEqual(TouchIDChangeResponse(.needsRecoveryPassphrase), .recoverySheet)
        XCTAssertEqual(TouchIDChangeResponse(.failed("Try again.")), .failure("Try again."))
    }

    func testTurningTheToggleOnWithoutARecoveryPassphraseOpensTheRecoverySheet() async throws {
        let rig = try makeModelRig()
        let model = try await rig.openedModel()
        let bytes = try rig.fileBytes()

        let response = await model.toggleTouchID(true)

        XCTAssertEqual(response, .recoverySheet)
        XCTAssertFalse(model.requireBiometrics)
        XCTAssertEqual(try rig.fileBytes(), bytes)
    }

    func testTurningTheToggleOnWithARecoveryPassphraseTurnsTouchIDOn() async throws {
        let rig = try makeModelRig()
        let model = try await rig.openedModel()
        try await rig.saveRecovery(Self.recovery, in: model)

        let response = await model.toggleTouchID(true)

        XCTAssertEqual(response, .nothing)
        XCTAssertTrue(model.requireBiometrics)
    }

    func testPendingRowShowsOnlyForAPendingKeyChange() throws {
        XCTAssertNil(PendingKeyChangeRow.make(isRotationPending: false, hasRecoveryPassphrase: true))
        XCTAssertNil(PendingKeyChangeRow.make(isRotationPending: false, hasRecoveryPassphrase: false))

        let finish = try XCTUnwrap(PendingKeyChangeRow.make(isRotationPending: true, hasRecoveryPassphrase: true))
        XCTAssertEqual(finish.action, .finish)
        XCTAssertEqual(finish.title, "Finish Key Change…")
        XCTAssertEqual(finish.subtitle, UserMessage.pendingKeyChangeFinish)

        let set = try XCTUnwrap(PendingKeyChangeRow.make(isRotationPending: true, hasRecoveryPassphrase: false))
        XCTAssertEqual(set.action, .setRecoveryPassphrase)
        XCTAssertEqual(set.title, "Set Recovery Passphrase…")
        XCTAssertEqual(set.subtitle, UserMessage.pendingKeyChangeNeedsPassphrase)
    }

    func testKeyChangeReportIsTakenFromTheNoticeOnce() async throws {
        let rig = try makeModelRig()
        try await rig.writeLegacyVault(passphrase: Self.recovery,
                                       extraWraps: [try KeyFixture.foreignCurrentWrap(), KeyFixture.unknownWrap()])
        let model = try await rig.openedModel()
        let token = model.noticeToken

        let failure = await model.finishPendingRotation(passphrase: Self.recovery)

        XCTAssertNil(failure)
        let expected = try XCTUnwrap(UserMessage.removedWrapsNotice([.secureEnclave, .unknown("")]))
        XCTAssertEqual(model.takeKeyChangeReport(since: token), expected)
        XCTAssertNil(model.notice)
        XCTAssertNil(model.takeKeyChangeReport(since: token))
    }

    func testKeyChangeReportLeavesANoticeFromBeforeTheChange() async throws {
        let rig = try makeModelRig()
        let model = try await rig.openedModel()
        model.present(.info("Copied"))
        let token = model.noticeToken

        try await rig.saveRecovery(Self.recovery, in: model)

        XCTAssertNil(model.takeKeyChangeReport(since: token))
        XCTAssertEqual(model.notice, .info("Copied"))
    }

    func testKeyChangeReportIgnoresAFailure() async throws {
        let rig = try makeModelRig()
        let model = try await rig.openedModel()
        let token = model.noticeToken
        model.present(.failure("Couldn’t save."))

        XCTAssertNil(model.takeKeyChangeReport(since: token))
        XCTAssertEqual(model.notice, .failure("Couldn’t save."))
    }
}
