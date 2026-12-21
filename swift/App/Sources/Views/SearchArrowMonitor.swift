import AppKit
import SwiftUI

struct SearchArrow: Equatable, Sendable {
    let key: KeyEquivalent
    let modifiers: EventModifiers
    let windowNumber: Int

    init?(_ event: NSEvent) {
        guard event.type == .keyDown,
              let scalar = event.charactersIgnoringModifiers?.unicodeScalars.first else { return nil }
        switch Int(scalar.value) {
        case NSUpArrowFunctionKey: key = .upArrow
        case NSDownArrowFunctionKey: key = .downArrow
        default: return nil
        }
        let flags = event.modifierFlags
        var modifiers: EventModifiers = []
        if flags.contains(.shift) { modifiers.insert(.shift) }
        if flags.contains(.control) { modifiers.insert(.control) }
        if flags.contains(.option) { modifiers.insert(.option) }
        if flags.contains(.command) { modifiers.insert(.command) }
        self.modifiers = modifiers
        windowNumber = event.windowNumber
    }
}

// Search arrows are taken before window dispatch: on some systems the field editor gets them ahead of any key handler.
struct SearchArrowMonitor: NSViewRepresentable {
    let take: @MainActor (SearchArrow) -> Bool

    func makeNSView(context: Context) -> MonitorView { MonitorView() }

    func updateNSView(_ nsView: MonitorView, context: Context) { nsView.take = take }

    static func dismantleNSView(_ nsView: MonitorView, coordinator: ()) { nsView.take = nil }

    final class MonitorView: NSView {
        var take: (@MainActor (SearchArrow) -> Bool)?
        private var monitor: LocalKeyMonitor?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil { monitor = nil }
            guard window != nil, monitor == nil else { return }
            monitor = LocalKeyMonitor { [weak self] event in
                guard let arrow = SearchArrow(event) else { return false }
                return MainActor.assumeIsolated { self?.consumes(arrow) ?? false }
            }
        }

        private func consumes(_ arrow: SearchArrow) -> Bool {
            guard let window, window.windowNumber == arrow.windowNumber, let take,
                  let editor = window.firstResponder as? NSTextView, !editor.hasMarkedText()
            else { return false }
            return take(arrow)
        }
    }
}

private final class LocalKeyMonitor {
    private let token: Any?

    init(consumes: @escaping @Sendable (NSEvent) -> Bool) {
        token = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in consumes(event) ? nil : event }
    }

    deinit {
        if let token { NSEvent.removeMonitor(token) }
    }
}
