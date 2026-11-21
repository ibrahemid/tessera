import XCTest
import TesseraCore
@testable import Tessera

final class RowSpeechTests: XCTestCase {
    func testEachTypeMapsToWhatTheRowShows() {
        XCTAssertEqual(RowCode(VaultFixture.account("t", type: .totp)), .timeBased)
        XCTAssertEqual(RowCode(VaultFixture.account("s", type: .steam)), .timeBased)
        XCTAssertEqual(RowCode(VaultFixture.account("h", type: .hotp, period: 0)), .counter)
        XCTAssertEqual(RowCode(VaultFixture.account("u", type: .unrecognized("push"))), .unavailable)
        XCTAssertEqual(RowCode(VaultFixture.account("e", type: .unrecognized(""))), .unavailable)
        XCTAssertTrue(RowCode.timeBased.hasCode)
        XCTAssertTrue(RowCode.counter.hasCode)
        XCTAssertFalse(RowCode.unavailable.hasCode)
    }

    func testATimeBasedCodeIsSpelledWithItsSecondsAndNextCode() {
        let speech = RowSpeech(kind: .timeBased, code: "123456", remaining: 12)
        XCTAssertEqual(speech.value, "1 2 3 4 5 6, 12 seconds left")
        var withNext = speech
        withNext.next = "654321"
        XCTAssertEqual(withNext.value, "1 2 3 4 5 6, 12 seconds left, next code 6 5 4 3 2 1")
        withNext.next = ""
        XCTAssertEqual(withNext.value, "1 2 3 4 5 6, 12 seconds left")
        XCTAssertEqual(speech.hint, "Copies the code")
    }

    func testACounterCodeNamesItsCounter() {
        let speech = RowSpeech(kind: .counter, code: "123456", counter: 7)
        XCTAssertEqual(speech.value, "1 2 3 4 5 6, counter 7")
        XCTAssertEqual(speech.hint, "Advances the counter and copies the new code")
    }

    func testAHiddenCodeIsNotRead() {
        for kind in [RowCode.timeBased, .counter] {
            let speech = RowSpeech(kind: kind, code: "123456", counter: 7, remaining: 12, next: "654321", masked: true)
            XCTAssertEqual(speech.value, "Code hidden")
        }
    }

    func testAnUnknownTypeSaysWhyThereIsNoCodeAndOffersNoCopy() {
        let speech = RowSpeech(kind: .unavailable, code: "------", remaining: 12, next: "------", masked: true)
        XCTAssertEqual(speech.value, "Unknown code type, update Tessera to see its codes")
        XCTAssertEqual(speech.hint, "")
        XCTAssertEqual(RowSpeech.unavailable, "Unknown code type")
        XCTAssertEqual(RowSpeech.unavailableHelp, "Update Tessera to see its codes.")
    }

    func testTheNotesFirstLineFollowsTheCode() {
        let speech = RowSpeech(kind: .timeBased, code: "123456", remaining: 12,
                               note: "codes in the safe\nsecond line")
        XCTAssertEqual(speech.value, "1 2 3 4 5 6, 12 seconds left, note: codes in the safe")
        let hidden = RowSpeech(kind: .counter, masked: true, note: "pin 4")
        XCTAssertEqual(hidden.value, "Code hidden, note: pin 4")
        let unknown = RowSpeech(kind: .unavailable, note: "from work")
        XCTAssertEqual(unknown.value, "Unknown code type, update Tessera to see its codes, note: from work")
    }

    func testTheSpokenNameCarriesTheAliasAfterTheName() {
        let github = VaultFixture.account("g", issuer: "GitHub", account: "me@example.com", handle: "gh",
                                          tags: ["dev", "ops"], pinned: true)
        XCTAssertEqual(RowSpeech.label(for: github), "GitHub, me@example.com, alias gh, pinned, tags dev, ops")
        let plain = VaultFixture.account("p", issuer: "GitHub", handle: "gh")
        XCTAssertEqual(RowSpeech.label(for: plain), "GitHub, alias gh")
        XCTAssertEqual(RowSpeech.label(for: VaultFixture.account("n", issuer: "GitHub")), "GitHub")
    }

    func testTheNoteLineSkipsBlankLinesAndIsCleaned() {
        XCTAssertNil(RowSpeech.noteLine(""))
        XCTAssertNil(RowSpeech.noteLine(" \n\t\r\n\u{202E}"))
        XCTAssertEqual(RowSpeech.noteLine("\n \nfirst\nsecond"), "first")
        XCTAssertEqual(RowSpeech.noteLine("first\r\nsecond"), "first")
        XCTAssertEqual(RowSpeech.noteLine("  a\u{202E}b\tc\u{0}  \nsecond"), "abc")
        XCTAssertEqual(RowSpeech.noteLine("one\u{2028}two"), "one")
    }
}
