import AppKit
import XCTest

final class KeyRecordingWindow: NSWindow {
    private(set) var keyDowns: [UInt16] = []

    var arrowsDispatched: Int { keyDowns.filter(HostedKeys.arrowKeyCodes.contains).count }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown { keyDowns.append(event.keyCode) }
        super.sendEvent(event)
    }
}

@MainActor
enum HostedKeys {
    static let down = String(UnicodeScalar(UInt16(NSDownArrowFunctionKey))!)
    static let up = String(UnicodeScalar(UInt16(NSUpArrowFunctionKey))!)
    static let left = String(UnicodeScalar(UInt16(NSLeftArrowFunctionKey))!)
    static let right = String(UnicodeScalar(UInt16(NSRightArrowFunctionKey))!)
    static let arrowKeyCodes: Set<UInt16> = [125, 126]

    static func event(_ type: NSEvent.EventType, _ characters: String, keyCode: UInt16,
                      modifiers: NSEvent.ModifierFlags = [], windowNumber: Int) -> NSEvent? {
        NSEvent.keyEvent(with: type, location: .zero, modifierFlags: modifiers,
                         timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: windowNumber, context: nil,
                         characters: characters, charactersIgnoringModifiers: characters,
                         isARepeat: false, keyCode: keyCode)
    }

    static func press(_ characters: String, keyCode: UInt16, modifiers: NSEvent.ModifierFlags = [],
                      in window: NSWindow) {
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            guard let event = event(type, characters, keyCode: keyCode, modifiers: modifiers,
                                    windowNumber: window.windowNumber)
            else { return XCTFail("could not build a key event for keyCode \(keyCode)") }
            NSApp.sendEvent(event)
        }
    }

    static func arrow(down isDown: Bool, shift: Bool = false, in window: NSWindow) {
        var flags: NSEvent.ModifierFlags = [.numericPad, .function]
        if shift { flags.insert(.shift) }
        press(isDown ? down : up, keyCode: isDown ? 125 : 126, modifiers: flags, in: window)
    }

    static func waitUntil(_ what: String, timeout: Duration = .seconds(20), observed: () -> String = { "" },
                          _ condition: () -> Bool) async {
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        while !condition() {
            guard clock.now < deadline else { return XCTFail("timed out waiting for \(what)\(observed())") }
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    static func waitUntilSteady(_ what: String, holding hold: Duration = .milliseconds(400),
                                timeout: Duration = .seconds(20), observed: () -> String = { "" },
                                _ condition: () -> Bool) async {
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        var heldSince: ContinuousClock.Instant?
        while true {
            let now = clock.now
            if condition() {
                if let since = heldSince, now - since >= hold { return }
                if heldSince == nil { heldSince = now }
            } else {
                heldSince = nil
            }
            guard now < deadline else { return XCTFail("timed out waiting for \(what) to hold\(observed())") }
            try? await Task.sleep(for: .milliseconds(20))
        }
    }
}
