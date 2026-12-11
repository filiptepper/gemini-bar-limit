import Foundation
import CryptoKit

// Minimal test harness matching claude-bar-limit style (no XCTest dependency needed).

var passed = 0
var failed = 0

func expect(_ condition: @autoclosure () -> Bool, _ message: String, file: String = #file, line: Int = #line) {
    if condition() {
        passed += 1
    } else {
        failed += 1
        fputs("FAIL [\(URL(fileURLWithPath: file).lastPathComponent):\(line)] \(message)\n", stderr)
    }
}

func expectEqual<T: Equatable>(_ actual: T, _ expected: T, _ message: String = "", file: String = #file, line: Int = #line) {
    if actual == expected {
        passed += 1
    } else {
        failed += 1
        let prefix = message.isEmpty ? "" : "\(message): "
        fputs("FAIL [\(URL(fileURLWithPath: file).lastPathComponent):\(line)] \(prefix)expected \(expected), got \(actual)\n", stderr)
    }
}

let fixturesDir: String = {
    if CommandLine.arguments.count > 1 { return CommandLine.arguments[1] }
    return FileManager.default.currentDirectoryPath + "/Tests/Fixtures"
}()

func loadFixture(_ name: String) -> String {
    let url = URL(fileURLWithPath: fixturesDir).appendingPathComponent(name)
    guard let text = try? String(contentsOf: url, encoding: .utf8) else {
        fatalError("Missing fixture: \(url.path)")
    }
    return text
}

// MARK: - Parser tests

func testParser() {
    let full = try? UsageParser.parse(loadFixture("usage_full.json"))
    expect(full != nil, "usage_full.json should parse")
    if let full {
        expectEqual(full.groups.count, 2, "two groups")
        expectEqual(full.groups[0].name, "Gemini Models")
        expectEqual(full.groups[0].buckets.map(\.id), ["gemini-5h", "gemini-weekly"], "5h sorted before weekly")
        expectEqual(full.geminiFiveHour?.percentRemaining, 77)
        expectEqual(full.geminiFiveHour?.percentUsed, 23)
        expect(full.geminiFiveHour?.resetDate != nil, "active 5h bucket has resetDate")
        expectEqual(full.geminiWeekly?.percentRemaining, 78)
        expectEqual(full.geminiWeekly?.percentUsed, 22)
        expect(full.geminiWeekly?.resetDate != nil, "active weekly bucket has resetDate")

        let thirdParty = full.groups[1]
        expectEqual(thirdParty.name, "Claude and GPT models")
        expectEqual(thirdParty.buckets.map(\.id), ["3p-5h", "3p-weekly"])
        expect(thirdParty.buckets.allSatisfy { $0.resetDate == nil }, "epoch-0 reset_time maps to nil")
        expect(thirdParty.buckets.allSatisfy { $0.percentUsed == 0 }, "unused 3p buckets are 0% used")
    }

    let free = try? UsageParser.parse(loadFixture("usage_free_weekly_only.json"))
    expect(free != nil, "usage_free_weekly_only.json should parse")
    if let free {
        expect(free.geminiFiveHour == nil, "no 5h bucket on free plan")
        expectEqual(free.geminiWeekly?.percentUsed, 35)
        expect(free.geminiWeekly?.resetDate != nil, "fractional ISO8601 reset_time should parse")
        expectEqual(free.primaryBucket(mode: .gemini5h)?.id, "gemini-weekly", "gemini5h mode falls back to weekly")
    }

    let exhausted = try? UsageParser.parse(loadFixture("usage_exhausted.json"))
    expect(exhausted != nil, "usage_exhausted.json should parse")
    if let exhausted {
        expectEqual(exhausted.geminiFiveHour?.percentUsed, 100)
        expectEqual(exhausted.geminiFiveHour?.percentRemaining, 0)
        expectEqual(exhausted.primaryBucket(mode: .geminiHighest)?.id, "gemini-5h")
    }

    do {
        _ = try UsageParser.parse(loadFixture("usage_error_auth.json"))
        expect(false, "usage_error_auth.json should throw")
    } catch let err as UsageParseError {
        if case .cliError(let msg) = err {
            expect(msg.contains("authentication"), "cliError should carry error message")
        } else {
            expect(false, "expected cliError, got \(err)")
        }
    } catch {
        expect(false, "unexpected error \(error)")
    }

    do {
        _ = try UsageParser.parse(loadFixture("usage_changed_format.json"))
        expect(false, "usage_changed_format.json should throw")
    } catch let err as UsageParseError {
        expectEqual(err, .noUsageData)
    } catch {
        expect(false, "unexpected error \(error)")
    }

    do {
        _ = try UsageParser.parse("not json at all")
        expect(false, "invalid json should throw")
    } catch let err as UsageParseError {
        expectEqual(err, .invalidJSON)
    } catch {
        expect(false, "unexpected error \(error)")
    }

    do {
        _ = try UsageParser.parse(#"{"status":"SUCCESS","command":{"name":"usage","data":{"groups":[{"name":"G","buckets":[{"id":"x"}]}]}}}"#)
        expect(false, "schema mismatch should throw")
    } catch let err as UsageParseError {
        expectEqual(err, .unexpectedFormat)
    } catch {
        expect(false, "unexpected error \(error)")
    }

    // Tie-breaker for geminiHighest prefers 5h (first sorted bucket)
    let tiedReport = UsageReport(groups: [
        UsageGroup(name: "Gemini Models", buckets: [
            UsageBucket(id: "gemini-weekly", name: "Weekly", window: "weekly", remainingFraction: 0.4),
            UsageBucket(id: "gemini-5h", name: "5h", window: "5h", remainingFraction: 0.4),
        ])
    ])
    expectEqual(tiedReport.primaryBucket(mode: .geminiHighest)?.id, "gemini-5h")
}

// MARK: - Locator & Service tests

func testLocatorAndService() {
    let home = "/Users/tester"
    let foundLocal = AgyLocator.find(
        home: home,
        pathEnv: "/usr/bin:/bin",
        customPath: "/custom/agy",
        isExecutable: { $0 == "\(home)/.local/bin/agy" }
    )
    expectEqual(foundLocal?.path, "\(home)/.local/bin/agy")

    let foundCustom = AgyLocator.find(
        home: home,
        pathEnv: "/usr/bin:/bin",
        customPath: "/custom/agy",
        isExecutable: { $0 == "/custom/agy" }
    )
    expectEqual(foundCustom?.path, "/custom/agy")

    let foundNone = AgyLocator.find(
        home: home,
        pathEnv: "/usr/bin:/bin",
        customPath: nil,
        isExecutable: { _ in false }
    )
    expect(foundNone == nil, "no executable returns nil")

    let now = Date(timeIntervalSince1970: 1_796_640_000)

    // Noisy stderr alongside valid stdout JSON should still succeed
    let noisyOK = GeminiUsageService.interpret(
        ProcessResult(
            status: 0,
            stdout: loadFixture("usage_full.json"),
            stderr: "Fetching available quotas...\nwarning: minor notice\n",
            timedOut: false,
            truncated: false,
            launchError: nil
        ),
        now: now
    )
    if case .success(let r) = noisyOK {
        expectEqual(r.geminiFiveHour?.percentUsed, 23)
    } else {
        expect(false, "noisy stderr + valid stdout should succeed")
    }

    let authErr = GeminiUsageService.interpret(
        ProcessResult(status: 1, stdout: loadFixture("usage_error_auth.json"), stderr: "", timedOut: false, truncated: false, launchError: nil),
        now: now
    )
    expectEqual(authErr, .failure(.notAuthenticated))

    let offlineErr = GeminiUsageService.interpret(
        ProcessResult(status: 1, stdout: "", stderr: "Post https://cloudcode-pa.googleapis.com: dial tcp: lookup cloudcode-pa.googleapis.com: no such host", timedOut: false, truncated: false, launchError: nil),
        now: now
    )
    expectEqual(offlineErr, .failure(.offline))

    let timedOutErr = GeminiUsageService.interpret(
        ProcessResult(status: nil, stdout: "", stderr: "", timedOut: true, truncated: false, launchError: nil),
        now: now
    )
    expectEqual(timedOutErr, .failure(.timedOut))

    let launchErr = GeminiUsageService.interpret(
        ProcessResult(status: nil, stdout: "", stderr: "", timedOut: false, truncated: false, launchError: "Permission denied"),
        now: now
    )
    expectEqual(launchErr, .failure(.launchFailed("Permission denied")))

    let exitErr = GeminiUsageService.interpret(
        ProcessResult(status: 2, stdout: "", stderr: "unexpected crash", timedOut: false, truncated: false, launchError: nil),
        now: now
    )
    expectEqual(exitErr, .failure(.processFailed(status: 2)))

    let byokErr = GeminiUsageService.interpret(
        ProcessResult(status: 0, stdout: loadFixture("usage_changed_format.json"), stderr: "Using personal API key (BYOK)", timedOut: false, truncated: false, launchError: nil),
        now: now
    )
    expectEqual(byokErr, .failure(.noSubscriptionData))

    let changedErr = GeminiUsageService.interpret(
        ProcessResult(status: 0, stdout: loadFixture("usage_changed_format.json"), stderr: "", timedOut: false, truncated: false, launchError: nil),
        now: now
    )
    expectEqual(changedErr, .failure(.unexpectedFormat))

    let cancelledErr = GeminiUsageService.interpret(
        ProcessResult(status: nil, stdout: "", stderr: "", timedOut: false, truncated: false, launchError: nil, cancelled: true),
        now: now
    )
    expectEqual(cancelledErr, .failure(.cancelled))
}

final class SpyRunner: ProcessRunning, @unchecked Sendable {
    var invocations = 0
    var lastEnvironment: [String: String] = [:]
    var nextResult: ProcessResult

    init(nextResult: ProcessResult) {
        self.nextResult = nextResult
    }

    func run(
        executable: URL,
        arguments: [String],
        environment: [String: String],
        workingDirectory: URL,
        timeout: TimeInterval,
        maxOutputBytes: Int
    ) async -> ProcessResult {
        invocations += 1
        lastEnvironment = environment
        return nextResult
    }
}

func testServiceFetchAndCancellation() async {
    let exeURL = URL(fileURLWithPath: "/usr/bin/true")

    // Unreachable network skips spawning agy completely
    let spyOffline = SpyRunner(nextResult: ProcessResult(status: 0, stdout: loadFixture("usage_full.json"), stderr: "", timedOut: false, truncated: false, launchError: nil))
    let offlineSvc = GeminiUsageService(
        runner: spyOffline,
        locate: { exeURL },
        checkReachability: { false }
    )
    let offlineRes = await offlineSvc.fetch()
    expectEqual(offlineRes, .failure(.offline))
    expectEqual(spyOffline.invocations, 0, "unreachable network must not spawn agy")

    // Reachable network runs agy with CI=true
    let spyOnline = SpyRunner(nextResult: ProcessResult(status: 0, stdout: loadFixture("usage_full.json"), stderr: "", timedOut: false, truncated: false, launchError: nil))
    let onlineSvc = GeminiUsageService(
        runner: spyOnline,
        locate: { exeURL },
        checkReachability: { true }
    )
    let onlineRes = await onlineSvc.fetch()
    if case .success(let report) = onlineRes {
        expectEqual(report.geminiFiveHour?.percentUsed, 23)
    } else {
        expect(false, "reachable fetch should succeed")
    }
    expectEqual(spyOnline.invocations, 1)
    expectEqual(spyOnline.lastEnvironment["CI"], "true")

    // SystemProcessRunner task cancellation terminates child quickly with cancelled == true
    let runner = SystemProcessRunner()
    let startedAt = Date()
    let task = Task {
        await runner.run(
            executable: URL(fileURLWithPath: "/bin/sleep"),
            arguments: ["10"],
            environment: [:],
            workingDirectory: URL(fileURLWithPath: "/tmp"),
            timeout: 15,
            maxOutputBytes: 4096
        )
    }
    try? await Task.sleep(nanoseconds: 50_000_000)
    task.cancel()
    let cancelResult = await task.value
    let elapsed = Date().timeIntervalSince(startedAt)
    expectEqual(cancelResult.cancelled, true, "task cancellation sets cancelled == true")
    expect(elapsed < 1.5, "cancelled child process should finish in <1.5s, took \(elapsed)s")

    // SystemProcessRunner hard timeout kills hung child and sets timedOut == true
    let timeoutResult = await runner.run(
        executable: URL(fileURLWithPath: "/bin/sleep"),
        arguments: ["10"],
        environment: [:],
        workingDirectory: URL(fileURLWithPath: "/tmp"),
        timeout: 0.2,
        maxOutputBytes: 4096
    )
    expectEqual(timeoutResult.timedOut, true, "hung child hits hard timeout")

    // SystemProcessRunner keeps stdout and stderr streams isolated
    let splitResult = await runner.run(
        executable: URL(fileURLWithPath: "/bin/sh"),
        arguments: ["-c", "echo out_payload; echo err_noise >&2"],
        environment: [:],
        workingDirectory: URL(fileURLWithPath: "/tmp"),
        timeout: 5,
        maxOutputBytes: 4096
    )
    expectEqual(splitResult.status, 0)
    expect(splitResult.stdout.contains("out_payload") && !splitResult.stdout.contains("err_noise"), "stdout stays isolated")
    expect(splitResult.stderr.contains("err_noise"), "stderr captured separately")
}

// MARK: - Store tests

final class MockService: UsageFetching, @unchecked Sendable {
    var next: Result<UsageReport, UsageError>
    init(_ next: Result<UsageReport, UsageError>) { self.next = next }
    func fetch() async -> Result<UsageReport, UsageError> { next }
}

@MainActor
func testStore() async {
    let suiteName = "dev.local.geminibarlimit.tests.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let now = Date(timeIntervalSince1970: 1_796_640_000)
    var alerts: [AlertLevel] = []

    let reportNormal = try! UsageParser.parse(loadFixture("usage_full.json"))
    let mock = MockService(.success(reportNormal))
    let store = UsageStore(service: mock, defaults: defaults, clock: { now }, playAlert: { alerts.append($0) })

    expectEqual(store.menuBarTitle(at: now), "G: ?%")
    expectEqual(store.isStale(at: now), false)

    await store.refresh()
    expectEqual(store.menuBarTitle(at: now), "G: 23%")
    expectEqual(store.consecutiveFailures, 0)
    expectEqual(store.nextDelay, 60)

    store.showRemaining = true
    expectEqual(store.menuBarTitle(at: now), "G: 77%")
    store.showRemaining = false

    // Mode switching
    store.menuBarMode = .geminiWeekly
    expectEqual(store.menuBarTitle(at: now), "G: 22%")
    store.menuBarMode = .gemini5h
    expectEqual(store.menuBarTitle(at: now), "G: 23%")

    // Alerts
    store.soundAlerts = true
    store.colorAlerts = true
    let report82 = UsageReport(groups: [
        UsageGroup(name: "Gemini Models", buckets: [
            UsageBucket(id: "gemini-5h", name: "5h", window: "5h", remainingFraction: 0.18, resetDate: now.addingTimeInterval(3600)),
            UsageBucket(id: "gemini-weekly", name: "Weekly", window: "weekly", remainingFraction: 0.50, resetDate: now.addingTimeInterval(86400)),
        ])
    ])
    mock.next = .success(report82)
    await store.refresh()
    expectEqual(alerts, [.warning])
    expectEqual(store.titleAlertLevel, .warning)

    // Same level does not re-fire
    await store.refresh()
    expectEqual(alerts, [.warning])

    // Crosses 95%
    let report96 = UsageReport(groups: [
        UsageGroup(name: "Gemini Models", buckets: [
            UsageBucket(id: "gemini-5h", name: "5h", window: "5h", remainingFraction: 0.04, resetDate: now.addingTimeInterval(3600)),
        ])
    ])
    mock.next = .success(report96)
    await store.refresh()
    expectEqual(alerts, [.warning, .critical])
    expectEqual(store.titleAlertLevel, .critical)

    // Resets back to normal, then crosses warning again
    mock.next = .success(reportNormal)
    await store.refresh()
    expectEqual(store.announcedLevel, .normal)
    mock.next = .success(report82)
    await store.refresh()
    expectEqual(alerts, [.warning, .critical, .warning])

    store.colorAlerts = false
    expectEqual(store.titleAlertLevel, .normal)

    // Staleness: nil resetDate is NOT stale; age > 180s IS stale; past resetDate IS stale
    let nilResetReport = UsageReport(groups: [
        UsageGroup(name: "Gemini Models", buckets: [
            UsageBucket(id: "gemini-5h", name: "5h", window: "5h", remainingFraction: 0.9, resetDate: nil)
        ])
    ])
    mock.next = .success(nilResetReport)
    await store.refresh()
    expectEqual(store.isStale(at: now.addingTimeInterval(60)), false)
    expectEqual(store.isStale(at: now.addingTimeInterval(181)), true)

    let soonResetReport = UsageReport(groups: [
        UsageGroup(name: "Gemini Models", buckets: [
            UsageBucket(id: "gemini-5h", name: "5h", window: "5h", remainingFraction: 0.9, resetDate: now.addingTimeInterval(30))
        ])
    ])
    mock.next = .success(soonResetReport)
    await store.refresh()
    expectEqual(store.isStale(at: now.addingTimeInterval(29)), false)
    expectEqual(store.isStale(at: now.addingTimeInterval(31)), true)

    // Backoff on consecutive failures
    mock.next = .failure(.offline)
    await store.refresh()
    expectEqual(store.consecutiveFailures, 1)
    expectEqual(store.nextDelay, 120)
    expectEqual(store.isStale(at: now), true)
    expectEqual(store.menuBarTitle(at: now), "G: 10% ⚠︎")

    await store.refresh()
    expectEqual(store.nextDelay, 240)
    await store.refresh()
    expectEqual(store.nextDelay, 480)
    await store.refresh()
    expectEqual(store.nextDelay, 600)
}

final class SlowCancellableService: UsageFetching, @unchecked Sendable {
    var cancelledCount = 0
    var fetchCount = 0
    let delayNs: UInt64

    init(delayNs: UInt64 = 5_000_000_000) {
        self.delayNs = delayNs
    }

    func fetch() async -> Result<UsageReport, UsageError> {
        fetchCount += 1
        do {
            try await Task.sleep(nanoseconds: delayNs)
            return .failure(.timedOut)
        } catch {
            cancelledCount += 1
            return .failure(.cancelled)
        }
    }
}

@MainActor
func testStoreLifecycle() async {
    let suiteName = "dev.local.geminibarlimit.tests.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let now = Date(timeIntervalSince1970: 1_796_640_000)
    let slow = SlowCancellableService()
    let store = UsageStore(service: slow, defaults: defaults, clock: { now })

    // Pausing cancels an in-flight slow fetch without setting lastError or incrementing consecutiveFailures
    let refreshTask = Task { await store.refresh() }
    try? await Task.sleep(nanoseconds: 30_000_000)
    expectEqual(store.refreshing, true)
    store.pause(reason: .systemSleep)
    await refreshTask.value
    expectEqual(store.refreshing, false)
    expectEqual(store.lastError == nil, true, "cancelled fetch must not set lastError")
    expectEqual(store.consecutiveFailures, 0, "cancelled fetch must not increment consecutiveFailures")
    expectEqual(slow.cancelledCount, 1)

    // Dark Wake & multi-reason pause/resume + non-shrinking wakeGraceUntil
    store.pause(reason: .screenSleep)
    expectEqual(store.isPaused, true)

    store.resume(reason: .systemSleep, settleDelay: 15)
    expectEqual(store.isPaused, true, "still paused due to screenSleep")
    expectEqual(store.wakeGraceUntil, now.addingTimeInterval(15))

    // Shorter settleDelay must not shrink an existing longer wakeGraceUntil
    store.pause(reason: .screenLocked)
    store.resume(reason: .screenLocked, settleDelay: 5)
    expectEqual(store.wakeGraceUntil, now.addingTimeInterval(15))

    store.resume(reason: .screenSleep, settleDelay: 5)
    expectEqual(store.isPaused, false)
    expectEqual(store.wakeGraceUntil, now.addingTimeInterval(15))

    // Manual refreshNow() clears wakeGraceUntil immediately and deduplicates concurrent refreshes
    let shortSlow = SlowCancellableService(delayNs: 120_000_000)
    let dedupeStore = UsageStore(service: shortSlow, defaults: defaults, clock: { now })
    dedupeStore.pause(reason: .systemSleep)
    dedupeStore.resume(reason: .systemSleep, settleDelay: 15)
    expectEqual(dedupeStore.wakeGraceUntil, now.addingTimeInterval(15))
    dedupeStore.refreshNow()
    expect(dedupeStore.wakeGraceUntil == nil, "refreshNow clears wakeGraceUntil")
    await dedupeStore.refresh()
    expectEqual(shortSlow.fetchCount, 1, "overlapping refresh calls are deduplicated")
}

// MARK: - Formatting tests (critical reset boundaries)

func testFormatting() {
    let base = Date(timeIntervalSince1970: 1_796_640_000)
    let noResetBucket = UsageBucket(id: "3p-5h", name: "Five Hour Limit Remaining", window: "5h", remainingFraction: 1.0, resetDate: nil)
    expect(Formatting.resetLine(for: noResetBucket, now: base) == nil, "nil resetDate produces nil resetLine")

    let pastBucket = UsageBucket(id: "gemini-5h", name: "Five Hour Limit Remaining", window: "5h", remainingFraction: 0.5, resetDate: base.addingTimeInterval(-10))
    expectEqual(Formatting.resetLine(for: pastBucket, now: base), "Reset time has passed")

    let futureBucket = UsageBucket(id: "gemini-5h", name: "Five Hour Limit Remaining", window: "5h", remainingFraction: 0.5, resetDate: base.addingTimeInterval(3660))
    let line = Formatting.resetLine(for: futureBucket, now: base, locale: Locale(identifier: "en_US_POSIX"), timeZone: TimeZone(secondsFromGMT: 0)!)
    expect(line?.hasPrefix("Resets in 1h 1m (") == true, "future resetLine includes countdown and time, got \(line ?? "nil")")
}

// MARK: - Updater tests

@MainActor
func testUpdater() async {
    expect(SemVer("v0.2.0")! > SemVer("0.1.0")!, "v0.2.0 > 0.1.0")
    expect(SemVer("0.10.0")! > SemVer("0.2.0")!, "0.10.0 > 0.2.0")
    expect(SemVer("bad") == nil, "invalid semver rejected")

    let current = SemVer(major: 0, minor: 1, patch: 0)
    let newerStr = """
    {
      "tag_name": "v0.2.0",
      "draft": false,
      "prerelease": false,
      "html_url": "https://github.com/filiptepper/gemini-bar-limit/releases/tag/v0.2.0",
      "assets": [
        {"name": "GeminiBarLimit-0.2.0-macOS.zip", "browser_download_url": "https://example.com/GeminiBarLimit-0.2.0-macOS.zip"},
        {"name": "GeminiBarLimit-0.2.0-macOS.zip.sha256", "browser_download_url": "https://example.com/GeminiBarLimit-0.2.0-macOS.zip.sha256"}
      ]
    }
    """
    let newerJSON = Data(newerStr.utf8)
    let selected = try? AppUpdater.selectRelease(from: newerJSON, currentVersion: current)
    expectEqual(selected?.version, SemVer("0.2.0")!)
    expectEqual(selected?.zipURL.lastPathComponent, "GeminiBarLimit-0.2.0-macOS.zip")

    let draftJSON = Data(newerStr.replacingOccurrences(of: "\"draft\": false", with: "\"draft\": true").utf8)
    expect((try? AppUpdater.selectRelease(from: draftJSON, currentVersion: current)) ?? nil == nil, "draft release ignored")

    let olderJSON = Data(newerStr.replacingOccurrences(of: "v0.2.0", with: "v0.1.0").utf8)
    expect((try? AppUpdater.selectRelease(from: olderJSON, currentVersion: current)) ?? nil == nil, "same/older version ignored")

    let missingShaJSON = """
    {
      "tag_name": "v0.2.0",
      "draft": false,
      "prerelease": false,
      "html_url": "https://github.com/filiptepper/gemini-bar-limit/releases/tag/v0.2.0",
      "assets": [
        {"name": "GeminiBarLimit-0.2.0-macOS.zip", "browser_download_url": "https://example.com/GeminiBarLimit-0.2.0-macOS.zip"}
      ]
    }
    """.data(using: .utf8)!
    expect((try? AppUpdater.selectRelease(from: missingShaJSON, currentVersion: current)) ?? nil == nil, "missing sha256 asset ignored")

    // SHA-256 verification
    let payload = Data("gemini-bar-limit-zip-bytes".utf8)
    let digestHex = SHA256.hash(data: payload).map { String(format: "%02x", $0) }.joined()
    let shaFile = "\(digestHex)  GeminiBarLimit-0.2.0-macOS.zip\n"
    let parsedHex = AppUpdater.parseSHA256(shaFile)
    expectEqual(parsedHex, digestHex)
    expectEqual(AppUpdater.verifySHA256(data: payload, expectedHex: parsedHex!), true)
    expectEqual(AppUpdater.verifySHA256(data: Data("tampered".utf8), expectedHex: parsedHex!), false)
    expect(AppUpdater.parseSHA256("not-a-hash  file.zip") == nil, "short/non-hex sha rejected")

    // Install mode classification
    expectEqual(
        AppUpdater.installMode(bundleURL: URL(fileURLWithPath: "/Applications/GeminiBarLimit.app"), isWritable: { _ in true }),
        .selfReplace
    )
    expectEqual(
        AppUpdater.installMode(bundleURL: URL(fileURLWithPath: "/Applications/GeminiBarLimit.app"), isWritable: { _ in false }),
        .manual
    )
    expectEqual(
        AppUpdater.installMode(bundleURL: URL(fileURLWithPath: "/opt/homebrew/Caskroom/gemini-bar-limit/0.1.0/GeminiBarLimit.app"), isWritable: { _ in true }),
        .homebrew
    )
    expectEqual(
        AppUpdater.installMode(bundleURL: URL(fileURLWithPath: "/tmp/tests"), isWritable: { _ in true }),
        .manual
    )

    // Notify-only default (autoInstall == false) sets availableRelease without failing
    let suiteName = "dev.local.geminibarlimit.updatertests.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defer { defaults.removePersistentDomain(forName: suiteName) }
    let updater = AppUpdater(
        currentVersion: current,
        bundleURL: URL(fileURLWithPath: "/Applications/GeminiBarLimit.app"),
        defaults: defaults,
        fetchData: { _ in newerJSON },
        isWritable: { _ in true }
    )
    expectEqual(updater.autoInstall, false, "autoInstall defaults to false")
    await updater.checkForUpdates(userInitiated: false)
    expectEqual(updater.availableRelease?.version, SemVer("0.2.0")!)
    expectEqual(updater.installing, false)
}

// MARK: - Runner

testParser()
testLocatorAndService()
testFormatting()

var done = false
Task { @MainActor in
    await testServiceFetchAndCancellation()
    await testStore()
    await testStoreLifecycle()
    await testUpdater()
    done = true
}
while !done {
    RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.01))
}

print("Tests: \(passed) passed, \(failed) failed")
exit(failed == 0 ? 0 : 1)
