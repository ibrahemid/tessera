import AppKit
import SwiftUI
import XCTest
@testable import Tessera

@MainActor
final class SettingsTouchIDHostedTests: XCTestCase {
    private static let passphrase = "settings-hosted-passphrase-1"

    private func views(in view: NSView) -> [NSView] { [view] + view.subviews.flatMap { views(in: $0) } }

    private func hostSecurityTab(_ model: AppModel) async throws -> (window: NSWindow, toggle: NSSwitch) {
        let window = KeyRecordingWindow(contentRect: NSRect(x: 0, y: 0, width: 460, height: 600),
                                        styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: SettingsView(tab: .security).environmentObject(model)
            .defaultAppStorage(try makeThrowawayDefaults()))
        window.orderFrontRegardless()
        window.makeKey()
        let content = try XCTUnwrap(window.contentView)
        await HostedKeys.waitUntil("the Touch ID toggle") { !self.views(in: content).compactMap { $0 as? NSSwitch }.isEmpty }
        let toggle = try XCTUnwrap(views(in: content).compactMap { $0 as? NSSwitch }.first)
        return (window, toggle)
    }

    func testTheToggleIsOffWhileTheVaultIsLocked() async throws {
        let model = try await makeModelRig().openedModel()
        model.lock()
        let hosted = try await hostSecurityTab(model)
        defer { hosted.window.close() }

        XCTAssertFalse(hosted.toggle.isEnabled)
    }

    func testTurningTouchIDOnWithoutARecoveryPassphraseOpensThePassphraseSheet() async throws {
        let model = try await makeModelRig().openedModel()
        let hosted = try await hostSecurityTab(model)
        defer { hosted.window.close() }
        XCTAssertTrue(hosted.toggle.isEnabled)
        XCTAssertNil(hosted.window.attachedSheet)

        hosted.toggle.performClick(nil)

        await HostedKeys.waitUntil("the recovery passphrase sheet") { hosted.window.attachedSheet != nil }
        XCTAssertFalse(model.requireBiometrics)
    }

    func testTurningTouchIDOnWithARecoveryPassphraseRequiresIt() async throws {
        let rig = try makeModelRig()
        let model = try await rig.openedModel()
        try await rig.saveRecovery(Self.passphrase, in: model)
        await model.settlePendingCommits()
        let hosted = try await hostSecurityTab(model)
        defer { hosted.window.close() }

        hosted.toggle.performClick(nil)

        await HostedKeys.waitUntil("Touch ID to turn on") { model.requireBiometrics }
        await HostedKeys.waitUntil("the toggle to show it") { hosted.toggle.state == .on }
        XCTAssertNil(hosted.window.attachedSheet)
    }
}
