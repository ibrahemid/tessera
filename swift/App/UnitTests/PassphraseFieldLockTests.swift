import AppKit
import SwiftUI
import XCTest
@testable import Tessera

@MainActor
final class PassphraseFieldLockTests: XCTestCase {
    private let size = CGSize(width: 300, height: 80)

    private func field(_ model: AppModel, revealed: Bool) -> some View {
        let field = PassphraseField("Vault passphrase", text: .constant("correct-horse-battery"))
        return (revealed ? field.showingText() : field)
            .padding(12)
            .frame(width: size.width, height: size.height)
            .environmentObject(model)
            .environment(\.colorScheme, .light)
    }

    private func host<V: View>(_ view: V) -> (NSWindow, NSHostingView<V>) {
        let host = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = host
        host.frame = NSRect(origin: .zero, size: size)
        return (window, host)
    }

    private func pixels(_ view: NSView, name: String) throws -> Data {
        RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        view.layoutSubtreeIfNeeded()
        let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        let attachment = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
        attachment.name = name
        add(attachment)
        return Data(bytes: try XCTUnwrap(rep.bitmapData), count: rep.bytesPerRow * rep.pixelsHigh)
    }

    func testARevealedPassphraseIsHiddenAgainWhenTheVaultLocks() async throws {
        let model = try await makeModelRig().openedModel()
        let (hiddenWindow, hiddenHost) = host(field(model, revealed: false))
        defer { hiddenWindow.close() }
        let hidden = try pixels(hiddenHost, name: "hidden")

        let (window, revealedHost) = host(field(model, revealed: true))
        defer { window.close() }
        let revealed = try pixels(revealedHost, name: "revealed")
        XCTAssertNotEqual(revealed, hidden)

        model.lock()
        XCTAssertTrue(model.isLocked)
        let afterLock = try pixels(revealedHost, name: "after-lock")
        XCTAssertEqual(afterLock, hidden)
    }
}
