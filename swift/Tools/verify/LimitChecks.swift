import Foundation

/// Input limits in `/spec/otpauth.md`: text import keeps the first
/// `maxItemErrors` problems and counts the rest, with the Go core's lines,
/// previews and reasons; one input yields at most `Account.maxPerInput`
/// accounts, and memory past that cap grows only with the input.
func runLimitChecks(_ check: (Bool, String) -> Void) {
    let link = "otpauth://totp/A?secret=JBSWY3DPEHPK3PXP"
    let text = link + "\n" + String(repeating: "nope\n\n", count: InputDetect.maxItemErrors + 30) + link + "\n"
    let report = InputDetect.parseTextReport(text)
    let want = (0..<InputDetect.maxItemErrors).map {
        InputDetect.ItemError(line: 2 + 2 * $0, display: "invalid (4 characters)",
                              reason: "unrecognized input", kind: .unrecognizedInput)
    }
    check(InputDetect.maxItemErrors == 100, "text import keeps 100 problems")
    check(report.accounts.count == 2 && report.errors == want && report.omittedErrors == 30,
          "text import keeps the first problems and counts the rest")

    let short = InputDetect.parseTextReport("nope\n" + link + "\n")
    check(short.errors.count == 1 && short.omittedErrors == 0, "text import counts nothing under the cap")

    let lines = 1 << 20
    let many = InputDetect.parseTextReport(String(repeating: "x\n", count: lines))
    check(many.accounts.isEmpty && many.errors.count == InputDetect.maxItemErrors
              && many.omittedErrors == lines - InputDetect.maxItemErrors
              && many.errors.last?.line == InputDetect.maxItemErrors,
          "text import of \(lines) bad lines keeps \(InputDetect.maxItemErrors) and counts the rest")

    runAccountCapChecks(check)
    for probe in MemoryProbe.allCases { runMemoryCheck(probe, check) }
}

private let tooManyText = "input has more than 100000 accounts"

private func isTooMany(_ report: (accounts: [Account], errors: [InputDetect.ItemError], omittedErrors: Int),
                       line: Int) -> Bool {
    report.accounts.isEmpty && report.omittedErrors == 0 && report.errors.count == 1
        && report.errors[0].kind == .tooManyAccounts && report.errors[0].reason == tooManyText
        && report.errors[0].line == line
}

private func capMigrationLink(params: Int) -> String {
    let param: [UInt8] = [0x0A, 0x0A] + Array("0123456789".utf8) + [0x12, 0x01, 0x61, 0x30, 0x02]
    var payload: [UInt8] = []
    payload.reserveCapacity(params * (param.count + 2))
    for _ in 0..<params { payload += [0x0A, UInt8(param.count)]; payload += param }
    return "otpauth-migration://offline?data="
        + GoURL.escape(Data(payload).base64EncodedString(), .queryComponent)
}

private func runAccountCapChecks(_ check: (Bool, String) -> Void) {
    let cap = Account.maxPerInput
    check(cap == 100_000 && TooManyAccountsError().description == tooManyText
              && Importers.ImporterError.tooManyAccounts.description == tooManyText,
          "the accounts cap is 100000 with the Go core's text")

    let raivo = #"{"issuer":"A","secret":"JBSWY3DPEHPK3PXP","kind":"TOTP"}"#
    let export = { (n: Int) in Data(("[" + Array(repeating: raivo, count: n).joined(separator: ",") + "]").utf8) }
    let atCap = (try? Importers.parse(export(cap)))??.accounts.count
    var pastCap: Error?
    do { _ = try Importers.parse(export(cap + 1)) } catch { pastCap = error }
    check(atCap == cap && pastCap as? Importers.ImporterError == .tooManyAccounts,
          "an export of \(cap + 1) accounts fails with the cap")

    let link = capMigrationLink(params: cap)
    var pastLink: Error?
    do { _ = try Migration.parse(capMigrationLink(params: cap + 1)) } catch { pastLink = error }
    check((try? Migration.parse(link))?.count == cap && pastLink is TooManyAccountsError,
          "a migration link of \(cap + 1) accounts fails with the cap")

    let key = "ZB573K4APD63E6RLD3WAHI3QFZ35RLEP\n"
    check(isTooMany(InputDetect.parseTextReport(String(repeating: key, count: cap + 1)), line: cap + 1),
          "text of \(cap + 1) setup keys fails at line \(cap + 1)")
    check(isTooMany(InputDetect.parseTextReport(link + "\n" + key), line: 2),
          "accounts count across the lines of a text")
}

/// The flag that runs one `MemoryProbe` in a child of the verifier, which
/// prints the probe's input size and the child's peak resident memory.
let memoryProbeFlag = "--memory-probe"

/// A parse whose peak memory is compared at two input sizes: past the
/// accounts cap, or with one group name shared by every account, the growth
/// stays in proportion to the input's growth.
enum MemoryProbe: String, CaseIterable {
    case migrationLink = "migration-link"
    case linesPastTheCap = "lines-past-the-cap"
    case exportPastTheCap = "export-past-the-cap"
    case sharedGroupName = "shared-group-name"

    var scales: (small: Int, large: Int) {
        switch self {
        case .migrationLink: return (2, 8)
        case .linesPastTheCap, .exportPastTheCap: return (2, 6)
        case .sharedGroupName: return (1, 8)
        }
    }

    /// Peak memory growth allowed per byte of input growth.
    var budget: Int { 8 }

    var label: String {
        switch self {
        case .migrationLink: return "a migration link past the cap"
        case .linesPastTheCap: return "link lines past the cap"
        case .exportPastTheCap: return "an export past the cap"
        case .sharedGroupName: return "a group name shared by 200 accounts"
        }
    }

    private func input(scale: Int) -> String {
        let cap = Account.maxPerInput
        switch self {
        case .migrationLink:
            let unit = Data([0x0A, 0x03, 0x0A, 0x01, 0x41, 0x0A, 0x03, 0x0A, 0x01, 0x41, 0x0A, 0x03, 0x0A, 0x01, 0x41])
            return "otpauth-migration://offline?data="
                + String(repeating: GoURL.escape(unit.base64EncodedString(), .queryComponent), count: scale * cap / 3 + 1)
        case .linesPastTheCap:
            return String(repeating: "otpauth://totp/A?secret=JBSWY3DPEHPK3PXP\n", count: scale * cap)
        case .exportPastTheCap:
            let entry = #"{"issuer":"A","secret":"JBSWY3DPEHPK3PXP","kind":"TOTP"}"#
            return "[" + Array(repeating: entry, count: scale * cap).joined(separator: ",") + "]"
        case .sharedGroupName:
            let service = #"{"name":"A","secret":"JBSWY3DPEHPK3PXP","otp":{"tokenType":"TOTP"},"groupId":"g"}"#
            return #"{"groups":[{"id":"g","name":" "# + String(repeating: "g", count: scale << 20) + #" "}],"services":["#
                + Array(repeating: service, count: 200).joined(separator: ",") + "]}"
        }
    }

    /// Builds the input at `scale` and parses it; nil when the parse does not
    /// give the expected result, else the input's size in bytes.
    func run(scale: Int) -> Int? {
        let text = input(scale: scale)
        let report = InputDetect.parseTextReport(text)
        switch self {
        case .migrationLink, .exportPastTheCap:
            guard isTooMany(report, line: 1) else { return nil }
        case .linesPastTheCap:
            guard isTooMany(report, line: Account.maxPerInput + 1) else { return nil }
        case .sharedGroupName:
            guard report.errors.isEmpty, report.accounts.count == 200,
                  report.accounts.allSatisfy({ $0.folder.utf8.count == scale << 20 }) else { return nil }
        }
        return text.utf8.count
    }
}

/// The child's side of `memoryProbeFlag`: runs the probe and prints its input
/// size and this process's peak resident memory in bytes.
func runMemoryProbe(_ name: String, _ scale: String) -> Never {
    guard let probe = MemoryProbe(rawValue: name), let scale = Int(scale), let size = probe.run(scale: scale) else {
        exit(1)
    }
    var usage = rusage()
    guard getrusage(RUSAGE_SELF, &usage) == 0 else { exit(1) }
    #if os(Linux)
    let peak = Int(usage.ru_maxrss) * 1024
    #else
    let peak = Int(usage.ru_maxrss)
    #endif
    print(size, peak)
    exit(0)
}

private func measureProbe(_ probe: MemoryProbe, scale: Int) -> (input: Int, peak: Int)? {
    let child = Process()
    child.executableURL = Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])
    child.arguments = [memoryProbeFlag, probe.rawValue, String(scale)]
    let out = Pipe()
    child.standardOutput = out
    do { try child.run() } catch { return nil }
    let data = out.fileHandleForReading.readDataToEndOfFile()
    child.waitUntilExit()
    let fields = String(decoding: data, as: UTF8.self).split(separator: " ").compactMap {
        Int($0.trimmingCharacters(in: .whitespacesAndNewlines))
    }
    guard child.terminationStatus == 0, fields.count == 2 else { return nil }
    return (fields[0], fields[1])
}

private func runMemoryCheck(_ probe: MemoryProbe, _ check: (Bool, String) -> Void) {
    guard let small = measureProbe(probe, scale: probe.scales.small),
          let large = measureProbe(probe, scale: probe.scales.large) else {
        check(false, "memory of \(probe.label): the probe failed")
        return
    }
    let inputGrowth = large.input - small.input
    let peakGrowth = large.peak - small.peak
    check(peakGrowth <= probe.budget * inputGrowth,
          "memory of \(probe.label): \(inputGrowth) more input bytes raised the peak by \(peakGrowth), "
              + "at most \(probe.budget) times")
}
