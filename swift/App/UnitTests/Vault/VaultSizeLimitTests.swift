import Darwin
import XCTest
import TesseraCore
@testable import Tessera

extension XCTestCase {
    /// Lowers the vault size limit for reads and writes until the test ends.
    func lowerVaultSizeLimit(to limit: Int) {
        DurableFile.limitVaultSize(limit)
        addTeardownBlock { DurableFile.limitVaultSize(nil) }
    }

    /// Leaves a vault temp file old enough for a sweep to remove.
    func plantStaleTemp(_ name: String, in dir: URL) throws -> URL {
        let url = dir.appendingPathComponent(name)
        try VaultFiles.write(Data("left by a crash".utf8), to: url, mode: 0o600)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-DurableFile.staleTempAge - 60)],
                                              ofItemAtPath: url.path)
        return url
    }

    func folderNames(_ dir: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).sorted()
    }
}

final class VaultSizeLimitTests: XCTestCase {
    private let github = VaultFixture.account("g", issuer: "GitHub", account: "me@example.com")
    private let aws = VaultFixture.account("a", issuer: "AWS", account: "root")
    private let allAccess: [VaultLocation.Access] = [.container, .folder, .fileOnly]

    private func makeLocation(_ access: VaultLocation.Access) throws -> VaultLocation {
        VaultLocation(fileURL: try makeScratchDirectory().appendingPathComponent("vault.json"), access: access)
    }

    private func makeWriter(_ location: VaultLocation) -> VaultWriter {
        VaultWriter(location: location, queue: VaultIOQueue(label: "tests.vault-io.\(UUID().uuidString)"))
    }

    private func makeVault(at location: VaultLocation) async throws -> CommittedVault {
        let (envelope, dek) = try VaultFiles.makeEnvelope()
        return try await makeWriter(location)
            .create(VaultCommit(envelope: envelope, accounts: [], dek: dek, backupPolicy: .keep))
    }

    private func encodedSize(_ envelope: Envelope, _ accounts: [Account], dek: Data) throws -> Int {
        try envelope.reseal(accounts: accounts, dek: dek).encoded().count
    }

    private func assertWriteError(_ expected: VaultWriteError, file: StaticString = #filePath, line: UInt = #line,
                                  _ body: () async throws -> Void) async {
        do {
            try await body()
            XCTFail("expected \(expected)", file: file, line: line)
        } catch {
            XCTAssertEqual(error as? VaultWriteError, expected, file: file, line: line)
        }
    }

    /// An envelope that encodes to exactly `size` bytes. Its payload is not sealed accounts.
    private func envelope(ofSize size: Int) throws -> Envelope {
        var envelope = try VaultFiles.makeEnvelope().0
        envelope.payload.ct = ""
        let base = try envelope.encoded().count
        envelope.payload.ct = String(repeating: "A", count: size - base)
        XCTAssertEqual(try envelope.encoded().count, size)
        return envelope
    }

    func testACommitAtTheLimitWritesAndReadsBack() async throws {
        for access in allAccess {
            let location = try makeLocation(access)
            let created = try await makeVault(at: location)
            let writer = makeWriter(location)
            lowerVaultSizeLimit(to: try encodedSize(created.envelope, [github], dek: created.dek))

            let committed = try await writer.commit(heldDEK: created.dek, VaultFiles.appending(github, dek: created.dek))

            let snapshot = try await writer.read()
            XCTAssertEqual(try DurableFile.read(location.fileURL), committed.bytes, "\(access)")
            XCTAssertEqual(try snapshot.envelope.open(dek: created.dek), [github], "\(access)")
        }
    }

    func testACommitOneByteOverTheLimitChangesNoFile() async throws {
        for access in allAccess {
            let location = try makeLocation(access)
            let dir = location.fileURL.deletingLastPathComponent()
            let created = try await makeVault(at: location)
            let writer = makeWriter(location)
            let first = try await writer.commit(heldDEK: created.dek, VaultFiles.appending(github, dek: created.dek))
            let backup = VaultSidecar.backupURL(for: location.fileURL)
            let stale = try plantStaleTemp(".tess-1.tmp", in: dir)
            let vaultBefore = try Data(contentsOf: location.fileURL)
            let backupBefore = try? Data(contentsOf: backup)
            let namesBefore = folderNames(dir)
            let size = try encodedSize(first.envelope, [github, aws], dek: created.dek)
            lowerVaultSizeLimit(to: size - 1)

            await assertWriteError(.tooLarge(location.fileURL, size: size, limit: size - 1)) {
                _ = try await writer.commit(heldDEK: created.dek, VaultFiles.appending(aws, dek: created.dek))
            }

            XCTAssertEqual(try Data(contentsOf: location.fileURL), vaultBefore, "\(access)")
            XCTAssertEqual(try? Data(contentsOf: backup), backupBefore, "\(access)")
            XCTAssertEqual(backupBefore != nil, access != .fileOnly, "\(access)")
            XCTAssertEqual(folderNames(dir), namesBefore, "\(access)")
            XCTAssertTrue(VaultFiles.exists(stale), "\(access)")
        }
    }

    func testCreatingAVaultOverTheLimitCreatesNothing() async throws {
        for access in allAccess {
            let location = try makeLocation(access)
            let (envelope, dek) = try VaultFiles.makeEnvelope(accounts: [github])
            let size = try envelope.encoded().count
            lowerVaultSizeLimit(to: size - 1)

            await assertWriteError(.tooLarge(location.fileURL, size: size, limit: size - 1)) {
                _ = try await makeWriter(location)
                    .create(VaultCommit(envelope: envelope, accounts: [github], dek: dek, backupPolicy: .keep))
            }

            XCTAssertEqual(folderNames(location.fileURL.deletingLastPathComponent()), [], "\(access)")
        }
    }

    func testAVaultCopyIsWrittenOnlyWithinTheLimit() async throws {
        let dir = try makeScratchDirectory()
        let target = dir.appendingPathComponent("export.json")
        let bytes = try VaultFiles.makeEnvelope(accounts: [github]).0.encoded()
        lowerVaultSizeLimit(to: bytes.count - 1)

        await assertWriteError(.tooLarge(target, size: bytes.count, limit: bytes.count - 1)) {
            try DurableFile.writeVaultCopy(bytes, to: target)
        }
        XCTAssertEqual(folderNames(dir), [])

        DurableFile.limitVaultSize(bytes.count)
        try DurableFile.writeVaultCopy(bytes, to: target)
        XCTAssertEqual(try DurableFile.read(target), bytes)
    }

    func testReaderAndWriterShareTheLimit() async throws {
        XCTAssertEqual(DurableFile.vaultSizeLimit, DurableFile.maxVaultSize)
        let location = try makeLocation(.container)
        let target = location.fileURL
        let fits = try envelope(ofSize: DurableFile.maxVaultSize)

        _ = try await makeWriter(location).create(VaultCommit(envelope: fits, accounts: [], dek: Data(), backupPolicy: .keep))
        let written = try DurableFile.read(target)
        XCTAssertEqual(written.count, DurableFile.maxVaultSize)

        let over = try envelope(ofSize: DurableFile.maxVaultSize + 1).encoded()
        await assertWriteError(.tooLarge(target, size: DurableFile.maxVaultSize + 1, limit: DurableFile.maxVaultSize)) {
            try DurableFile.replace(over, at: target, hasDirectoryAccess: true)
        }
        XCTAssertEqual(try DurableFile.read(target), written)

        let raw = target.deletingLastPathComponent().appendingPathComponent("over.json")
        try VaultFiles.write(over, to: raw, mode: 0o600)
        await assertWriteError(.unparseable(raw)) { _ = try DurableFile.read(raw) }
    }
}
