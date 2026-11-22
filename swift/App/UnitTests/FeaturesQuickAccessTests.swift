import AppKit
import SwiftUI
import XCTest
@testable import Tessera
import TesseraCore

final class FeaturesQuickAccessListTests: XCTestCase {
    private let order = ["a", "b", "c"]

    func testNothingIsTargetedUntilTheUserTypesOrMoves() {
        let list = QuickAccessList()
        XCTAssertNil(list.target(in: order))
        XCTAssertFalse(list.isHighlighted("a", in: order))
    }

    func testTypingTargetsTheFirstMatch() {
        var list = QuickAccessList()
        list.query = "g"
        XCTAssertEqual(list.target(in: order), "a")
        XCTAssertNil(list.target(in: []))
    }

    func testMovingFromNothingStartsAtTheMatchingEnd() {
        var down = QuickAccessList()
        down.move(by: 1, in: order)
        XCTAssertEqual(down.cursor, "a")
        var up = QuickAccessList()
        up.move(by: -1, in: order)
        XCTAssertEqual(up.cursor, "c")
    }

    func testMovingStopsAtTheEnds() {
        var list = QuickAccessList()
        list.point(at: "c")
        list.move(by: 1, in: order)
        XCTAssertEqual(list.cursor, "c")
        list.move(by: -5, in: order)
        XCTAssertEqual(list.cursor, "a")
        list.move(by: 1, in: [])
        XCTAssertEqual(list.cursor, "a")
    }

    func testMovingAfterTypingStartsFromTheFirstMatch() {
        var list = QuickAccessList()
        list.query = "x"
        list.move(by: 1, in: order)
        XCTAssertEqual(list.cursor, "b")
    }

    func testChangingTheQueryClearsTheCursor() {
        var list = QuickAccessList()
        list.point(at: "b")
        list.query = ""
        XCTAssertEqual(list.cursor, "b")
        list.query = "g"
        XCTAssertNil(list.cursor)
    }

    func testCursorOutsideTheListFallsBack() {
        var list = QuickAccessList()
        list.point(at: "z")
        XCTAssertNil(list.target(in: order))
        list.query = "q"
        list.point(at: "z")
        XCTAssertEqual(list.target(in: order), "a")
    }

    func testOnlyBareArrowsMove() {
        XCTAssertEqual(QuickAccessList.moveDelta(key: .downArrow, modifiers: []), 1)
        XCTAssertEqual(QuickAccessList.moveDelta(key: .upArrow, modifiers: []), -1)
        XCTAssertNil(QuickAccessList.moveDelta(key: .downArrow, modifiers: [.shift]))
        XCTAssertNil(QuickAccessList.moveDelta(key: .upArrow, modifiers: [.command]))
        XCTAssertNil(QuickAccessList.moveDelta(key: .return, modifiers: []))
    }

    func testVisibleAccountsFollowTheQuery() {
        let accounts = [VaultFixture.account("1", issuer: "GitHub"), VaultFixture.account("2", issuer: "AWS")]
        var list = QuickAccessList()
        XCTAssertEqual(VaultFixture.ids(list.visible(accounts)), ["2", "1"])
        list.query = "git"
        XCTAssertEqual(VaultFixture.ids(list.visible(accounts)), ["1"])
    }

    func testTheCopiedRowHoldsBeforeThePanelCloses() {
        XCTAssertEqual(QuickAccessList.copiedFlagHold(reduceMotion: false), .milliseconds(300))
    }

    func testReduceMotionClosesThePanelWithoutTheCopiedFlag() {
        XCTAssertNil(QuickAccessList.copiedFlagHold(reduceMotion: true))
    }
}

@MainActor
final class FeaturesQuickAccessClockTests: XCTestCase {
    func testClockRunsOnlyBetweenStartAndStop() {
        let clock = QuickAccessClock()
        XCTAssertFalse(clock.isRunning)
        clock.start()
        XCTAssertTrue(clock.isRunning)
        clock.stop()
        XCTAssertFalse(clock.isRunning)
    }

    func testFrozenClockNeverStarts() {
        let clock = QuickAccessClock()
        let instant = Date(timeIntervalSince1970: 1_800_000_012)
        clock.freeze(at: instant)
        clock.start()
        XCTAssertFalse(clock.isRunning)
        XCTAssertEqual(clock.refresh(), instant)
    }
}

@MainActor
final class FeaturesQuickAccessModelTests: XCTestCase {
    private let time = Date(timeIntervalSince1970: 1_800_000_012)

    private func pasteboard() -> NSPasteboard {
        let board = NSPasteboard(name: NSPasteboard.Name("tessera.test-pasteboard.\(UUID().uuidString)"))
        addTeardownBlock { @MainActor in board.releaseGlobally() }
        return board
    }

    private func totp(_ model: AppModel) throws -> Account {
        try XCTUnwrap(model.accounts.first { $0.type == .totp })
    }

    func testLockStateFollowsTheModel() {
        XCTAssertEqual(QuickAccessLockState(AppModel(demo: .populated)), .open)
        let locked = AppModel(demo: .locked)
        XCTAssertEqual(QuickAccessLockState(locked), .locked(touchID: true))
        locked.requireBiometrics = false
        XCTAssertEqual(QuickAccessLockState(locked), .locked(touchID: false))
        locked.needsPassphrase = true
        XCTAssertEqual(QuickAccessLockState(locked), .needsWindow)
        let unreachable = AppModel(demo: .populated)
        unreachable.vaultUnreachable = true
        XCTAssertEqual(QuickAccessLockState(unreachable), .needsWindow)
    }

    func testCopyPutsTheShownCodeOnThePasteboard() throws {
        let model = AppModel(demo: .populated)
        defer { model.clipboard.pendingClear?.cancel() }
        let board = pasteboard()
        let account = try totp(model)
        XCTAssertTrue(model.copyFromQuickAccess(account, at: time, to: board))
        XCTAssertEqual(board.string(forType: .string), model.code(for: account, at: time))
    }

    func testCopyNearExpiryUsesTheNextCode() throws {
        let model = AppModel(demo: .populated)
        defer { model.clipboard.pendingClear?.cancel() }
        let board = pasteboard()
        let account = try totp(model)
        let late = CodeTiming.windowEnd(account, at: time).addingTimeInterval(-1)
        XCTAssertTrue(model.copyFromQuickAccess(account, at: late, to: board))
        XCTAssertEqual(board.string(forType: .string),
                       try OTP.code(for: account, at: CodeTiming.windowEnd(account, at: late)))
    }

    func testLockedModelCopiesNothing() throws {
        let model = AppModel(demo: .populated)
        let account = try totp(model)
        let board = pasteboard()
        model.isLocked = true
        XCTAssertFalse(model.copyFromQuickAccess(account, at: time, to: board))
        XCTAssertNil(board.string(forType: .string))
    }
}

@MainActor
private final class QuickAccessListProbe {
    var list = QuickAccessList()
}

@MainActor
final class FeaturesQuickAccessKeyboardTests: XCTestCase {
    @MainActor private struct Panel {
        let window: KeyRecordingWindow
        let probe: QuickAccessListProbe
        let accounts: [Account]

        var order: [String] { probe.list.visible(accounts).map(\.id) }
        var highlighted: String? { probe.list.target(in: order) }
    }

    private func hostPanel() async -> Panel {
        let model = AppModel(demo: .populated)
        let probe = QuickAccessListProbe()
        let window = KeyRecordingWindow(contentRect: NSRect(x: 0, y: 0, width: QuickAccessView.width, height: 480),
                                        styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: QuickAccessView(clock: QuickAccessClock(), hideCodes: false,
                                                                     onListChange: { probe.list = $0 })
            .environmentObject(model))
        window.orderFrontRegardless()
        window.makeKey()
        await HostedKeys.waitUntilSteady("quick access search focus") { window.firstResponder is NSTextView }
        return Panel(window: window, probe: probe, accounts: model.accounts)
    }

    private func state(_ panel: Panel) -> () -> String {
        {
            "; highlighted \(String(describing: panel.highlighted)) in \(panel.order), "
                + "first responder \(String(describing: panel.window.firstResponder)), "
                + "arrows dispatched \(panel.window.arrowsDispatched) "
                + "on \(ProcessInfo.processInfo.operatingSystemVersionString)"
        }
    }

    func testEachArrowPressInSearchMovesTheHighlightOneRow() async throws {
        let panel = await hostPanel()
        defer { panel.window.close() }
        let order = panel.order
        XCTAssertGreaterThanOrEqual(order.count, 3)
        XCTAssertNil(panel.highlighted)

        HostedKeys.arrow(down: true, in: panel.window)
        await HostedKeys.waitUntilSteady("first row highlighted", observed: state(panel)) {
            panel.highlighted == order[0]
        }
        HostedKeys.arrow(down: true, in: panel.window)
        await HostedKeys.waitUntilSteady("second row highlighted", observed: state(panel)) {
            panel.highlighted == order[1]
        }
        HostedKeys.arrow(down: false, in: panel.window)
        await HostedKeys.waitUntilSteady("first row highlighted again", observed: state(panel)) {
            panel.highlighted == order[0]
        }

        XCTAssertEqual(panel.window.arrowsDispatched, 0, "search arrows also reached the window's own key dispatch")
        XCTAssertEqual((panel.window.firstResponder as? NSTextView)?.string, "", "search arrows edited the search text")
    }

    func testArrowStaysWithTheSearchFieldWhileTextIsBeingComposed() async throws {
        let panel = await hostPanel()
        defer { panel.window.close() }
        HostedKeys.arrow(down: true, in: panel.window)
        await HostedKeys.waitUntilSteady("first row highlighted", observed: state(panel)) {
            panel.highlighted == panel.order.first
        }

        let editor = try XCTUnwrap(panel.window.firstResponder as? NSTextView)
        editor.setMarkedText("i", selectedRange: NSRange(location: 1, length: 0),
                             replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertTrue(editor.hasMarkedText())
        await HostedKeys.waitUntilSteady("composition settled", observed: state(panel)) {
            panel.order.count >= 2 && panel.highlighted == panel.order.first
        }
        let composing = panel.highlighted

        HostedKeys.arrow(down: true, in: panel.window)
        await HostedKeys.waitUntilSteady("composition kept the arrow", observed: state(panel)) {
            panel.highlighted == composing
        }
        XCTAssertEqual(panel.window.arrowsDispatched, 1, "the arrow never reached the search field")
    }
}
