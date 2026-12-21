import Foundation
import XCTest
@testable import Tessera

final class BackupWrapRecordTests: XCTestCase {
    private func record(backedUp: [String] = [], superseded: [String] = [], retired: [String] = [],
                        unverified: [String] = [], undecided: [String] = [],
                        cleanupOwed: Bool = false) -> BackupWrapRecord {
        var r = BackupWrapRecord()
        r.backedUp = backedUp
        r.superseded = superseded
        r.retired = retired
        r.unverified = unverified
        r.undecided = undecided
        r.cleanupOwed = cleanupOwed
        return r
    }

    private func assertInvariants(_ r: BackupWrapRecord, current: [String],
                                  file: StaticString = #filePath, line: UInt = #line) {
        let classes = [r.superseded, r.retired, r.unverified, r.undecided]
        for (i, a) in classes.enumerated() {
            XCTAssertEqual(Set(a).count, a.count, "duplicate in class \(i)", file: file, line: line)
            XCTAssertTrue(Set(a).isDisjoint(with: current), "class \(i) holds a current wrap", file: file, line: line)
            XCTAssertTrue(Set(a).isDisjoint(with: r.backedUp), "class \(i) overlaps backedUp", file: file, line: line)
            for b in classes[(i + 1)...] {
                XCTAssertTrue(Set(a).isDisjoint(with: b), "classes overlap", file: file, line: line)
            }
        }
    }

    func testRecordObserveMovesMissingToUnverified() {
        var r = record(backedUp: ["a", "b", "c"])
        r.observe(current: ["a", "d"])
        XCTAssertEqual(r.backedUp, ["a"])
        XCTAssertEqual(Set(r.unverified), ["b", "c"])
        XCTAssertEqual(r.keyTestWraps.sorted(), ["b", "c"])
        assertInvariants(r, current: ["a", "d"])
    }

    func testRecordUnverifiedDoNotBelong() {
        var r = record(backedUp: ["old"])
        r.observe(current: ["new"])
        XCTAssertEqual(r.unverified, ["old"])
        XCTAssertFalse(r.belongs(fileWraps: ["old"], current: ["new"]))
        XCTAssertFalse(r.isUndecided(fileWraps: ["old"], current: ["new"]))
        XCTAssertFalse(r.isCleanupTarget(fileWraps: ["old"], current: ["new"]))
        XCTAssertTrue(r.belongs(fileWraps: ["old", "new"], current: ["new"]))
    }

    func testRecordRetireOwnRotation() {
        var r = record(backedUp: ["old"])
        r.observe(current: ["old"])
        r.retire(removed: ["old"], current: ["new"])
        r.observe(current: ["new"])
        XCTAssertEqual(r.retired, ["old"])
        XCTAssertTrue(r.cleanupOwed)
        XCTAssertEqual(r.backedUp, [])
        XCTAssertTrue(r.isCleanupTarget(fileWraps: ["old"], current: ["new"]))
        XCTAssertTrue(r.belongs(fileWraps: ["old"], current: ["new"]))
        assertInvariants(r, current: ["new"])
    }

    func testRecordRetireWithoutRecord() {
        var r = BackupWrapRecord()
        r.observe(current: ["old"])
        r.retire(removed: ["old"], current: ["new"])
        r.observe(current: ["new"])
        XCTAssertEqual(r.retired, ["old"])
        XCTAssertTrue(r.cleanupOwed)
        var none = BackupWrapRecord()
        none.retire(removed: [], current: ["new"])
        XCTAssertFalse(none.cleanupOwed)
        XCTAssertEqual(none.retired, [])
    }

    func testRecordRetireTakesSuperseded() {
        var r = record(backedUp: ["a"], superseded: ["s"])
        r.observe(current: ["a"])
        r.retire(removed: ["a"], current: ["n"])
        XCTAssertEqual(Set(r.retired), ["a", "s"])
        XCTAssertEqual(r.superseded, [])
        XCTAssertTrue(r.cleanupOwed)
        XCTAssertTrue(r.isCleanupTarget(fileWraps: ["s"], current: ["n"]))
        var onlySuperseded = record(superseded: ["s"])
        onlySuperseded.retire(removed: [], current: ["n"])
        XCTAssertEqual(onlySuperseded.retired, ["s"])
        XCTAssertTrue(onlySuperseded.cleanupOwed)
        assertInvariants(r, current: ["n"])
    }

    func testRecordRetireKeepsUndecided() {
        var r = record(backedUp: ["a"], undecided: ["u1", "u2"])
        r.observe(current: ["a"])
        r.retire(removed: ["a"], current: ["n"])
        XCTAssertEqual(r.undecided, ["u1", "u2"])
        XCTAssertEqual(r.retired, ["a"])
        XCTAssertFalse(r.isCleanupTarget(fileWraps: ["u1"], current: ["n"]))
        XCTAssertTrue(r.isUndecided(fileWraps: ["u1"], current: ["n"]))
        assertInvariants(r, current: ["n"])
    }

    func testRecordRotationKeyTestWraps() {
        XCTAssertEqual(record(unverified: ["u"]).rotationKeyTestWraps, ["u"])
        XCTAssertEqual(record(superseded: ["s"]).rotationKeyTestWraps, ["s"])
        XCTAssertEqual(Set(record(superseded: ["s"], unverified: ["u"]).rotationKeyTestWraps), ["s", "u"])
        XCTAssertEqual(record(backedUp: ["b"], retired: ["r"], undecided: ["d"]).rotationKeyTestWraps, [])
        XCTAssertEqual(record(superseded: ["s"]).keyTestWraps, [])
        XCTAssertEqual(Set(record(superseded: ["s"], unverified: ["u"]).keyTestWraps), ["s", "u"])
    }

    func testRecordKeyTestUnreadable() {
        var withUnverified = record(superseded: ["s"], unverified: ["u"])
        withUnverified.undecidedReported = true
        withUnverified.keyTested(.unreadable)
        XCTAssertEqual(Set(withUnverified.undecided), ["s", "u"])
        XCTAssertEqual(withUnverified.superseded, [])
        XCTAssertEqual(withUnverified.unverified, [])
        XCTAssertFalse(withUnverified.undecidedReported)

        var withoutUnverified = record(superseded: ["s"])
        withoutUnverified.keyTested(.unreadable)
        XCTAssertEqual(withoutUnverified.superseded, ["s"])
        XCTAssertEqual(withoutUnverified.undecided, [])
        withoutUnverified.retire(removed: ["a"], current: ["n"])
        XCTAssertEqual(Set(withoutUnverified.retired), ["a", "s"])
    }

    func testRecordSupersedeOwnRemoval() {
        var r = record(backedUp: ["a", "b"])
        r.observe(current: ["a", "b"])
        r.supersede(removed: ["b"], current: ["a"])
        r.observe(current: ["a"])
        XCTAssertEqual(r.superseded, ["b"])
        XCTAssertEqual(r.backedUp, ["a"])
        XCTAssertEqual(r.retired, [])
        XCTAssertFalse(r.cleanupOwed)
        XCTAssertEqual(r.unverified, [])
        assertInvariants(r, current: ["a"])
    }

    func testRecordSupersededStillBelong() {
        let r = record(superseded: ["s"])
        XCTAssertTrue(r.belongs(fileWraps: ["s"], current: ["n"]))
        XCTAssertFalse(r.isUndecided(fileWraps: ["s"], current: ["n"]))
    }

    func testRecordSupersededNeverCleanupTarget() {
        let r = record(superseded: ["s"], retired: ["r"], cleanupOwed: true)
        XCTAssertFalse(r.isCleanupTarget(fileWraps: ["s"], current: ["n"]))
        XCTAssertTrue(r.isCleanupTarget(fileWraps: ["r"], current: ["n"]))
    }

    func testRecordCleanupSparesFilesWithCurrentWrap() {
        let r = record(retired: ["r"], cleanupOwed: true)
        XCTAssertFalse(r.isCleanupTarget(fileWraps: ["r", "n"], current: ["n"]))
        XCTAssertTrue(r.isCleanupTarget(fileWraps: ["r", "x"], current: ["n"]))
        XCTAssertFalse(r.isCleanupTarget(fileWraps: [], current: ["n"]))
    }

    func testRecordKeyTestOpensSupersedes() {
        var r = record(superseded: ["s"], unverified: ["u"])
        r.keyTested(.opens)
        XCTAssertEqual(Set(r.superseded), ["s", "u"])
        XCTAssertEqual(r.unverified, [])
        XCTAssertEqual(r.undecided, [])
        XCTAssertTrue(r.belongs(fileWraps: ["u"], current: ["n"]))
    }

    func testRecordKeyTestDiffersMakesUndecided() {
        var r = record(superseded: ["s"], unverified: ["u"])
        r.undecidedReported = true
        r.keyTested(.differs)
        XCTAssertEqual(Set(r.undecided), ["s", "u"])
        XCTAssertEqual(r.superseded, [])
        XCTAssertEqual(r.unverified, [])
        XCTAssertFalse(r.undecidedReported)
        XCTAssertTrue(r.isUndecided(fileWraps: ["s"], current: ["n"]))
    }

    func testRecordKeyTestNoFileDropsUnverified() {
        var r = record(superseded: ["s"], unverified: ["u"])
        r.keyTested(.noFile)
        XCTAssertEqual(r.superseded, ["s"])
        XCTAssertEqual(r.unverified, [])
        XCTAssertEqual(r.undecided, [])
        XCTAssertFalse(r.belongs(fileWraps: ["u"], current: ["n"]))
    }

    func testRecordUndecidedDoNotBelong() {
        let r = record(undecided: ["d"])
        XCTAssertFalse(r.belongs(fileWraps: ["d"], current: ["n"]))
        XCTAssertTrue(r.isUndecided(fileWraps: ["d"], current: ["n"]))
        XCTAssertFalse(r.isUndecided(fileWraps: ["d", "n"], current: ["n"]))
        XCTAssertFalse(r.isCleanupTarget(fileWraps: ["d"], current: ["n"]))
    }

    func testRecordDeleteUndecidedRetiresAndOwes() {
        var r = record(retired: ["r"], undecided: ["d1", "d2"])
        r.undecidedFiles = 3
        r.undecidedReported = true
        r.deleteUndecided()
        XCTAssertEqual(r.retired, ["r", "d1", "d2"])
        XCTAssertTrue(r.cleanupOwed)
        XCTAssertEqual(r.undecided, [])
        XCTAssertEqual(r.undecidedFiles, 0)
        XCTAssertFalse(r.undecidedReported)
        XCTAssertTrue(r.isCleanupTarget(fileWraps: ["d1"], current: ["n"]))

        var empty = BackupWrapRecord()
        empty.deleteUndecided()
        XCTAssertFalse(empty.cleanupOwed)
    }

    func testRecordKeepUndecidedForgetsWraps() {
        var r = record(undecided: ["d"])
        r.undecidedFiles = 2
        r.undecidedReported = true
        r.keepUndecided()
        XCTAssertEqual(r.undecided, [])
        XCTAssertEqual(r.undecidedFiles, 0)
        XCTAssertFalse(r.undecidedReported)
        XCTAssertFalse(r.belongs(fileWraps: ["d"], current: ["n"]))
        XCTAssertFalse(r.isUndecided(fileWraps: ["d"], current: ["n"]))
        XCTAssertFalse(r.isCleanupTarget(fileWraps: ["d"], current: ["n"]))
    }

    func testRecordCountedZeroDropsUndecided() {
        var r = record(undecided: ["d"])
        r.counted(undecidedFiles: 2)
        XCTAssertEqual(r.undecidedFiles, 2)
        XCTAssertEqual(r.undecided, ["d"])
        r.undecidedReported = true
        r.counted(undecidedFiles: 0)
        XCTAssertEqual(r.undecidedFiles, 0)
        XCTAssertEqual(r.undecided, [])
        XCTAssertFalse(r.undecidedReported)
    }

    func testRecordReportsOnce() {
        var r = record(unverified: ["u"])
        r.keyTested(.differs)
        r.counted(undecidedFiles: 1)
        XCTAssertTrue(r.needsReport)
        r.markReported()
        XCTAssertFalse(r.needsReport)
        r.counted(undecidedFiles: 2)
        XCTAssertFalse(r.needsReport)
        r.observe(current: ["n"])
        r.backed(written: ["n"], digest: "x")
        XCTAssertFalse(r.needsReport)

        r.unverified = ["v"]
        r.keyTested(.differs)
        XCTAssertTrue(r.needsReport)
        r.markReported()
        r.unverified = ["v"]
        r.keyTested(.differs)
        XCTAssertFalse(r.needsReport)
    }

    func testRecordRebaselineKeepsRetiredAndUndecided() {
        var r = record(backedUp: ["b"], superseded: ["s"], retired: ["r"], unverified: ["u"], undecided: ["d"],
                       cleanupOwed: true)
        r.undecidedFiles = 4
        r.undecidedReported = true
        r.vaultSHA256 = "abc"
        r.rebaseline(current: ["n"])
        XCTAssertEqual(r.backedUp, [])
        XCTAssertEqual(r.superseded, [])
        XCTAssertEqual(r.unverified, [])
        XCTAssertEqual(r.vaultSHA256, "")
        XCTAssertEqual(r.retired, ["r"])
        XCTAssertEqual(r.undecided, ["d"])
        XCTAssertTrue(r.cleanupOwed)
        XCTAssertEqual(r.undecidedFiles, 4)
        XCTAssertTrue(r.undecidedReported)
        XCTAssertTrue(r.needsBackup(digest: "abc"))
    }

    func testRecordReturningWrapLeavesEveryList() {
        let wrap = "w"
        for var r in [record(superseded: [wrap]), record(retired: [wrap], cleanupOwed: true),
                      record(unverified: [wrap]), record(undecided: [wrap])] {
            r.observe(current: [wrap])
            XCTAssertEqual(r.superseded + r.retired + r.unverified + r.undecided, [])
            assertInvariants(r, current: [wrap])
        }
        var backed = record(superseded: ["s"], retired: ["r"], unverified: ["u"], undecided: ["d"])
        backed.backed(written: ["s", "r", "u", "d"], digest: "x")
        XCTAssertEqual(backed.superseded + backed.retired + backed.unverified + backed.undecided, [])
        XCTAssertEqual(backed.backedUp, ["s", "r", "u", "d"])
        XCTAssertEqual(backed.vaultSHA256, "x")
        XCTAssertFalse(backed.needsBackup(digest: "x"))
    }

    func testRecordCleanedClearsOwedOnlyWhenCovered() {
        var r = record(retired: ["a", "b"], cleanupOwed: true)
        r.cleaned(covering: ["a"])
        XCTAssertTrue(r.cleanupOwed)
        r.cleaned(covering: ["a", "b", "c"])
        XCTAssertFalse(r.cleanupOwed)
        XCTAssertEqual(r.retired, ["a", "b"])
    }

    func testRecordCapsKeepOwedAndUndecided() {
        let many = (0..<100).map { "w\($0)" }
        var r = BackupWrapRecord()
        r.supersede(removed: many, current: [])
        XCTAssertEqual(r.superseded, Array(many.suffix(BackupWrapRecord.supersededCap)))

        var owed = BackupWrapRecord()
        owed.retire(removed: many, current: [])
        XCTAssertTrue(owed.cleanupOwed)
        XCTAssertEqual(owed.retired, many)
        owed.cleaned(covering: many)
        XCTAssertEqual(owed.retired, Array(many.suffix(BackupWrapRecord.retiredCap)))

        var missing = record(backedUp: many)
        missing.observe(current: [])
        XCTAssertEqual(missing.unverified, Array(many.suffix(BackupWrapRecord.unverifiedCap)))

        var held = record(unverified: Array(many.prefix(60)))
        held.superseded = Array(many.suffix(30))
        held.keyTested(.differs)
        XCTAssertEqual(held.undecided.count, 90)
        held.observe(current: [])
        XCTAssertEqual(held.undecided.count, 90)
    }

    func testJSONMatchesGoLayout() throws {
        var r = record(backedUp: ["b"], superseded: ["s"], retired: ["r"], unverified: ["u"], undecided: ["d"],
                       cleanupOwed: true)
        r.undecidedFiles = 2
        r.undecidedReported = true
        r.vaultSHA256 = "abc"
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(r)) as? [String: Any])
        XCTAssertEqual(Set(object.keys), ["backed_up", "superseded", "retired", "unverified", "undecided",
                                          "cleanup_owed", "undecided_files", "undecided_reported", "vault_sha256"])
        XCTAssertEqual(object["backed_up"] as? [String], ["b"])
        XCTAssertEqual(object["cleanup_owed"] as? Bool, true)
        XCTAssertEqual(object["undecided_files"] as? Int, 2)
        XCTAssertEqual(object["vault_sha256"] as? String, "abc")

        let go = Data("""
        {"backed_up":["b"],"superseded":["s"],"retired":["r"],"unverified":["u"],"undecided":["d"],\
        "cleanup_owed":true,"undecided_files":2,"undecided_reported":true,"vault_sha256":"abc"}
        """.utf8)
        XCTAssertEqual(try JSONDecoder().decode(BackupWrapRecord.self, from: go), r)
    }

    func testDecodesWithMissingKeys() throws {
        XCTAssertEqual(try JSONDecoder().decode(BackupWrapRecord.self, from: Data("{}".utf8)), BackupWrapRecord())
        let partial = try JSONDecoder().decode(BackupWrapRecord.self,
                                               from: Data(#"{"retired":["r"],"backed_up":null,"x":1}"#.utf8))
        XCTAssertEqual(partial.retired, ["r"])
        XCTAssertEqual(partial.backedUp, [])
        XCTAssertFalse(partial.cleanupOwed)
        XCTAssertEqual(partial.vaultSHA256, "")
    }
}
