import AppKit
import SwiftUI

@MainActor
final class AppSession {
    private(set) static var shared: AppSession?

    let model: AppModel
    var openWindow: OpenWindowAction?
    private var statusItem: StatusItemController?
    private let links: LinkEventHandler
    private var observers: [NSObjectProtocol] = []
    private(set) var autoUnlock: AutoUnlockController?
    private var presenceMonitor: OwnerPresenceMonitor?

    static func start(model: AppModel) {
        guard shared == nil else { return }
        shared = AppSession(model: model)
    }

    static var isEnabled: Bool { isEnabled(arguments: CommandLine.arguments) }

    static func isEnabled(arguments args: [String]) -> Bool {
        if args.contains("--selftest") { return false }
        #if DEBUG
        if args.contains("--selftest-se") || Screenshots.isRequested || args.contains("--marketing") { return false }
        #endif
        return true
    }

    private init(model: AppModel) {
        self.model = model
        links = LinkEventHandler()
        links.receive = { [weak self] urls in self?.openLinks(urls) }
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: NSApplication.willFinishLaunchingNotification,
                                            object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.links.install() }
        })
        observers.append(center.addObserver(forName: NSApplication.didFinishLaunchingNotification,
                                            object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.finishLaunching() }
        })
        autoUnlock = AutoUnlockController(model: model) { [weak self] in self?.ownerPresence ?? OwnerPresence() }
        presenceMonitor = OwnerPresenceMonitor { [weak self] in self?.autoUnlock?.presenceChanged() }
    }

    private func trackMainWindowKey() {
        let center = NotificationCenter.default
        let changes: [(Notification.Name, Bool)] = [(NSWindow.didBecomeKeyNotification, true),
                                                    (NSWindow.didResignKeyNotification, false),
                                                    (NSWindow.willCloseNotification, false)]
        for (name, isKey) in changes {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let window = note.object as? NSWindow
                MainActor.assumeIsolated {
                    guard window?.identifier?.rawValue == AppDelegate.mainWindowID else { return }
                    self?.model.mainWindowKeyChanged(isKey)
                }
            })
        }
        model.mainWindowKeyChanged(mainWindow?.isKeyWindow == true)
    }

    private func finishLaunching() {
        trackMainWindowKey()
        let controller = StatusItemController(model: model, settings: model.quickAccess,
                                              onPanelChange: { [weak self] isOpened in
                                                  if isOpened {
                                                      self?.autoUnlock?.panelOpened()
                                                  } else {
                                                      self?.autoUnlock?.presenceChanged()
                                                  }
                                              },
                                              showMainWindow: { [weak self] in self?.showMainWindow() })
        controller.install()
        statusItem = controller
        model.quickAccess.activate { [weak controller] in controller?.toggleFromShortcut() }
    }

    private var mainWindow: NSWindow? {
        NSApp.windows.first { $0.identifier?.rawValue == AppDelegate.mainWindowID }
    }

    var isMainWindowVisible: Bool { mainWindow?.isVisible == true }

    private var ownerPresence: OwnerPresence {
        OwnerPresence(isAppActive: NSApp?.isActive == true,
                      isAppHidden: NSApp?.isHidden == true,
                      isScreenLocked: presenceMonitor?.isScreenLocked == true,
                      isSessionActive: presenceMonitor?.isSessionActive != false,
                      isAsleep: presenceMonitor?.isAsleep == true,
                      isMainWindowVisible: mainWindow.map { $0.isVisible && !$0.isMiniaturized } == true,
                      isPanelShown: statusItem?.isShown == true)
    }

    func showMainWindow() {
        if let window = mainWindow {
            window.makeKeyAndOrderFront(nil)
        } else {
            openWindow?(id: AppDelegate.mainWindowID)
        }
        NSApp.activate()
    }

    func openLinks(_ urls: [URL]) {
        guard model.receiveLinks(urls) else { return }
        showMainWindow()
    }
}

@MainActor
final class LinkEventHandler: NSObject {
    var receive: (@MainActor ([URL]) -> Void)?

    func install() {
        NSAppleEventManager.shared().setEventHandler(self, andSelector: #selector(handle(_:reply:)),
                                                     forEventClass: AEEventClass(kInternetEventClass),
                                                     andEventID: AEEventID(kAEGetURL))
    }

    @objc func handle(_ event: NSAppleEventDescriptor, reply: NSAppleEventDescriptor) {
        guard let text = event.paramDescriptor(forKeyword: keyDirectObject)?.stringValue,
              let url = URL(string: text) else { return }
        receive?([url])
    }
}

struct MainWindowBridge: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
            .onAppear { AppSession.shared?.openWindow = openWindow }
    }
}
