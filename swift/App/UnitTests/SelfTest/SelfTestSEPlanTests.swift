import LocalAuthentication
import os
import XCTest
import TesseraCore
@testable import Tessera

final class FakeSelfTestBiometrics: SelfTestBiometrics, Sendable {
    let isAvailable: Bool
    private let calls = OSAllocatedUnfairLock(initialState: 0)

    init(isAvailable: Bool) {
        self.isAvailable = isAvailable
    }

    var callCount: Int { calls.withLock { $0 } }

    func authenticatedContext(reason: String) async throws -> LAContext {
        calls.withLock { $0 += 1 }
        return LAContext()
    }
}

final class FakeSelfTestKeySweep: SelfTestKeySweep, Sendable {
    private let items: InMemoryKeyItemStore?
    private let fault: KeyItemError?
    private let calls = OSAllocatedUnfairLock(initialState: 0)

    init(items: InMemoryKeyItemStore? = nil, fault: KeyItemError? = nil) {
        self.items = items
        self.fault = fault
    }

    var callCount: Int { calls.withLock { $0 } }

    func removeAll() throws(KeyItemError) {
        calls.withLock { $0 += 1 }
        if let fault { throw fault }
        for account in items?.accounts ?? [] { try items?.delete(account: account) }
    }
}

final class SelfTestSEPlanTests: XCTestCase {
    private static let planSteps = [
        "sweep", "entitlement", "create", "read-back", "wrap", "unwrap", "legacy-create", "migrate", "migrate-pending",
        "rotate", "touch-id", "delete", "item-gone", "cleanup",
    ]
    private static let secureEnclaveSteps = planSteps.filter { !["sweep", "entitlement", "cleanup"].contains($0) }

    private struct Run {
        let report: SelfTestSEReport
        let emitted: [String]
        let directory: URL
    }

    private func dependencies(items: any KeyItemStore, sweep: any SelfTestKeySweep, enclaveAvailable: Bool = true,
                              biometrics: FakeSelfTestBiometrics) -> SelfTestSERunner.Dependencies {
        let suiteName = "tessera.tests.selftest.\(UUID().uuidString)"
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("tessera-selftest-tests-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock {
            UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: directory)
        }
        return .init(items: items, sweep: sweep, enclave: SoftwareEnclaveKeyFactory(isAvailable: enclaveAvailable),
                     biometrics: biometrics, argon2: TestArgon2(), suiteName: suiteName, directory: directory,
                     makeTransaction: VaultTransactions.live)
    }

    private func run(items: any KeyItemStore = InMemoryKeyItemStore(), sweep: FakeSelfTestKeySweep = FakeSelfTestKeySweep(),
                     enclaveAvailable: Bool = true,
                     biometrics: FakeSelfTestBiometrics = FakeSelfTestBiometrics(isAvailable: true)) async -> Run {
        let deps = dependencies(items: items, sweep: sweep, enclaveAvailable: enclaveAvailable, biometrics: biometrics)
        let directory = deps.directory
        let runner = SelfTestSERunner(dependencies: deps)
        let emitted = OSAllocatedUnfairLock(initialState: [String]())
        let report = await runner.run { line in emitted.withLock { $0.append(line) } }
        return Run(report: report, emitted: emitted.withLock { $0 }, directory: directory)
    }

    private func stepLines(_ lines: [String]) -> [String: String] {
        var out: [String: String] = [:]
        for line in lines {
            let parts = line.split(separator: " ", maxSplits: 2).map(String.init)
            guard parts.count == 3, Self.planSteps.contains(parts[1]) else { continue }
            out[parts[1]] = parts[2]
        }
        return out
    }

    func testStepsFollowThePlanInOrder() {
        XCTAssertEqual(SelfTestSEStep.allCases.map(\.rawValue), Self.planSteps)
        XCTAssertEqual(SelfTestSEStep.allCases.filter(\.needsSecureEnclave).map(\.rawValue), Self.secureEnclaveSteps)
    }

    func testFullRunPassesEveryStepAndLeavesNothing() async throws {
        let items = InMemoryKeyItemStore()
        let biometrics = FakeSelfTestBiometrics(isAvailable: true)
        let result = await run(items: items, biometrics: biometrics)
        let lines = result.report.lines

        XCTAssertEqual(result.emitted, lines)
        let format = try Regex(#"SELFTEST-SE [a-z-]+ (PASS( \S.*)?|FAIL \S.*|SKIP \S.*)"#)
        for line in lines.dropLast() {
            XCTAssertNotNil(line.wholeMatch(of: format), line)
        }
        XCTAssertEqual(lines.dropLast().map { $0.split(separator: " ")[1] }.map(String.init), Self.planSteps)
        let steps = stepLines(lines)
        for step in Self.planSteps where step != "touch-id" && step != "migrate" && step != "migrate-pending" {
            XCTAssertEqual(steps[step], "PASS", step)
        }
        XCTAssertEqual(steps["migrate"], "PASS rotated")
        XCTAssertEqual(steps["migrate-pending"], "PASS marker set then cleared")
        XCTAssertEqual(steps["touch-id"], "PASS prompts=1")
        XCTAssertEqual(lines.last, "SELFTEST-SE PASS")
        XCTAssertTrue(result.report.passed)
        XCTAssertFalse(lines.contains { $0.hasPrefix("SELFTEST-SE leftovers") })
        XCTAssertEqual(items.accounts, [])
        XCTAssertEqual(biometrics.callCount, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: result.directory.path))
    }

    func testWithoutSecureEnclaveSkipsTheKeySteps() async {
        let biometrics = FakeSelfTestBiometrics(isAvailable: true)
        let result = await run(enclaveAvailable: false, biometrics: biometrics)
        let steps = stepLines(result.report.lines)

        XCTAssertEqual(steps["entitlement"], "PASS")
        for step in Self.secureEnclaveSteps {
            XCTAssertEqual(steps[step], "SKIP no Secure Enclave", step)
        }
        XCTAssertEqual(steps["cleanup"], "PASS")
        XCTAssertEqual(result.report.lines.last, "SELFTEST-SE PASS")
        XCTAssertTrue(result.report.passed)
        XCTAssertEqual(biometrics.callCount, 0)
    }

    func testWithoutTouchIDSkipsOnlyThatStep() async {
        let biometrics = FakeSelfTestBiometrics(isAvailable: false)
        let result = await run(biometrics: biometrics)
        let steps = stepLines(result.report.lines)

        XCTAssertEqual(steps["touch-id"], "SKIP no Touch ID")
        XCTAssertEqual(steps["delete"], "PASS")
        XCTAssertEqual(steps["item-gone"], "PASS")
        XCTAssertEqual(result.report.lines.last, "SELFTEST-SE PASS")
        XCTAssertTrue(result.report.passed)
        XCTAssertEqual(biometrics.callCount, 0)
    }

    func testMissingEntitlementFailsAndSkipsTheRest() async {
        let items = FaultyKeyItemStore()
        items.setFaults { $0.add = .missingEntitlement }
        let result = await run(items: items)
        let lines = result.report.lines
        let steps = stepLines(lines)

        XCTAssertTrue(steps["entitlement"]?.hasPrefix("FAIL ") == true, steps["entitlement"] ?? "")
        for step in Self.secureEnclaveSteps {
            XCTAssertEqual(steps[step], "SKIP after entitlement failed", step)
        }
        XCTAssertEqual(steps["cleanup"], "PASS")
        XCTAssertEqual(Array(lines.suffix(2)), ["SELFTEST-SE leftovers none", "SELFTEST-SE FAIL"])
        XCTAssertFalse(result.report.passed)
    }

    func testItemsThatCannotBeDeletedAreListed() async throws {
        let items = FaultyKeyItemStore()
        items.setFaults { $0.delete = .interactionNotAllowed }
        let result = await run(items: items)
        let lines = result.report.lines
        let steps = stepLines(lines)

        XCTAssertEqual(steps["cleanup"], "FAIL 1 key items left")
        let leftovers = try XCTUnwrap(lines.first { $0.hasPrefix("SELFTEST-SE leftovers ") })
        XCTAssertEqual(items.accounts.count, 1)
        XCTAssertEqual(leftovers, "SELFTEST-SE leftovers \(items.accounts[0])")
        XCTAssertTrue(items.accounts[0].hasPrefix("selftest.probe."))
        XCTAssertEqual(lines.last, "SELFTEST-SE FAIL")
        XCTAssertFalse(result.report.passed)
    }

    func testKeyItemsLeftByAnEarlierRunAreSweptBeforeTheFirstStep() async throws {
        let items = InMemoryKeyItemStore()
        try items.add(KeyItem(data: Data([1]), isRotationPending: false, requiresBiometrics: false),
                      account: "selftest.probe.earlier")
        let sweep = FakeSelfTestKeySweep(items: items)
        let result = await run(items: items, sweep: sweep)

        XCTAssertEqual(result.report.lines.first, "SELFTEST-SE sweep PASS")
        XCTAssertEqual(sweep.callCount, 1)
        XCTAssertEqual(items.accounts, [])
        XCTAssertTrue(result.report.passed)
    }

    func testASweepThatFailsSkipsTheRest() async {
        let result = await run(sweep: FakeSelfTestKeySweep(fault: .missingEntitlement))
        let steps = stepLines(result.report.lines)

        XCTAssertTrue(steps["sweep"]?.hasPrefix("FAIL ") == true, steps["sweep"] ?? "")
        XCTAssertEqual(steps["entitlement"], "SKIP after sweep failed")
        XCTAssertEqual(steps["cleanup"], "PASS")
        XCTAssertEqual(result.report.lines.last, "SELFTEST-SE FAIL")
        XCTAssertFalse(result.report.passed)
    }

    func testRemovingLeftoversClearsKeyItemsDefaultsAndTheFolder() throws {
        let items = InMemoryKeyItemStore()
        try items.add(KeyItem(data: Data([1]), isRotationPending: false, requiresBiometrics: false), account: "a")
        let deps = dependencies(items: items, sweep: FakeSelfTestKeySweep(items: items),
                                biometrics: FakeSelfTestBiometrics(isAvailable: true))
        let defaults = try XCTUnwrap(UserDefaults(suiteName: deps.suiteName))
        defaults.set(true, forKey: "registered")
        try FileManager.default.createDirectory(at: deps.directory, withIntermediateDirectories: true)
        try Data([1]).write(to: deps.directory.appendingPathComponent("vault.json"))

        XCTAssertEqual(SelfTestSERunner(dependencies: deps).removeLeftovers(), .pass(nil))
        XCTAssertEqual(items.accounts, [])
        XCTAssertNil(UserDefaults(suiteName: deps.suiteName)?.object(forKey: "registered"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: deps.directory.path))
    }

    func testDetailsStayOnOneLine() {
        XCTAssertEqual(SelfTestSERunner.line("wrap", .fail("first\nsecond")), "SELFTEST-SE wrap FAIL first second")
        XCTAssertEqual(SelfTestSERunner.line("wrap", .fail("")), "SELFTEST-SE wrap FAIL unknown")
        XCTAssertEqual(SelfTestSERunner.line("wrap", .pass("")), "SELFTEST-SE wrap PASS")
        XCTAssertEqual(SelfTestSERunner.line("wrap", .skip(" \n ")), "SELFTEST-SE wrap SKIP unknown")
    }

    @MainActor
    func testTheRunStartsWithoutHoldingTheMainActorAndMayHopToIt() async {
        let finished = expectation(description: "finished")
        let statuses = OSAllocatedUnfairLock(initialState: [Int32]())
        let hops = OSAllocatedUnfairLock(initialState: 0)

        let events = OSAllocatedUnfairLock(initialState: [String]())

        SelfTestSE.launch(timeoutSeconds: 50, run: {
            await MainActor.run { hops.withLock { $0 += 1 } }
            return true
        }, cleanup: {
            events.withLock { $0.append("cleanup") }
            return []
        }, finish: { status in
            statuses.withLock { $0.append(status) }
            finished.fulfill()
        })
        XCTAssertEqual(hops.withLock { $0 }, 0, "launch returns before the run reaches the main actor")

        await fulfillment(of: [finished], timeout: 20)
        XCTAssertEqual(hops.withLock { $0 }, 1)
        XCTAssertEqual(statuses.withLock { $0 }, [0])
        XCTAssertEqual(events.withLock { $0 }, [])
    }

    func testAFailedRunEndsWithStatusOne() async {
        let finished = expectation(description: "finished")
        let statuses = OSAllocatedUnfairLock(initialState: [Int32]())

        SelfTestSE.launch(timeoutSeconds: 50, run: { false }, cleanup: { [] }, finish: { status in
            statuses.withLock { $0.append(status) }
            finished.fulfill()
        })

        await fulfillment(of: [finished], timeout: 20)
        XCTAssertEqual(statuses.withLock { $0 }, [1])
    }

    func testARunWithNoResultCleansUpAndFailsAtTheTimeoutAndEndsOnce() async throws {
        let finished = expectation(description: "finished")
        let events = OSAllocatedUnfairLock(initialState: [String]())

        SelfTestSE.launch(timeoutSeconds: 1, run: {
            try? await Task.sleep(for: .seconds(3))
            return true
        }, cleanup: {
            events.withLock { $0.append("cleanup") }
            return []
        }, finish: { status in
            events.withLock { $0.append("finish \(status)") }
            finished.fulfill()
        })

        await fulfillment(of: [finished], timeout: 20)
        try await Task.sleep(for: .seconds(4))
        XCTAssertEqual(events.withLock { $0 }, ["cleanup", "finish 1"])
    }
}
