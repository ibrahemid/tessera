import XCTest
import TesseraCore
@testable import Tessera

@MainActor
final class LockBookkeepingTests: XCTestCase {
    private let allReasons: [LockReason] = [.manual, .idle, .screenLocked, .sleep, .sessionResigned, .quit, .keyChanged]

    func testEveryLockIncrementsTheGeneration() {
        let model = AppModel(demo: .populated)
        let start = model.lockGeneration
        model.lock(reason: .sleep)
        XCTAssertEqual(model.lockGeneration, start + 1)
        model.lock(reason: .quit)
        XCTAssertEqual(model.lockGeneration, start + 2)
    }

    func testLockClearsTheUnlockedState() {
        let model = AppModel(demo: .populated)
        model.dek = Data(repeating: 1, count: 32)
        model.appKey = Data(repeating: 2, count: 32)
        model.notice = .info("Copied")
        model.lock(reason: .screenLocked)
        XCTAssertTrue(model.isLocked)
        XCTAssertTrue(model.accounts.isEmpty)
        XCTAssertNil(model.dek)
        XCTAssertNil(model.appKey)
        XCTAssertNil(model.envelope)
        XCTAssertNil(model.notice)
        XCTAssertTrue(model.codeCache.isEmpty)
    }

    func testOnlyManualAndIdleRequireOwnerAuth() {
        XCTAssertEqual(allReasons.filter(\.requiresOwnerAuth), [.manual, .idle])
        for reason in allReasons {
            let model = AppModel(demo: .populated)
            model.lock(reason: reason)
            XCTAssertEqual(model.isOwnerAuthRequired, reason.requiresOwnerAuth, "\(reason)")
            XCTAssertEqual(model.dependencies.defaults.bool(forKey: AppModel.lockRequiresAuthPrefKey),
                           reason.requiresOwnerAuth, "\(reason)")
        }
    }

    func testDefaultLockIsManual() {
        let model = AppModel(demo: .populated)
        let posted = XCTNSNotificationExpectation(name: .tesseraVaultDidLock, object: model)
        posted.handler = { $0.userInfo?["reason"] as? String == LockReason.manual.rawValue }
        model.lock()
        wait(for: [posted], timeout: 1)
        XCTAssertTrue(model.isOwnerAuthRequired)
    }

    func testOwnerAuthFlagIsKeptAcrossALaterSilentLock() {
        let model = AppModel(demo: .populated)
        model.lock(reason: .idle)
        model.lock(reason: .sleep)
        XCTAssertTrue(model.isOwnerAuthRequired)
    }

    func testNotificationIsPostedOnceWithTheReason() {
        let model = AppModel(demo: .populated)
        let posted = XCTNSNotificationExpectation(name: .tesseraVaultDidLock, object: model)
        posted.expectedFulfillmentCount = 1
        posted.assertForOverFulfill = true
        let withReason = XCTNSNotificationExpectation(name: .tesseraVaultDidLock, object: model)
        withReason.handler = { $0.userInfo?["reason"] as? String == LockReason.idle.rawValue }
        model.lock(reason: .idle)
        model.lock(reason: .idle)
        model.lock(reason: .manual)
        wait(for: [posted, withReason], timeout: 1)
    }

    func testLockingALockedVaultPostsNothing() {
        let model = AppModel(demo: .locked)
        let posted = XCTNSNotificationExpectation(name: .tesseraVaultDidLock, object: model)
        posted.isInverted = true
        model.lock(reason: .sleep)
        wait(for: [posted], timeout: 0.2)
    }
}
