import Darwin
import Foundation
import os
import TesseraCore
import XCTest
@testable import Tessera

private final class RemovalLog: Sendable {
    private let state = OSAllocatedUnfairLock(initialState: [String]())

    var paths: [String] { state.withLock { $0 } }

    func remover(failing: Set<String> = [], code: Int32 = EACCES, vanished: Set<String> = []) -> AutoBackupWriter.Remove {
        { path in
            self.state.withLock { $0.append(path) }
            let name = URL(fileURLWithPath: path).lastPathComponent
            if failing.contains(name) { return code }
            if vanished.contains(name) { _ = AutoBackupWriter.systemRemove(path) }
            return AutoBackupWriter.systemRemove(path)
        }
    }
}

private final class ReadLog: Sendable {
    private let state = OSAllocatedUnfairLock(initialState: [String]())

    var paths: [String] { state.withLock { $0 } }

    var reader: AutoBackupWriter.Read {
        { url in
            self.state.withLock { $0.append(url.path) }
            return AutoBackupWriter.systemRead(url)
        }
    }
}

private final class SwapAfterRead: Sendable {
    static let swapped = Data(#"{"swapped":true}"#.utf8)
    private let pending: OSAllocatedUnfairLock<Set<String>>

    init(_ names: Set<String>) { pending = OSAllocatedUnfairLock(initialState: names) }

    var reader: AutoBackupWriter.Read {
        { url in
            let result = AutoBackupWriter.systemRead(url)
            let name = url.lastPathComponent
            guard self.pending.withLock({ $0.remove(name) != nil }) else { return result }
            let staged = url.deletingLastPathComponent().appendingPathComponent(".swap-\(name)")
            try? VaultFiles.write(Self.swapped, to: staged, mode: 0o600)
            _ = rename(staged.path, url.path)
            return result
        }
    }
}

final class AutoBackupWriterTests: XCTestCase {
    private let passphrase = "pw"

    private func seal(_ issuer: String) throws -> Envelope {
        try Envelope.create(accounts: [VaultFixture.account("a", issuer: issuer)], passphrase: passphrase,
                            argon2: TestArgon2())
    }

    private func edited(_ envelope: Envelope, issuer: String) throws -> Envelope {
        try envelope.reseal(accounts: [VaultFixture.account("a", issuer: issuer)], passphrase: passphrase,
                            argon2: TestArgon2())
    }

    private func prints(_ envelope: Envelope) -> [String] { envelope.passphraseWrapFingerprints() }

    private func backupBytes(_ envelope: Envelope) throws -> Data {
        try envelope.passphraseWrapsOnly().encoded()
    }

    private func put(_ data: Data, _ name: String, in dir: URL) throws {
        try VaultFiles.write(data, to: dir.appendingPathComponent(name), mode: 0o600)
    }

    private func issuer(at url: URL) throws -> String {
        let accounts = try Envelope.decode(Data(contentsOf: url)).open(passphrase: passphrase, argon2: TestArgon2())
        return try XCTUnwrap(accounts.first).issuer
    }

    private func touch(_ url: URL) throws {
        try VaultFiles.write(Data("{}".utf8), to: url, mode: 0o600)
    }

    private func names(in dir: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).sorted()
    }

    private func day(_ offset: Int, from date: Date) -> String {
        BackupDates.name(BackupDates.adding(days: offset, to: date))
    }

    private func job(_ envelope: Envelope, folder: URL, at: Date, record: BackupWrapRecord = BackupWrapRecord(),
                     vault: URL? = nil, stripSalt: String? = nil, writesDayFile: Bool = true) -> AutoBackupJob {
        let absent = folder.deletingLastPathComponent().appendingPathComponent("absent-\(UUID().uuidString).json")
        return AutoBackupJob(vaultKey: "/vault.json", epoch: 0, vault: vault ?? absent, folder: folder,
                             envelope: envelope, writesDayFile: writesDayFile, stripSalt: stripSalt, record: record,
                             at: at)
    }

    private func written(_ at: Date) -> BackupResult {
        BackupResult(at: at, fileName: BackupRotation.fileName(for: at), failure: nil)
    }

    private func retiring(_ envelopes: Envelope...) -> BackupWrapRecord {
        var record = BackupWrapRecord()
        record.retired = envelopes.flatMap { prints($0) }
        record.cleanupOwed = true
        return record
    }

    func testStartsANewFileAtTheUTCDayBoundary() throws {
        let dir = try makeScratchDirectory()
        let writer = AutoBackupWriter()
        let late = BackupDates.at(2026, 11, 20, 23, 59, 59, millisecond: 999)
        let next = late.addingTimeInterval(0.001)
        let first = try seal("first")

        let one = writer.write(job(first, folder: dir, at: late))
        let two = writer.write(job(try edited(first, issuer: "second"), folder: dir, at: next))

        XCTAssertEqual(one.failures, [])
        XCTAssertEqual(one.written, written(late))
        XCTAssertEqual(two.failures, [])
        XCTAssertEqual(two.written, written(next))
        let want = ["tessera-backup-20261120.json", "tessera-backup-20261121.json"]
        XCTAssertEqual(names(in: dir), want)
        XCTAssertEqual(try issuer(at: dir.appendingPathComponent(want[0])), "first")
        XCTAssertEqual(try issuer(at: dir.appendingPathComponent(want[1])), "second")
    }

    func testBackupReplacesOwnDayFile() throws {
        let dir = try makeScratchDirectory()
        let writer = AutoBackupWriter()
        let morning = BackupDates.at(2026, 11, 20)
        let later = morning.addingTimeInterval(23 * 3600)
        let first = try seal("first")
        let second = try edited(first, issuer: "second")
        _ = writer.write(job(first, folder: dir, at: morning))

        let outcome = writer.write(job(second, folder: dir, at: later))

        XCTAssertEqual(outcome.failures, [])
        XCTAssertEqual(outcome.written, written(later))
        XCTAssertEqual(outcome.writtenFingerprints, prints(second))
        XCTAssertEqual(outcome.vaultDigest, try second.digest)
        XCTAssertEqual(names(in: dir), ["tessera-backup-20261120.json"])
        let file = dir.appendingPathComponent("tessera-backup-20261120.json")
        XCTAssertEqual(try issuer(at: file), "second")
        XCTAssertEqual(VaultFiles.mode(of: file), 0o600)
        XCTAssertEqual(VaultFiles.tempNames(in: dir), [])
    }

    func testBackupReplacesDayFileWithSupersededWrap() throws {
        let dir = try makeScratchDirectory()
        let at = BackupDates.at(2026, 11, 20, 9)
        let old = try seal("old")
        try put(try backupBytes(old), BackupDates.name(at), in: dir)
        var record = BackupWrapRecord()
        record.superseded = prints(old)

        let outcome = AutoBackupWriter().write(job(try seal("new"), folder: dir, at: at, record: record))

        XCTAssertEqual(outcome.failures, [])
        XCTAssertEqual(outcome.written, written(at))
        XCTAssertEqual(try issuer(at: dir.appendingPathComponent(BackupDates.name(at))), "new")
    }

    func testBackupReplacesDayFileWithRetiredWrap() throws {
        let dir = try makeScratchDirectory()
        let at = BackupDates.at(2026, 11, 20, 9)
        let old = try seal("old")
        try put(try backupBytes(old), BackupDates.name(at), in: dir)
        var record = BackupWrapRecord()
        record.retired = prints(old)

        let outcome = AutoBackupWriter().write(job(try seal("new"), folder: dir, at: at, record: record))

        XCTAssertEqual(outcome.failures, [])
        XCTAssertEqual(outcome.written, written(at))
        XCTAssertEqual(try issuer(at: dir.appendingPathComponent(BackupDates.name(at))), "new")
    }

    func testBackupRefusesForeignDayFile() throws {
        try assertDayFileRefused(.notThisVault) { _ in BackupWrapRecord() }
    }

    func testBackupReportsAnUnreadableDayFile() throws {
        let dir = try makeScratchDirectory()
        let at = BackupDates.at(2026, 11, 20, 9)
        let name = BackupDates.name(at)
        let mine = try seal("mine")
        let bytes = try backupBytes(mine)
        try put(bytes, name, in: dir)
        let path = dir.appendingPathComponent(name).path
        XCTAssertEqual(chmod(path, 0o000), 0)
        defer { chmod(path, 0o600) }

        let outcome = AutoBackupWriter().write(job(mine, folder: dir, at: at))

        XCTAssertEqual(outcome.failures, [.dayFileUnreadable(name: name, errno: EACCES)])
        XCTAssertNil(outcome.written)
        XCTAssertEqual(chmod(path, 0o600), 0)
        XCTAssertEqual(try Data(contentsOf: dir.appendingPathComponent(name)), bytes)
        XCTAssertEqual(names(in: dir), [name])
    }

    func testBackupRefusesUndecidedDayFile() throws {
        try assertDayFileRefused(.undecided) { other in
            var record = BackupWrapRecord()
            record.undecided = other
            return record
        }
    }

    func testBackupRefusesUnverifiedOnlyDayFile() throws {
        try assertDayFileRefused(.notThisVault) { other in
            var record = BackupWrapRecord()
            record.unverified = other
            return record
        }
    }

    private func assertDayFileRefused(_ reason: DayFileRefusal, record: ([String]) -> BackupWrapRecord,
                                      file: StaticString = #filePath, line: UInt = #line) throws {
        let dir = try makeScratchDirectory()
        let at = BackupDates.at(2026, 11, 20, 9)
        let name = BackupDates.name(at)
        let other = try seal("other")
        let bytes = try backupBytes(other)
        try put(bytes, name, in: dir)

        let outcome = AutoBackupWriter().write(job(try seal("mine"), folder: dir, at: at,
                                                   record: record(prints(other))))

        XCTAssertEqual(outcome.failures, [.dayFile(name: name, reason: reason)], file: file, line: line)
        XCTAssertNil(outcome.written, file: file, line: line)
        XCTAssertEqual(outcome.writtenFingerprints, [], file: file, line: line)
        XCTAssertEqual(try Data(contentsOf: dir.appendingPathComponent(name)), bytes, file: file, line: line)
        XCTAssertEqual(names(in: dir), [name], file: file, line: line)
    }

    func testRefusesTheVaultAsDayFile() throws {
        let at = BackupDates.at(2026, 11, 20, 9)
        let name = BackupDates.name(at)
        var (envelope, dek) = try VaultFiles.makeEnvelope(accounts: [VaultFixture.account("a", issuer: "vault")])
        try envelope.addPassphraseWrap(dek: dek, passphrase: passphrase, argon2: TestArgon2())
        let bytes = try envelope.encoded()

        let dir = try makeScratchDirectory()
        let vault = dir.appendingPathComponent(name)
        try VaultFiles.write(bytes, to: vault, mode: 0o600)
        let direct = AutoBackupWriter().write(job(envelope, folder: dir, at: at, vault: vault))

        XCTAssertEqual(direct.failures, [.dayFile(name: name, reason: .isVault)])
        XCTAssertNil(direct.written)
        XCTAssertEqual(try Data(contentsOf: vault), bytes)
        XCTAssertEqual(try Envelope.decode(Data(contentsOf: vault)).wrapTypes, ["secure-enclave", "passphrase"])

        let linked = try makeScratchDirectory()
        let elsewhere = try makeScratchDirectory()
        let real = elsewhere.appendingPathComponent("vault.json")
        try VaultFiles.write(bytes, to: real, mode: 0o600)
        XCTAssertEqual(link(real.path, linked.appendingPathComponent(name).path), 0)
        let throughLink = AutoBackupWriter().write(job(envelope, folder: linked, at: at, vault: real))

        XCTAssertEqual(throughLink.failures, [.dayFile(name: name, reason: .isVault)])
        XCTAssertEqual(try Data(contentsOf: real), bytes)
    }

    func testBackupRefusesCaseOnlyName() {
        let name = "tessera-backup-20261120.json"
        XCTAssertFalse(AutoBackupWriter.hasEntry(named: name, in: ["TESSERA-BACKUP-20261120.json"]))
        XCTAssertTrue(AutoBackupWriter.hasEntry(named: name, in: ["notes.txt", name]))
        XCTAssertFalse(AutoBackupWriter.hasEntry(named: "caf\u{E9}.json", in: ["cafe\u{301}.json"]))
        XCTAssertTrue(AutoBackupWriter.hasEntry(named: "caf\u{E9}.json", in: ["caf\u{E9}.json"]))
    }

    func testBackupRefusesCaseOnlyNameOnVolume() throws {
        let dir = try makeScratchDirectory()
        let at = BackupDates.at(2026, 11, 20, 9)
        let name = BackupDates.name(at)
        let upper = name.uppercased()
        let mine = try seal("mine")
        let bytes = try backupBytes(mine)
        try put(bytes, upper, in: dir)
        guard VaultFiles.exists(dir.appendingPathComponent(name)) else {
            return XCTFail("the scratch volume is case-sensitive")
        }

        let outcome = AutoBackupWriter().write(job(mine, folder: dir, at: at))

        XCTAssertEqual(outcome.failures, [.dayFile(name: name, reason: .otherName)])
        XCTAssertNil(outcome.written)
        XCTAssertEqual(names(in: dir), [upper])
        XCTAssertEqual(try Data(contentsOf: dir.appendingPathComponent(upper)), bytes)
    }

    func testBackupRefusesSymlinkOrDirectoryDayFile() throws {
        let at = BackupDates.at(2026, 11, 20, 9)
        let name = BackupDates.name(at)
        let mine = try seal("mine")
        let bytes = try backupBytes(mine)

        let dir = try makeScratchDirectory()
        let elsewhere = try makeScratchDirectory()
        let target = elsewhere.appendingPathComponent("target.json")
        try VaultFiles.write(bytes, to: target, mode: 0o600)
        try VaultFiles.symlink(dir.appendingPathComponent(name), to: target)
        let throughLink = AutoBackupWriter().write(job(try edited(mine, issuer: "next"), folder: dir, at: at))

        XCTAssertEqual(throughLink.failures, [.dayFile(name: name, reason: .notRegular)])
        XCTAssertEqual(try Data(contentsOf: target), bytes)
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: dir.appendingPathComponent(name).path),
                       target.path)

        let folders = try makeScratchDirectory()
        try FileManager.default.createDirectory(at: folders.appendingPathComponent(name, isDirectory: true),
                                                withIntermediateDirectories: false)
        let intoDirectory = AutoBackupWriter().write(job(mine, folder: folders, at: at))

        XCTAssertEqual(intoDirectory.failures, [.dayFile(name: name, reason: .notRegular)])
        XCTAssertEqual(names(in: folders.appendingPathComponent(name, isDirectory: true)), [])
    }

    func testBackupRefusesUnparsableDayFile() throws {
        let dir = try makeScratchDirectory()
        let at = BackupDates.at(2026, 11, 20, 9)
        let name = BackupDates.name(at)
        try touch(dir.appendingPathComponent(name))

        let outcome = AutoBackupWriter().write(job(try seal("mine"), folder: dir, at: at))

        XCTAssertEqual(outcome.failures, [.dayFile(name: name, reason: .notThisVault)])
        XCTAssertEqual(try Data(contentsOf: dir.appendingPathComponent(name)), Data("{}".utf8))
    }

    func testKeepsOnlyPassphraseWraps() throws {
        let dir = try makeScratchDirectory()
        var envelope = try seal("x")
        let secureEnclave = try VaultWrap.secureEnclave(keyID: Data(repeating: 1, count: 16),
                                                        nonce: Data(repeating: 2, count: XChaCha.nonceSize),
                                                        ct: Data(repeating: 3, count: 48))
        envelope.wraps = [secureEnclave, KeyFixture.unknownWrap()] + envelope.wraps
        let at = BackupDates.at(2026, 11, 20, 9)

        let outcome = AutoBackupWriter().write(job(envelope, folder: dir, at: at))

        XCTAssertEqual(outcome.failures, [])
        XCTAssertEqual(outcome.written, written(at))
        let file = dir.appendingPathComponent(BackupRotation.fileName(for: at))
        XCTAssertEqual(try Envelope.decode(Data(contentsOf: file)).wrapTypes, ["passphrase"])
        XCTAssertEqual(envelope.wrapTypes, ["secure-enclave", "hardware-key", "passphrase"])
        XCTAssertEqual(try issuer(at: file), "x")
        XCTAssertEqual(VaultFiles.mode(of: file), 0o600)
    }

    func testAppKeyWrapLeftOut() throws {
        let dir = try makeScratchDirectory()
        let at = BackupDates.at(2026, 11, 20, 9)
        var (envelope, dek) = try VaultFiles.makeEnvelope(accounts: [VaultFixture.account("a", issuer: "x")])
        try envelope.addPassphraseWrap(dek: dek, passphrase: passphrase, argon2: TestArgon2())
        let recovery = prints(envelope)
        try envelope.addPassphraseWrap(dek: dek, passphrase: "app key", argon2: TestArgon2())
        let appKeySalt = try XCTUnwrap(envelope.wraps.last?.salt)

        let outcome = AutoBackupWriter().write(job(envelope, folder: dir, at: at, stripSalt: appKeySalt))

        XCTAssertEqual(outcome.failures, [])
        XCTAssertEqual(outcome.writtenFingerprints, recovery)
        let file = try Envelope.decode(Data(contentsOf: dir.appendingPathComponent(BackupDates.name(at))))
        XCTAssertEqual(file.passphraseWrapFingerprints(), recovery)
        XCTAssertFalse(file.wraps.contains { $0.salt == appKeySalt })
        XCTAssertEqual(try issuer(at: dir.appendingPathComponent(BackupDates.name(at))), "x")
    }

    func testOnlyTheAppKeyWrapWritesNoDayFileButStillCleansUp() throws {
        let dir = try makeScratchDirectory()
        let at = BackupDates.at(2026, 11, 20, 9)
        let old = try seal("old")
        let stale = day(-1, from: at)
        try put(try backupBytes(old), stale, in: dir)
        var (envelope, dek) = try VaultFiles.makeEnvelope(accounts: [VaultFixture.account("a", issuer: "x")])
        try envelope.addPassphraseWrap(dek: dek, passphrase: "app key", argon2: TestArgon2())
        let appKeySalt = try XCTUnwrap(envelope.wraps.last?.salt)
        let record = retiring(old)

        let outcome = AutoBackupWriter().write(job(envelope, folder: dir, at: at, record: record,
                                                   stripSalt: appKeySalt))

        XCTAssertEqual(outcome.failures, [.needsPassphrase])
        XCTAssertNil(outcome.written)
        XCTAssertEqual(outcome.cleaned, [stale])
        XCTAssertEqual(outcome.cleanupCovered, record.retired)
        XCTAssertEqual(names(in: dir), [])
    }

    func testWithoutAPassphraseWrapWritesNothing() throws {
        let dir = try makeScratchDirectory()
        let (envelope, _) = try VaultFiles.makeEnvelope(accounts: [VaultFixture.account("a", issuer: "x")])

        let outcome = AutoBackupWriter().write(job(envelope, folder: dir, at: BackupDates.at(2026, 11, 20)))

        XCTAssertEqual(outcome.failures, [.needsPassphrase])
        XCTAssertNil(outcome.written)
        XCTAssertEqual(names(in: dir), [])
    }

    func testDirectorySyncFailureIsNotDurableSuccess() throws {
        let dir = try makeScratchDirectory()
        let at = BackupDates.at(2026, 11, 20, 9)

        let outcome = AutoBackupWriter(syncDirectory: { _ in EIO }).write(job(try seal("x"), folder: dir, at: at))

        XCTAssertEqual(outcome.failures, [])
        var want = written(at)
        want.notDurable = true
        XCTAssertEqual(outcome.written, want)
        XCTAssertEqual(try issuer(at: dir.appendingPathComponent(BackupDates.name(at))), "x")
    }

    func testKeepsTheThirtyNewestExactMatches() throws {
        let dir = try makeScratchDirectory()
        let mine = try seal("x")
        let bytes = try backupBytes(mine)
        let start = BackupDates.at(2026, 1, 1, 12)
        let dated = (0..<35).map { day($0, from: start) }
        for name in dated { try put(bytes, name, in: dir) }
        let others = ["tessera-backup-2025010.json", "tessera-backup-20250101.json.bak",
                      "Tessera-backup-20250101.json", "tessera-backup-20250101.json~",
                      "tessera-backup-2025010a.json", "notes.txt"]
        for name in others { try put(bytes, name, in: dir) }
        let folderNamedLikeABackup = dir.appendingPathComponent("tessera-backup-20240101.json", isDirectory: true)
        try FileManager.default.createDirectory(at: folderNamedLikeABackup, withIntermediateDirectories: false)
        let log = RemovalLog()
        let at = BackupDates.at(2026, 3, 1, 9)

        let outcome = AutoBackupWriter(remove: log.remover()).write(job(mine, folder: dir, at: at))

        XCTAssertEqual(outcome.failures, [])
        XCTAssertEqual(outcome.written, written(at))
        XCTAssertEqual(outcome.removed, Array(dated[..<6].reversed()))
        XCTAssertEqual(log.paths, dated[..<6].reversed().map { dir.appendingPathComponent($0).path })
        let kept = names(in: dir).filter { BackupRotation.date(fromName: $0) != nil && $0 != "tessera-backup-20240101.json" }
        XCTAssertEqual(kept.count, BackupRotation.retention)
        XCTAssertEqual(kept.last, "tessera-backup-20260301.json")
        XCTAssertEqual(kept.first, dated[6])
        for name in others + ["tessera-backup-20240101.json"] {
            XCTAssertTrue(VaultFiles.exists(dir.appendingPathComponent(name)), name)
        }
    }

    func testRetentionDeletesOnlyOwnFiles() throws {
        let dir = try makeScratchDirectory()
        let at = BackupDates.at(2026, 11, 20, 12)
        let mine = try seal("mine")
        let foreign = try seal("foreign")
        let held = try seal("held")
        let own = try backupBytes(mine)
        var record = BackupWrapRecord()
        record.undecided = prints(held)
        for i in 1...34 {
            let data: Data
            switch i {
            case 5, 31: data = try backupBytes(foreign)
            case 6, 32: data = try backupBytes(held)
            case 34: data = Data("{}".utf8)
            default: data = own
            }
            try put(data, day(-i, from: at), in: dir)
        }
        let log = RemovalLog()

        let outcome = AutoBackupWriter(remove: log.remover()).write(job(mine, folder: dir, at: at, record: record))

        XCTAssertEqual(outcome.failures, [])
        XCTAssertEqual(outcome.removed, [day(-30, from: at), day(-33, from: at)])
        XCTAssertEqual(log.paths, outcome.removed.map { dir.appendingPathComponent($0).path })
        for i in [5, 6, 31, 32, 34] {
            XCTAssertTrue(VaultFiles.exists(dir.appendingPathComponent(day(-i, from: at))), "day -\(i)")
        }
        XCTAssertEqual(outcome.undecidedFiles, 2)
    }

    func testRetentionDeletesSupersededFiles() throws {
        let dir = try makeScratchDirectory()
        let at = BackupDates.at(2026, 11, 20, 12)
        let mine = try seal("mine")
        let replaced = try seal("replaced")
        let unknown = try seal("unknown")
        for i in 1...29 { try put(try backupBytes(mine), day(-i, from: at), in: dir) }
        try put(try backupBytes(replaced), day(-30, from: at), in: dir)
        try put(try backupBytes(unknown), day(-31, from: at), in: dir)
        var record = BackupWrapRecord()
        record.superseded = prints(replaced)
        record.unverified = prints(unknown)

        let outcome = AutoBackupWriter().write(job(mine, folder: dir, at: at, record: record))

        XCTAssertEqual(outcome.failures, [])
        XCTAssertEqual(outcome.removed, [day(-30, from: at)])
        XCTAssertTrue(VaultFiles.exists(dir.appendingPathComponent(day(-31, from: at))))
    }

    func testOrdinaryWriteReadsOnlyDayFileAndCandidates() throws {
        let dir = try makeScratchDirectory()
        let at = BackupDates.at(2026, 11, 20, 12)
        let mine = try seal("mine")
        let bytes = try backupBytes(mine)
        for i in 0...31 { try put(bytes, day(-i, from: at), in: dir) }
        let reads = ReadLog()

        let outcome = AutoBackupWriter(read: reads.reader).write(job(mine, folder: dir, at: at))

        XCTAssertEqual(outcome.failures, [])
        XCTAssertEqual(outcome.removed, [day(-30, from: at), day(-31, from: at)])
        XCTAssertEqual(reads.paths, [0, -30, -31].map { dir.appendingPathComponent(day($0, from: at)).path })
        XCTAssertNil(outcome.undecidedFiles)
    }

    func testRetentionCountsOnlyRealDates() throws {
        let dir = try makeScratchDirectory()
        let at = BackupDates.at(2026, 11, 20, 12)
        let mine = try seal("Now")
        let real = (1...10).map { day(-$0, from: at) }
        for name in real { try put(try backupBytes(mine), name, in: dir) }
        for i in 0..<(BackupRotation.retention - 1) {
            try touch(dir.appendingPathComponent(String(format: "tessera-backup-9999%04d.json", Int32(i))))
        }

        let outcome = AutoBackupWriter().write(job(mine, folder: dir, at: at))

        XCTAssertEqual(outcome.failures, [])
        XCTAssertEqual(outcome.removed, [])
        XCTAssertEqual(real.filter { !VaultFiles.exists(dir.appendingPathComponent($0)) }, [])
    }

    func testRetentionNeitherCountsNorPrunesUnrankedNames() throws {
        let dir = try makeScratchDirectory()
        let at = BackupDates.at(2026, 11, 20, 12)
        let mine = try seal("Now")
        let bytes = try backupBytes(mine)
        let unranked = ["tessera-backup-20261121.json", "tessera-backup-20991231.json", "tessera-backup-20260230.json",
                        "tessera-backup-20261300.json", "tessera-backup-00000000.json"]
        for name in unranked { try put(bytes, name, in: dir) }
        let real = (1...(BackupRotation.retention + 2)).map { day(-$0, from: at) }
        for name in real { try put(bytes, name, in: dir) }
        let log = RemovalLog()

        let outcome = AutoBackupWriter(remove: log.remover()).write(job(mine, folder: dir, at: at))

        XCTAssertEqual(outcome.failures, [])
        XCTAssertEqual(log.paths.sorted(), real.suffix(3).map { dir.appendingPathComponent($0).path }.sorted())
        for name in unranked {
            XCTAssertTrue(VaultFiles.exists(dir.appendingPathComponent(name)), name)
        }
    }

    func testRetentionSparesTheVault() throws {
        let at = BackupDates.at(2026, 11, 20, 12)
        let mine = try seal("Restored")
        let bytes = try backupBytes(mine)

        let dir = try makeScratchDirectory()
        let vault = dir.appendingPathComponent(day(-40, from: at))
        try VaultFiles.write(try mine.encoded(), to: vault, mode: 0o600)
        for i in 1...BackupRotation.retention { try put(bytes, day(-i, from: at), in: dir) }
        let direct = AutoBackupWriter().write(job(mine, folder: dir, at: at, vault: vault))

        XCTAssertEqual(direct.failures, [])
        XCTAssertEqual(direct.removed, [day(-30, from: at)])
        XCTAssertTrue(VaultFiles.exists(vault))
        XCTAssertEqual(try issuer(at: vault), "Restored")

        let linked = try makeScratchDirectory()
        let elsewhere = try makeScratchDirectory()
        let real = elsewhere.appendingPathComponent("vault.json")
        try VaultFiles.write(try mine.encoded(), to: real, mode: 0o600)
        let alias = linked.appendingPathComponent(day(-40, from: at))
        XCTAssertEqual(link(real.path, alias.path), 0)
        for i in 1...BackupRotation.retention { try put(bytes, day(-i, from: at), in: linked) }
        let throughLink = AutoBackupWriter().write(job(mine, folder: linked, at: at, vault: real))

        XCTAssertEqual(throughLink.failures, [])
        XCTAssertEqual(throughLink.removed, [day(-30, from: at)])
        XCTAssertTrue(VaultFiles.exists(alias))
    }

    func testFailedPruneKeepsTheDayFile() throws {
        let dir = try makeScratchDirectory()
        let at = BackupDates.at(2026, 11, 20, 12)
        let mine = try seal("Now")
        for i in 1...31 { try put(try backupBytes(mine), day(-i, from: at), in: dir) }
        let older = [day(-30, from: at), day(-31, from: at)]
        let log = RemovalLog()

        let outcome = AutoBackupWriter(remove: log.remover(failing: Set(older))).write(job(mine, folder: dir, at: at))

        XCTAssertEqual(outcome.failures, [.prune(failed: older)])
        XCTAssertEqual(outcome.written, written(at))
        XCTAssertEqual(log.paths.count, 2)
        XCTAssertEqual(try issuer(at: dir.appendingPathComponent(BackupDates.name(at))), "Now")
        XCTAssertEqual(names(in: dir).count, 32)
    }

    func testOlderBackupAlreadyGoneCountsAsRemoved() throws {
        let dir = try makeScratchDirectory()
        let at = BackupDates.at(2026, 11, 20, 12)
        let mine = try seal("Now")
        for i in 1...30 { try put(try backupBytes(mine), day(-i, from: at), in: dir) }
        let older = day(-30, from: at)

        let writer = AutoBackupWriter(remove: RemovalLog().remover(vanished: [older]))
        let outcome = writer.write(job(mine, folder: dir, at: at))

        XCTAssertEqual(outcome.failures, [])
        XCTAssertEqual(outcome.removed, [older])
        XCTAssertFalse(VaultFiles.exists(dir.appendingPathComponent(older)))
    }

    func testUnusableFolderWritesNothing() throws {
        let dir = try makeScratchDirectory()
        let missing = dir.appendingPathComponent("missing", isDirectory: true)
        let file = dir.appendingPathComponent("file")
        try touch(file)
        let mine = try seal("x")

        let toMissing = AutoBackupWriter().write(job(mine, folder: missing, at: Date()))
        let toFile = AutoBackupWriter().write(job(mine, folder: file, at: Date()))

        XCTAssertEqual(toMissing.failures, [.folderUnavailable])
        XCTAssertNil(toMissing.written)
        XCTAssertEqual(toFile.failures, [.folderUnavailable])
        XCTAssertFalse(VaultFiles.exists(missing))
        XCTAssertEqual(names(in: dir), ["file"])
    }

    func testRemovedFolderGivesAFailure() throws {
        let dir = try makeScratchDirectory()
        let folder = dir.appendingPathComponent("backups", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let at = BackupDates.at(2026, 11, 20)
        let mine = try seal("x")
        XCTAssertEqual(AutoBackupWriter().write(job(mine, folder: folder, at: at)).written, written(at))
        try FileManager.default.removeItem(at: folder)

        let outcome = AutoBackupWriter().write(job(mine, folder: folder, at: at))

        XCTAssertEqual(outcome.failures, [.folderUnavailable])
        XCTAssertFalse(VaultFiles.exists(folder))
    }

    func testCleanupDeletesRetiredWrapFilesAnyDate() throws {
        let dir = try makeScratchDirectory()
        let at = BackupDates.at(2026, 11, 20, 12)
        let old = try seal("old")
        let mine = try seal("new")
        let stale = try backupBytes(old)
        let doomed = ["tessera-backup-20991231.json", "tessera-backup-20261300.json", day(-1, from: at),
                      day(-400, from: at)]
        for name in doomed { try put(stale, name, in: dir) }
        try put(stale, "notes.json", in: dir)
        try put(try backupBytes(mine), day(-2, from: at), in: dir)
        let record = retiring(old)

        let outcome = AutoBackupWriter().write(job(mine, folder: dir, at: at, record: record))

        XCTAssertEqual(outcome.failures, [])
        XCTAssertEqual(outcome.cleaned, doomed)
        XCTAssertEqual(outcome.cleanupCovered, record.retired)
        XCTAssertEqual(names(in: dir), ["notes.json", day(-2, from: at), day(0, from: at)].sorted())
    }

    func testCleanupKeepsSupersededAndUndecidedFiles() throws {
        let dir = try makeScratchDirectory()
        let at = BackupDates.at(2026, 11, 20, 12)
        let retired = try seal("retired")
        let replaced = try seal("replaced")
        let held = try seal("held")
        let mine = try seal("mine")
        try put(try backupBytes(retired), day(-1, from: at), in: dir)
        try put(try backupBytes(replaced), day(-2, from: at), in: dir)
        try put(try backupBytes(held), day(-3, from: at), in: dir)
        var record = retiring(retired)
        record.superseded = prints(replaced)
        record.undecided = prints(held)

        let outcome = AutoBackupWriter().write(job(mine, folder: dir, at: at, record: record))

        XCTAssertEqual(outcome.failures, [])
        XCTAssertEqual(outcome.cleaned, [day(-1, from: at)])
        XCTAssertEqual(outcome.undecidedFiles, 1)
        XCTAssertTrue(VaultFiles.exists(dir.appendingPathComponent(day(-2, from: at))))
        XCTAssertTrue(VaultFiles.exists(dir.appendingPathComponent(day(-3, from: at))))
    }

    func testCleanupFailureKeepsCleanupOwed() throws {
        let dir = try makeScratchDirectory()
        let at = BackupDates.at(2026, 11, 20, 12)
        let old = try seal("old")
        let mine = try seal("new")
        let stale = [day(-1, from: at), day(-2, from: at)]
        for name in stale { try put(try backupBytes(old), name, in: dir) }
        var record = retiring(old)

        let outcome = AutoBackupWriter(remove: RemovalLog().remover(failing: [stale[0]]))
            .write(job(mine, folder: dir, at: at, record: record))

        XCTAssertEqual(outcome.failures, [.cleanup(failed: [stale[0]])])
        XCTAssertEqual(outcome.cleaned, [stale[1]])
        XCTAssertNil(outcome.cleanupCovered)
        if let covering = outcome.cleanupCovered { record.cleaned(covering: covering) }
        XCTAssertTrue(record.cleanupOwed)

        XCTAssertEqual(chmod(dir.path, 0o300), 0)
        defer { chmod(dir.path, 0o700) }
        let unlisted = AutoBackupWriter().write(job(mine, folder: dir, at: at, record: record, writesDayFile: false))

        XCTAssertEqual(unlisted.failures, [.cleanup(failed: [])])
        XCTAssertNil(unlisted.cleanupCovered)
    }

    func testRotationThenBackupThenWriteKeepsThirty() throws {
        let dir = try makeScratchDirectory()
        let start = BackupDates.at(2026, 11, 20, 12)
        let old = try seal("old")
        let mine = try seal("new")
        for i in 1...35 { try put(try backupBytes(old), day(-i, from: start), in: dir) }
        var record = retiring(old)

        for offset in 0...34 {
            let at = BackupDates.adding(days: offset, to: start)
            let outcome = AutoBackupWriter().write(job(mine, folder: dir, at: at, record: record))
            XCTAssertEqual(outcome.failures, [], "day \(offset)")
            record.backed(written: outcome.writtenFingerprints, digest: outcome.vaultDigest)
            if let covering = outcome.cleanupCovered { record.cleaned(covering: covering) }
            if offset == 0 {
                XCTAssertEqual(names(in: dir), [day(0, from: start)])
                XCTAssertFalse(record.cleanupOwed)
            }
        }

        let left = names(in: dir)
        XCTAssertEqual(left.count, BackupRotation.retention)
        XCTAssertEqual(left.first, day(5, from: start))
        XCTAssertEqual(left.last, day(34, from: start))
        for name in left { XCTAssertEqual(try issuer(at: dir.appendingPathComponent(name)), "new", name) }
    }

    func testCleanupAfterFolderReturns() throws {
        let dir = try makeScratchDirectory()
        let folder = dir.appendingPathComponent("backups", isDirectory: true)
        let away = dir.appendingPathComponent("away", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let at = BackupDates.at(2026, 11, 20, 12)
        let old = try seal("old")
        let mine = try seal("new")
        let stale = [day(-1, from: at), day(-2, from: at)]
        for name in stale { try put(try backupBytes(old), name, in: folder) }
        var record = retiring(old)
        try FileManager.default.moveItem(at: folder, to: away)

        let missing = AutoBackupWriter().write(job(mine, folder: folder, at: at, record: record))

        XCTAssertEqual(missing.failures, [.folderUnavailable])
        XCTAssertNil(missing.cleanupCovered)
        if let covering = missing.cleanupCovered { record.cleaned(covering: covering) }
        XCTAssertTrue(record.cleanupOwed)

        try FileManager.default.moveItem(at: away, to: folder)
        let returned = AutoBackupWriter().write(job(mine, folder: folder, at: at, record: record))

        XCTAssertEqual(returned.failures, [])
        XCTAssertEqual(returned.cleaned, stale)
        XCTAssertEqual(returned.cleanupCovered, record.retired)
        XCTAssertEqual(names(in: folder), [BackupDates.name(at)])
    }

    func testCleanupSkipsFilesThatAreNotVaults() throws {
        let dir = try makeScratchDirectory()
        let elsewhere = try makeScratchDirectory()
        let at = BackupDates.at(2026, 11, 20, 12)
        let old = try seal("old")
        let stale = try backupBytes(old)
        try put(stale, day(-1, from: at), in: dir)
        try touch(dir.appendingPathComponent(day(-2, from: at)))
        try FileManager.default.createDirectory(at: dir.appendingPathComponent(day(-3, from: at), isDirectory: true),
                                                withIntermediateDirectories: false)
        let target = elsewhere.appendingPathComponent("old.json")
        try VaultFiles.write(stale, to: target, mode: 0o600)
        try VaultFiles.symlink(dir.appendingPathComponent(day(-4, from: at)), to: target)
        let record = retiring(old)

        let outcome = AutoBackupWriter().write(job(try seal("new"), folder: dir, at: at, record: record))

        XCTAssertEqual(outcome.failures, [])
        XCTAssertEqual(outcome.cleaned, [day(-1, from: at)])
        XCTAssertEqual(outcome.cleanupCovered, record.retired)
        for i in 2...4 { XCTAssertTrue(VaultFiles.exists(dir.appendingPathComponent(day(-i, from: at))), "day -\(i)") }
        XCTAssertEqual(try Data(contentsOf: target), stale)
    }

    func testCleanupRetriesUnreadableFiles() throws {
        let dir = try makeScratchDirectory()
        let at = BackupDates.at(2026, 11, 20, 12)
        let old = try seal("old")
        let mine = try seal("new")
        let stale = [day(-1, from: at), day(-2, from: at)]
        for name in stale { try put(try backupBytes(old), name, in: dir) }
        let locked = dir.appendingPathComponent(stale[0]).path
        XCTAssertEqual(chmod(locked, 0o000), 0)
        defer { chmod(locked, 0o600) }
        var record = retiring(old)

        let outcome = AutoBackupWriter().write(job(mine, folder: dir, at: at, record: record))

        XCTAssertEqual(outcome.failures, [.cleanup(failed: [], unread: [stale[0]])])
        XCTAssertEqual(outcome.cleaned, [stale[1]])
        XCTAssertNil(outcome.cleanupCovered)
        XCTAssertTrue(VaultFiles.exists(URL(fileURLWithPath: locked)))

        let failing: AutoBackupWriter.Read = { url in
            url.path == locked ? .unreadable(errno: EIO) : AutoBackupWriter.systemRead(url)
        }
        XCTAssertEqual(chmod(locked, 0o600), 0)
        let hooked = AutoBackupWriter(read: failing).write(job(mine, folder: dir, at: at, record: record))

        XCTAssertEqual(hooked.failures, [.cleanup(failed: [], unread: [stale[0]])])
        XCTAssertNil(hooked.cleanupCovered)

        let retried = AutoBackupWriter().write(job(mine, folder: dir, at: at, record: record))

        XCTAssertEqual(retried.failures, [])
        XCTAssertEqual(retried.cleaned, [stale[0]])
        XCTAssertEqual(retried.cleanupCovered, record.retired)
        if let covering = retried.cleanupCovered { record.cleaned(covering: covering) }
        XCTAssertFalse(record.cleanupOwed)
        XCTAssertEqual(names(in: dir), [day(0, from: at)])
    }

    func testCleanupKeepsAFileSwappedInAfterTheRead() throws {
        let dir = try makeScratchDirectory()
        let at = BackupDates.at(2026, 11, 20, 12)
        let old = try seal("old")
        let mine = try seal("new")
        let swappedName = day(-1, from: at)
        try put(try backupBytes(old), swappedName, in: dir)
        try put(try backupBytes(old), day(-2, from: at), in: dir)
        let log = RemovalLog()
        let record = retiring(old)

        let outcome = AutoBackupWriter(remove: log.remover(), read: SwapAfterRead([swappedName]).reader)
            .write(job(mine, folder: dir, at: at, record: record))

        XCTAssertEqual(outcome.failures, [])
        XCTAssertEqual(outcome.cleaned, [day(-2, from: at)])
        XCTAssertNil(outcome.cleanupCovered)
        XCTAssertEqual(try Data(contentsOf: dir.appendingPathComponent(swappedName)), SwapAfterRead.swapped)
        XCTAssertFalse(log.paths.contains(dir.appendingPathComponent(swappedName).path))
    }

    func testRetentionKeepsAFileSwappedInAfterTheRead() throws {
        let dir = try makeScratchDirectory()
        let at = BackupDates.at(2026, 11, 20, 12)
        let mine = try seal("mine")
        for i in 1...31 { try put(try backupBytes(mine), day(-i, from: at), in: dir) }
        let swappedName = day(-31, from: at)

        let outcome = AutoBackupWriter(read: SwapAfterRead([swappedName]).reader).write(job(mine, folder: dir, at: at))

        XCTAssertEqual(outcome.failures, [])
        XCTAssertEqual(outcome.removed, [day(-30, from: at)])
        XCTAssertEqual(try Data(contentsOf: dir.appendingPathComponent(swappedName)), SwapAfterRead.swapped)
    }

    func testRetentionReportsRetiredRemovals() throws {
        let dir = try makeScratchDirectory()
        let at = BackupDates.at(2026, 11, 20, 12)
        let mine = try seal("mine")
        let old = try seal("old")
        let replaced = try seal("replaced")
        for i in 1...29 { try put(try backupBytes(mine), day(-i, from: at), in: dir) }
        try put(try backupBytes(replaced), day(-30, from: at), in: dir)
        try put(try backupBytes(old), day(-31, from: at), in: dir)
        var record = retiring(old)
        record.superseded = prints(replaced)

        let outcome = AutoBackupWriter().write(job(mine, folder: dir, at: at, record: record))

        XCTAssertEqual(outcome.failures, [])
        XCTAssertEqual(outcome.removed, [day(-30, from: at), day(-31, from: at)])
        XCTAssertEqual(outcome.removedRetired, [day(-31, from: at)])
        XCTAssertEqual(outcome.cleaned, [])
        XCTAssertEqual(outcome.cleanupCovered, record.retired)
    }

    func testSweepWithoutCleanupOwedKeepsRetiredFiles() throws {
        let dir = try makeScratchDirectory()
        let at = BackupDates.at(2026, 11, 20, 12)
        let old = try seal("old")
        let held = try seal("held")
        let mine = try seal("mine")
        try put(try backupBytes(old), day(-1, from: at), in: dir)
        try put(try backupBytes(held), day(-2, from: at), in: dir)
        var record = BackupWrapRecord()
        record.retired = prints(old)
        record.undecided = prints(held)
        let log = RemovalLog()

        let outcome = AutoBackupWriter(remove: log.remover()).write(job(mine, folder: dir, at: at, record: record))

        XCTAssertEqual(outcome.failures, [])
        XCTAssertEqual(outcome.cleaned, [])
        XCTAssertNil(outcome.cleanupCovered)
        XCTAssertEqual(outcome.undecidedFiles, 1)
        XCTAssertEqual(log.paths, [])
        XCTAssertEqual(names(in: dir), [day(-2, from: at), day(-1, from: at), day(0, from: at)])
    }

    func testNoRecordDeletesNothing() throws {
        let dir = try makeScratchDirectory()
        let at = BackupDates.at(2026, 11, 20, 12)
        let earlier = try backupBytes(try seal("earlier key"))
        let others = (1...40).map { day(-$0, from: at) }
        for name in others { try put(earlier, name, in: dir) }
        let log = RemovalLog()

        let outcome = AutoBackupWriter(remove: log.remover()).write(job(try seal("mine"), folder: dir, at: at))

        XCTAssertEqual(outcome.failures, [])
        XCTAssertEqual(outcome.written, written(at))
        XCTAssertEqual(outcome.removed, [])
        XCTAssertEqual(outcome.cleaned, [])
        XCTAssertNil(outcome.cleanupCovered)
        XCTAssertEqual(log.paths, [])
        XCTAssertEqual(names(in: dir), (others + [BackupDates.name(at)]).sorted())
    }

    func testCleanupSparesTheVault() throws {
        let at = BackupDates.at(2026, 11, 20, 12)
        var (envelope, dek) = try VaultFiles.makeEnvelope(accounts: [VaultFixture.account("a", issuer: "old")])
        try envelope.addPassphraseWrap(dek: dek, passphrase: passphrase, argon2: TestArgon2())
        let onDisk = try envelope.encoded()
        let mine = try seal("new")
        let record = retiring(envelope)

        let dir = try makeScratchDirectory()
        let vault = dir.appendingPathComponent(day(-5, from: at))
        try VaultFiles.write(onDisk, to: vault, mode: 0o600)
        let direct = AutoBackupWriter().write(job(mine, folder: dir, at: at, record: record, vault: vault))

        XCTAssertEqual(direct.failures, [])
        XCTAssertEqual(direct.cleaned, [])
        XCTAssertEqual(try Data(contentsOf: vault), onDisk)

        let linked = try makeScratchDirectory()
        let elsewhere = try makeScratchDirectory()
        let real = elsewhere.appendingPathComponent("vault.json")
        try VaultFiles.write(onDisk, to: real, mode: 0o600)
        let alias = linked.appendingPathComponent(day(-5, from: at))
        XCTAssertEqual(link(real.path, alias.path), 0)
        let throughLink = AutoBackupWriter().write(job(mine, folder: linked, at: at, record: record, vault: real))

        XCTAssertEqual(throughLink.failures, [])
        XCTAssertEqual(throughLink.cleaned, [])
        XCTAssertTrue(VaultFiles.exists(alias))
        XCTAssertEqual(try Data(contentsOf: real), onDisk)
    }

    func testUndecidedFilesCounted() throws {
        let dir = try makeScratchDirectory()
        let at = BackupDates.at(2026, 11, 20, 12)
        let held = try seal("held")
        let mine = try seal("mine")
        try put(try backupBytes(held), day(-1, from: at), in: dir)
        try put(try backupBytes(held), day(-2, from: at), in: dir)
        try put(try backupBytes(try seal("foreign")), day(-3, from: at), in: dir)
        try put(try backupBytes(mine), day(-4, from: at), in: dir)
        var mixed = try held.passphraseWrapsOnly()
        mixed.wraps += mine.wraps
        try put(try mixed.encoded(), day(-5, from: at), in: dir)
        var record = BackupWrapRecord()
        record.undecided = prints(held)

        let counted = AutoBackupWriter().write(job(mine, folder: dir, at: at, record: record))

        XCTAssertEqual(counted.failures, [])
        XCTAssertEqual(counted.undecidedFiles, 2)
        XCTAssertEqual(counted.cleaned, [])

        let quiet = AutoBackupWriter().write(job(mine, folder: dir, at: at))

        XCTAssertNil(quiet.undecidedFiles)
    }

    func testKeyTestFilePicksNewestCarryingFile() throws {
        let dir = try makeScratchDirectory()
        let at = BackupDates.at(2026, 11, 20, 12)
        let older = try seal("older")
        let newer = try edited(older, issuer: "newer")
        let other = try seal("other")
        try put(try backupBytes(try seal("current")), day(-1, from: at), in: dir)
        try put(try backupBytes(newer), day(-2, from: at), in: dir)
        try put(try backupBytes(older), day(-3, from: at), in: dir)
        try put(try backupBytes(other), day(-4, from: at), in: dir)

        let vault = dir.appendingPathComponent("vault.json")
        let candidate = AutoBackupWriter().keyTestCandidate(folder: dir, vault: vault,
                                                            wraps: prints(other) + prints(older))

        guard case .file(let found) = candidate else { return XCTFail("no candidate") }
        XCTAssertEqual(try found.open(passphrase: passphrase, argon2: TestArgon2()).first?.issuer, "newer")
    }

    func testKeyTestFileSkipsVaultAndUnreadable() throws {
        let dir = try makeScratchDirectory()
        let elsewhere = try makeScratchDirectory()
        let at = BackupDates.at(2026, 11, 20, 12)
        let old = try seal("vault")
        let carrying = try edited(old, issuer: "backup")
        let vault = elsewhere.appendingPathComponent("vault.json")
        try VaultFiles.write(try old.encoded(), to: vault, mode: 0o600)
        XCTAssertEqual(link(vault.path, dir.appendingPathComponent(day(-1, from: at)).path), 0)
        try touch(dir.appendingPathComponent(day(-2, from: at)))
        let target = elsewhere.appendingPathComponent("target.json")
        try VaultFiles.write(try backupBytes(carrying), to: target, mode: 0o600)
        try VaultFiles.symlink(dir.appendingPathComponent(day(-3, from: at)), to: target)
        try put(try backupBytes(carrying), day(-4, from: at), in: dir)
        let reads = ReadLog()

        let candidate = AutoBackupWriter(read: reads.reader).keyTestCandidate(folder: dir, vault: vault,
                                                                              wraps: prints(old))

        guard case .file(let found) = candidate else { return XCTFail("no candidate") }
        XCTAssertEqual(try found.open(passphrase: passphrase, argon2: TestArgon2()).first?.issuer, "backup")
        XCTAssertFalse(reads.paths.contains(dir.appendingPathComponent(day(-1, from: at)).path))
    }

    func testKeyTestFileNone() throws {
        let dir = try makeScratchDirectory()
        let at = BackupDates.at(2026, 11, 20, 12)
        let mine = try seal("mine")
        try put(try backupBytes(mine), day(-1, from: at), in: dir)
        let vault = dir.appendingPathComponent("vault.json")
        let writer = AutoBackupWriter()

        guard case .none = writer.keyTestCandidate(folder: dir, vault: vault, wraps: []) else {
            return XCTFail("no wraps to test")
        }
        guard case .none = writer.keyTestCandidate(folder: dir, vault: vault, wraps: prints(try seal("gone"))) else {
            return XCTFail("no file carries the wrap")
        }
        let missing = dir.appendingPathComponent("missing", isDirectory: true)
        guard case .unlisted = writer.keyTestCandidate(folder: missing, vault: vault, wraps: prints(mine)) else {
            return XCTFail("missing folder")
        }
    }

    func testADayFileOverTheVaultSizeLimitChangesNothing() throws {
        let dir = try makeScratchDirectory()
        let writer = AutoBackupWriter()
        let at = BackupDates.at(2026, 11, 20, 12)
        let first = try seal("first")
        XCTAssertEqual(writer.write(job(first, folder: dir, at: at)).failures, [])
        let dayURL = dir.appendingPathComponent(BackupRotation.fileName(for: at))
        let stale = try plantStaleTemp(".tessera-backup-abc.tmp", in: dir)
        let dayBefore = try Data(contentsOf: dayURL)
        let namesBefore = names(in: dir)
        let bigger = try edited(first, issuer: "a longer issuer than the first")
        let size = try backupBytes(bigger).count
        lowerVaultSizeLimit(to: size - 1)

        let refused = writer.write(job(bigger, folder: dir, at: at))

        XCTAssertEqual(refused.failures, [.tooLarge(size: size, limit: size - 1)])
        XCTAssertNil(refused.written)
        XCTAssertEqual(try Data(contentsOf: dayURL), dayBefore)
        XCTAssertEqual(names(in: dir), namesBefore)
        XCTAssertTrue(VaultFiles.exists(stale))

        DurableFile.limitVaultSize(size)
        let fits = writer.write(job(bigger, folder: dir, at: at))

        XCTAssertEqual(fits.failures, [])
        XCTAssertEqual(fits.written, written(at))
        XCTAssertEqual(try issuer(at: dayURL), "a longer issuer than the first")
    }
}
