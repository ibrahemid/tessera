import XCTest
@testable import Tessera

final class AutoUnlockTests: XCTestCase {
    private let front = OwnerPresence(isAppActive: true, isMainWindowVisible: true)
    private let locked = AutoUnlockVault(isPlainlyLocked: true, isUnlockRunning: false)
    private let running = AutoUnlockVault(isPlainlyLocked: true, isUnlockRunning: true)
    private let open = AutoUnlockVault(isPlainlyLocked: false, isUnlockRunning: false)
    private let resetting = AutoUnlockVault(isPlainlyLocked: false, isUnlockRunning: false, isResetPending: true)

    private var away: OwnerPresence {
        var presence = front
        presence.isAppActive = false
        return presence
    }

    private func step(_ state: inout AutoUnlock, _ presence: OwnerPresence, _ vault: AutoUnlockVault,
                      _ event: AutoUnlockEvent = .presenceChanged) -> Bool {
        let decision = AutoUnlock.decide(state, on: event, presence: presence, vault: vault)
        state = decision.state
        return decision.startsUnlock
    }

    func testALockedVaultComingInFrontStartsOneUnlock() {
        var state = AutoUnlock()
        XCTAssertTrue(step(&state, front, locked))
        XCTAssertFalse(step(&state, front, locked))
    }

    func testEachReturnAfterLeavingStartsAnUnlock() {
        var state = AutoUnlock()
        XCTAssertTrue(step(&state, front, locked))
        XCTAssertFalse(step(&state, away, locked))
        XCTAssertTrue(step(&state, front, locked))
    }

    func testDismissingThePromptDoesNotPromptAgain() {
        var state = AutoUnlock()
        XCTAssertTrue(step(&state, front, locked))
        XCTAssertFalse(step(&state, away, running))
        XCTAssertFalse(step(&state, front, running))
        XCTAssertFalse(step(&state, front, locked))
    }

    func testACancelThatEndsBeforeTheAppReturnsDoesNotPromptAgain() {
        var state = AutoUnlock()
        XCTAssertTrue(step(&state, front, locked))
        XCTAssertFalse(step(&state, away, running))
        XCTAssertFalse(step(&state, front, locked))
    }

    func testAfterACancelTheNextReturnPrompts() {
        var state = AutoUnlock()
        XCTAssertTrue(step(&state, front, locked))
        XCTAssertFalse(step(&state, away, running))
        XCTAssertFalse(step(&state, front, locked))
        XCTAssertFalse(step(&state, away, locked))
        XCTAssertTrue(step(&state, front, locked))
    }

    func testALaunchOpenInFrontCountsAsThisAppearancesUnlock() {
        var state = AutoUnlock()
        XCTAssertFalse(step(&state, front, locked, .launchOpenStarted))
        XCTAssertTrue(state.isAppearanceOpen)
        XCTAssertFalse(step(&state, front, locked))
        XCTAssertFalse(step(&state, away, running))
        XCTAssertFalse(step(&state, front, locked))
        XCTAssertFalse(step(&state, away, locked))
        XCTAssertTrue(step(&state, front, locked))
    }

    func testALaunchOpenOutOfSightLeavesTheAppearanceClosed() {
        var state = AutoUnlock()
        XCTAssertFalse(step(&state, away, locked, .launchOpenStarted))
        XCTAssertFalse(state.isAppearanceOpen)
    }

    func testLockingWhileInFrontDoesNotPrompt() {
        var state = AutoUnlock()
        XCTAssertFalse(step(&state, front, open))
        XCTAssertFalse(step(&state, front, locked))
    }

    func testOpeningThePanelPromptsEvenWithTheWindowInFront() {
        var state = AutoUnlock()
        XCTAssertFalse(step(&state, front, open))
        var panel = front
        panel.isPanelShown = true
        XCTAssertTrue(step(&state, panel, locked, .panelOpened))
        XCTAssertFalse(step(&state, panel, running, .panelOpened))
    }

    func testThePanelAloneCountsAsInFront() {
        var state = AutoUnlock()
        let panel = OwnerPresence(isAppActive: true, isPanelShown: true)
        XCTAssertTrue(step(&state, panel, locked, .panelOpened))
    }

    func testNoPromptWhileTheOwnerCannotSeeTheVault() {
        let hidden: [(String, (inout OwnerPresence) -> Void)] = [
            ("screen locked", { $0.isScreenLocked = true }),
            ("session resigned", { $0.isSessionActive = false }),
            ("app inactive", { $0.isAppActive = false }),
            ("app hidden", { $0.isAppHidden = true }),
            ("asleep", { $0.isAsleep = true }),
            ("no window or panel", { $0.isMainWindowVisible = false }),
        ]
        for (name, change) in hidden {
            var presence = front
            change(&presence)
            for event in [AutoUnlockEvent.presenceChanged, .panelOpened, .launchOpenStarted] {
                var state = AutoUnlock()
                XCTAssertFalse(step(&state, presence, locked, event), name)
                XCTAssertFalse(state.isAppearanceOpen, name)
            }
        }
    }

    func testNoPromptWhileAnUnlockRunsOrTheVaultIsNotPlainlyLocked() {
        var state = AutoUnlock()
        XCTAssertFalse(step(&state, front, running))
        state = AutoUnlock()
        XCTAssertFalse(step(&state, front, open))
        state = AutoUnlock()
        XCTAssertFalse(step(&state, front, open, .panelOpened))
    }

    func testNoPromptWhileAResetIsPending() {
        let lockedAndResetting = AutoUnlockVault(isPlainlyLocked: true, isUnlockRunning: false, isResetPending: true)
        for vault in [resetting, lockedAndResetting] {
            for event in [AutoUnlockEvent.presenceChanged, .panelOpened] {
                var state = AutoUnlock()
                XCTAssertFalse(step(&state, front, vault, event))
                XCTAssertTrue(state.isAppearanceOpen)
            }
        }
    }

    func testReturningDuringTheResetsOwnerCheckDoesNotPromptAndItsEndDoesNotEither() {
        var state = AutoUnlock()
        XCTAssertFalse(step(&state, front, open))
        XCTAssertFalse(step(&state, front, locked))
        XCTAssertFalse(step(&state, front, resetting))
        XCTAssertFalse(step(&state, away, resetting))
        XCTAssertTrue(state.isAppearanceOpen)
        XCTAssertFalse(step(&state, front, resetting))
        XCTAssertFalse(step(&state, front, locked))
        XCTAssertFalse(step(&state, away, locked))
        XCTAssertTrue(step(&state, front, locked))
    }

    func testReturningWhileTheResetConfirmationIsOpenDoesNotPrompt() {
        var state = AutoUnlock()
        XCTAssertTrue(step(&state, front, locked))
        XCTAssertFalse(step(&state, away, locked))
        XCTAssertFalse(step(&state, front, resetting))
        XCTAssertFalse(step(&state, away, resetting))
        XCTAssertFalse(step(&state, front, resetting))
        XCTAssertFalse(step(&state, front, resetting, .panelOpened))
        XCTAssertFalse(step(&state, front, locked))
    }
}
