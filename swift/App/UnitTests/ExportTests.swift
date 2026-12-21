import AppKit
import XCTest
import TesseraCore
@testable import Tessera

@MainActor
final class ExportVectorTests: XCTestCase {
    private func exportVectors() throws -> [String: Any] {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "testvectors", withExtension: "json"))
        let root = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        return try XCTUnwrap(root["exports"] as? [String: Any])
    }

    private func accounts(_ block: [String: Any]) throws -> [Account] {
        try CanonicalJSON.decode(Data(try XCTUnwrap(block["canonical_json"] as? String).utf8))
    }

    func testEveryFormatMatchesTheVectorsByteForByte() throws {
        let vectors = try exportVectors()
        let input = try accounts(vectors)
        let batchID = try XCTUnwrap(Int32(exactly: try XCTUnwrap(vectors["batch_id"] as? Int)))
        let cases = try XCTUnwrap(vectors["formats"] as? [[String: Any]])
        XCTAssertEqual(Set(cases.compactMap { $0["format"] as? String }), Set(ExportFormat.allCases.map(\.rawValue)))
        let model = AppModel(demo: .empty)
        for vector in cases {
            let name = try XCTUnwrap(vector["format"] as? String)
            let format = try XCTUnwrap(ExportFormat(rawValue: name), name)
            let job = try model.prepareExport(format, accounts: input, batchID: batchID)
            switch job.rendered.output {
            case .files(let files):
                let want = try XCTUnwrap(vector["files"] as? [[String: Any]], name)
                XCTAssertEqual(files.map(\.name), want.compactMap { $0["name"] as? String }, name)
                XCTAssertEqual(files.map(\.data), want.compactMap { ($0["content"] as? String).map { Data($0.utf8) } }, name)
            case .transferCodes(let codes):
                let want = try XCTUnwrap(vector["codes"] as? [[String: Any]], name)
                XCTAssertEqual(codes.map(\.name), want.compactMap { $0["name"] as? String }, name)
                XCTAssertEqual(codes.map(\.uri), want.compactMap { $0["uri"] as? String }, name)
            }
            let skipped = try XCTUnwrap(vector["skipped"] as? [[String: Any]], name)
            let kinds = try skipped.map { try XCTUnwrap(Exporters.SkipKind(rawValue: $0["kind"] as? String ?? ""), name) }
            let formatSkips = zip(skipped, kinds).filter { $0.1 != .unknownType }.map(\.0)
            XCTAssertEqual(job.rendered.skipped.map(\.kind.rawValue), formatSkips.compactMap { $0["kind"] as? String }, name)
            XCTAssertEqual(job.rendered.skipped.map(\.label), formatSkips.compactMap { $0["label"] as? String }, name)
            XCTAssertEqual(job.skipped.count, skipped.count, name)
            XCTAssertEqual(job.skipped.filter(\.isUnknownType).count, skipped.count - formatSkips.count, name)
            XCTAssertEqual(job.exported, input.count - kinds.filter(ExportSkip.leavesAccountOut).count, name)
        }
    }

    func testTransferCodesSkipAnEmptySecretAsTheVectorsDo() throws {
        let vectors = try exportVectors()
        let block = try XCTUnwrap(vectors["migration_empty_secret"] as? [String: Any])
        let batchID = try XCTUnwrap(Int32(exactly: try XCTUnwrap(vectors["batch_id"] as? Int)))
        let job = try AppModel(demo: .empty).prepareExport(.googleMigration, accounts: try accounts(block), batchID: batchID)
        guard case .transferCodes(let codes) = job.rendered.output else { return XCTFail("not transfer codes") }
        let want = try XCTUnwrap(block["codes"] as? [[String: Any]])
        XCTAssertEqual(codes.map(\.uri), want.compactMap { $0["uri"] as? String })
        let skipped = try XCTUnwrap(block["skipped"] as? [[String: Any]])
        XCTAssertEqual(job.rendered.skipped.map(\.kind.rawValue), skipped.compactMap { $0["kind"] as? String })
    }

    func testNothingToExportThrows() {
        XCTAssertThrowsError(try AppModel(demo: .empty).prepareExport(.aegis, accounts: [])) { error in
            XCTAssertEqual(error as? ExportError, .nothingToExport)
        }
        XCTAssertThrowsError(try AppModel(demo: .empty).planExport(.aegis, accounts: [])) { error in
            XCTAssertEqual(error as? ExportError, .nothingToExport)
        }
    }

    func testThePlanFromMetadataMatchesTheExportForEveryFormat() throws {
        let vectors = try exportVectors()
        let emptySecret = try accounts(try XCTUnwrap(vectors["migration_empty_secret"] as? [String: Any]))
        let long = (0..<14).map { i in
            Account(id: "l\(i)", type: .totp, issuer: String(repeating: "Issuer\(i) ", count: 10),
                    account: String(repeating: "x", count: 50),
                    secret: Data((0..<40).map { UInt8(truncatingIfNeeded: 0xF8 | ($0 &* 7 &+ i)) }))
        }
        let model = AppModel(demo: .empty)
        for (label, input) in [("vectors", try accounts(vectors)), ("empty secret", emptySecret), ("long", long)] {
            for format in ExportFormat.allCases {
                let job = try model.prepareExport(format, accounts: input, batchID: 1)
                let plan = try model.planExport(format, accounts: input)
                XCTAssertEqual(plan.names, job.names, "\(label) \(format)")
                XCTAssertEqual(plan.exported, job.exported, "\(label) \(format)")
                XCTAssertEqual(plan.skipped, job.skipped, "\(label) \(format)")
            }
        }
        let codes = try model.planExport(.googleMigration, accounts: long).names
        XCTAssertGreaterThan(codes.count, 2)
    }

    func testOnlyTheSkippedAccountsLeaveTheCount() throws {
        let counter = VaultFixture.account("h", issuer: "Bank", type: .hotp)
        let steam = VaultFixture.account("s", issuer: "Steam", type: .steam)
        let github = VaultFixture.account("g", issuer: "GitHub")
        let job = try AppModel(demo: .empty).prepareExport(.proton, accounts: [counter, steam, github], batchID: 1)
        XCTAssertEqual(job.exported, 2)
        XCTAssertEqual(job.skipped, [ExportSkip(label: "Bank", reason: "Proton Authenticator can’t store this type of account.")])
        let none = try AppModel(demo: .empty).prepareExport(.googleMigration, accounts: [steam], batchID: 1)
        XCTAssertTrue(none.names.isEmpty)
        XCTAssertEqual(none.exported, 0)
    }
}

@MainActor
final class ExportFormatTests: XCTestCase {
    func testEveryFormatNamesItsCoreFormat() {
        XCTAssertEqual(ExportFormat.allCases.count, Exporters.Format.allCases.count)
        for format in ExportFormat.allCases {
            XCTAssertEqual(format.coreFormat.name, format.rawValue)
            XCTAssertEqual(format.writesFolder, format.coreFormat.isMultiFile)
            XCTAssertFalse(format.title.isEmpty)
        }
    }

    func testEverySkipKindHasAReason() {
        for kind in Exporters.SkipKind.allCases {
            let reason = ExportSkip.reason(kind, format: .appleCSV)
            XCTAssertTrue(reason.hasSuffix("."), kind.rawValue)
            XCTAssertFalse(reason.contains("'"), kind.rawValue)
            XCTAssertEqual(ExportSkip.leavesAccountOut(kind), kind != .formulaNote, kind.rawValue)
        }
    }

    func testANoteSkipNamesTheAccount() {
        let note = Exporters.Skipped(label: "the note of GitHub (me)", reason: "", kind: .formulaNote)
        XCTAssertEqual(ExportSkip(note, format: .appleCSV).label, "GitHub (me)")
        let name = Exporters.Skipped(label: "the note of a name", reason: "", kind: .formulaName)
        XCTAssertEqual(ExportSkip(name, format: .appleCSV).label, "the note of a name")
    }

    func testOnlyExistingNamesAreReplaced() throws {
        let folder = try makeScratchDirectory()
        try Data("x".utf8).write(to: folder.appendingPathComponent("google-migration-1-of-2.png"))
        try VaultFiles.symlink(folder.appendingPathComponent("google-migration-2-of-2.png"),
                               to: folder.appendingPathComponent("missing"))
        let planned = ["google-migration-1-of-3.png", "google-migration-1-of-2.png", "google-migration-2-of-2.png"]
        XCTAssertEqual(ExportFiles.namesToReplace(planned) { ExportFiles.exists($0, in: folder) },
                       ["google-migration-1-of-2.png", "google-migration-2-of-2.png"])
    }

    func testSummaryNamesTheFileOrFolder() {
        let file = ExportOutcome(written: [URL(fileURLWithPath: "/u/Documents/aegis-export.json")], exported: 1, skipped: [])
        XCTAssertEqual(ExportAccountsView.summary(.aegis, file), "Exported 1 account to aegis-export.json.")
        let images = ExportOutcome(written: [URL(fileURLWithPath: "/u/Documents/google-migration-1-of-2.png"),
                                             URL(fileURLWithPath: "/u/Documents/google-migration-2-of-2.png")],
                                   exported: 12, skipped: [])
        XCTAssertEqual(ExportAccountsView.summary(.googleMigration, images), "Saved 12 accounts as 2 images in Documents.")
    }
}

final class ExportWriteTests: XCTestCase {
    func testFilesAndImagesAreOwnerOnly() throws {
        let folder = try makeScratchDirectory()
        let file = folder.appendingPathComponent("aegis-export.json")
        let image = folder.appendingPathComponent("google-migration-1-of-1.png")
        try VaultFiles.write(Data("old".utf8), to: image, mode: 0o644)
        let uri = "otpauth-migration://offline?data=CgcKAWEQARgB"
        let written = try ExportTarget.write([ExportTarget(url: file, content: .data(Data("{}".utf8))),
                                              ExportTarget(url: image, content: .qrCode(uri))])
        XCTAssertEqual(written, [file, image])
        XCTAssertEqual(try Data(contentsOf: file), Data("{}".utf8))
        XCTAssertEqual(VaultFiles.mode(of: file), 0o600)
        XCTAssertEqual(VaultFiles.mode(of: image), 0o600)
        let png = try Data(contentsOf: image)
        XCTAssertEqual(png.prefix(4), Data([0x89, 0x50, 0x4E, 0x47]))
        XCTAssertNotNil(NSBitmapImageRep(data: png))
        XCTAssertTrue(VaultFiles.tempNames(in: folder).isEmpty)
    }

    func testAMissingFolderReportsTheFile() throws {
        let target = try makeScratchDirectory().appendingPathComponent("gone/aegis-export.json")
        XCTAssertThrowsError(try ExportTarget.write([ExportTarget(url: target, content: .data(Data()))])) { error in
            guard case .write(let url, let code)? = error as? ExportError else { return XCTFail("\(error)") }
            XCTAssertEqual(url, target)
            XCTAssertEqual(code, ENOENT)
        }
    }
}

@MainActor
final class ExportScopeTests: XCTestCase {
    func testScopeKeepsTheLiveOrderAndDropsTheTrash() {
        let model = AppModel(demo: .empty)
        model.vaultAccounts = [VaultFixture.account("b", issuer: "Zeta"),
                               TrashFixture.trashed(VaultFixture.account("x", issuer: "Acme"), at: 10),
                               VaultFixture.account("a", issuer: "Alpha"),
                               VaultFixture.account("c", issuer: "Mid")]
        XCTAssertEqual(VaultFixture.ids(model.accountsToExport(.all, selectedIDs: [])), VaultFixture.ids(model.accounts))
        XCTAssertEqual(VaultFixture.ids(model.accountsToExport(.selected, selectedIDs: ["c", "x", "b"])), ["b", "c"])
        XCTAssertFalse(model.accountsToExport(.all, selectedIDs: []).contains { $0.id == "x" })
    }

    func testALockedModelExportsNothing() async {
        let model = AppModel(demo: .locked)
        let result = await model.exportAccounts(.aegis, scope: .all, selectedIDs: [])
        XCTAssertEqual(result, .cancelled)
    }
}
