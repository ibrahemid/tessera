import AppKit
import XCTest
@testable import Tessera

private final class ChangeCounter {
    var changes = 0
}

@MainActor
final class OwnerPresenceMonitorTests: XCTestCase {
    private let app = NotificationCenter()
    private let workspace = NotificationCenter()
    private let distributed = NotificationCenter()
    private let counter = ChangeCounter()

    private func makeMonitor() -> OwnerPresenceMonitor {
        let counter = counter
        let monitor = OwnerPresenceMonitor(app: app, workspace: workspace, distributed: distributed) {
            counter.changes += 1
        }
        addTeardownBlock { @MainActor in monitor.stop() }
        return monitor
    }

    func testTracksTheScreenLock() {
        let monitor = makeMonitor()
        XCTAssertFalse(monitor.isScreenLocked)
        distributed.post(name: LockPolicy.screenIsLocked, object: nil)
        XCTAssertTrue(monitor.isScreenLocked)
        distributed.post(name: OwnerPresenceMonitor.screenIsUnlocked, object: nil)
        XCTAssertFalse(monitor.isScreenLocked)
        XCTAssertEqual(counter.changes, 2)
    }

    func testTracksTheLoginSession() {
        let monitor = makeMonitor()
        workspace.post(name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
        XCTAssertFalse(monitor.isSessionActive)
        workspace.post(name: NSWorkspace.sessionDidBecomeActiveNotification, object: nil)
        XCTAssertTrue(monitor.isSessionActive)
        XCTAssertEqual(counter.changes, 2)
    }

    func testTracksSystemAndDisplaySleep() {
        let monitor = makeMonitor()
        workspace.post(name: NSWorkspace.willSleepNotification, object: nil)
        XCTAssertTrue(monitor.isAsleep)
        workspace.post(name: NSWorkspace.screensDidSleepNotification, object: nil)
        workspace.post(name: NSWorkspace.didWakeNotification, object: nil)
        XCTAssertTrue(monitor.isAsleep, "the displays still sleep")
        workspace.post(name: NSWorkspace.screensDidWakeNotification, object: nil)
        XCTAssertFalse(monitor.isAsleep)
        XCTAssertEqual(counter.changes, 4)
    }

    func testReportsAppChangesAtOnce() {
        _ = makeMonitor()
        for name in [NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification,
                     NSApplication.didHideNotification, NSApplication.didUnhideNotification] {
            app.post(name: name, object: nil)
        }
        XCTAssertEqual(counter.changes, 4)
    }

    func testReportsWindowChangesOnTheNextHop() async {
        _ = makeMonitor()
        app.post(name: NSWindow.willCloseNotification, object: nil)
        XCTAssertEqual(counter.changes, 0)
        await waitUntil { self.counter.changes == 1 }
    }

    func testStopEndsReporting() {
        let monitor = makeMonitor()
        monitor.stop()
        distributed.post(name: LockPolicy.screenIsLocked, object: nil)
        app.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        XCTAssertFalse(monitor.isScreenLocked)
        XCTAssertEqual(counter.changes, 0)
    }
}
