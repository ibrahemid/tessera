import Foundation
import XCTest

@MainActor
final class SavePanelExportUITests: XCTestCase {
    private let password = "correct horse battery staple"

    func testExportThroughSavePanelIsPrivateAndAtomic() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["TESSERA_ATTENDED"] == "1")
        continueAfterFailure = false
        let root = try XCTUnwrap(ProcessInfo.processInfo.environment["TESSERA_UITEST_DIR"])
        let run = URL(fileURLWithPath: root).appendingPathComponent("tessera-uitest-\(UUID().uuidString)")
        let folder = run.appendingPathComponent("exports")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        let app = XCUIApplication()
        app.launchArguments += ["-uitest", "-ApplePersistenceIgnoreState", "YES"]
        app.launchEnvironment["TESSERA_VAULT"] = run.appendingPathComponent("vault.json").path
        app.launch()
        addAccount(app)
        app.typeKey(",", modifierFlags: .command)
        let backupTab = app.toolbars.buttons["Backup"]
        XCTAssertTrue(backupTab.waitForExistence(timeout: 8), "settings did not open")
        backupTab.click()

        let target = folder.appendingPathComponent("tessera-backup.json")
        export(app, into: folder, name: target.lastPathComponent, replacing: false)
        try assertPrivateEnvelope(at: target)
        let first = try Data(contentsOf: target)

        export(app, into: folder, name: target.lastPathComponent, replacing: true)
        try assertPrivateEnvelope(at: target)
        XCTAssertNotEqual(try Data(contentsOf: target), first)

        let shared = folder.appendingPathComponent("shared.json")
        let other = folder.appendingPathComponent("other-link.json")
        let kept = Data("kept bytes".utf8)
        try kept.write(to: shared)
        XCTAssertEqual(link(shared.path, other.path), 0)
        export(app, into: folder, name: shared.lastPathComponent, replacing: true)
        try assertPrivateEnvelope(at: shared)
        XCTAssertEqual(try Data(contentsOf: other), kept)

        XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: folder.path)),
                       [target.lastPathComponent, shared.lastPathComponent, other.lastPathComponent])
    }

    private func addAccount(_ app: XCUIApplication) {
        let add = app.buttons["Add account"].firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 15), "vault empty state did not appear")
        add.click()
        let field = app.textViews.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 8), "add sheet did not open")
        field.click()
        field.typeText("otpauth://totp/GitHub:me?secret=JBSWY3DPEHPK3PXP&issuer=GitHub")
        app.buttons["Add"].click()
        XCTAssertTrue(field.waitForNonExistence(timeout: 8), "account was not added")
    }

    private func export(_ app: XCUIApplication, into folder: URL, name: String, replacing: Bool) {
        let open = app.buttons["Export…"].firstMatch
        XCTAssertTrue(open.waitForExistence(timeout: 5), "no Export… button")
        open.click()
        let passwordField = app.secureTextFields["Backup password"]
        XCTAssertTrue(passwordField.waitForExistence(timeout: 5), "export sheet did not open")
        passwordField.click()
        passwordField.typeText(password)
        let confirmField = app.secureTextFields["Confirm password"]
        confirmField.click()
        confirmField.typeText(password)
        app.sheets.buttons["Export…"].firstMatch.click()

        let save = app.buttons["Save"].firstMatch
        XCTAssertTrue(save.waitForExistence(timeout: 8), "save panel did not open")
        app.typeKey("g", modifierFlags: [.command, .shift])
        app.typeText(folder.path + "\r")
        let nameField = app.textFields["Save As:"].firstMatch
        XCTAssertTrue(nameField.waitForExistence(timeout: 5), "save panel has no name field")
        nameField.click()
        nameField.typeKey("a", modifierFlags: .command)
        nameField.typeText(name)
        save.click()
        if replacing {
            let replace = app.buttons["Replace"].firstMatch
            XCTAssertTrue(replace.waitForExistence(timeout: 5), "no replace confirmation")
            replace.click()
        }
        XCTAssertTrue(passwordField.waitForNonExistence(timeout: 30), "export did not finish")
    }

    private func assertPrivateEnvelope(at url: URL, file: StaticString = #filePath, line: UInt = #line) throws {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        XCTAssertEqual(attributes[.type] as? FileAttributeType, .typeRegular, file: file, line: line)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600, file: file, line: line)
        let object = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
        let wraps = object?["wraps"] as? [[String: Any]] ?? []
        XCTAssertFalse(wraps.isEmpty, file: file, line: line)
        XCTAssertTrue(wraps.allSatisfy { $0["type"] as? String == "passphrase" }, file: file, line: line)
        XCTAssertNotNil(object?["payload"] as? [String: Any], file: file, line: line)
    }
}
