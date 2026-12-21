import AppKit

/// Whether the screen is locked and the login session is on the console.
struct OwnerSessionState: Equatable, Sendable {
    static let unlockedOnConsole = OwnerSessionState(isScreenLocked: false, isSessionActive: true)

    let isScreenLocked: Bool
    let isSessionActive: Bool

    /// Reads a `CGSessionCopyCurrentDictionary` dictionary; nil without one.
    init?(session: [String: Any]?) {
        guard let session else { return nil }
        isScreenLocked = (session["CGSSessionScreenIsLocked"] as? Bool) ?? false
        isSessionActive = (session["kCGSSessionOnConsoleKey"] as? Bool) ?? true
    }

    init(isScreenLocked: Bool, isSessionActive: Bool) {
        self.isScreenLocked = isScreenLocked
        self.isSessionActive = isSessionActive
    }

    /// This login session's state now, or unlocked on the console when the
    /// window server reports no session.
    static func current() -> OwnerSessionState {
        OwnerSessionState(session: CGSessionCopyCurrentDictionary() as? [String: Any]) ?? .unlockedOnConsole
    }
}

/// Tracks the screen lock, the login session and sleep, and reports every
/// change to the app, its windows or those states.
@MainActor
final class OwnerPresenceMonitor {
    static let screenIsUnlocked = Notification.Name("com.apple.screenIsUnlocked")

    private(set) var isScreenLocked: Bool
    private(set) var isSessionActive: Bool
    private var isSystemAsleep = false
    private var areScreensAsleep = false
    private let onChange: @MainActor () -> Void
    private let observers = NotificationObservers()

    var isAsleep: Bool { isSystemAsleep || areScreensAsleep }

    init(app: NotificationCenter = .default,
         workspace: NotificationCenter = NSWorkspace.shared.notificationCenter,
         distributed: NotificationCenter = DistributedNotificationCenter.default(),
         initialState: OwnerSessionState = .current(),
         onChange: @escaping @MainActor () -> Void) {
        isScreenLocked = initialState.isScreenLocked
        isSessionActive = initialState.isSessionActive
        self.onChange = onChange
        track(distributed, LockPolicy.screenIsLocked) { $0.isScreenLocked = true }
        track(distributed, Self.screenIsUnlocked) { $0.isScreenLocked = false }
        track(workspace, NSWorkspace.sessionDidResignActiveNotification) { $0.isSessionActive = false }
        track(workspace, NSWorkspace.sessionDidBecomeActiveNotification) { $0.isSessionActive = true }
        track(workspace, NSWorkspace.willSleepNotification) { $0.isSystemAsleep = true }
        track(workspace, NSWorkspace.didWakeNotification) { $0.isSystemAsleep = false }
        track(workspace, NSWorkspace.screensDidSleepNotification) { $0.areScreensAsleep = true }
        track(workspace, NSWorkspace.screensDidWakeNotification) { $0.areScreensAsleep = false }
        for name in [NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification,
                     NSApplication.didHideNotification, NSApplication.didUnhideNotification] {
            track(app, name) { _ in }
        }
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didMiniaturizeNotification,
                     NSWindow.didDeminiaturizeNotification, NSWindow.didChangeOcclusionStateNotification,
                     NSWindow.willCloseNotification] {
            observers.add(app, app.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                // willClose fires while the window is still visible; read it on the next hop.
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.onChange() } }
            })
        }
    }

    func stop() { observers.stop() }

    private func track(_ center: NotificationCenter, _ name: Notification.Name,
                       _ update: @escaping @MainActor (OwnerPresenceMonitor) -> Void) {
        observers.add(center, center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                update(self)
                self.onChange()
            }
        })
    }
}
