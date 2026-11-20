import AppKit
import LocalAuthentication
import SwiftUI
import XCTest
import TesseraCore
@testable import Tessera

@MainActor
private enum HostedViews {
    static func all<T: NSView>(_ type: T.Type, in view: NSView) -> [T] {
        ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap { all(type, in: $0) }
    }

    static func textFields(in view: NSView) -> [NSTextField] {
        all(NSTextField.self, in: view).filter { !($0.superview is NSTextField) }
    }

    static func topGap(of fields: [NSTextField], in content: NSView) -> CGFloat? {
        fields.map { field in
            let rect = content.convert(field.bounds, from: field)
            return content.isFlipped ? rect.minY - content.bounds.minY : content.bounds.maxY - rect.maxY
        }.min()
    }
}

@MainActor
private final class MenuProbe {
    var menu: VaultMenuContext?
    var selected: [String] { menu?.selected.map(\.id) ?? [] }
}

private struct MenuSpy: View {
    let probe: MenuProbe
    @FocusedValue(\.vaultMenu) private var menu

    var body: some View {
        let _ = (probe.menu = menu)
        Color.clear.allowsHitTesting(false)
    }
}

@MainActor
final class VaultIntegrationHostedTests: XCTestCase {
    @MainActor
    private struct Hosted {
        let window: KeyRecordingWindow
        let probe: MenuProbe
        let suite: String

        func close() {
            window.close()
            UserDefaults().removePersistentDomain(forName: suite)
        }
    }

    private func host(_ model: AppModel, focusesSearch: Bool = true) async throws -> Hosted {
        let suite = "tessera.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let probe = MenuProbe()
        let window = KeyRecordingWindow(contentRect: NSRect(x: 0, y: 0, width: 920, height: 620),
                                        styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: VaultView()
            .overlay(MenuSpy(probe: probe))
            .environmentObject(model)
            .defaultAppStorage(defaults))
        window.orderFrontRegardless()
        window.makeKey()
        if focusesSearch {
            await HostedKeys.waitUntilSteady("search field focus") { window.firstResponder is NSTextView }
        }
        await HostedKeys.waitUntil("the menu context") { probe.menu != nil }
        return Hosted(window: window, probe: probe, suite: suite)
    }

    private func assertHolds(_ what: String, for duration: Duration = .milliseconds(800),
                             _ condition: () -> Bool) async {
        let clock = ContinuousClock()
        let end = clock.now + duration
        while clock.now < end {
            guard condition() else { return XCTFail("\(what) stopped holding") }
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    private func openedModel(_ accounts: [Account]) async throws -> AppModel {
        try await openedRig(accounts).model
    }

    private func openedRig(_ accounts: [Account]) async throws -> (rig: ModelRig, model: AppModel) {
        let rig = try makeModelRig()
        let model = try await rig.openedModel()
        model.vaultAccounts = accounts
        return (rig, model)
    }

    private func asked(_ rig: ModelRig, since count: Int) -> [String] {
        Array(rig.authenticator.reasons.dropFirst(count))
    }

    private func outlines(in view: NSView) -> [NSOutlineView] {
        HostedViews.all(NSOutlineView.self, in: view)
    }

    private func accountListTop(in view: NSView) -> CGFloat? {
        guard let list = outlines(in: view).max(by: { $0.frame.width < $1.frame.width }),
              let scroll = list.enclosingScrollView else { return nil }
        return scroll.convert(scroll.bounds, to: nil).maxY
    }

    private func click(row: Int, of list: NSOutlineView, in window: NSWindow) {
        let rect = list.rect(ofRow: row)
        let point = list.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
        let events = [NSEvent.EventType.leftMouseDown, .leftMouseUp].compactMap { type in
            NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                               timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                               context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)
        }
        guard events.count == 2 else { return XCTFail("could not build mouse events for row \(row)") }
        // A row's mouse-down tracking loop waits for a queued mouse-up before it returns.
        NSApp.postEvent(events[1], atStart: false)
        NSApp.sendEvent(events[0])
    }

    private func clickFirstAccount(_ h: Hosted) async throws {
        let content = try XCTUnwrap(h.window.contentView)
        let list = try XCTUnwrap(outlines(in: content).max { $0.frame.width < $1.frame.width }, "account list missing")
        let clock = ContinuousClock()
        for row in 0..<list.numberOfRows {
            click(row: row, of: list, in: h.window)
            let deadline = clock.now + .milliseconds(600)
            while h.probe.selected.isEmpty && clock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
            if !h.probe.selected.isEmpty { return }
        }
        XCTFail("no row click selected an account; \(list.numberOfRows) rows")
    }

    func testClickingOrReturnOnAnAccountWithoutACodeCopiesNothing() async throws {
        let model = try await openedModel([UnknownTypeFixture.unknown])
        let h = try await host(model)
        defer { h.close() }

        try await clickFirstAccount(h)
        XCTAssertEqual(h.probe.selected, ["u"])
        await assertHolds("no notice after a click") { model.notice == nil }

        HostedKeys.press("\u{1B}", keyCode: 53, in: h.window)
        await HostedKeys.waitUntil("Escape cleared the selection") { h.probe.selected.isEmpty }
        HostedKeys.arrow(down: true, in: h.window)
        await HostedKeys.waitUntil("the account selected") { h.probe.selected == ["u"] }
        HostedKeys.press("\r", keyCode: 36, in: h.window)
        await assertHolds("no notice after Return") { model.notice == nil }
    }

    func testAnAccountWithoutACodeAddsTheStandingLineAboveTheList() async throws {
        let model = try await openedModel([UnknownTypeFixture.github])
        let h = try await host(model)
        defer { h.close() }
        let content = try XCTUnwrap(h.window.contentView)
        await HostedKeys.waitUntil("the account list") { self.accountListTop(in: content) != nil }
        let before = try XCTUnwrap(accountListTop(in: content))

        model.vaultAccounts.append(UnknownTypeFixture.unknown)
        let height = h.window.frame.height
        await HostedKeys.waitUntil("the list to move down for the line",
                                   observed: { "; top \(String(describing: self.accountListTop(in: content))) was \(before)" }) {
            (self.accountListTop(in: content) ?? before) < before - 12
        }
        XCTAssertEqual(h.window.frame.height, height, "the line changed the window's height")

        model.vaultAccounts.removeAll { $0.id == UnknownTypeFixture.unknown.id }
        await HostedKeys.waitUntil("the line to go") { self.accountListTop(in: content) == before }
    }

    func testAddingWhileBlockedOpensNothingAndSaysWhy() async throws {
        let model = try await openedModel([UnknownTypeFixture.github, UnknownTypeFixture.unknown])
        let h = try await host(model)
        defer { h.close() }

        for action in [VaultAction.add, .importFiles] {
            model.clearNotice()
            h.probe.menu?.perform(action)
            await HostedKeys.waitUntil("the refusal for \(action)") {
                model.notice == .failure(UserMessage.unknownTypeBlocksChanges)
            }
            await assertHolds("no sheet for \(action)") { h.window.attachedSheet == nil }
        }
    }

    func testExportAccountsOpensItsSheetAndALockClosesIt() async throws {
        try await assertSheet(for: .exportAccounts)
    }

    func testMergeOpensItsSheetAndALockClosesIt() async throws {
        try await assertSheet(for: .mergeVault)
    }

    private func assertSheet(for action: VaultAction) async throws {
        let model = try await openedModel([UnknownTypeFixture.github, VaultFixture.account("b", issuer: "Bravo")])
        let h = try await host(model)
        defer { h.close() }
        XCTAssertEqual(h.probe.menu?.hasAccounts, true)

        h.probe.menu?.perform(action)
        await HostedKeys.waitUntil("the \(action) sheet") { h.window.attachedSheet != nil }
        await HostedKeys.waitUntil("menus off while the sheet is open") { h.probe.menu == nil }

        model.lock()
        await HostedKeys.waitUntil("the lock to close the sheet") { h.window.attachedSheet == nil }
    }

    func testExportNeedsAnAccount() async throws {
        let model = try await openedModel([])
        let h = try await host(model, focusesSearch: false)
        defer { h.close() }
        XCTAssertEqual(h.probe.menu?.hasAccounts, false)
    }

    func testTheMenuPathReachesNoSecretWhenTheOwnerCheckFails() async throws {
        let (rig, model) = try await openedRig([UnknownTypeFixture.github, VaultFixture.account("b", issuer: "Bravo")])
        rig.authenticator.fail(with: .authenticationFailed)
        let h = try await host(model)
        defer { h.close() }
        let pasteboard = NSPasteboard.general.changeCount
        let before = rig.authenticator.reasons.count

        h.probe.menu?.perform(.exportAccounts)
        await HostedKeys.waitUntil("the export sheet") { h.window.attachedSheet != nil }
        let sheet = try XCTUnwrap(h.window.attachedSheet)
        await assertHolds("no owner check while the sheet opens") { self.asked(rig, since: before).isEmpty }

        sheet.makeKey()
        HostedKeys.press("\r", keyCode: 36, in: sheet)
        await HostedKeys.waitUntil("the owner check for the export",
                                   observed: { "; asked \(self.asked(rig, since: before))" }) {
            self.asked(rig, since: before) == [SecretRelease.exportAccounts.reason]
        }
        await assertHolds("the sheet stays without a save panel") {
            h.window.attachedSheet === sheet && sheet.attachedSheet == nil && NSApp.modalWindow == nil
        }
        XCTAssertEqual(NSPasteboard.general.changeCount, pasteboard)
    }

    func testSetupSecretsOfAnAccountWithoutACodeStillAskTheOwner() async throws {
        let (rig, model) = try await openedRig([UnknownTypeFixture.unknown])
        rig.authenticator.fail(with: .authenticationFailed)
        let h = try await host(model)
        defer { h.close() }
        try await clickFirstAccount(h)
        let pasteboard = NSPasteboard.general.changeCount

        for (action, release) in [(VaultAction.copySetupKey, SecretRelease.copySetupKey), (.copySetupLink, .copySetupLink)] {
            let before = rig.authenticator.reasons.count
            h.probe.menu?.perform(action)
            await HostedKeys.waitUntil("the owner check for \(action)") { self.asked(rig, since: before) == [release.reason] }
        }
        XCTAssertEqual(NSPasteboard.general.changeCount, pasteboard)

        let before = rig.authenticator.reasons.count
        h.probe.menu?.perform(.showQR)
        await HostedKeys.waitUntil("the QR sheet") { h.window.attachedSheet != nil }
        await HostedKeys.waitUntil("the owner check for the QR code") {
            self.asked(rig, since: before) == [SecretRelease.setupKey.reason]
        }
        XCTAssertEqual(NSPasteboard.general.changeCount, pasteboard)
    }
}

private struct EditSheetHost: View {
    let account: Account
    let model: AppModel
    @State private var shown = true

    var body: some View {
        Color.clear.frame(width: 480, height: 720)
            .sheet(isPresented: $shown) { EditAccountView(account: account).environmentObject(model) }
    }
}

@MainActor
final class EditAccountBlockedHostedTests: XCTestCase {
    private func presentEdit(_ account: Account, vault: [Account]) async throws -> (window: NSWindow, sheet: NSWindow) {
        let model = try await makeModelRig().openedModel()
        model.vaultAccounts = vault
        let window = KeyRecordingWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 720),
                                        styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: EditSheetHost(account: account, model: model))
        window.orderFrontRegardless()
        window.makeKey()
        await HostedKeys.waitUntil("the edit sheet") { window.attachedSheet != nil }
        let sheet = try XCTUnwrap(window.attachedSheet)
        sheet.makeKey()
        let content = try XCTUnwrap(sheet.contentView)
        await HostedKeys.waitUntil("the sheet's fields") { HostedViews.textFields(in: content).count >= 4 }
        return (window, sheet)
    }

    func testABlockedEditSheetHasNoEditableFieldsAndReturnCloses() async throws {
        let blocked = try await presentEdit(UnknownTypeFixture.github,
                                            vault: [UnknownTypeFixture.github, UnknownTypeFixture.unknown])
        defer { blocked.window.close() }
        let fields = HostedViews.textFields(in: try XCTUnwrap(blocked.sheet.contentView))
        XCTAssertEqual(fields.filter(\.isEnabled).count, 0, "\(fields.map(\.stringValue))")
        XCTAssertFalse(blocked.sheet.firstResponder is NSTextView, "\(String(describing: blocked.sheet.firstResponder))")

        HostedKeys.press("\r", keyCode: 36, in: blocked.sheet)
        await HostedKeys.waitUntil("Done to close the sheet") { blocked.window.attachedSheet == nil }
    }

    func testABlockedEditSheetShowsTheReasonAboveTheFields() async throws {
        let open = try await presentEdit(UnknownTypeFixture.github, vault: [UnknownTypeFixture.github])
        defer { open.window.close() }
        let openContent = try XCTUnwrap(open.sheet.contentView)
        let openFields = HostedViews.textFields(in: openContent)
        XCTAssertEqual(openFields.filter(\.isEnabled).count, openFields.count)
        let openGap = try XCTUnwrap(HostedViews.topGap(of: openFields, in: openContent))

        let blocked = try await presentEdit(UnknownTypeFixture.github,
                                            vault: [UnknownTypeFixture.github, UnknownTypeFixture.unknown])
        defer { blocked.window.close() }
        let blockedContent = try XCTUnwrap(blocked.sheet.contentView)
        let blockedGap = try XCTUnwrap(HostedViews.topGap(of: HostedViews.textFields(in: blockedContent),
                                                          in: blockedContent))
        XCTAssertGreaterThan(blockedGap - openGap, 12, "gap blocked \(blockedGap), open \(openGap)")
    }
}
