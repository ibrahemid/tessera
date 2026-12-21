import XCTest
import TesseraCore
@testable import Tessera

@MainActor
final class VaultSizeLimitModelTests: XCTestCase {
    private struct Files: Equatable {
        let vault: Data
        let backup: Data?
        let names: [String]
    }

    private static let tooLargeText = "This change would make vault.json larger than Tessera can open, so nothing was "
        + "changed. Import fewer accounts, or empty the Trash."

    private func link(_ issuer: String) -> String {
        "otpauth://totp/\(issuer):me?secret=JBSWY3DPEHPK3PXP&issuer=\(issuer)"
    }

    private func files(_ rig: ModelRig) throws -> Files {
        Files(vault: try rig.fileBytes(), backup: try? Data(contentsOf: rig.backupURL), names: folderNames(rig.directory))
    }

    /// A model whose vault holds one account and a `.bak`, with a stale temp beside it.
    private func makeModel() async throws -> (ModelRig, AppModel) {
        let rig = try makeModelRig()
        let model = try await rig.openedModel()
        let added = await model.importReporting(link("GitHub"))
        XCTAssertTrue(added)
        await model.settlePendingCommits()
        XCTAssertNotNil(try? Data(contentsOf: rig.backupURL))
        _ = try plantStaleTemp(".tess-1.tmp", in: rig.directory)
        model.notice = nil
        return (rig, model)
    }

    func testAnImportThatWouldCrossTheLimitAddsNothing() async throws {
        let (rig, model) = try await makeModel()
        let before = try files(rig)
        let ids = model.vaultAccounts.map(\.id)
        lowerVaultSizeLimit(to: before.vault.count)

        let added = await model.importReporting([link("Dropbox"), link("Slack")].joined(separator: "\n"))
        XCTAssertFalse(added)

        XCTAssertEqual(model.errorMessage, Self.tooLargeText)
        XCTAssertNil(model.importReport)
        XCTAssertNil(model.notice)
        XCTAssertEqual(model.vaultAccounts.map(\.id), ids)
        XCTAssertEqual(try files(rig), before)
    }

    func testAnImportThatEndsAtTheLimitIsAdded() async throws {
        let (probeRig, probe) = try await makeModel()
        let probeAdded = await probe.importReporting(link("Dropbox"))
        XCTAssertTrue(probeAdded)
        await probe.settlePendingCommits()
        let size = try probeRig.fileBytes().count
        let (rig, model) = try await makeModel()
        lowerVaultSizeLimit(to: size)

        let added = await model.importReporting(link("Dropbox"))
        XCTAssertTrue(added)
        await model.settlePendingCommits()

        XCTAssertNil(model.errorMessage)
        XCTAssertEqual(model.importReport?.added, 1)
        XCTAssertEqual(try rig.fileBytes().count, size)
        XCTAssertEqual(try rig.fileEnvelope().open(dek: XCTUnwrap(model.dek)).count, 2)
    }

    func testAnEditThatWouldCrossTheLimitChangesNothing() async throws {
        let (rig, model) = try await makeModel()
        let before = try files(rig)
        let ids = model.vaultAccounts.map(\.id)
        let added = VaultFixture.account("added", issuer: "Dropbox", account: "me")
        lowerVaultSizeLimit(to: before.vault.count)

        XCTAssertTrue(model.mutate { $0.append(added) })
        await model.settlePendingCommits()

        XCTAssertEqual(model.notice, .failure(Self.tooLargeText))
        XCTAssertEqual(model.vaultAccounts.map(\.id), ids)
        XCTAssertEqual(try files(rig), before)
    }
}
