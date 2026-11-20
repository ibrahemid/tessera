import AppKit
import SwiftUI
import XCTest
@testable import Tessera

@MainActor
private final class SelectionProbe {
    var ids: [String] = []
}

private struct SelectionSpy: View {
    let probe: SelectionProbe
    @FocusedValue(\.vaultMenu) private var menu

    var body: some View {
        Color.clear
            .allowsHitTesting(false)
            .onChange(of: menu?.selected.map(\.id) ?? [], initial: true) { _, ids in probe.ids = ids }
    }
}

@MainActor
final class VaultKeyboardTests: XCTestCase {
    @MainActor private struct Harness {
        let window: KeyRecordingWindow
        let probe: SelectionProbe
        let suite: String

        var searchText: String? { (window.firstResponder as? NSTextView)?.string }
        var selected: Set<String> { Set(probe.ids) }
        var arrowsDispatched: Int { window.arrowsDispatched }

        func close() {
            window.close()
            UserDefaults().removePersistentDomain(forName: suite)
        }
    }

    private func makeHarness() async throws -> Harness {
        let suite = "tessera.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let probe = SelectionProbe()
        let window = KeyRecordingWindow(contentRect: NSRect(x: 0, y: 0, width: 920, height: 620),
                                        styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: VaultView()
            .overlay(SelectionSpy(probe: probe))
            .environmentObject(AppModel(demo: .populated))
            .defaultAppStorage(defaults))
        window.orderFrontRegardless()
        window.makeKey()
        let harness = Harness(window: window, probe: probe, suite: suite)
        await HostedKeys.waitUntilSteady("search field focus") { harness.window.firstResponder is NSTextView }
        return harness
    }

    private func outlines(in view: NSView) -> [NSOutlineView] {
        var found: [NSOutlineView] = []
        if let outline = view as? NSOutlineView { found.append(outline) }
        for sub in view.subviews { found += outlines(in: sub) }
        return found
    }

    private func outline(in view: NSView) -> NSOutlineView? {
        outlines(in: view).first
    }

    private func state(_ h: Harness) -> () -> String {
        {
            "; selected \(h.selected.sorted()), first responder \(String(describing: h.window.firstResponder)), "
                + "key window \(h.window.isKeyWindow), arrows dispatched \(h.arrowsDispatched) "
                + "on \(ProcessInfo.processInfo.operatingSystemVersionString)"
        }
    }

    func testSearchArrowReadsUpAndDownWithTheirModifiers() throws {
        let down = try XCTUnwrap(HostedKeys.event(.keyDown, HostedKeys.down, keyCode: 125,
                                                  modifiers: [.numericPad, .function, .shift], windowNumber: 7))
        XCTAssertEqual(SearchArrow(down)?.key, .downArrow)
        XCTAssertEqual(SearchArrow(down)?.modifiers, .shift)
        XCTAssertEqual(SearchArrow(down)?.windowNumber, 7)

        let up = try XCTUnwrap(HostedKeys.event(.keyDown, HostedKeys.up, keyCode: 126,
                                                modifiers: [.numericPad, .function, .command, .option, .control],
                                                windowNumber: 7))
        XCTAssertEqual(SearchArrow(up)?.key, .upArrow)
        XCTAssertEqual(SearchArrow(up)?.modifiers, [.command, .option, .control])
    }

    func testSearchArrowIgnoresOtherKeysAndKeyUp() throws {
        let others: [(String, UInt16)] = [(HostedKeys.left, 123), (HostedKeys.right, 124), ("a", 0), ("\u{7F}", 51),
                                          ("\u{1B}", 53), ("\r", 36)]
        for (characters, keyCode) in others {
            let event = try XCTUnwrap(HostedKeys.event(.keyDown, characters, keyCode: keyCode, windowNumber: 7))
            XCTAssertNil(SearchArrow(event), "keyCode \(keyCode)")
        }
        let release = try XCTUnwrap(HostedKeys.event(.keyUp, HostedKeys.down, keyCode: 125,
                                                     modifiers: [.numericPad, .function], windowNumber: 7))
        XCTAssertNil(SearchArrow(release))
    }

    func testArrowKeysMoveTheSelectionWhileSearchHasFocus() async throws {
        let h = try await makeHarness()
        defer { h.close() }

        HostedKeys.arrow(down: true, in: h.window)
        await HostedKeys.waitUntil("first row selected", observed: state(h)) { h.selected == ["1"] }
        HostedKeys.arrow(down: true, in: h.window)
        await HostedKeys.waitUntil("second row selected", observed: state(h)) { h.selected == ["2"] }
        HostedKeys.arrow(down: false, in: h.window)
        await HostedKeys.waitUntil("selection moved back up", observed: state(h)) { h.selected == ["1"] }
        HostedKeys.arrow(down: true, shift: true, in: h.window)
        await HostedKeys.waitUntil("selection extended", observed: state(h)) { h.selected == ["1", "2"] }
        XCTAssertTrue(h.window.firstResponder is NSTextView, "arrows took focus out of search")

        HostedKeys.press("\u{1B}", keyCode: 53, in: h.window)
        await HostedKeys.waitUntil("Escape cleared the selection") { h.selected.isEmpty }
    }

    func testEachArrowPressInSearchMovesTheSelectionOnce() async throws {
        let h = try await makeHarness()
        defer { h.close() }

        HostedKeys.arrow(down: true, in: h.window)
        await HostedKeys.waitUntilSteady("first row selected", observed: state(h)) { h.selected == ["1"] }
        HostedKeys.arrow(down: true, in: h.window)
        await HostedKeys.waitUntilSteady("second row selected", observed: state(h)) { h.selected == ["2"] }
        HostedKeys.arrow(down: false, in: h.window)
        await HostedKeys.waitUntilSteady("first row selected again", observed: state(h)) { h.selected == ["1"] }
        HostedKeys.arrow(down: true, shift: true, in: h.window)
        await HostedKeys.waitUntilSteady("selection extended by one row", observed: state(h)) { h.selected == ["1", "2"] }
        HostedKeys.arrow(down: true, shift: true, in: h.window)
        await HostedKeys.waitUntilSteady("selection extended by one more row", observed: state(h)) {
            h.selected.count == 3 && h.selected.isSuperset(of: ["1", "2"])
        }
        HostedKeys.arrow(down: false, shift: true, in: h.window)
        await HostedKeys.waitUntilSteady("selection shrunk by one row", observed: state(h)) { h.selected == ["1", "2"] }

        XCTAssertEqual(h.arrowsDispatched, 0, "search arrows also reached the window's own key dispatch")
        XCTAssertEqual(h.searchText, "", "search arrows edited the search text")
    }

    func testTextEditingKeysStayWithTheSearchField() async throws {
        let h = try await makeHarness()
        defer { h.close() }

        HostedKeys.press("a", keyCode: 0, in: h.window)
        HostedKeys.press("b", keyCode: 11, in: h.window)
        HostedKeys.press(HostedKeys.left, keyCode: 123, modifiers: [.numericPad, .function], in: h.window)
        HostedKeys.press("x", keyCode: 7, in: h.window)
        await HostedKeys.waitUntil("left arrow moved the caret", observed: { "; search \(h.searchText ?? "nil")" }) {
            h.searchText == "axb"
        }
        HostedKeys.press(HostedKeys.right, keyCode: 124, modifiers: [.numericPad, .function], in: h.window)
        HostedKeys.press("\u{7F}", keyCode: 51, in: h.window)
        await HostedKeys.waitUntil("right arrow and delete edited the text", observed: { "; search \(h.searchText ?? "nil")" }) {
            h.searchText == "ax"
        }
        HostedKeys.press(HostedKeys.up, keyCode: 126, modifiers: [.numericPad, .function, .command], in: h.window)
        HostedKeys.press("y", keyCode: 16, in: h.window)
        await HostedKeys.waitUntil("command up moved the caret to the start", observed: { "; search \(h.searchText ?? "nil")" }) {
            h.searchText == "yax"
        }
        XCTAssertEqual(h.arrowsDispatched, 1, "command up did not reach the search field")
    }

    func testArrowKeysStayWithTheSearchFieldWhileTextIsBeingComposed() async throws {
        let h = try await makeHarness()
        defer { h.close() }
        HostedKeys.arrow(down: true, in: h.window)
        await HostedKeys.waitUntilSteady("first row selected", observed: state(h)) { h.selected == ["1"] }

        let editor = try XCTUnwrap(h.window.firstResponder as? NSTextView)
        editor.setMarkedText("i", selectedRange: NSRange(location: 1, length: 0),
                             replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertTrue(editor.hasMarkedText())
        await HostedKeys.waitUntilSteady("first row still selected while composing", observed: state(h)) { h.selected == ["1"] }

        HostedKeys.arrow(down: true, in: h.window)
        await HostedKeys.waitUntilSteady("composition kept the arrow", observed: state(h)) { h.selected == ["1"] }
        XCTAssertEqual(h.arrowsDispatched, 1, "the arrow never reached the search field")
    }

    func testArrowKeysMoveTheSidebarOneRowWhenItHasFocus() async throws {
        let h = try await makeHarness()
        defer { h.close() }
        let content = try XCTUnwrap(h.window.contentView)
        let sidebar = try XCTUnwrap(outlines(in: content).min { $0.frame.width < $1.frame.width }, "sidebar list missing")
        XCTAssertTrue(h.window.makeFirstResponder(sidebar))
        await HostedKeys.waitUntilSteady("sidebar focus") { h.window.firstResponder === sidebar }
        let start = sidebar.selectedRow
        let observed = { "; sidebar row \(sidebar.selectedRow) of \(sidebar.numberOfRows) from \(start)" + self.state(h)() }

        HostedKeys.arrow(down: true, in: h.window)
        await HostedKeys.waitUntilSteady("sidebar moved down one row", observed: observed) { sidebar.selectedRow == start + 1 }
        HostedKeys.arrow(down: false, shift: true, in: h.window)
        await HostedKeys.waitUntilSteady("sidebar moved back up one row", observed: observed) { sidebar.selectedRow == start }
        XCTAssertEqual(h.selected, [], "sidebar arrows moved the account selection")
        XCTAssertEqual(h.arrowsDispatched, 2, "sidebar arrows did not reach the window")
    }

    func testTypingOutsideSearchFiltersAndEscapeClearsSearchThenSelection() async throws {
        let h = try await makeHarness()
        defer { h.close() }
        let sidebar = try XCTUnwrap(h.window.contentView.flatMap(outline(in:)), "sidebar list missing")
        XCTAssertTrue(h.window.makeFirstResponder(sidebar))
        try await Task.sleep(for: .milliseconds(300))

        HostedKeys.press("c", keyCode: 8, in: h.window)
        HostedKeys.press("l", keyCode: 37, in: h.window)
        await HostedKeys.waitUntil("typed text reached search") { h.searchText == "cl" }
        await HostedKeys.waitUntil("first match selected") { h.selected == ["2"] }

        HostedKeys.press("\u{1B}", keyCode: 53, in: h.window)
        await HostedKeys.waitUntil("Escape cleared the search") { h.searchText == "" }
        XCTAssertEqual(h.selected, ["2"], "first Escape cleared the selection")

        HostedKeys.press("\u{1B}", keyCode: 53, in: h.window)
        await HostedKeys.waitUntil("second Escape cleared the selection") { h.selected.isEmpty }
    }
}
